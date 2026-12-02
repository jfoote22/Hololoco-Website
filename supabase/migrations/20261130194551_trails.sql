-- Trails, and collectibles seen from afar (asked for 2026-11-30).
--
--  * Each collectible shows on the map one of two ways, its maker's choice: hidden
--    until a player is in range (within their sight, like every drop), or on the
--    map from afar (up to 10 km away), for collections meant to be found.
--  * A trail (or tour) is a route through its maker's own drops, in order: drops of
--    any kind. Anyone can make one. Its first stop shows on the map from afar. Each
--    stop after it stays hidden, and can't be captured, until the player has
--    captured the one before. Then it shows from afar too (up to 50 km), and the app
--    draws the walking route to it. Stops captured before, in any order, count.
--  * Capturing the last stop finishes the trail: its award, numbered in the order
--    people finish, worth 100 XP, not tradeable, on the Collectibles shelf. The
--    maker never gets their own.
--  * Plans cap trails and their stops: Free 1 trail of up to 10 stops, Plus 5 of
--    25, Business and Events 25 of 50. Staff have no limits.
--  * The website's public map and search leave out what's hidden: collectibles
--    hidden until in range, and trail stops after the first.
--  * Collections drop their "trail" style: trails are their own thing now.
--  * When a drop in a trail or a collection is deleted, the ones after it move up,
--    so the numbers stay 1 to n.

alter table public.plans
  add column trails integer not null default 1 check (trails between 0 and 10000),
  add column trail_stops integer not null default 10 check (trail_stops between 2 and 200);
update public.plans set trails = 1, trail_stops = 10 where id = 'free';
update public.plans set trails = 5, trail_stops = 25 where id = 'plus';
update public.plans set trails = 25, trail_stops = 50 where id in ('business', 'events');

alter table public.collectibles add column on_map boolean not null default false;

update public.collections set style = 'custom' where style = 'trail';
alter table public.collections drop constraint collections_style_check;
alter table public.collections add constraint collections_style_check
  check (style in ('series', 'tiered', 'limited', 'custom'));

