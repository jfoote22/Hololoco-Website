-- Explore and scans (agreed with the user 2026-12-09; docs/explore-build-plan.md).
--
-- Scans are bag items: a Deal, Foresight, Secret sight or Deep scan, of one size
-- (500 m, 1.5 km, 4 km; Secret sight and Deep only 500 m) and one length (5, 15 or
-- 60 minutes). Using one starts it where the player aims: around them, or anywhere
-- in the city for Deal and Foresight. While it runs, app_nearby returns what it
-- reveals. Far pins come only from scans recorded here, never from a place the app
-- names. One free scan a day (not giftable, gone at midnight); more from streaks,
-- level-ups, finished quests, ladder visits and scan pickups on the map.
--
-- Also: secret offers (rare and epic only) that only a running Secret sight or
-- Deep scan shows, or reaching them in a quest, or standing within reach; the
-- businesses on the map (storefronts); and Watch eyes, private markers that open
-- when a deal appears or opens within 50 m.
--
-- No new cron job: the daily scan is handed out when the app asks (app_explore),
-- and the existing daily play-upkeep sweeps what has run out.

-- ===== Scans in the bag ======================================================
alter table public.inventory drop constraint inventory_kind_check;
alter table public.inventory add constraint inventory_kind_check
  check (kind in ('offer', 'object', 'message', 'scan'));
alter table public.inventory drop constraint inventory_status_check;
alter table public.inventory add constraint inventory_status_check
  check (status in ('held', 'dropped', 'redeemed', 'discarded', 'used'));
alter table public.inventory drop constraint inventory_source_check;
alter table public.inventory add constraint inventory_source_check
  check (source in ('capture', 'trade', 'pick_up', 'reward', 'ladder', 'pass_on', 'renew',
                    'daily', 'streak', 'level', 'quest', 'visit'));
