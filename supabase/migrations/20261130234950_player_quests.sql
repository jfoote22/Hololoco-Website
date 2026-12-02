-- Quests players make (asked for 2026-11-30): a night out built in the app from
-- coupons that businesses opted into quests, in the order the player chooses.
--
--  * 3 to 6 stops, each a live coupon whose business opted it into quests, each
--    from a different business, each within 5 km of the stop before. The last stop
--    must be a rare coupon: every quest ends in a prize the business gives.
--  * Its maker can share it with their friends, who then see it and can play it.
--  * A player's progress is the stops they've captured in a row from the first
--    (captures from before count). Capturing the last one finishes it: 150 XP.
--  * Up to 20 quests a player.
--
-- The quests Hololoco builds by itself (quests, quest_stages) are unchanged.

create table public.player_quests (
  id text primary key default public.new_drop_id(),
  owner_id uuid not null references public.profiles (id) on delete cascade,
  title text not null check (char_length(btrim(title)) between 1 and 60),
  shared boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index player_quests_owner_idx on public.player_quests (owner_id);

create table public.player_quest_stops (
  quest_id text not null references public.player_quests (id) on delete cascade,
  position smallint not null check (position between 1 and 6),
  drop_id text not null references public.drops (id) on delete cascade,
  primary key (quest_id, position) deferrable initially deferred,
  unique (quest_id, drop_id)
);
create index player_quest_stops_drop_idx on public.player_quest_stops (drop_id);

create table public.player_quest_finishes (
  quest_id text not null references public.player_quests (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  at timestamptz not null default now(),
  primary key (quest_id, user_id)
);

alter table public.player_quests enable row level security;
alter table public.player_quest_stops enable row level security;
alter table public.player_quest_finishes enable row level security;
revoke all on table public.player_quests, public.player_quest_stops, public.player_quest_finishes from anon, authenticated;

-- A stop whose coupon is deleted: the ones after it move up.
create function public.player_quest_stops_close_gaps()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.player_quest_stops t set position = r.n
  from (select s.quest_id, s.drop_id, row_number() over (partition by s.quest_id order by s.position) as n
        from public.player_quest_stops s
        where s.quest_id in (select distinct g.quest_id from gone g)) r
  where t.quest_id = r.quest_id and t.drop_id = r.drop_id and t.position <> r.n;
  return null;
end;
$$;

revoke execute on function public.player_quest_stops_close_gaps() from public, anon, authenticated;

create trigger player_quest_stops_close_gaps
  after delete on public.player_quest_stops
  referencing old table as gone
  for each statement execute function public.player_quest_stops_close_gaps();

-- How far along a player is: the stops captured in a row from the first.
create function private.player_quest_reached(p_quest text, p_user uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case when p_user is null then 0 else coalesce(
    (select min(s.position)::integer - 1
     from public.player_quest_stops s
     where s.quest_id = p_quest
       and not exists (select 1 from public.inventory i
                       where i.drop_id = s.drop_id and i.captured_by = p_user and i.source = 'capture')),
    (select count(*)::integer from public.player_quest_stops s where s.quest_id = p_quest)) end;
$$;

-- Can this player see (and play) this quest? Its maker, and the maker's friends once it's shared.
create function private.player_quest_visible(q public.player_quests, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user is not null and (q.owner_id = p_user or (q.shared and private.are_friends(q.owner_id, p_user)));
$$;

revoke execute on function private.player_quest_reached(text, uuid) from public, anon, authenticated;
revoke execute on function private.player_quest_visible(public.player_quests, uuid) from public, anon, authenticated;

-- A quest as a player sees it: its stops (each done or not, with its place), how
-- far along they are, and the next stop with its distance.
create function private.player_quest_json(q public.player_quests, p_user uuid, p_here extensions.geography)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', q.id,
    'title', q.title,
    'shared', q.shared,
    'mine', q.owner_id = p_user,
    'owner', private.player_card(q.owner_id),
    'count', c.n,
    'reached', r.reached,
    'finished', exists (select 1 from public.player_quest_finishes f where f.quest_id = q.id and f.user_id = p_user),
    'stops', coalesce((
      select jsonb_agg(jsonb_build_object(
               'position', s.position, 'dropId', d.id, 'title', d.title,
               'business', (select coalesce(p.display_name, 'A business') from public.profiles p where p.id = d.owner_id),
               'rarity', o.rarity, 'savings', o.savings, 'lat', d.lat, 'lng', d.lng,
               'live', public.drop_on_map(d),
               'done', exists (select 1 from public.inventory i
                               where i.drop_id = d.id and i.captured_by = p_user and i.source = 'capture'))
             order by s.position)
      from public.player_quest_stops s
      join public.drops d on d.id = s.drop_id
      left join public.offers o on o.drop_id = d.id
      where s.quest_id = q.id), '[]'::jsonb),
    'next', (select public.drop_to_json(d) || jsonb_build_object(
                      'distance', round(extensions.st_distance(d.geom::extensions.geography, p_here)::numeric, 1),
                      'captured', false, 'mine', false)
             from public.player_quest_stops s join public.drops d on d.id = s.drop_id
             where s.quest_id = q.id and s.position = r.reached + 1 and public.drop_on_map(d)))
  from (select private.player_quest_reached(q.id, p_user) as reached) r,
       (select count(*)::integer as n from public.player_quest_stops s where s.quest_id = q.id) c;
$$;

revoke execute on function private.player_quest_json(public.player_quests, uuid, extensions.geography) from public, anon, authenticated;

-- Coupons a quest can be built from: live, opted into quests by their business,
-- within 5 km, nearest first.
create function public.quest_options(lat double precision, lng double precision)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_here extensions.geography;
begin
  if quest_options.lat is null or quest_options.lng is null
     or quest_options.lat not between -85 and 85 or quest_options.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  v_here := private.point(quest_options.lat, quest_options.lng);
  return coalesce((
    select jsonb_agg(x.j order by x.dist)
    from (
      select public.drop_to_json(d) || jsonb_build_object('distance', round(m.dist::numeric, 1)) as j, m.dist
      from public.drops d
      join public.offers o on o.drop_id = d.id
      cross join lateral (select extensions.st_distance(d.geom::extensions.geography, v_here) as dist) m
      where d.type = 'offer' and o.in_quests and o.claimed < o.quantity
        and public.drop_on_map(d)
        and extensions.st_dwithin(d.geom::extensions.geography, v_here, 5000)
      order by m.dist
      limit 80) x), '[]'::jsonb);
end;
$$;

-- Makes a quest, or changes one of yours: {id?, title, shared, stops: [drop ids in order]}.
create function public.save_player_quest(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_id text := nullif(btrim(coalesce(payload ->> 'id', '')), '');
  v_title text := btrim(coalesce(payload ->> 'title', ''));
  v_shared boolean := coalesce((payload ->> 'shared')::boolean, false);
  v_stops text[];
  v_count integer;
  v_row public.player_quests;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  select coalesce(array_agg(x order by n), '{}') into v_stops
  from jsonb_array_elements_text(coalesce(payload -> 'stops', '[]'::jsonb)) with ordinality as t(x, n);
  v_count := cardinality(v_stops);
  if v_title = '' or char_length(v_title) > 60 then
    raise exception 'quest_title' using errcode = 'P0001';
  end if;
  if v_count < 3 or v_count > 6 then
    raise exception 'quest_stop_count' using errcode = 'P0001';
  end if;
  if v_count <> (select count(distinct x) from unnest(v_stops) x) then
    raise exception 'quest_stop_twice' using errcode = 'P0001';
  end if;
  -- Every stop: a live coupon its business opted into quests.
  if exists (select 1 from unnest(v_stops) x
             where not exists (select 1 from public.drops d join public.offers o on o.drop_id = d.id
                               where d.id = x and d.type = 'offer' and o.in_quests and public.drop_on_map(d))) then
    raise exception 'quest_stop_not_open' using errcode = 'P0001';
  end if;
  -- Each from a different business.
  if (select count(distinct d.owner_id) from public.drops d where d.id = any (v_stops)) <> v_count then
    raise exception 'quest_same_business' using errcode = 'P0001';
  end if;
  -- It ends in a rare prize.
  if (select o.rarity from public.offers o where o.drop_id = v_stops[v_count]) <> 'rare' then
    raise exception 'quest_last_not_rare' using errcode = 'P0001';
  end if;
  -- Each stop within 5 km of the one before.
  if exists (select 1 from generate_series(2, v_count) i
             join public.drops a on a.id = v_stops[i - 1]
             join public.drops b on b.id = v_stops[i]
             where not extensions.st_dwithin(a.geom::extensions.geography, b.geom::extensions.geography, 5000)) then
    raise exception 'quest_stops_too_far' using errcode = 'P0001';
  end if;

  if v_id is null then
    if (select count(*) from public.player_quests q where q.owner_id = me) >= 20 then
      raise exception 'limit_player_quests' using errcode = 'P0001';
    end if;
    insert into public.player_quests (owner_id, title, shared) values (me, v_title, v_shared) returning * into v_row;
  else
    update public.player_quests q set title = v_title, shared = v_shared, updated_at = now()
    where q.id = v_id and q.owner_id = me
    returning * into v_row;
    if v_row.id is null then
      raise exception 'quest_not_found' using errcode = 'P0001';
    end if;
    delete from public.player_quest_stops s where s.quest_id = v_row.id;
  end if;
  insert into public.player_quest_stops (quest_id, position, drop_id)
  select v_row.id, u.n, u.x from unnest(v_stops) with ordinality as u(x, n);
  return private.player_quest_json(v_row, me, (select d.geom::extensions.geography from public.drops d where d.id = v_stops[1]));
end;
$$;

-- Shares a quest of yours with your friends, or stops sharing it.
create function public.share_player_quest(quest_id text, shared boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.player_quests q set shared = coalesce(share_player_quest.shared, false), updated_at = now()
  where q.id = share_player_quest.quest_id and q.owner_id = auth.uid();
  if not found then
    raise exception 'quest_not_found' using errcode = 'P0001';
  end if;
end;
$$;

create function public.delete_player_quest(quest_id text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.player_quests q where q.id = delete_player_quest.quest_id and q.owner_id = auth.uid();
  if not found then
    raise exception 'quest_not_found' using errcode = 'P0001';
  end if;
end;
$$;

-- Your quests and the ones your friends shared with you: the ones you're on first.
create function public.my_player_quests(lat double precision, lng double precision)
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
  if my_player_quests.lat is null or my_player_quests.lng is null
     or my_player_quests.lat not between -85 and 85 or my_player_quests.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  v_here := private.point(my_player_quests.lat, my_player_quests.lng);
  return coalesce((
    select jsonb_agg(x.j order by x.started desc, x.created_at desc)
    from (
      select private.player_quest_json(q, me, v_here) as j,
             private.player_quest_reached(q.id, me) > 0 as started, q.created_at
      from public.player_quests q
      where private.player_quest_visible(q, me)
      limit 60) x), '[]'::jsonb);
end;
$$;

-- Finishing a quest: when a capture means the player has captured every stop of
-- one they can see, in order.
create function public.inventory_player_quest_finish()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quest public.player_quests;
begin
  if new.drop_id is null or new.source <> 'capture' or new.captured_by is null then
    return new;
  end if;
  for v_quest in
    select q.* from public.player_quest_stops s join public.player_quests q on q.id = s.quest_id
    where s.drop_id = new.drop_id
  loop
    continue when not private.player_quest_visible(v_quest, new.captured_by);
    continue when exists (select 1 from public.player_quest_finishes f
                          where f.quest_id = v_quest.id and f.user_id = new.captured_by);
    continue when private.player_quest_reached(v_quest.id, new.captured_by)
                  < (select count(*) from public.player_quest_stops s where s.quest_id = v_quest.id);
    insert into public.player_quest_finishes (quest_id, user_id) values (v_quest.id, new.captured_by);
    insert into public.player_stats (user_id) values (new.captured_by) on conflict (user_id) do nothing;
    perform private.award(new.captured_by, 150, 0, 'quest_complete', new.drop_id);
  end loop;
  return new;
end;
$$;

revoke execute on function public.inventory_player_quest_finish() from public, anon, authenticated;

create trigger inventory_player_quest_finish
  after insert on public.inventory
  for each row execute function public.inventory_player_quest_finish();

-- Does this drop show up for this player (as in friends_and_tours)? A stop of a
-- quest they made or a friend shared always does, whatever its rarity or its
-- place in one of Hololoco's own quests.
create or replace function private.drop_shown(p_drop text, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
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
    else coalesce((select private.rarity_roll(p_drop, o.rarity, p_user)
                   from public.offers o join public.drops d on d.id = o.drop_id
                   where o.drop_id = p_drop and d.type = 'offer'), true)
  end;
$$;

-- Capturing (as in friends_and_tours): a stop of a quest the player made or a friend
-- shared can be captured even when it's a later stage of one of Hololoco's own quests.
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
  if v_drop.owner_id = me then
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

  if not private.drop_shown(v_drop.id, me) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;

  -- Events it's a stop of, where it's the player's next find.
  for v_event in
    select e.id, e.format, es.position,
           coalesce(g.found, '{}') as found_ids
    from public.event_stops es
    join public.events e on e.id = es.event_id
    left join public.event_progress g on g.event_id = e.id and g.user_id = me
    where es.drop_id = v_drop.id and private.event_live(e)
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
  select count(*), count(*) filter (where i.status <> 'discarded') into v_ever, v_kept
  from public.inventory i
  where i.drop_id = v_drop.id and i.captured_by = me and i.source = 'capture';
  if v_kept < v_limit then
    if v_drop.type = 'offer' then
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
    insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
    values (me, v_drop.id, v_drop.owner_id, v_drop.type, v_offer.rarity, coalesce(v_offer.tradeable, true),
            private.drop_snapshot(v_drop), 'capture', me)
    returning * into v_item;
    -- XP once for each capture allowed: capturing again what they threw away earns none.
    if v_ever < v_limit then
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
    perform private.award(me, 25, 0, 'quest_stage', v_drop.id, v_stage.quest_id);
    v_xp := v_xp + 25;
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
    captures = s.captures + case when v_take then 1 else 0 end, updated_at = now()
  where s.user_id = me;

  return jsonb_build_object(
    'item', case when v_item.id is not null then public.item_to_json(v_item) end,
    'xp', v_xp,
    'points', v_points,
    'quest', v_quest_json,
    'events', v_events_json,
    'rewards', v_rewards_json,
    'player', public.player_json(me));
end;
$$;

revoke execute on function public.quest_options(double precision, double precision) from public, anon;
revoke execute on function public.save_player_quest(jsonb) from public, anon;
revoke execute on function public.share_player_quest(text, boolean) from public, anon;
revoke execute on function public.delete_player_quest(text) from public, anon;
revoke execute on function public.my_player_quests(double precision, double precision) from public, anon;
grant execute on function public.quest_options(double precision, double precision) to authenticated;
grant execute on function public.save_player_quest(jsonb) to authenticated;
grant execute on function public.share_player_quest(text, boolean) to authenticated;
grant execute on function public.delete_player_quest(text) to authenticated;
grant execute on function public.my_player_quests(double precision, double precision) to authenticated;