create table public.trails (
  id text primary key default public.new_drop_id(),
  owner_id uuid not null references public.profiles (id) on delete cascade,
  title text not null check (char_length(btrim(title)) between 1 and 60),
  description text not null default '' check (char_length(description) <= 400),
  award_title text not null check (char_length(btrim(award_title)) between 1 and 60),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index trails_owner_idx on public.trails (owner_id);

create table public.trail_stops (
  drop_id text primary key references public.drops (id) on delete cascade,
  trail_id text not null references public.trails (id) on delete cascade,
  position smallint not null check (position between 1 and 200),
  -- Deferred, so stops can be renumbered.
  unique (trail_id, position) deferrable initially deferred
);

create table public.trail_awards (
  trail_id text not null references public.trails (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  number integer not null,
  item_id uuid references public.inventory (id) on delete set null,
  at timestamptz not null default now(),
  primary key (trail_id, user_id)
);
create index trail_awards_user_idx on public.trail_awards (user_id);

-- Read and changed only through the functions below.
alter table public.trails enable row level security;
alter table public.trail_stops enable row level security;
alter table public.trail_awards enable row level security;
revoke all on table public.trails, public.trail_stops, public.trail_awards from anon, authenticated;

alter table public.xp_log drop constraint xp_log_reason_check;
alter table public.xp_log add constraint xp_log_reason_check
  check (reason in ('capture', 'quest_stage', 'quest_complete', 'event_stop', 'event_complete', 'pick_up',
                    'collection_complete', 'trail_complete'));

-- ---------------------------------------------------------------------------
-- Keeping the numbers 1 to n when a stop or an item goes (its drop deleted, or
-- taken out of its collection).
-- ---------------------------------------------------------------------------

create function public.trail_stops_close_gaps()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.trail_stops t set position = r.n
  from (select s.drop_id, row_number() over (partition by s.trail_id order by s.position) as n
        from public.trail_stops s
        where s.trail_id in (select distinct g.trail_id from gone g)) r
  where t.drop_id = r.drop_id and t.position <> r.n;
  return null;
end;
$$;

create function public.collectibles_close_gaps()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.collectibles k set position = r.n
  from (select c.drop_id, row_number() over (partition by c.collection_id order by c.position) as n
        from public.collectibles c
        where c.collection_id in (select distinct g.collection_id from gone g)) r
  where k.drop_id = r.drop_id and k.position <> r.n;
  return null;
end;
$$;

revoke execute on function public.trail_stops_close_gaps() from public, anon, authenticated;
revoke execute on function public.collectibles_close_gaps() from public, anon, authenticated;

create trigger trail_stops_close_gaps
  after delete on public.trail_stops
  referencing old table as gone
  for each statement execute function public.trail_stops_close_gaps();

create trigger collectibles_close_gaps
  after delete on public.collectibles
  referencing old table as gone
  for each statement execute function public.collectibles_close_gaps();

-- Taking an item out of its collection: the trigger above closes the gap now.
create or replace function private.take_out_collectible(p_drop text)
returns void
language sql
security definer
set search_path = ''
as $$
  delete from public.collectibles k where k.drop_id = p_drop;
$$;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- How far along a trail a player is: the stops captured in a row from the first.
-- Stops captured before, even before the trail existed, count.
create function private.trail_reached(p_trail text, p_user uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case when p_user is null then 0 else coalesce(
    (select min(s.position)::integer - 1
     from public.trail_stops s
     where s.trail_id = p_trail
       and not exists (select 1 from public.inventory i
                       where i.drop_id = s.drop_id and i.captured_by = p_user and i.source = 'capture')),
    (select count(*)::integer from public.trail_stops s where s.trail_id = p_trail)) end;
$$;

-- Left off the website's public map and search: a trail's stops after the first,
-- and (when not in a trail) collectibles hidden until a player is in range.
create function private.drop_hidden(p_drop text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when exists (select 1 from public.trail_stops t where t.drop_id = p_drop)
      then exists (select 1 from public.trail_stops t where t.drop_id = p_drop and t.position > 1)
    else exists (select 1 from public.collectibles k where k.drop_id = p_drop and not k.on_map)
  end;
$$;

revoke execute on function private.trail_reached(text, uuid) from public, anon, authenticated;
revoke execute on function private.drop_hidden(text) from public, anon, authenticated;

-- Does this drop show up for this player (as in play, with trails first)? A trail's
-- later stop: to its maker, and to a player once they've captured the stop before.
create or replace function private.drop_shown(p_drop text, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when exists (select 1 from public.trail_stops t where t.drop_id = p_drop and t.position > 1)
      then exists (select 1 from public.drops d where d.id = p_drop and d.owner_id = p_user)
        or exists (select 1 from public.trail_stops t
                   where t.drop_id = p_drop and private.trail_reached(t.trail_id, p_user) >= t.position - 1)
    when exists (select 1 from public.quest_stages s join public.quests q on q.id = s.quest_id
                 where s.drop_id = p_drop and q.status = 'active' and s.position > 1)
      then exists (select 1 from public.quest_stages s
                   join public.quests q on q.id = s.quest_id
                   join public.quest_progress g on g.quest_id = q.id and g.user_id = p_user
                   where s.drop_id = p_drop and q.status = 'active' and g.stage >= s.position - 1)
    when exists (select 1 from public.event_stops es join public.events e on e.id = es.event_id
                 where es.drop_id = p_drop and private.event_live(e))
      then true
    else coalesce((select private.rarity_roll(p_drop, o.rarity, p_user)
                   from public.offers o join public.drops d on d.id = o.drop_id
                   where o.drop_id = p_drop and d.type = 'offer'), true)
  end;
$$;

-- ---------------------------------------------------------------------------
-- Drops say when they're a trail's stop, and whether a collectible is on the map
-- from afar (as in collections, plus `trail` and `collectible.onMap`).
-- ---------------------------------------------------------------------------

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
                'rarity', o.rarity, 'inQuests', o.in_quests,
                'kind', o.kind, 'category', o.category, 'tradeable', o.tradeable,
                'valueCents', o.value_cents, 'decayPercent', o.decay_percent, 'decayDays', o.decay_days,
                'valueSince', o.created_at,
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
                'trailId', t.id, 'trail', t.title, 'position', s.position,
                'count', (select count(*) from public.trail_stops x where x.trail_id = t.id))
              from public.trail_stops s join public.trails t on t.id = s.trail_id
              where s.drop_id = d.id),
    'placement', jsonb_build_object('lat', d.lat, 'lng', d.lng, 'height', d.height, 'size', d.size, 'turn', d.turn),
    'timeZone', d.time_zone,
    'timing', case d.timing
      when 'always' then jsonb_build_object('kind', 'always')
      when 'once' then jsonb_build_object(
        'kind', 'once',
        'start', to_char(d.starts_at at time zone d.time_zone, 'YYYY-MM-DD"T"HH24:MI'),
        'end', to_char(d.ends_at at time zone d.time_zone, 'YYYY-MM-DD"T"HH24:MI'))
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
    'createdAt', d.created_at
  );
$$;

-- The website's map and search, without what's hidden (as in people_and_drops).
create or replace function public.public_drops_in_bounds(
  west double precision,
  south double precision,
  east double precision,
  north double precision,
  max_results integer default 300
)
returns setof jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select public.drop_to_json(d)
  from public.drops d
  where extensions.st_intersects(d.geom, extensions.st_makeenvelope(west, south, east, north, 4326))
    and public.drop_on_map(d)
    and not private.drop_hidden(d.id)
  order by d.created_at desc
  limit least(greatest(max_results, 1), 500);
$$;

create or replace function public.search_public_drops(query text, max_results integer default 3)
returns setof jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select public.drop_to_json(d)
  from public.drops d
  left join public.profiles p on p.id = d.owner_id
  left join public.library_objects o on o.id = d.object_id
  where char_length(btrim(query)) between 1 and 100
    and public.drop_on_map(d)
    and not private.drop_hidden(d.id)
    and not exists (
      select 1
      from regexp_split_to_table(lower(btrim(query)), '\s+') w
      where w <> ''
        and position(w in lower(concat_ws(' ', d.title, p.display_name, d.description, o.name))) = 0
    )
  order by d.created_at desc
  limit least(greatest(max_results, 1), 20);
$$;

-- ---------------------------------------------------------------------------
-- Nearby (as in pick_up_again), plus `far`: what shows on the map from beyond
-- sight. Trail starts and collectibles on the map from afar up to 10 km away, and
-- the player's next stop on each trail they're on up to 50 km away. Not the
-- player's own drops, nor what they've captured.
-- ---------------------------------------------------------------------------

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
          and public.drop_on_map(d)
          and private.drop_shown(d.id, me)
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
        where d.id in (select s.drop_id from public.trail_stops s
                       union all
                       select k.drop_id from public.collectibles k where k.on_map)
          and extensions.st_dwithin(d.geom::extensions.geography, v_here, 50000)
          and m.dist > v_radius
          and public.drop_on_map(d)
          and (me is null or d.owner_id <> me)
          and not (me is not null and exists (
                     select 1 from public.inventory i where i.drop_id = d.id and i.captured_by = me and i.source = 'capture'))
          and case
                when t.drop_id is null then m.dist <= 10000
                when t.position = 1 then m.dist <= 10000
                else me is not null and private.trail_reached(t.trail_id, me) = t.position - 1
              end
        order by m.dist
        limit 100) x), '[]'::jsonb),
    'items', coalesce((
      select jsonb_agg(x.j order by x.dist)
      from (
        select jsonb_build_object(
                 'id', i.id, 'kind', i.kind, 'rarity', i.rarity, 'title', i.snapshot ->> 'title', 'drop', i.snapshot,
                 'placement', jsonb_build_object('lat', l.lat, 'lng', l.lng),
                 'distance', round(m.dist::numeric, 1), 'droppedAt', l.dropped_at, 'mine', l.dropped_by = me) as j,
               m.dist
        from public.loose_items l
        join public.inventory i on i.id = l.item_id
        cross join lateral (select extensions.st_distance(l.geom::extensions.geography, v_here) as dist) m
        where extensions.st_dwithin(l.geom::extensions.geography, v_here, v_radius)
          and l.expires_at > now() and i.status = 'dropped'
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
    'player', case when me is not null then public.player_json(me) end);
end;
$$;

-- ---------------------------------------------------------------------------
-- Trails in the app
-- ---------------------------------------------------------------------------

-- A trail as a player sees it: how far along they are, the stops so far (later
-- ones by number only), and the next stop on the map.
create function private.trail_play_json(t public.trails, p_user uuid, p_here extensions.geography)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', t.id,
    'title', t.title,
    'description', t.description,
    'awardTitle', t.award_title,
    'owner', (select jsonb_build_object('name', coalesce(p.display_name, 'Someone'), 'kind', p.kind)
              from public.profiles p where p.id = t.owner_id),
    'count', c.n,
    'reached', r.reached,
    'award', (select jsonb_build_object('number', a.number, 'at', a.at)
              from public.trail_awards a where a.trail_id = t.id and a.user_id = p_user),
    'stops', coalesce((
      select jsonb_agg(jsonb_build_object(
               'position', s.position,
               'title', case when s.position <= r.reached + 1 then d.title end,
               'done', s.position <= r.reached) order by s.position)
      from public.trail_stops s join public.drops d on d.id = s.drop_id
      where s.trail_id = t.id), '[]'::jsonb),
    'next', (select public.drop_to_json(d) || jsonb_build_object(
                      'distance', round(extensions.st_distance(d.geom::extensions.geography, p_here)::numeric, 1),
                      'captured', false, 'mine', false)
             from public.trail_stops s join public.drops d on d.id = s.drop_id
             where s.trail_id = t.id and s.position = r.reached + 1 and public.drop_on_map(d)))
  from (select private.trail_reached(t.id, p_user) as reached) r,
       (select count(*)::integer as n from public.trail_stops s where s.trail_id = t.id) c;
$$;

revoke execute on function private.trail_play_json(public.trails, uuid, extensions.geography) from public, anon, authenticated;

-- The trails for the app's Quests tab: the ones the player is on or has finished,
-- anywhere, then ones starting within 10 km. Not their own.
create function public.app_trails(lat double precision, lng double precision)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_here extensions.geography;
begin
  if app_trails.lat is null or app_trails.lng is null
     or app_trails.lat not between -85 and 85 or app_trails.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  v_here := private.point(app_trails.lat, app_trails.lng);
  return coalesce((
    select jsonb_agg(x.j order by x.started desc, x.dist)
    from (
      select private.trail_play_json(tr, me, v_here) as j, r.reached > 0 as started, m.dist
      from public.trails tr
      join public.trail_stops s1 on s1.trail_id = tr.id and s1.position = 1
      join public.drops d1 on d1.id = s1.drop_id
      cross join lateral (select private.trail_reached(tr.id, me) as reached) r
      cross join lateral (select extensions.st_distance(d1.geom::extensions.geography, v_here) as dist) m
      where (me is null or tr.owner_id <> me)
        and not exists (select 1 from public.profiles p where p.id = tr.owner_id and p.strikes >= 3)
        and (r.reached > 0 or (m.dist <= 10000 and public.drop_on_map(d1)))
      order by r.reached > 0 desc, m.dist
      limit 50) x), '[]'::jsonb);
end;
$$;

-- Finishing a trail: when a capture means the player has now captured every stop.
create function public.inventory_trail_award()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_trail public.trails;
  v_total integer;
  v_number integer;
  v_maker text;
  v_item public.inventory;
begin
  if new.drop_id is null or new.source <> 'capture' or new.captured_by is null then
    return new;
  end if;
  select tr.* into v_trail
  from public.trail_stops s join public.trails tr on tr.id = s.trail_id
  where s.drop_id = new.drop_id;
  if v_trail.id is null or v_trail.owner_id = new.captured_by then
    return new;
  end if;
  if exists (select 1 from public.trail_awards a where a.trail_id = v_trail.id and a.user_id = new.captured_by) then
    return new;
  end if;
  select count(*) into v_total from public.trail_stops s where s.trail_id = v_trail.id;
  if v_total = 0 or private.trail_reached(v_trail.id, new.captured_by) < v_total then
    return new;
  end if;

  -- Numbered in the order people finish.
  perform 1 from public.trails tr where tr.id = v_trail.id for update;
  select count(*) + 1 into v_number from public.trail_awards a where a.trail_id = v_trail.id;
  select coalesce(p.display_name, 'Someone') into v_maker from public.profiles p where p.id = v_trail.owner_id;
  insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by, copy_no)
  values (new.captured_by, null, v_trail.owner_id, 'object', null, false,
          jsonb_build_object(
            'type', 'object', 'title', v_trail.award_title,
            'description', 'For finishing ' || v_trail.title || '.',
            'objectId', 'star',
            'owner', jsonb_build_object('name', v_maker, 'kind', null, 'verified', false),
            'award', jsonb_build_object('trailId', v_trail.id, 'trail', v_trail.title,
                                        'number', v_number, 'count', v_total)),
          'reward', new.captured_by, v_number)
  returning * into v_item;
  insert into public.trail_awards (trail_id, user_id, number, item_id)
  values (v_trail.id, new.captured_by, v_number, v_item.id);
  insert into public.player_stats (user_id) values (new.captured_by) on conflict (user_id) do nothing;
  perform private.award(new.captured_by, 100, 0, 'trail_complete', null);
  return new;