-- Only the free daily scan runs out by itself (at the player's midnight).
alter table public.inventory add column expires_at timestamptz;

alter table public.player_stats
  add column time_zone text,
  add column daily_scan_day date,
  add column streak_days integer not null default 0,
  add column streak_best integer not null default 0,
  add column streak_day date,
  add column streak_grace_at date;

-- A secret offer: rare and epic only (save_offer_pins sets it; secret_blocked checks the rarity too).
alter table public.offers add column secret boolean not null default false;

create function private.scan_ok(p_kind text, p_size integer, p_minutes integer)
returns boolean
language sql immutable set search_path = ''
as $$
  select coalesce(p_minutes in (5, 15, 60) and case
    when p_kind in ('deal', 'fore') then p_size in (500, 1500, 4000)
    when p_kind in ('secret', 'deep') then p_size = 500
    else false
  end, false);
$$;

-- Bigger and longer is rarer: Deep is epic; Secret sight, 4 km or 60 minutes rare;
-- 1.5 km or 15 minutes uncommon; a 500 m, 5-minute Deal or Foresight scan common.
create function private.scan_rarity(p_kind text, p_size integer, p_minutes integer)
returns text
language sql immutable set search_path = ''
as $$
  select case
    when p_kind = 'deep' then 'epic'
    when p_kind = 'secret' or p_size = 4000 or p_minutes = 60 then 'rare'
    when p_size = 1500 or p_minutes = 15 then 'uncommon'
    else 'common'
  end;
$$;

create function private.scan_snapshot(p_kind text, p_size integer, p_minutes integer)
returns jsonb
language sql immutable set search_path = ''
as $$
  select jsonb_build_object(
    'title', case p_kind when 'deal' then 'Deal scan' when 'fore' then 'Foresight scan'
                         when 'secret' then 'Secret sight scan' else 'Deep scan' end,
    'scan', jsonb_build_object('kind', p_kind, 'sizeM', p_size, 'minutes', p_minutes));
$$;

-- What the bag (or the daily grant) couldn't take yet: handed over when there's room.
create table private.scans_owed (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  kind text not null,
  size_m integer not null,
  minutes integer not null,
  source text not null,
  created_at timestamptz not null default now()
);
create index scans_owed_user_idx on private.scans_owed (user_id, id);

-- Earned scans wait here until the player takes them (claim_scans), so a reward never
-- fills the bag behind their back and blocks the next coupon.
create function private.owe_scan(p_user uuid, p_kind text, p_size integer, p_minutes integer, p_source text)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not private.scan_ok(p_kind, p_size, p_minutes) then
    raise exception 'bad_scan' using errcode = 'P0001';
  end if;
  if p_user is not null and exists (select 1 from public.profiles p where p.id = p_user) then
    insert into private.scans_owed (user_id, kind, size_m, minutes, source)
    values (p_user, p_kind, p_size, p_minutes, p_source);
  end if;
end;
$$;

-- Shelf and space: a scan takes one of the bag's spaces, like an offer.
create or replace function private.shelf_of(p_kind text, p_snapshot jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_kind = 'scan' then 'scans'
    when jsonb_typeof(p_snapshot -> 'collectible') = 'object' or jsonb_typeof(p_snapshot -> 'award') = 'object' then 'collectibles'
    when p_kind = 'offer' then 'offers'
    when p_kind = 'object' then 'objects'
    when jsonb_typeof(p_snapshot -> 'found') = 'object' then 'events'
    else 'messages'
  end;
$$;

create or replace function private.space_of(p_kind text, p_snapshot jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select case private.shelf_of(p_kind, p_snapshot)
    when 'offers' then 'bag'
    when 'scans' then 'bag'
    when 'events' then 'events'
  end;
$$;

create or replace function private.bag_used(p_user uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::integer from public.inventory i
  where i.owner_id = p_user and i.status = 'held' and private.space_of(i.kind, i.snapshot) = 'bag'
    and (i.expires_at is null or i.expires_at > now());
$$;

-- Into the player's bag, or owed to them when it's full (p_queue), or nothing (the daily one).
create function private.grant_scan(p_user uuid, p_kind text, p_size integer, p_minutes integer, p_source text,
                                   p_tradeable boolean default true, p_expires timestamptz default null,
                                   p_queue boolean default true)
returns public.inventory
language plpgsql security definer set search_path = ''
as $$
declare
  v_item public.inventory;
begin
  if not private.scan_ok(p_kind, p_size, p_minutes) then
    raise exception 'bad_scan' using errcode = 'P0001';
  end if;
  if p_user is null or not exists (select 1 from public.profiles p where p.id = p_user) then
    return null;
  end if;
  if private.bag_used(p_user) >= (private.player_limits(p_user)).bag_slots then
    if p_queue then
      insert into private.scans_owed (user_id, kind, size_m, minutes, source)
      values (p_user, p_kind, p_size, p_minutes, p_source);
    end if;
    return null;
  end if;
  insert into public.inventory (owner_id, kind, rarity, tradeable, snapshot, source, captured_by, expires_at)
  values (p_user, 'scan', private.scan_rarity(p_kind, p_size, p_minutes), p_tradeable,
          private.scan_snapshot(p_kind, p_size, p_minutes), p_source, p_user, p_expires)
  returning * into v_item;
  return v_item;
end;
$$;

create or replace function public.my_inventory()
returns setof jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select public.item_to_json(i)
  from public.inventory i
  where i.owner_id = (select auth.uid())
    and (i.status in ('held', 'dropped') or (i.status = 'redeemed' and i.redeemed_at > now() - interval '30 days'))
    and (i.expires_at is null or i.expires_at > now())
  order by i.created_at desc
  limit 500;
$$;

-- ===== Running scans =========================================================
create table public.active_scans (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles (id) on delete cascade,
  item_id uuid references public.inventory (id) on delete set null,
  kind text not null check (kind in ('deal', 'fore', 'secret', 'deep')),
  lat double precision not null check (lat between -85 and 85),
  lng double precision not null check (lng between -180 and 180),
  geom extensions.geometry(Point, 4326)
    generated always as (extensions.st_setsrid(extensions.st_makepoint(lng, lat), 4326)) stored,
  radius_m integer not null check (radius_m in (500, 1500, 4000)),
  around_you boolean not null,
  started_at timestamptz not null default now(),
  ends_at timestamptz not null
);
create index active_scans_owner_idx on public.active_scans (owner_id, ends_at);
create index active_scans_geom_idx on public.active_scans using gist (geom);
alter table public.active_scans enable row level security;
-- Read and written through the functions below only.

create function private.scan_json(s public.active_scans)
returns jsonb
language sql stable set search_path = ''
as $$
  select jsonb_build_object(
    'id', s.id, 'kind', s.kind, 'lat', s.lat, 'lng', s.lng, 'radiusM', s.radius_m,
    'aroundYou', s.around_you, 'startedAt', s.started_at, 'endsAt', s.ends_at);
$$;

-- When a drop that's closed now next opens, if that's within the next 24 hours.
create function private.drop_opens_at(d public.drops)
returns timestamptz
language sql stable security definer
set search_path = ''
as $$
  select case
    when d.timing = 'always' or public.drop_is_open(d) then null
    when d.timing = 'once' then case when d.starts_at > now() and d.starts_at <= now() + interval '24 hours' then d.starts_at end
    when d.timing = 'popup' then (
      select min(w.opens)
      from (select * from private.popup_windows(d, (now() at time zone d.time_zone)::date)
            union all
            select * from private.popup_windows(d, (now() at time zone d.time_zone)::date + 1)) w
      where w.opens > now() and w.opens <= now() + interval '24 hours')
    else (
      select min(x.t)
      from (select ((y.day + b.start_time) at time zone d.time_zone) as t
            from public.schedule_blocks b
            cross join (values ((now() at time zone d.time_zone)::date),
                               ((now() at time zone d.time_zone)::date + 1)) y(day)
            where b.drop_id = d.id and extract(dow from y.day)::smallint = any (b.days)) x
      where x.t > now() and x.t <= now() + interval '24 hours')
  end;
$$;

-- ===== Secret offers =========================================================
-- A secret offer is out of sight unless the player owns it, has a Secret sight or Deep
-- scan running over it, or has reached it as a stop in a quest. Standing within reach
-- shows it too (app_nearby and capture, which know where the player is).
create function private.secret_blocked(p_drop text, p_user uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from public.offers o where o.drop_id = p_drop and o.secret and o.rarity in ('rare', 'epic'))
    and not exists (select 1 from public.drops d where d.id = p_drop and d.owner_id = p_user)
    and not exists (select 1 from public.active_scans s join public.drops d on d.id = p_drop
                    where s.owner_id = p_user and s.ends_at > now() and s.kind in ('secret', 'deep')
                      and extensions.st_dwithin(d.geom::extensions.geography, s.geom::extensions.geography, s.radius_m))
    and not exists (select 1 from public.quest_stages qs
                    join public.quests q on q.id = qs.quest_id
                    join public.quest_progress g on g.quest_id = q.id and g.user_id = p_user
                    where qs.drop_id = p_drop and q.status = 'active' and qs.position > 1 and g.stage >= qs.position - 1);
$$;


-- The rules as they were, under a new name; drop_shown adds the secret check.
create or replace function private.drop_shown_base(p_drop text, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    -- A welcome deal this person has had, or can't use.
    when exists (select 1 from public.offers o join public.drops d on d.id = o.drop_id
                 where o.drop_id = p_drop and o.welcome and private.welcome_taken(d.owner_id, p_user))
      then false
    -- One of an offer's several pins, for someone who has claimed the offer at the others.
    when private.pins_claimed(p_drop, p_user)
      then false
    when exists (select 1 from public.trail_stops t join public.trails tr on tr.id = t.trail_id
                 where t.drop_id = p_drop and t.position > 1 and tr.kind = 'trail')
      then exists (select 1 from public.drops d where d.id = p_drop and d.owner_id = p_user)
        or exists (select 1 from public.trail_stops t
                   where t.drop_id = p_drop and private.trail_reached(t.trail_id, p_user) >= t.position - 1)
    when exists (select 1 from public.player_quest_stops s join public.player_quests q on q.id = s.quest_id
                 where s.drop_id = p_drop and private.player_quest_visible(q, p_user))
      then true
    when exists (select 1 from public.quest_stages s join public.quests q on q.id = s.quest_id
                 where s.drop_id = p_drop and q.status = 'active' and s.position > 1)
      then exists (select 1 from public.quest_stages s
                   join public.quests q on q.id = s.quest_id
                   join public.quest_progress g on g.quest_id = q.id and g.user_id = p_user
                   where s.drop_id = p_drop and q.status = 'active' and g.stage >= s.position - 1)
    when exists (select 1 from public.event_stops es join public.events e on e.id = es.event_id
                 where es.drop_id = p_drop and private.event_live(e))
      then true
    else coalesce((select o.secret or private.rarity_roll(p_drop, o.rarity, p_user)
                   from public.offers o join public.drops d on d.id = o.drop_id
                   where o.drop_id = p_drop and d.type = 'offer'), true)
  end;
$$;

create or replace function private.drop_shown(p_drop text, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.drop_shown_base(p_drop, p_user) and not private.secret_blocked(p_drop, p_user);
$$;


-- Kept off the public map, search and deal alerts (they use drop_hidden): secret offers too.
create or replace function private.drop_hidden(p_drop text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when exists (select 1 from public.trail_stops t where t.drop_id = p_drop)
      then exists (select 1 from public.trail_stops t join public.trails tr on tr.id = t.trail_id
                   where t.drop_id = p_drop and t.position > 1 and tr.kind = 'trail')
    else exists (select 1 from public.collectibles k where k.drop_id = p_drop and not k.on_map)
  end
  or exists (select 1 from public.offers o where o.drop_id = p_drop and o.secret);
$$;

-- A link to a drop: a secret offer only for its owner.
create or replace function public.public_drop(drop_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select public.drop_to_json(d)
  from public.drops d
  where d.id = drop_id and d.review = 'approved' and not d.paused
    and not exists (select 1 from public.profiles p where p.id = d.owner_id and p.strikes >= 3)
    and (d.audience <> 'friends' or d.owner_id = (select auth.uid()) or private.are_friends(d.owner_id, (select auth.uid())))
    and (d.owner_id = (select auth.uid())
         or not exists (select 1 from public.offers o where o.drop_id = d.id and o.secret));
$$;

-- Quests, hunts, sets and events made by players can't give away someone's secret offer.
create function private.refuse_secret_stop()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if exists (select 1 from public.offers o join public.drops d on d.id = o.drop_id
             where o.drop_id = new.drop_id and o.secret and d.owner_id is distinct from auth.uid()) then
    raise exception 'secret_stop' using errcode = 'P0001';
  end if;
  return new;
end;
$$;
create trigger trail_stops_no_secret before insert or update of drop_id on public.trail_stops
  for each row execute function private.refuse_secret_stop();
create trigger player_quest_stops_no_secret before insert or update of drop_id on public.player_quest_stops
  for each row execute function private.refuse_secret_stop();
create trigger event_stops_no_secret before insert or update of drop_id on public.event_stops
  for each row execute function private.refuse_secret_stop();

-- ===== Using a scan ==========================================================
-- lat/lng: where the player is. at_lat/at_lng: the middle of the ring (null = the player).
-- Within max(size, sight) of the player it's "around you" and snaps to the player.
create function public.use_scan(item_id uuid, lat double precision, lng double precision,
                                at_lat double precision default null, at_lng double precision default null,
                                accuracy_m real default 10, mock boolean default false)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_item public.inventory;
  v_kind text;
  v_size integer;
  v_minutes integer;
  v_at_lat double precision := coalesce(use_scan.at_lat, use_scan.lat);
  v_at_lng double precision := coalesce(use_scan.at_lng, use_scan.lng);
  v_dist double precision;
  v_around boolean;
  v_scan public.active_scans;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if use_scan.lat is null or use_scan.lng is null
     or use_scan.lat not between -85 and 85 or use_scan.lng not between -180 and 180
     or v_at_lat not between -85 and 85 or v_at_lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(use_scan.mock, false) and not private.testing(me) then
    raise exception 'mock_location' using errcode = 'P0001';
  end if;
  if coalesce(use_scan.accuracy_m, 1000) > 100 then
    raise exception 'location_unclear' using errcode = 'P0001';
  end if;

  v_item := private.my_item(use_scan.item_id);
  if v_item.kind <> 'scan' then
    raise exception 'not_a_scan' using errcode = 'P0001';
  end if;
  if v_item.expires_at is not null and v_item.expires_at <= now() then
    raise exception 'scan_expired' using errcode = 'P0001';
  end if;
  v_kind := v_item.snapshot -> 'scan' ->> 'kind';
  v_size := (v_item.snapshot -> 'scan' ->> 'sizeM')::integer;
  v_minutes := (v_item.snapshot -> 'scan' ->> 'minutes')::integer;
  if not private.scan_ok(v_kind, v_size, v_minutes) then
    raise exception 'bad_scan' using errcode = 'P0001';
  end if;
  if (select count(*) from public.active_scans s where s.owner_id = me and s.ends_at > now()) >= 5 then
    raise exception 'limit_scans' using errcode = 'P0001';
  end if;

  v_dist := extensions.st_distance(private.point(v_at_lat, v_at_lng), private.point(use_scan.lat, use_scan.lng));
  v_around := v_dist <= greatest(v_size, (private.player_limits(me)).sight_m);
  if not v_around and v_kind in ('secret', 'deep') then
    raise exception 'around_you_only' using errcode = 'P0001';
  end if;
  -- Anywhere in the city, not across the country.
  if v_dist > 50000 then
    raise exception 'scan_too_far' using errcode = 'P0001';
  end if;
  if v_around then
    v_at_lat := use_scan.lat;
    v_at_lng := use_scan.lng;
  end if;

  insert into public.active_scans (owner_id, item_id, kind, lat, lng, radius_m, around_you, ends_at)
  values (me, v_item.id, v_kind, v_at_lat, v_at_lng, v_size, v_around, now() + make_interval(mins => v_minutes))
  returning * into v_scan;
  update public.inventory i set status = 'used', redeemed_at = now(), for_trade = false, updated_at = now()
  where i.id = v_item.id;

  return private.scan_json(v_scan) || jsonb_build_object(
    'deals', (select count(*) from public.drops d join public.offers o on o.drop_id = d.id
              where v_kind <> 'fore'
                and extensions.st_dwithin(d.geom::extensions.geography, v_scan.geom::extensions.geography, v_size)
                and (v_kind in ('deal', 'deep') or o.secret)
                and private.drop_live_for(d, me) and d.owner_id <> me and private.drop_shown(d.id, me)),
    'upcoming', (select count(*) from public.drops d join public.offers o on o.drop_id = d.id
                 where v_kind in ('fore', 'deep') and d.review = 'approved' and not d.paused and d.audience = 'everyone'
                   and extensions.st_dwithin(d.geom::extensions.geography, v_scan.geom::extensions.geography, v_size)
                   and private.drop_opens_at(d) is not null and private.drop_shown(d.id, me)),
    'secrets', (select count(*) from public.drops d join public.offers o on o.drop_id = d.id
                where v_kind in ('secret', 'deep') and o.secret
                  and extensions.st_dwithin(d.geom::extensions.geography, v_scan.geom::extensions.geography, v_size)
                  and private.drop_live_for(d, me) and private.drop_shown(d.id, me)),
    'player', public.player_json(me));
end;
$$;

-- ===== Storefronts ===========================================================
-- Businesses that have finished their setup, on the map without their deals.
create function public.app_businesses(west double precision, south double precision,
                                      east double precision, north double precision)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', b.id, 'name', coalesce(p.display_name, 'A business'), 'type', b.business_type,
           'lat', b.lat, 'lng', b.lng)), '[]'::jsonb)
  from (select * from public.businesses b
        where b.setup_done_at is not null and b.lat is not null and b.lng is not null
          and b.lat between least(south, north) and greatest(south, north)
          and b.lng between least(west, east) and greatest(west, east)
        limit 300) b
  join public.profiles p on p.id = b.id
  where p.strikes < 3;
$$;

-- ===== Watch eyes ============================================================
-- Up to three private markers at a time, a week each. One opens when a deal appears or
-- opens within 50 m after it was placed (not one already open then).
create table public.watch_eyes (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles (id) on delete cascade,
  lat double precision not null check (lat between -85 and 85),
  lng double precision not null check (lng between -180 and 180),
  geom extensions.geometry(Point, 4326)
    generated always as (extensions.st_setsrid(extensions.st_makepoint(lng, lat), 4326)) stored,
  seen_open text[] not null default '{}',
  placed_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '7 days'
);
create index watch_eyes_owner_idx on public.watch_eyes (owner_id, expires_at);
alter table public.watch_eyes enable row level security;

create function private.eye_json(e public.watch_eyes, p_user uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'id', e.id, 'lat', e.lat, 'lng', e.lng, 'placedAt', e.placed_at, 'expiresAt', e.expires_at,
    'open', exists (
      select 1 from public.drops d
      where d.type = 'offer'
        and extensions.st_dwithin(d.geom::extensions.geography, e.geom::extensions.geography, 50)
        and not (d.id = any (e.seen_open))
        and private.drop_live_for(d, p_user) and d.owner_id <> p_user and private.drop_shown(d.id, p_user)));
$$;

create function public.place_eye(lat double precision, lng double precision)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_eye public.watch_eyes;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if place_eye.lat is null or place_eye.lng is null
     or place_eye.lat not between -85 and 85 or place_eye.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if (select count(*) from public.watch_eyes e where e.owner_id = me and e.expires_at > now()) >= 3 then
    raise exception 'limit_eyes' using errcode = 'P0001';
  end if;
  insert into public.watch_eyes (owner_id, lat, lng, seen_open)
  values (me, place_eye.lat, place_eye.lng,
          array(select d.id from public.drops d
                where d.type = 'offer'
                  and extensions.st_dwithin(d.geom::extensions.geography, private.point(place_eye.lat, place_eye.lng), 50)
                  and private.drop_live_for(d, me)))
  returning * into v_eye;
  return private.eye_json(v_eye, me);
end;
$$;

create function public.remove_eye(eye_id uuid)
returns void
language sql security definer set search_path = ''
as $$
  delete from public.watch_eyes e where e.id = remove_eye.eye_id and e.owner_id = (select auth.uid());
$$;

-- ===== Earning scans =========================================================
-- Streaks: something collected each day (the player's own day); one missed day a week is forgiven.
-- Day 3: an uncommon scan; every 7th day: a rare one; every 30th: an epic Deep scan.
create function private.bump_streak(p_user uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_stats public.player_stats;
  v_today date;
  v_days integer;
  v_grace date;
begin
  select * into v_stats from public.player_stats s where s.user_id = p_user for update;
  if v_stats.user_id is null then
    return;
  end if;
  v_today := (now() at time zone coalesce(v_stats.time_zone, 'UTC'))::date;
  if v_stats.streak_day >= v_today then
    return;
  end if;
  v_grace := v_stats.streak_grace_at;
  if v_stats.streak_day = v_today - 1 then
    v_days := v_stats.streak_days + 1;
  elsif v_stats.streak_day = v_today - 2 and (v_grace is null or v_grace <= v_today - 7) then
    v_days := v_stats.streak_days + 1;
    v_grace := v_today;
  else
    v_days := 1;
  end if;
  update public.player_stats s set streak_days = v_days, streak_best = greatest(s.streak_best, v_days),
    streak_day = v_today, streak_grace_at = v_grace, updated_at = now()
  where s.user_id = p_user;

  if v_days % 30 = 0 then
    perform private.owe_scan(p_user, 'deep', 500, 15, 'streak');
  elsif v_days % 7 = 0 then
    perform private.owe_scan(p_user, 'deal', 4000, 15, 'streak');
  elsif v_days = 3 then
    perform private.owe_scan(p_user, 'deal', 1500, 15, 'streak');
  end if;
end;
$$;

create function private.inventory_streak()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.source = 'capture' and new.captured_by = new.owner_id then
    perform private.bump_streak(new.owner_id);
  end if;
  return null;
end;
$$;
create trigger inventory_streak after insert on public.inventory
  for each row execute function private.inventory_streak();

-- Level-ups: an uncommon scan each level, a rare one every 5th, an epic Deep scan every 10th.
create function private.level_reward(p_user uuid, p_level integer)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if p_level % 10 = 0 then
    perform private.owe_scan(p_user, 'deep', 500, 15, 'level');
  elsif p_level % 5 = 0 then
    perform private.owe_scan(p_user, 'deal', 4000, 60, 'level');
  else
    perform private.owe_scan(p_user, 'deal', 1500, 15, 'level');
  end if;
end;
$$;

-- XP as before; a level-up and a finished quest, hunt or event also give scans.
create or replace function private.award(p_user uuid, p_xp integer, p_points integer, p_reason text,
                                         p_drop text default null, p_quest text default null, p_event text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_before integer;
  v_after integer;
begin
  if p_xp <= 0 and p_points <= 0 then
    return;
  end if;
  insert into public.xp_log (user_id, xp, points, reason, drop_id, quest_id, event_id)
  values (p_user, p_xp, p_points, p_reason, p_drop, p_quest, p_event);
  update public.player_stats s set xp = s.xp + p_xp, points = s.points + p_points, updated_at = now()
  where s.user_id = p_user
  returning public.level_for(s.xp - p_xp), public.level_for(s.xp) into v_before, v_after;
  if v_after > v_before then
    for l in v_before + 1 .. v_after loop
      perform private.level_reward(p_user, l);
    end loop;
  end if;
  if p_reason in ('quest_complete', 'trail_complete', 'event_complete') then
    perform private.owe_scan(p_user, 'fore', 1500, 15, 'quest');
  end if;
end;
$$;

-- A ladder visit counted at the counter: a common Deal scan.
create function private.regulars_visit_scan()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.visits > coalesce(case when tg_op = 'UPDATE' then old.visits end, 0) then
    perform private.owe_scan(new.player_id, 'deal', 500, 5, 'visit');
  end if;
  return null;
end;
$$;
create trigger regulars_visit_scan after insert or update of visits on public.regulars
  for each row execute function private.regulars_visit_scan();

-- Scan pickups: a drop on the map that gives a scan when collected (staff set these).
create table public.scan_pickups (
  drop_id text primary key references public.drops (id) on delete cascade,
  kind text not null,
  size_m integer not null,
  minutes integer not null,
  check (private.scan_ok(kind, size_m, minutes))
);
alter table public.scan_pickups enable row level security;

create function public.set_scan_pickup(drop_id text, kind text default null, size_m integer default null,
                                       minutes integer default null)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_staff() then
    raise exception 'staff_only' using errcode = 'P0001';
  end if;
  if set_scan_pickup.kind is null then
    delete from public.scan_pickups p where p.drop_id = set_scan_pickup.drop_id;
    return;
  end if;
  if not private.scan_ok(set_scan_pickup.kind, set_scan_pickup.size_m, set_scan_pickup.minutes) then
    raise exception 'bad_scan' using errcode = 'P0001';
  end if;
  insert into public.scan_pickups as p (drop_id, kind, size_m, minutes)
  values (set_scan_pickup.drop_id, set_scan_pickup.kind, set_scan_pickup.size_m, set_scan_pickup.minutes)
  on conflict on constraint scan_pickups_pkey do update set kind = excluded.kind, size_m = excluded.size_m, minutes = excluded.minutes;
end;
$$;

-- Collecting a scan pickup puts the scan in the bag instead of the drop itself. Named to
-- run before the bag check, so the scan's space is what's checked.
create function private.inventory_scan_pickup()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_pick public.scan_pickups;
begin
  if new.drop_id is null or new.source <> 'capture' then
    return new;
  end if;
  select * into v_pick from public.scan_pickups p where p.drop_id = new.drop_id;
  if v_pick.drop_id is not null then
    new.kind := 'scan';
    new.rarity := private.scan_rarity(v_pick.kind, v_pick.size_m, v_pick.minutes);
    new.snapshot := private.scan_snapshot(v_pick.kind, v_pick.size_m, v_pick.minutes);
    new.tradeable := true;
  end if;
  return new;
end;
$$;
create trigger inventory_a_scan_pickup before insert on public.inventory
  for each row execute function private.inventory_scan_pickup();

-- ===== What Explore needs ====================================================
-- Hands out today's free scan (once a day, in the player's time zone; gone at their
-- midnight; not giftable), and scans owed while the bag was full; then the player's
-- scans, running scans, eyes and streak.
create function public.app_explore(time_zone text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_tz text := case when app_explore.time_zone is not null and public.is_time_zone(app_explore.time_zone)
                    then app_explore.time_zone end;
  v_stats public.player_stats;
  v_today date;
  v_daily public.inventory;
  v_owed record;
  v_waiting boolean := false;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  insert into public.player_stats (user_id) values (me) on conflict (user_id) do nothing;
  update public.player_stats s set time_zone = coalesce(v_tz, s.time_zone) where s.user_id = me
  returning * into v_stats;
  v_today := (now() at time zone coalesce(v_stats.time_zone, 'UTC'))::date;

  -- Yesterday's free scan is gone.
  update public.inventory i set status = 'discarded', updated_at = now()
  where i.owner_id = me and i.kind = 'scan' and i.status = 'held' and i.expires_at <= now();

  if v_stats.daily_scan_day is distinct from v_today then
    v_daily := private.grant_scan(me, 'deal', 500, 5, 'daily', false,
                                  ((v_today + 1)::timestamp at time zone coalesce(v_stats.time_zone, 'UTC')), false);
    if v_daily.id is not null then
      update public.player_stats s set daily_scan_day = v_today where s.user_id = me;
    else
      v_waiting := true;
    end if;
  end if;

  select * into v_stats from public.player_stats s where s.user_id = me;
  return private.explore_json(me, v_stats, v_today) || jsonb_build_object('dailyWaiting', v_waiting);
end;
$$;

-- Earned scans waiting: list them (explore_json) and take them into the bag while there's room.
create function public.claim_scans(owed_ids bigint[] default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_owed record;
  v_stats public.player_stats;
  v_full boolean := false;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  for v_owed in select * from private.scans_owed o
                where o.user_id = me and (claim_scans.owed_ids is null or o.id = any (claim_scans.owed_ids))
                order by o.id for update loop
    if private.bag_used(me) >= (private.player_limits(me)).bag_slots then
      v_full := true;
      exit;
    end if;
    delete from private.scans_owed o where o.id = v_owed.id;
    perform private.grant_scan(me, v_owed.kind, v_owed.size_m, v_owed.minutes, v_owed.source);
  end loop;
  select * into v_stats from public.player_stats s where s.user_id = me;
  return private.explore_json(me, v_stats, (now() at time zone coalesce(v_stats.time_zone, 'UTC'))::date)
         || jsonb_build_object('bagFull', v_full);
end;
$$;

create function private.explore_json(me uuid, v_stats public.player_stats, v_today date)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'scans', coalesce((select jsonb_agg(public.item_to_json(i) order by i.created_at)
                       from public.inventory i
                       where i.owner_id = me and i.kind = 'scan' and i.status = 'held'
                         and (i.expires_at is null or i.expires_at > now())), '[]'::jsonb),
    'active', coalesce((select jsonb_agg(private.scan_json(s) order by s.started_at)
                        from public.active_scans s where s.owner_id = me and s.ends_at > now()), '[]'::jsonb),
    'eyes', coalesce((select jsonb_agg(private.eye_json(e, me) order by e.placed_at)
                      from public.watch_eyes e where e.owner_id = me and e.expires_at > now()), '[]'::jsonb),
    'eyesLeft', 3 - (select count(*) from public.watch_eyes e where e.owner_id = me and e.expires_at > now()),
    'owed', coalesce((select jsonb_agg(jsonb_build_object(
                        'id', o.id, 'source', o.source, 'at', o.created_at,
                        'rarity', private.scan_rarity(o.kind, o.size_m, o.minutes),
                        'title', private.scan_snapshot(o.kind, o.size_m, o.minutes) ->> 'title',
                        'scan', private.scan_snapshot(o.kind, o.size_m, o.minutes) -> 'scan') order by o.id)
                      from private.scans_owed o where o.user_id = me), '[]'::jsonb),
    'streak', jsonb_build_object(
      'days', case when v_stats.streak_day >= v_today - 1
                     or (v_stats.streak_day = v_today - 2
                         and (v_stats.streak_grace_at is null or v_stats.streak_grace_at <= v_today - 7))
                   then v_stats.streak_days else 0 end,
      'best', v_stats.streak_best,
      'today', coalesce(v_stats.streak_day = v_today, false)),
    'player', public.player_json(me));
$$;


-- A secret offer within reach can be collected without a scan (capture checks the distance first).
create or replace function public.capture(drop_id text, lat double precision, lng double precision, accuracy_m real default 10,
                               mock boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_testing boolean := private.testing(auth.uid());
  v_drop public.drops;
  v_offer public.offers;
  v_stats public.player_stats;
  v_here extensions.geography;
  v_seconds double precision;
  v_limit integer := 1;
  v_take boolean := false;
  v_sold_out boolean := false;
  v_stage record;
  v_progress public.quest_progress;
  v_advance boolean := false;
  v_event record;
  v_event_ids text[] := '{}';
  v_found text[];
  v_total integer;
  v_item public.inventory;
  v_reward public.inventory;
  v_xp integer := 0;
  v_points integer := 0;
  v_gain integer;
  v_ever integer;
  v_kept integer;
  v_quest_json jsonb;
  v_events_json jsonb := '[]'::jsonb;
  v_rewards_json jsonb := '[]'::jsonb;
  v_player_quest boolean;
  v_own boolean;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if capture.lat is null or capture.lng is null
     or capture.lat not between -85 and 85 or capture.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(capture.mock, false) and not private.testing(me) then
    raise exception 'mock_location' using errcode = 'P0001';
  end if;
  if coalesce(capture.accuracy_m, 1000) > 100 then
    raise exception 'location_unclear' using errcode = 'P0001';
  end if;
  v_here := private.point(capture.lat, capture.lng);

  -- One capture at a time per player.
  insert into public.player_stats (user_id) values (me) on conflict (user_id) do nothing;
  select * into v_stats from public.player_stats s where s.user_id = me for update;

  select * into v_drop from public.drops d where d.id = capture.drop_id;
  if v_drop.id is null or not private.drop_live_for(v_drop, me) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;
  -- Your own drop only as a stop in a quest someone else made.
  v_own := v_drop.owner_id = me;
  if v_own and not private.own_stop(v_drop.id, me) then
    raise exception 'own_drop' using errcode = 'P0001';
  end if;

  if extensions.st_distance(v_drop.geom::extensions.geography, v_here)
     > 40 + least(greatest(coalesce(capture.accuracy_m, 0), 0), 30) then
    raise exception 'too_far' using errcode = 'P0001';
  end if;

  -- In test mode a tester may jump from place to place.
  if v_stats.last_capture_at > now() - interval '1 hour' and not v_testing then
    v_seconds := greatest(extract(epoch from now() - v_stats.last_capture_at), 1);
    if extensions.st_distance(private.point(v_stats.last_lat, v_stats.last_lng), v_here) / v_seconds > 70 then
      raise exception 'moving_too_fast' using errcode = 'P0001';
    end if;
  end if;

  if (select count(*) from public.inventory i
      where i.captured_by = me and i.source = 'capture' and i.created_at > now() - interval '1 day') >= 100 then
    raise exception 'limit_captures' using errcode = 'P0001';
  end if;

  -- Its quest stage, if it's in an active quest.
  select s.quest_id, s.position, q.stage_count into v_stage
  from public.quest_stages s join public.quests q on q.id = s.quest_id
  where s.drop_id = v_drop.id and q.status = 'active'
  limit 1;
  if v_stage.quest_id is not null then
    select * into v_progress from public.quest_progress g
    where g.quest_id = v_stage.quest_id and g.user_id = me for update;
    -- A stop of a quest the player made, or a friend shared, opens it anyway.
    v_player_quest := exists (select 1 from public.player_quest_stops ps join public.player_quests pq on pq.id = ps.quest_id
                              where ps.drop_id = v_drop.id and private.player_quest_visible(pq, me));
    if v_stage.position > 1 and coalesce(v_progress.stage, 0) < v_stage.position - 1 and not v_player_quest then
      raise exception 'quest_locked' using errcode = 'P0001';
    end if;
    v_advance := coalesce(v_progress.stage, 0) = v_stage.position - 1 and v_progress.completed_at is null;
  end if;

  -- A business's welcome deal is one per person.
  if v_drop.type = 'offer' and not v_own and private.welcome_taken(v_drop.owner_id, me)
     and exists (select 1 from public.offers o where o.drop_id = v_drop.id and o.welcome) then
    raise exception 'welcome_taken' using errcode = 'P0001';
  end if;

  -- Claimed already at another of the offer's pins: say so, rather than that it isn't there.
  if v_drop.type = 'offer' and not v_own and private.pins_claimed(v_drop.id, me) then
    raise exception 'already_captured' using errcode = 'P0001';
  end if;
  if not private.drop_shown_base(v_drop.id, me) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;

  -- Events it's a stop of, where it's the player's next find. Never your own.
  for v_event in
    select e.id, e.format, es.position,
           coalesce(g.found, '{}') as found_ids
    from public.event_stops es
    join public.events e on e.id = es.event_id
    left join public.event_progress g on g.event_id = e.id and g.user_id = me
    where es.drop_id = v_drop.id and private.event_live(e) and not v_own
      and g.completed_at is null
      and not (v_drop.id = any (coalesce(g.found, '{}')))
  loop
    if v_event.format = 'hunt' or v_event.position = coalesce(array_length(v_event.found_ids, 1), 0) + 1 then
      v_event_ids := v_event_ids || v_event.id;
    end if;
  end loop;

  -- A new item?
  if v_drop.type = 'offer' then
    select * into v_offer from public.offers o where o.drop_id = v_drop.id;
    v_limit := v_offer.per_person;
  end if;
  -- What they threw away doesn't count: it can be captured again. Everything
  -- else they got from it does: held, left on the map, redeemed or traded.
  -- A business's welcome pins count as one deal, and so do an offer's several pins: the
  -- limit is for all of them, and XP comes once.
  select count(*), count(*) filter (where i.status <> 'discarded') into v_ever, v_kept
  from public.inventory i
  where i.captured_by = me and i.source = 'capture'
    and (i.drop_id = v_drop.id
         or (coalesce(v_offer.welcome, false) and i.business_id = v_drop.owner_id
             and exists (select 1 from public.offers w where w.drop_id = i.drop_id and w.welcome))
         or (v_offer.pin_group is not null
             and exists (select 1 from public.offers g where g.drop_id = i.drop_id and g.pin_group = v_offer.pin_group)));
  if v_kept < v_limit then
    -- Your own coupon doesn't come out of what's left for others.
    if v_drop.type = 'offer' and not v_own then
      v_take := private.change_stock(v_drop.id, 1);
      v_sold_out := not v_take;
    else
      v_take := true;
    end if;
  end if;

  if not v_take and not v_advance and cardinality(v_event_ids) = 0 then
    raise exception '%', case when v_sold_out then 'sold_out' else 'already_captured' end using errcode = 'P0001';
  end if;

  if v_take then
    -- Your own copy stays yours: it can't be traded, given or left on the map.
    insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
    values (me, v_drop.id, v_drop.owner_id, v_drop.type, v_offer.rarity, coalesce(v_offer.tradeable, true) and not v_own,
            private.drop_snapshot(v_drop), 'capture', me)
    returning * into v_item;
    -- XP once for each capture allowed: capturing again what they threw away earns
    -- none, and neither does your own.
    if v_ever < v_limit and not v_own then
      v_gain := private.capture_xp(v_drop.type, v_offer.rarity);
      perform private.award(me, v_gain, 0, 'capture', v_drop.id);
      v_xp := v_xp + v_gain;
    end if;
  end if;

  if v_advance then
    insert into public.quest_progress as g (quest_id, user_id, stage)
    values (v_stage.quest_id, me, v_stage.position)
    on conflict (quest_id, user_id) do update set stage = excluded.stage, updated_at = now()
    returning g.* into v_progress;
    if not v_own then
      perform private.award(me, 25, 0, 'quest_stage', v_drop.id, v_stage.quest_id);
      v_xp := v_xp + 25;
    end if;
    if v_stage.position = v_stage.stage_count then
      update public.quest_progress g set completed_at = now()
      where g.quest_id = v_stage.quest_id and g.user_id = me
      returning g.* into v_progress;
      perform private.award(me, 300, 100, 'quest_complete', v_drop.id, v_stage.quest_id);
      v_xp := v_xp + 300;
      v_points := v_points + 100;
    end if;
    v_quest_json := jsonb_build_object('id', v_stage.quest_id, 'stage', v_progress.stage,
                                       'stageCount', v_stage.stage_count, 'completed', v_progress.completed_at is not null);
  end if;

  for v_event in
    select e.*, (select count(*) from public.event_stops x where x.event_id = e.id) as total
    from public.events e where e.id = any (v_event_ids)
  loop
    insert into public.event_progress as g (event_id, user_id, found)
    values (v_event.id, me, array[v_drop.id])
    on conflict (event_id, user_id) do update set found = g.found || v_drop.id
    returning g.found into v_found;
    perform private.award(me, v_event.stop_xp, 0, 'event_stop', v_drop.id, null, v_event.id);
    v_xp := v_xp + v_event.stop_xp;

    if cardinality(v_found) >= v_event.total then
      update public.event_progress g set completed_at = now() where g.event_id = v_event.id and g.user_id = me;
      perform private.award(me, v_event.bonus_xp, v_event.bonus_points, 'event_complete', null, null, v_event.id);
      v_xp := v_xp + v_event.bonus_xp;
      v_points := v_points + v_event.bonus_points;
      -- The reward, while it lasts.
      if v_event.reward_drop_id is not null and private.change_stock(v_event.reward_drop_id, 1) then
        insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
        select me, d.id, d.owner_id, 'offer', o.rarity, o.tradeable, private.drop_snapshot(d), 'reward', me
        from public.drops d join public.offers o on o.drop_id = d.id
        where d.id = v_event.reward_drop_id
        returning * into v_reward;
        if v_reward.id is not null then
          v_rewards_json := v_rewards_json || public.item_to_json(v_reward);
        end if;
      end if;
    end if;
    v_events_json := v_events_json || jsonb_build_object(
      'id', v_event.id, 'found', cardinality(v_found), 'total', v_event.total,
      'completed', cardinality(v_found) >= v_event.total);
  end loop;

  update public.player_stats s set
    -- Test-mode captures don't move the last place, so turning test mode off
    -- measures from where the tester really was.
    last_lat = case when v_testing then s.last_lat else capture.lat end,
    last_lng = case when v_testing then s.last_lng else capture.lng end,
    last_capture_at = case when v_testing then s.last_capture_at else now() end,
    captures = s.captures + case when v_take and not v_own then 1 else 0 end, updated_at = now()
  where s.user_id = me;

  return jsonb_build_object(
    'item', case when v_item.id is not null then public.item_to_json(v_item) end,
    'xp', v_xp,
    'points', v_points,
    'own', v_own,
    'quest', v_quest_json,
    'events', v_events_json,
    'rewards', v_rewards_json,
    'player', public.player_json(me));
end;
$$;

-- Scans: what kind, size and length, and when the daily one runs out.
create or replace function public.item_to_json(i public.inventory)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'id', i.id,
    'kind', i.kind,
    'rarity', i.rarity,
    'title', i.snapshot ->> 'title',
    'status', i.status,
    'source', i.source,
    'tradeable', i.tradeable,
    'forTrade', i.for_trade,
    'dropId', i.drop_id,
    'shelf', private.shelf_of(i.kind, i.snapshot),
    'copy', i.copy_no,
    'copies', (select c.copies from private.drop_copies c where c.drop_id = i.drop_id),
    'drop', i.snapshot,
    'valueNowCents', case when i.status = 'held' or i.status = 'dropped' then public.item_value_now(i.snapshot) end,
    'at', i.created_at,
    'redeemedAt', i.redeemed_at,
    'validUntil', i.snapshot -> 'validUntil',
    'scan', i.snapshot -> 'scan',
    'expiresAt', i.expires_at,
    'ladder', i.snapshot -> 'ladder',
    -- A pass-on you earned is for giving to a friend; one a friend gave you is yours to use.
    'passOn', case when i.source = 'pass_on' then
                case when i.captured_by = i.owner_id then 'give' else 'use' end end,
    'redemption', (select jsonb_build_object('code', r.code, 'expiresAt', r.expires_at)
                   from public.redemptions r
                   where r.item_id = i.id and r.player_id = i.owner_id and r.confirmed_at is null and r.expires_at > now()
                   order by r.id desc limit 1),
    -- Where it can be redeemed by scanning: the business's counters (the button needs you near one).
    'counters', case when i.kind = 'offer' and i.status = 'held' then
                  (select jsonb_agg(jsonb_build_object('lat', c.lat, 'lng', c.lng, 'name', c.name) order by c.created_at)
                   from public.counters c where c.business_id = i.business_id and c.retired_at is null) end,
    'onMap', (select jsonb_build_object('lat', l.lat, 'lng', l.lng, 'expiresAt', l.expires_at)
              from public.loose_items l where l.item_id = i.id));
$$;

-- An offer says if it is secret; a scan pickup says what scan it gives.
create or replace function public.drop_to_json(d public.drops)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', d.id,
    'type', d.type,
    'title', d.title,
    'description', d.description,
    'objectId', d.object_id,
    'asset', (select jsonb_build_object(
                'id', a.id, 'kind', a.kind, 'status', a.status,
                'model', a.public_model_path, 'thumbnail', a.public_thumbnail_path, 'photo', a.public_photo_path)
              from public.assets a where a.id = d.asset_id),
    'offer', (select jsonb_build_object(
                'savings', o.savings, 'terms', o.terms, 'quantity', o.quantity,
                'remaining', greatest(o.quantity - o.claimed, 0), 'perPersonLimit', o.per_person,
                'rarity', o.rarity, 'inQuests', o.in_quests, 'secret', o.secret,
                'kind', o.kind, 'category', o.category, 'tradeable', o.tradeable,
                'valueCents', o.value_cents, 'decayPercent', o.decay_percent, 'decayDays', o.decay_days,
                'valueSince', o.created_at, 'validDays', o.valid_days, 'expiresWithValue', o.expires_with_value,
                'valueNowCents', public.offer_value_now(o.value_cents, o.decay_percent, o.decay_days, o.created_at))
              from public.offers o where o.drop_id = d.id and d.type = 'offer'),
    'found', (select public.found_public_json(e) from public.found_events e where e.id = d.found_event_id),
    'collectible', (select jsonb_build_object(
                      'collectionId', c.id, 'collection', c.title, 'style', c.style, 'position', k.position,
                      'count', (select count(*) from public.collectibles x where x.collection_id = c.id),
                      'rarity', k.rarity, 'copies', k.copies, 'onMap', k.on_map,
                      'remaining', greatest(k.copies - coalesce((select dc.copies from private.drop_copies dc where dc.drop_id = d.id), 0), 0))
                    from public.collectibles k join public.collections c on c.id = k.collection_id
                    where k.drop_id = d.id and d.type = 'object'),
    'trail', (select jsonb_build_object(
                'trailId', t.id, 'trail', t.title, 'kind', t.kind, 'position', s.position,
                'count', (select count(*) from public.trail_stops x where x.trail_id = t.id),
                'review', t.review)
              from public.trail_stops s join public.trails t on t.id = s.trail_id
              where s.drop_id = d.id and (t.review = 'approved' or t.owner_id = (select auth.uid()))),
    'scanPickup', (select jsonb_build_object('kind', p.kind, 'sizeM', p.size_m, 'minutes', p.minutes)
                   from public.scan_pickups p where p.drop_id = d.id),
    'placement', jsonb_build_object('lat', d.lat, 'lng', d.lng, 'height', d.height, 'size', d.size, 'turn', d.turn),
    'timeZone', d.time_zone,
    'timing', case d.timing
      when 'always' then jsonb_build_object('kind', 'always')
      when 'once' then jsonb_build_object(
        'kind', 'once',
        'start', to_char(d.starts_at at time zone d.time_zone, 'YYYY-MM-DD"T"HH24:MI'),
        'end', to_char(d.ends_at at time zone d.time_zone, 'YYYY-MM-DD"T"HH24:MI'))
      when 'popup' then jsonb_build_object(
        'kind', 'popup',
        'count', d.popup_count,
        'minutes', d.popup_minutes,
        'times', (select jsonb_agg(to_char(t, 'HH24:MI') order by t) from unnest(d.popup_times) t),
        'blocks', coalesce((
          select jsonb_agg(jsonb_build_object(
                   'days', to_jsonb(b.days),
                   'start', to_char(b.start_time, 'HH24:MI'),
                   'end', to_char(b.end_time, 'HH24:MI')) order by b.id)
          from public.schedule_blocks b where b.drop_id = d.id), '[]'::jsonb))
      else jsonb_build_object(
        'kind', 'weekly',
        'blocks', coalesce((
          select jsonb_agg(jsonb_build_object(
                   'days', to_jsonb(b.days),
                   'start', to_char(b.start_time, 'HH24:MI'),
                   'end', to_char(b.end_time, 'HH24:MI')) order by b.id)
          from public.schedule_blocks b where b.drop_id = d.id), '[]'::jsonb))
    end,
    'audience', d.audience,
    'owner', (select jsonb_build_object('name', coalesce(p.display_name, 'Someone'), 'kind', p.kind, 'verified', false)
              from public.profiles p where p.id = d.owner_id),
    'review', d.review,
    'reviewReason', d.review_reason,
    'paused', d.paused,
    'openNow', public.drop_is_open(d),
    'closesAt', private.drop_closes_at(d),
    'createdAt', d.created_at
  );
$$;

-- The offer flow's "Keep it secret" (rare and epic offers only).
create or replace function public.save_offer_pins(drop jsonb, spots jsonb, saved_offer uuid default null)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_group uuid := gen_random_uuid();
  v_spot jsonb;
  v_input jsonb;
  v_n integer := 0;
  v_id text;
  v_ids text[] := '{}';
  v_saved public.saved_offers;
  v_door public.businesses;
  v_drop jsonb := drop;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if coalesce(drop ->> 'type', '') <> 'offer' or jsonb_typeof(drop -> 'placement') <> 'object' then
    raise exception 'offer_incomplete' using errcode = 'P0001';
  end if;
  if jsonb_typeof(spots) <> 'array' or jsonb_array_length(spots) not between 1 and 11 then
    raise exception 'bad_spread' using errcode = 'P0001';
  end if;
  if saved_offer is not null then
    select * into v_saved from public.saved_offers s where s.id = saved_offer and s.business_id = me;
    if v_saved.id is null then
      raise exception 'not_found' using errcode = 'P0001';
    end if;
    -- How rare it is follows what kind of deal it is, never a free choice; an offer that
    -- comes again and again is the holder's own.
    v_drop := jsonb_set(v_drop, '{offer,rarity}', to_jsonb(private.deal_rarity(v_saved.deal_kind)));
    if v_saved.deal_kind = 'repeat' then
      v_drop := jsonb_set(v_drop, '{offer,tradeable}', 'false');
    end if;
    -- How long a collected coupon is good for comes from the saved offer too.
    v_drop := jsonb_set(jsonb_set(v_drop, '{offer,validDays}', coalesce(to_jsonb(v_saved.valid_days), 'null'::jsonb)),
                        '{offer,expiresWithValue}', to_jsonb(v_saved.expires_with_value));
  end if;
  select * into v_door from public.businesses b where b.id = me;
  for v_spot in select s.value from jsonb_array_elements(spots) s loop
    v_n := v_n + 1;
    if jsonb_typeof(v_spot) <> 'object'
       or coalesce(jsonb_typeof(v_spot -> 'lat'), '') <> 'number'
       or coalesce(jsonb_typeof(v_spot -> 'lng'), '') <> 'number' then
      raise exception 'bad_spread' using errcode = 'P0001';
    end if;
    -- Anywhere in the business's own city: within 25 km of its door.
    if v_door.lat is not null and extensions.st_distance(
         extensions.st_setsrid(extensions.st_makepoint((v_spot ->> 'lng')::double precision,
                                                       (v_spot ->> 'lat')::double precision), 4326)::extensions.geography,
         extensions.st_setsrid(extensions.st_makepoint(v_door.lng, v_door.lat), 4326)::extensions.geography) > 25000 then
      raise exception 'spot_too_far' using errcode = 'P0001', detail = v_n::text;
    end if;
    v_input := jsonb_set(jsonb_set(v_drop - 'id', '{placement,lat}', v_spot -> 'lat'), '{placement,lng}', v_spot -> 'lng');
    if jsonb_typeof(v_spot -> 'quantity') = 'number' then
      v_input := jsonb_set(v_input, '{offer,quantity}', v_spot -> 'quantity');
    end if;
    begin
      v_id := public.save_drop(v_input);
    exception when raise_exception then
      if sqlerrm = 'limit_crowded' then
        raise exception 'spot_crowded' using errcode = 'P0001', detail = v_n::text;
      end if;
      raise;
    end;
    v_ids := v_ids || v_id;
  end loop;
  update public.offers o
  set pin_group = case when v_n > 1 then v_group end, saved_offer_id = saved_offer,
      secret = coalesce((v_drop -> 'offer' ->> 'secret')::boolean, false) and o.rarity in ('rare', 'epic'),
      deal_kind = v_saved.deal_kind, repeat_uses = v_saved.repeat_uses, repeat_days = v_saved.repeat_days
  where o.drop_id = any (v_ids);
  return (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'review', d.review, 'lat', d.lat, 'lng', d.lng)
                                    order by array_position(v_ids, d.id)), '[]'::jsonb)
          from public.drops d where d.id = any (v_ids));
end;
$$;

-- The daily upkeep also sweeps finished scans, old eyes and yesterday's free scans.
create or replace function private.play_upkeep()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_returned integer;
  v_expired integer;
begin
  with gone as (
    delete from public.loose_items l where l.expires_at <= now() returning l.item_id, l.dropped_by
  )
  update public.inventory i set owner_id = gone.dropped_by, status = 'held', updated_at = now()
  from gone where i.id = gone.item_id and i.status = 'dropped';
  get diagnostics v_returned = row_count;

  update public.trades t set status = 'expired', decided_at = now() where t.status = 'open' and t.expires_at <= now();
  get diagnostics v_expired = row_count;

  delete from public.redemptions r where r.confirmed_at is null and r.expires_at < now() - interval '1 day';

  delete from public.active_scans s where s.ends_at < now() - interval '1 day';
  delete from public.watch_eyes e where e.expires_at < now();
  update public.inventory i set status = 'discarded', updated_at = now()
  where i.kind = 'scan' and i.status = 'held' and i.expires_at <= now();

  if private.setting('billing_open', 'off') = 'on' then
    perform private.call_function('billing', jsonb_build_object('action', 'sync'));
  end if;
  if private.setting('weekly_email', 'off') = 'on' and extract(isodow from now()) = 1 then
    perform private.call_function('weekly-email', jsonb_build_object('action', 'send'));
  end if;
  return jsonb_build_object('returned', v_returned, 'tradesExpired', v_expired);
end;
$$;

-- The streak, for the map's level chip.
create or replace function public.player_json(p_user uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'handle', p.handle,
    'name', p.display_name,
    'xp', coalesce(s.xp, 0),
    'points', coalesce(s.points, 0),
    'level', public.level_for(coalesce(s.xp, 0)),
    'levelXp', public.xp_for_level(public.level_for(coalesce(s.xp, 0))),
    'nextLevelXp', public.xp_for_level(public.level_for(coalesce(s.xp, 0)) + 1),
    'captures', coalesce(s.captures, 0),
    'streakDays', case when s.streak_day >= (now() at time zone coalesce(s.time_zone, 'UTC'))::date - 1
                         or (s.streak_day = (now() at time zone coalesce(s.time_zone, 'UTC'))::date - 2
                             and (s.streak_grace_at is null
                                  or s.streak_grace_at <= (now() at time zone coalesce(s.time_zone, 'UTC'))::date - 7))
                       then s.streak_days else 0 end,
    'sightMetres', coalesce(s.sight_m, 300),
    'bagSlots', coalesce(s.bag_slots, 10),
    'bagUsed', private.bag_used(p.id),
    'eventSlots', coalesce(s.event_slots, 50),
    'eventsHeld', private.events_held(p.id),
    'questsDone', (select count(*) from public.quest_progress g where g.user_id = p.id and g.completed_at is not null),
    'eventsDone', (select count(*) from public.event_progress g where g.user_id = p.id and g.completed_at is not null))
  from public.profiles p
  left join public.player_stats s on s.user_id = p.id
  where p.id = p_user;
$$;

-- Running scans, what they reveal beyond sight, deals opening soon, and eyes. A secret
-- offer within reach shows without a scan.
create or replace function public.app_nearby(lat double precision, lng double precision, radius_m integer default 500)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_here extensions.geography;
  v_radius integer := least(greatest(coalesce(radius_m, 500), 50), (private.player_limits(me)).sight_m);
begin
  if app_nearby.lat is null or app_nearby.lng is null
     or app_nearby.lat not between -85 and 85 or app_nearby.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  v_here := private.point(app_nearby.lat, app_nearby.lng);

  return jsonb_build_object(
    'radius', v_radius,
    'drops', coalesce((
      select jsonb_agg(x.j order by x.dist)
      from (
        select public.drop_to_json(d) || jsonb_build_object(
                 'distance', round(m.dist::numeric, 1),
                 'captured', me is not null and exists (
                   select 1 from public.inventory i where i.drop_id = d.id and i.captured_by = me and i.source = 'capture'
                     and i.status <> 'discarded'),
                 'mine', d.owner_id = me,
                 'ownStop', d.owner_id = me and private.own_stop(d.id, me),
                 'friend', me is not null and d.owner_id <> me and private.are_friends(d.owner_id, me),
                 'quest', (select jsonb_build_object('id', q.id, 'name', q.name, 'position', s.position, 'stageCount', q.stage_count)
                           from public.quest_stages s join public.quests q on q.id = s.quest_id
                           where s.drop_id = d.id and q.status = 'active' limit 1),
                 'events', (select jsonb_agg(jsonb_build_object('id', e.id, 'title', e.title, 'position', es.position))
                            from public.event_stops es join public.events e on e.id = es.event_id
                            where es.drop_id = d.id and private.event_live(e))) as j,
               m.dist
        from public.drops d
        cross join lateral (select extensions.st_distance(d.geom::extensions.geography, v_here) as dist) m
        where extensions.st_dwithin(d.geom::extensions.geography, v_here, v_radius)
          and private.drop_live_for(d, me)
          and (private.drop_shown(d.id, me) or (m.dist <= 70 and private.drop_shown_base(d.id, me)))
        order by m.dist
        limit 200) x), '[]'::jsonb),
    'far', coalesce((
      select jsonb_agg(x.j order by x.dist)
      from (
        select public.drop_to_json(d) || jsonb_build_object(
                 'distance', round(m.dist::numeric, 1), 'captured', false, 'mine', false, 'far', true) as j,
               m.dist
        from public.drops d
        cross join lateral (select extensions.st_distance(d.geom::extensions.geography, v_here) as dist) m
        left join public.trail_stops t on t.drop_id = d.id
        left join public.trails tr on tr.id = t.trail_id
        where d.id in (select s.drop_id from public.trail_stops s
                       union all
                       select k.drop_id from public.collectibles k where k.on_map)
          and extensions.st_dwithin(d.geom::extensions.geography, v_here, 50000)
          and m.dist > v_radius
          and public.drop_on_map(d)
          and (tr.id is null or tr.review = 'approved')
          and (me is null or d.owner_id <> me)
          and not (me is not null and exists (
                     select 1 from public.inventory i where i.drop_id = d.id and i.captured_by = me and i.source = 'capture'))
          and case
                when t.drop_id is null then m.dist <= 10000
                when t.position = 1 or tr.kind = 'tour' then m.dist <= 10000
                else me is not null and private.trail_reached(t.trail_id, me) = t.position - 1
                     and not private.has_left('trail', t.trail_id, me)
              end
        order by m.dist
        limit 100) x), '[]'::jsonb),
    'items', coalesce((
      select jsonb_agg(x.j order by x.dist)
      from (
        select jsonb_build_object(
                 'id', i.id, 'kind', i.kind, 'rarity', i.rarity, 'title', i.snapshot ->> 'title', 'drop', i.snapshot,
                 'placement', jsonb_build_object('lat', l.lat, 'lng', l.lng),
                 'distance', round(m.dist::numeric, 1), 'droppedAt', l.dropped_at, 'mine', l.dropped_by = me,
                 'forFriends', l.for_friends,
                 'friend', me is not null and l.dropped_by <> me and private.are_friends(l.dropped_by, me)) as j,
               m.dist
        from public.loose_items l
        join public.inventory i on i.id = l.item_id
        cross join lateral (select extensions.st_distance(l.geom::extensions.geography, v_here) as dist) m
        where extensions.st_dwithin(l.geom::extensions.geography, v_here, v_radius)
          and l.expires_at > now() and i.status = 'dropped'
          and (not l.for_friends or l.dropped_by = me or private.are_friends(l.dropped_by, me))
        order by m.dist
        limit 100) x), '[]'::jsonb),
    'quests', coalesce((
      select jsonb_agg(public.quest_to_json(q) || jsonb_build_object(
               'progress', (select jsonb_build_object('stage', g.stage, 'completedAt', g.completed_at)
                            from public.quest_progress g where g.quest_id = q.id and g.user_id = me)))
      from public.quests q
      where q.status = 'active'
        and exists (select 1 from public.quest_stages s join public.drops d on d.id = s.drop_id
                    where s.quest_id = q.id and s.position = 1
                      and extensions.st_dwithin(d.geom::extensions.geography, v_here, v_radius))), '[]'::jsonb),
    'events', coalesce((
      select jsonb_agg(public.event_to_json(e, me))
      from public.events e
      where private.event_live(e)
        and exists (select 1 from public.event_stops s join public.drops d on d.id = s.drop_id
                    where s.event_id = e.id
                      and extensions.st_dwithin(d.geom::extensions.geography, v_here, v_radius))), '[]'::jsonb),
    'scans', coalesce((select jsonb_agg(private.scan_json(s) order by s.started_at)
                       from public.active_scans s where s.owner_id = me and s.ends_at > now()), '[]'::jsonb),
    'scanned', coalesce((
      select jsonb_agg(x.j order by x.dist)
      from (
        select distinct on (d.id) public.drop_to_json(d) || jsonb_build_object(
                 'distance', round(extensions.st_distance(d.geom::extensions.geography, v_here)::numeric, 1),
                 'captured', exists (select 1 from public.inventory i where i.drop_id = d.id and i.captured_by = me
                                       and i.source = 'capture' and i.status <> 'discarded'),
                 'mine', d.owner_id = me,
                 'scanned', true) as j,
               extensions.st_distance(d.geom::extensions.geography, v_here) as dist
        from public.active_scans s
        join public.drops d
          on extensions.st_dwithin(d.geom::extensions.geography, s.geom::extensions.geography, s.radius_m)
        join public.offers o on o.drop_id = d.id
        where me is not null and s.owner_id = me and s.ends_at > now()
          and (s.kind in ('deal', 'deep') or (s.kind = 'secret' and o.secret))
          and d.type = 'offer'
          and not extensions.st_dwithin(d.geom::extensions.geography, v_here, v_radius)
          and private.drop_live_for(d, me)
          and private.drop_shown(d.id, me)
        order by d.id
        limit 300) x), '[]'::jsonb),
    'upcoming', coalesce((
      select jsonb_agg(x.j order by x.opens)
      from (
        select distinct on (d.id) public.drop_to_json(d) || jsonb_build_object(
                 'distance', round(extensions.st_distance(d.geom::extensions.geography, v_here)::numeric, 1),
                 'opensAt', private.drop_opens_at(d),
                 'mine', d.owner_id = me,
                 'upcoming', true) as j,
               private.drop_opens_at(d) as opens
        from public.active_scans s
        join public.drops d
          on extensions.st_dwithin(d.geom::extensions.geography, s.geom::extensions.geography, s.radius_m)
        where me is not null and s.owner_id = me and s.ends_at > now() and s.kind in ('fore', 'deep')
          and d.type = 'offer' and d.review = 'approved' and not d.paused and d.audience = 'everyone'
          and not exists (select 1 from public.profiles p where p.id = d.owner_id and p.strikes >= 3)
          and private.drop_opens_at(d) is not null
          and private.drop_shown(d.id, me)
        order by d.id
        limit 100) x), '[]'::jsonb),
    'eyes', coalesce((select jsonb_agg(private.eye_json(e, me) order by e.placed_at)
                      from public.watch_eyes e where e.owner_id = me and e.expires_at > now()), '[]'::jsonb),
    'social', case when me is not null then jsonb_build_object(
      'requests', (select count(*) from public.friend_requests r where r.to_id = me),
      'unread', (select count(*) from public.notes n
                 where n.to_id = me and n.read_at is null and not n.hidden
                   and private.are_friends(n.from_id, me))) end,
    'player', case when me is not null then public.player_json(me) end);
end;
$$;

-- ===== Who may call what =====================================================
revoke execute on function private.scan_ok(text, integer, integer) from public, anon, authenticated;
revoke execute on function private.scan_rarity(text, integer, integer) from public, anon, authenticated;
revoke execute on function private.scan_snapshot(text, integer, integer) from public, anon, authenticated;
revoke execute on function private.grant_scan(uuid, text, integer, integer, text, boolean, timestamptz, boolean) from public, anon, authenticated;
revoke execute on function private.scan_json(public.active_scans) from public, anon, authenticated;
revoke execute on function private.drop_opens_at(public.drops) from public, anon, authenticated;
revoke execute on function private.secret_blocked(text, uuid) from public, anon, authenticated;
revoke execute on function private.drop_shown_base(text, uuid) from public, anon, authenticated;
revoke execute on function private.refuse_secret_stop() from public, anon, authenticated;
revoke execute on function private.eye_json(public.watch_eyes, uuid) from public, anon, authenticated;
revoke execute on function private.bump_streak(uuid) from public, anon, authenticated;
revoke execute on function private.inventory_streak() from public, anon, authenticated;
revoke execute on function private.level_reward(uuid, integer) from public, anon, authenticated;
revoke execute on function private.regulars_visit_scan() from public, anon, authenticated;
revoke execute on function private.inventory_scan_pickup() from public, anon, authenticated;

revoke execute on function public.use_scan(uuid, double precision, double precision, double precision, double precision, real, boolean) from public, anon;
revoke execute on function public.app_businesses(double precision, double precision, double precision, double precision) from public, anon;
revoke execute on function public.place_eye(double precision, double precision) from public, anon;
revoke execute on function public.remove_eye(uuid) from public, anon;
revoke execute on function public.set_scan_pickup(text, text, integer, integer) from public, anon;
revoke execute on function public.app_explore(text) from public, anon;
grant execute on function public.use_scan(uuid, double precision, double precision, double precision, double precision, real, boolean) to authenticated;
grant execute on function public.app_businesses(double precision, double precision, double precision, double precision) to authenticated;
grant execute on function public.place_eye(double precision, double precision) to authenticated;
grant execute on function public.remove_eye(uuid) to authenticated;
grant execute on function public.set_scan_pickup(text, text, integer, integer) to authenticated;
grant execute on function public.app_explore(text) to authenticated;
revoke execute on function private.owe_scan(uuid, text, integer, integer, text) from public, anon, authenticated;
revoke execute on function private.explore_json(uuid, public.player_stats, date) from public, anon, authenticated;
revoke execute on function public.claim_scans(bigint[]) from public, anon;
grant execute on function public.claim_scans(bigint[]) to authenticated;
