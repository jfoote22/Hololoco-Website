-- Testers, test mode and mock locations (asked for 2026-11-29, from the app).
--
--  * The app now says when the phone's location comes from a mock-location app
--    (Android's developer option). Capturing, picking up, taking back and
--    leaving things with a mock location is refused: mock_location.
--  * A tester is an account in private.testers. Only the database owner adds one
--    (in the SQL editor), so nobody can make themselves a tester:
--      insert into private.testers (user_id) values ('<account id>');
--  * A tester turns test mode on and off in the app (set_test_mode). With it on,
--    their mock location is accepted and the speed check between captures is
--    skipped; their captures also leave the last place alone, so turning it off
--    measures from where they really were. With it off they play like everyone.
--  * my_player says whether you're a tester and whether test mode is on. Other
--    players never see it (player_json, which player_shelf shows, is unchanged).
--
-- The four functions are as in play and pick_up_again, plus `mock` (default
-- false, so an app from before this keeps working) and its check.

create table private.testers (
  user_id uuid primary key references auth.users (id) on delete cascade,
  test_mode boolean not null default false,
  changed_at timestamptz not null default now()
);

-- Whether this account is a tester with test mode on.
create function private.testing(p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select t.test_mode from private.testers t where t.user_id = p_user), false);
$$;

revoke execute on function private.testing(uuid) from public, anon, authenticated;

create or replace function public.my_player()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select public.player_json((select auth.uid())) || jsonb_build_object(
    'tester', t.user_id is not null,
    'testMode', coalesce(t.test_mode, false))
  from (select 1) one
  left join private.testers t on t.user_id = (select auth.uid());
$$;

-- A tester turns test mode on or off. Returns my_player.
create function public.set_test_mode(enabled boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  update private.testers t set test_mode = coalesce(set_test_mode.enabled, false), changed_at = now()
  where t.user_id = me;
  if not found then
    raise exception 'not_tester' using errcode = 'P0001';
  end if;
  return public.my_player();
end;
$$;

revoke execute on function public.set_test_mode(boolean) from public, anon;
grant execute on function public.set_test_mode(boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- The four things done where the phone says you are, with `mock` added.
-- ---------------------------------------------------------------------------

drop function public.capture(text, double precision, double precision, real);
drop function public.take_back_drop(text, double precision, double precision, real);
drop function public.drop_item(uuid, double precision, double precision);
drop function public.pick_up_item(uuid, double precision, double precision, real);

create function public.capture(drop_id text, lat double precision, lng double precision, accuracy_m real default 10,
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

create function public.take_back_drop(drop_id text, lat double precision, lng double precision, accuracy_m real default 10,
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

create function public.drop_item(item_id uuid, lat double precision, lng double precision, mock boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_item public.inventory := private.my_item(drop_item.item_id);
begin
  if drop_item.lat is null or drop_item.lng is null
     or drop_item.lat not between -85 and 85 or drop_item.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(drop_item.mock, false) and not private.testing(me) then
    raise exception 'mock_location' using errcode = 'P0001';
  end if;
  if not v_item.tradeable then
    raise exception 'not_tradeable' using errcode = 'P0001';
  end if;
  if (select count(*) from public.loose_items l where l.dropped_by = me) >= 20 then
    raise exception 'limit_dropped' using errcode = 'P0001';
  end if;
  update public.inventory i set status = 'dropped', for_trade = false, updated_at = now()
  where i.id = v_item.id returning * into v_item;
  delete from public.redemptions r where r.item_id = v_item.id and r.confirmed_at is null;
  insert into public.loose_items (item_id, dropped_by, lat, lng, expires_at)
  values (v_item.id, me, drop_item.lat, drop_item.lng, now() + interval '7 days');
  return public.item_to_json(v_item);
end;
$$;

create function public.pick_up_item(item_id uuid, lat double precision, lng double precision, accuracy_m real default 10,
                                    mock boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_loose public.loose_items;
  v_item public.inventory;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if pick_up_item.lat is null or pick_up_item.lng is null then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(pick_up_item.mock, false) and not private.testing(me) then
    raise exception 'mock_location' using errcode = 'P0001';
  end if;
  if coalesce(pick_up_item.accuracy_m, 1000) > 100 then
    raise exception 'location_unclear' using errcode = 'P0001';
  end if;
  select * into v_loose from public.loose_items l where l.item_id = pick_up_item.item_id for update;
  if v_loose.item_id is null or v_loose.expires_at <= now() then
    raise exception 'not_available' using errcode = 'P0001';
  end if;
  if extensions.st_distance(v_loose.geom::extensions.geography, private.point(pick_up_item.lat, pick_up_item.lng))
     > 40 + least(greatest(coalesce(pick_up_item.accuracy_m, 0), 0), 30) then
    raise exception 'too_far' using errcode = 'P0001';
  end if;

  delete from public.loose_items l where l.item_id = v_loose.item_id;
  update public.inventory i set
    owner_id = me, status = 'held',
    source = case when v_loose.dropped_by = me then i.source else 'pick_up' end,
    updated_at = now()
  where i.id = v_loose.item_id and i.status = 'dropped'
  returning * into v_item;
  if v_item.id is null then
    raise exception 'not_available' using errcode = 'P0001';
  end if;

  insert into public.player_stats (user_id) values (me) on conflict (user_id) do nothing;
  if v_loose.dropped_by <> me then
    perform private.award(me, 5, 0, 'pick_up', v_item.drop_id);
  end if;
  return jsonb_build_object('item', public.item_to_json(v_item), 'xp', case when v_loose.dropped_by <> me then 5 else 0 end,
                            'player', public.player_json(me));
end;
$$;

revoke execute on function public.capture(text, double precision, double precision, real, boolean) from public, anon;
revoke execute on function public.take_back_drop(text, double precision, double precision, real, boolean) from public, anon;
revoke execute on function public.drop_item(uuid, double precision, double precision, boolean) from public, anon;
revoke execute on function public.pick_up_item(uuid, double precision, double precision, real, boolean) from public, anon;
grant execute on function public.capture(text, double precision, double precision, real, boolean) to authenticated;
grant execute on function public.take_back_drop(text, double precision, double precision, real, boolean) to authenticated;
grant execute on function public.drop_item(uuid, double precision, double precision, boolean) to authenticated;
grant execute on function public.pick_up_item(uuid, double precision, double precision, real, boolean) to authenticated;
