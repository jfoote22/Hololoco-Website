-- Picking things up, whatever state they're in (asked for 2026-11-28, from the app).
--
--  * Your own drop, a message or a 3D object, can be picked back up where it is:
--    it goes in your bag and off the map. It's paused, not deleted, so it stays in
--    Your drops on the website. Offers, and drops that are a stop in a live quest
--    or event, stay put: those are run from the website.
--  * Something you captured and threw away can be captured again, with no XP the
--    second time. What you still have from a drop (held, left on the map,
--    redeemed or traded) counts toward its per-person limit as before, and
--    app_nearby's `captured` means the same: you have one, or had one and used it.

-- ---------------------------------------------------------------------------
-- Picking your own drop back up
-- ---------------------------------------------------------------------------

create function public.take_back_drop(drop_id text, lat double precision, lng double precision, accuracy_m real default 10)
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
                where es.drop_id = v_drop.id and private.event_live(e)) then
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

revoke execute on function public.take_back_drop(text, double precision, double precision, real) from public, anon;
grant execute on function public.take_back_drop(text, double precision, double precision, real) to authenticated;

-- ---------------------------------------------------------------------------
-- Capturing again what was thrown away. Only the per-person count and the XP
-- change; the rest is as in the play migration.
-- ---------------------------------------------------------------------------

create or replace function public.capture(drop_id text, lat double precision, lng double precision, accuracy_m real default 10)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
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
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if capture.lat is null or capture.lng is null
     or capture.lat not between -85 and 85 or capture.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(capture.accuracy_m, 1000) > 100 then
    raise exception 'location_unclear' using errcode = 'P0001';
  end if;
  v_here := private.point(capture.lat, capture.lng);

  -- One capture at a time per player.
  insert into public.player_stats (user_id) values (me) on conflict (user_id) do nothing;
  select * into v_stats from public.player_stats s where s.user_id = me for update;

  select * into v_drop from public.drops d where d.id = capture.drop_id;
  if v_drop.id is null or not public.drop_on_map(v_drop) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;
  if v_drop.owner_id = me then
    raise exception 'own_drop' using errcode = 'P0001';
  end if;

  if extensions.st_distance(v_drop.geom::extensions.geography, v_here)
     > 40 + least(greatest(coalesce(capture.accuracy_m, 0), 0), 30) then
    raise exception 'too_far' using errcode = 'P0001';
  end if;

  if v_stats.last_capture_at > now() - interval '1 hour' then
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
    if v_stage.position > 1 and coalesce(v_progress.stage, 0) < v_stage.position - 1 then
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
    last_lat = capture.lat, last_lng = capture.lng, last_capture_at = now(),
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

-- ---------------------------------------------------------------------------
-- Nearby: `captured` leaves out what was thrown away. Otherwise as in sight_and_bag.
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