end;
$$;

revoke execute on function public.inventory_trail_award() from public, anon, authenticated;

create trigger inventory_trail_award
  after insert on public.inventory
  for each row execute function public.inventory_trail_award();

-- Taking your own drop back (as in testers_and_mock_locations): not a trail's stop either.
create or replace function public.take_back_drop(drop_id text, lat double precision, lng double precision, accuracy_m real default 10,
                                                 mock boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_drop public.drops;
  v_item public.inventory;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if take_back_drop.lat is null or take_back_drop.lng is null
     or take_back_drop.lat not between -85 and 85 or take_back_drop.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(take_back_drop.mock, false) and not private.testing(me) then
    raise exception 'mock_location' using errcode = 'P0001';
  end if;
  if coalesce(take_back_drop.accuracy_m, 1000) > 100 then
    raise exception 'location_unclear' using errcode = 'P0001';
  end if;

  select * into v_drop from public.drops d where d.id = take_back_drop.drop_id for update;
  if v_drop.id is null or v_drop.owner_id is distinct from me or not public.drop_on_map(v_drop) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;
  if v_drop.type = 'offer' then
    raise exception 'own_offer' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.quest_stages s join public.quests q on q.id = s.quest_id
             where s.drop_id = v_drop.id and q.status = 'active')
     or exists (select 1 from public.event_stops es join public.events e on e.id = es.event_id
                where es.drop_id = v_drop.id and private.event_live(e))
     or exists (select 1 from public.trail_stops t where t.drop_id = v_drop.id) then
    raise exception 'drop_in_use' using errcode = 'P0001';
  end if;
  if extensions.st_distance(v_drop.geom::extensions.geography, private.point(take_back_drop.lat, take_back_drop.lng))
     > 40 + least(greatest(coalesce(take_back_drop.accuracy_m, 0), 0), 30) then
    raise exception 'too_far' using errcode = 'P0001';
  end if;

  -- Into the bag first: a full bag stops it here, with the drop still on the map.
  insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
  values (me, v_drop.id, v_drop.owner_id, v_drop.type, null, true, private.drop_snapshot(v_drop), 'pick_up', me)
  returning * into v_item;
  update public.drops d set paused = true where d.id = v_drop.id;

  insert into public.player_stats (user_id) values (me) on conflict (user_id) do nothing;
  return jsonb_build_object('item', public.item_to_json(v_item), 'xp', 0, 'player', public.player_json(me));
end;
$$;

-- ---------------------------------------------------------------------------
-- Trails on the website
-- ---------------------------------------------------------------------------

-- A trail as its maker sees it: its stops in order, and how many people have
-- started and finished it.
create function private.trail_json(t public.trails)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', t.id,
    'title', t.title,
    'description', t.description,
    'awardTitle', t.award_title,
    'createdAt', t.created_at,
    'finished', (select count(*) from public.trail_awards a where a.trail_id = t.id),
    'started', (select count(distinct i.captured_by)
                from public.trail_stops s join public.inventory i on i.drop_id = s.drop_id and i.source = 'capture'
                where s.trail_id = t.id and s.position = 1),
    'stops', coalesce((
      select jsonb_agg(jsonb_build_object(
               'dropId', d.id, 'title', d.title, 'type', d.type, 'position', s.position, 'objectId', d.object_id,
               'review', d.review, 'paused', d.paused, 'onMap', public.drop_on_map(d), 'lat', d.lat, 'lng', d.lng)
             order by s.position)
      from public.trail_stops s join public.drops d on d.id = s.drop_id
      where s.trail_id = t.id), '[]'::jsonb));
$$;

revoke execute on function private.trail_json(public.trails) from public, anon, authenticated;

-- The signed-in person's trails, and what their plan allows (null: no limit).
create function public.my_trails()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'limits', jsonb_build_object(
      'trails', case when p.is_staff then null else pl.trails end,
      'stops', case when p.is_staff then null else pl.trail_stops end),
    'trails', coalesce((select jsonb_agg(private.trail_json(t) order by t.created_at desc)
                        from public.trails t where t.owner_id = p.id), '[]'::jsonb))
  from public.profiles p
  cross join lateral public.plan_of(p.id) pl
  where p.id = (select auth.uid());
$$;

-- Makes a trail, or changes one: {id?, title, description, awardTitle}.
create function public.save_trail(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_id text := nullif(btrim(coalesce(payload ->> 'id', '')), '');
  v_title text := btrim(coalesce(payload ->> 'title', ''));
  v_description text := btrim(coalesce(payload ->> 'description', ''));
  v_award text := btrim(coalesce(payload ->> 'awardTitle', ''));
  v_staff boolean;
  v_row public.trails;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  select coalesce(p.is_staff, false) into v_staff from public.profiles p where p.id = me;
  if not v_staff and public.account_standing(me) = 'suspended' then
    raise exception 'account_suspended' using errcode = 'P0001';
  end if;
  if v_title = '' or char_length(v_title) > 60 then
    raise exception 'trail_title' using errcode = 'P0001';
  end if;
  if char_length(v_description) > 400 then
    raise exception 'trail_description' using errcode = 'P0001';
  end if;
  if v_award = '' then
    v_award := left(v_title, 51) || ' complete';
  end if;
  if char_length(v_award) > 60 then
    raise exception 'award_title' using errcode = 'P0001';
  end if;

  if v_id is null then
    if not v_staff and (select count(*) from public.trails t where t.owner_id = me) >= (public.plan_of(me)).trails then
      raise exception 'limit_trails' using errcode = 'P0001';
    end if;
    insert into public.trails (owner_id, title, description, award_title)
    values (me, v_title, v_description, v_award)
    returning * into v_row;
  else
    update public.trails t set title = v_title, description = v_description, award_title = v_award, updated_at = now()
    where t.id = v_id and t.owner_id = me
    returning * into v_row;
    if v_row.id is null then
      raise exception 'trail_not_found' using errcode = 'P0001';
    end if;
  end if;
  return private.trail_json(v_row);
end;
$$;

-- Deletes a trail. Its drops stay on the map, as they were; awards already given stay too.
create function public.delete_trail(trail_id text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.trails t where t.id = delete_trail.trail_id and t.owner_id = auth.uid();
  if not found then
    raise exception 'trail_not_found' using errcode = 'P0001';
  end if;
end;
$$;

-- Sets a trail's stops, in order: any of the person's own drops, each in one trail
-- at most. Returns the trail.
create function public.set_trail_stops(trail_id text, drop_ids text[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_trail public.trails;
  v_count integer := coalesce(cardinality(set_trail_stops.drop_ids), 0);
  v_staff boolean;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  select * into v_trail from public.trails t where t.id = set_trail_stops.trail_id and t.owner_id = me for update;
  if v_trail.id is null then
    raise exception 'trail_not_found' using errcode = 'P0001';
  end if;
  if exists (select 1 from unnest(set_trail_stops.drop_ids) x where x is null)
     or v_count <> (select count(distinct x) from unnest(set_trail_stops.drop_ids) x) then
    raise exception 'bad_stops' using errcode = 'P0001';
  end if;
  select coalesce(p.is_staff, false) into v_staff from public.profiles p where p.id = me;
  if not v_staff and v_count > (public.plan_of(me)).trail_stops then
    raise exception 'limit_trail_stops' using errcode = 'P0001';
  end if;
  if exists (select 1 from unnest(set_trail_stops.drop_ids) x
             where not exists (select 1 from public.drops d where d.id = x and d.owner_id = me)) then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.trail_stops s
             where s.drop_id = any (set_trail_stops.drop_ids) and s.trail_id <> v_trail.id) then
    raise exception 'stop_in_other_trail' using errcode = 'P0001';
  end if;

  delete from public.trail_stops s where s.trail_id = v_trail.id;
  insert into public.trail_stops (drop_id, trail_id, position)
  select u.x, v_trail.id, u.n
  from unnest(set_trail_stops.drop_ids) with ordinality as u(x, n);
  update public.trails t set updated_at = now() where t.id = v_trail.id;
  return private.trail_json(v_trail);
end;
$$;

-- Adds one of the person's drops to the end of a trail (the website's add flow,
-- after publishing a new stop). Already in it: nothing changes.
create function public.add_trail_stop(trail_id text, drop_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_trail public.trails;
  v_stops text[];
begin
  select * into v_trail from public.trails t where t.id = add_trail_stop.trail_id and t.owner_id = auth.uid();
  if v_trail.id is null then
    raise exception 'trail_not_found' using errcode = 'P0001';
  end if;
  select coalesce(array_agg(s.drop_id order by s.position), '{}') into v_stops
  from public.trail_stops s where s.trail_id = v_trail.id;
  if add_trail_stop.drop_id = any (v_stops) then
    return private.trail_json(v_trail);
  end if;
  return public.set_trail_stops(v_trail.id, v_stops || add_trail_stop.drop_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Collections: on the map from afar, and no trail style (as in collections)
-- ---------------------------------------------------------------------------

create or replace function private.collection_json(c public.collections)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', c.id,
    'title', c.title,
    'description', c.description,
    'style', c.style,
    'awardTitle', c.award_title,
    'createdAt', c.created_at,
    'finished', (select count(*) from public.collection_awards a where a.collection_id = c.id),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
               'dropId', k.drop_id, 'title', d.title, 'position', k.position, 'rarity', k.rarity, 'copies', k.copies,
               'onMap', k.on_map,
               'collected', coalesce((select dc.copies from private.drop_copies dc where dc.drop_id = k.drop_id), 0),
               'objectId', d.object_id, 'review', d.review, 'paused', d.paused)
             order by k.position)
      from public.collectibles k join public.drops d on d.id = k.drop_id
      where k.collection_id = c.id), '[]'::jsonb));
$$;

create or replace function public.save_collection(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_id text := nullif(btrim(coalesce(payload ->> 'id', '')), '');
  v_title text := btrim(coalesce(payload ->> 'title', ''));
  v_description text := btrim(coalesce(payload ->> 'description', ''));
  v_style text := coalesce(payload ->> 'style', 'series');
  v_award text := btrim(coalesce(payload ->> 'awardTitle', ''));
  v_staff boolean;
  v_row public.collections;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  select coalesce(p.is_staff, false) into v_staff from public.profiles p where p.id = me;
  if not v_staff and public.account_standing(me) = 'suspended' then
    raise exception 'account_suspended' using errcode = 'P0001';
  end if;
  if v_title = '' or char_length(v_title) > 60 then
    raise exception 'collection_title' using errcode = 'P0001';
  end if;
  if char_length(v_description) > 400 then
    raise exception 'collection_description' using errcode = 'P0001';
  end if;
  if v_style not in ('series', 'tiered', 'limited', 'custom') then
    raise exception 'bad_style' using errcode = 'P0001';
  end if;
  if v_award = '' then
    v_award := left(v_title, 51) || ' complete';
  end if;
  if char_length(v_award) > 60 then
    raise exception 'award_title' using errcode = 'P0001';
  end if;

  if v_id is null then
    if not v_staff and (select count(*) from public.collections c where c.owner_id = me) >= (public.plan_of(me)).collections then
      raise exception 'limit_collections' using errcode = 'P0001';
    end if;
    insert into public.collections (owner_id, title, description, style, award_title)
    values (me, v_title, v_description, v_style, v_award)
    returning * into v_row;
  else
    if v_style = 'limited' and (select count(*) from public.collectibles k where k.collection_id = v_id) > 1 then
      raise exception 'limited_one_item' using errcode = 'P0001';
    end if;
    update public.collections c set
      title = v_title, description = v_description, style = v_style, award_title = v_award, updated_at = now()
    where c.id = v_id and c.owner_id = me
    returning * into v_row;
    if v_row.id is null then
      raise exception 'not_found' using errcode = 'P0001';
    end if;
  end if;
  return private.collection_json(v_row);
end;
$$;

-- As in collections, plus on_map: whether it shows on the map from afar. That can
-- change any time, even once copies are out.
drop function public.set_collectible(text, text, text, integer);
create function public.set_collectible(drop_id text, collection_id text, rarity text, copies integer,
                                       on_map boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_drop public.drops;
  v_collection public.collections;
  v_was public.collectibles;
  v_staff boolean;
  v_plan public.plans;
  v_out integer;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  select * into v_drop from public.drops d where d.id = set_collectible.drop_id and d.owner_id = me;
  if v_drop.id is null then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
  if v_drop.type <> 'object' then
    raise exception 'collectible_objects_only' using errcode = 'P0001';
  end if;
  select * into v_collection from public.collections c where c.id = set_collectible.collection_id and c.owner_id = me for update;
  if v_collection.id is null then
    raise exception 'collection_not_found' using errcode = 'P0001';
  end if;
  if set_collectible.rarity is null or set_collectible.rarity not in ('common', 'uncommon', 'rare', 'ultra_rare', 'legendary') then
    raise exception 'bad_rarity' using errcode = 'P0001';
  end if;
  select coalesce(p.is_staff, false) into v_staff from public.profiles p where p.id = me;
  v_plan := public.plan_of(me);
  if set_collectible.copies is null or set_collectible.copies < 1 or set_collectible.copies > 1000000 then
    raise exception 'bad_copies' using errcode = 'P0001';
  end if;
  if not v_staff and set_collectible.copies > v_plan.copies_per_item then
    raise exception 'limit_copies' using errcode = 'P0001';
  end if;

  v_out := coalesce((select dc.copies from private.drop_copies dc where dc.drop_id = v_drop.id), 0);
  select * into v_was from public.collectibles k where k.drop_id = v_drop.id for update;

  if v_was.drop_id is not null and v_out > 0 then
    -- Copies are out: its collection and rarity stay, and the edition can only end sooner.
    if v_was.collection_id <> v_collection.id or v_was.rarity <> set_collectible.rarity then
      raise exception 'collectible_in_use' using errcode = 'P0001';
    end if;
    if set_collectible.copies > v_was.copies then
      raise exception 'edition_closed' using errcode = 'P0001';
    end if;
    if set_collectible.copies < v_out then
      raise exception 'copies_below_collected' using errcode = 'P0001';
    end if;
  end if;

  if v_was.drop_id is not null and v_was.collection_id = v_collection.id then
    update public.collectibles k
    set rarity = set_collectible.rarity, copies = set_collectible.copies, on_map = coalesce(set_collectible.on_map, false)
    where k.drop_id = v_drop.id;
  else
    if v_was.drop_id is not null then
      perform private.take_out_collectible(v_drop.id);
    end if;
    if v_collection.style = 'limited' and exists (select 1 from public.collectibles k where k.collection_id = v_collection.id) then
      raise exception 'limited_one_item' using errcode = 'P0001';
    end if;
    if not v_staff and (select count(*) from public.collectibles k where k.collection_id = v_collection.id) >= v_plan.collection_items then
      raise exception 'limit_collection_items' using errcode = 'P0001';
    end if;
    insert into public.collectibles (drop_id, collection_id, position, rarity, copies, on_map)
    values (v_drop.id, v_collection.id,
            coalesce((select max(k.position) from public.collectibles k where k.collection_id = v_collection.id), 0) + 1,
            set_collectible.rarity, set_collectible.copies, coalesce(set_collectible.on_map, false));
  end if;
  return private.collection_json(v_collection);
end;
$$;

revoke execute on function public.set_collectible(text, text, text, integer, boolean) from public, anon;
revoke execute on function public.app_trails(double precision, double precision) from public;
revoke execute on function public.my_trails() from public, anon;
revoke execute on function public.save_trail(jsonb) from public, anon;
revoke execute on function public.delete_trail(text) from public, anon;
revoke execute on function public.set_trail_stops(text, text[]) from public, anon;
revoke execute on function public.add_trail_stop(text, text) from public, anon;
grant execute on function public.set_collectible(text, text, text, integer, boolean) to authenticated;
grant execute on function public.app_trails(double precision, double precision) to anon, authenticated;
grant execute on function public.my_trails() to authenticated;
grant execute on function public.save_trail(jsonb) to authenticated;
grant execute on function public.delete_trail(text) to authenticated;
grant execute on function public.set_trail_stops(text, text[]) to authenticated;
grant execute on function public.add_trail_stop(text, text) to authenticated;
