-- A business's welcome deal is one per person. Once someone holds it, has used it, holds a
-- friend's pass-on for that business (their first-visit coupon) or has been there at all, the
-- business's welcome pins leave their map and its deal alerts, and can't be picked up. Someone
-- who threw theirs away unused can pick one up again, but XP for it comes once per business.

create function private.welcome_taken(p_business uuid, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user is not null and p_user <> p_business and (
    -- Been there: a welcome deal is for a first visit.
    exists (select 1 from public.regulars g where g.business_id = p_business and g.player_id = p_user)
    -- Has its welcome deal, or used it.
    or exists (select 1 from public.inventory i join public.offers o on o.drop_id = i.drop_id
               where i.business_id = p_business and i.captured_by = p_user and i.source = 'capture'
                 and i.status <> 'discarded' and o.welcome)
    -- Holds a friend's pass-on for it: that's their first-visit coupon.
    or exists (select 1 from public.referrals r join public.inventory i on i.id = r.item_id
               where r.business_id = p_business and r.to_id = p_user and i.owner_id = p_user and i.status = 'held'));
$$;
revoke execute on function private.welcome_taken(uuid, uuid) from public, anon, authenticated;

create or replace function private.drop_shown(p_drop text, p_user uuid)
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

  if not private.drop_shown(v_drop.id, me) then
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
  -- A business's welcome pins count as one deal: XP for it comes once.
  select count(*), count(*) filter (where i.status <> 'discarded') into v_ever, v_kept
  from public.inventory i
  where i.captured_by = me and i.source = 'capture'
    and (i.drop_id = v_drop.id
         or (coalesce(v_offer.welcome, false) and i.business_id = v_drop.owner_id
             and exists (select 1 from public.offers w where w.drop_id = i.drop_id and w.welcome)));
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

create or replace function public.deals_near(lat double precision, lng double precision, since timestamptz default null)
returns setof jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if deals_near.lat is null or deals_near.lng is null
     or deals_near.lat not between -85 and 85 or deals_near.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  return query
  select jsonb_build_object(
    'id', d.id,
    'title', d.title,
    'savings', o.savings,
    'rarity', o.rarity,
    'business', coalesce(p.display_name, 'A business'),
    'lat', d.lat,
    'lng', d.lng,
    'at', greatest(d.created_at, d.updated_at))
  from public.drops d
  join public.offers o on o.drop_id = d.id
  join public.profiles p on p.id = d.owner_id
  where d.lat between deals_near.lat - 0.02 and deals_near.lat + 0.02
    and d.lng between deals_near.lng - 0.03 and deals_near.lng + 0.03
    and extensions.st_distance(d.geom::extensions.geography, private.point(deals_near.lat, deals_near.lng)) <= 2000
    and greatest(d.created_at, d.updated_at) > coalesce(deals_near.since, now() - interval '3 days')
    and d.audience = 'everyone'
    and public.drop_on_map(d)
    and not private.drop_hidden(d.id)
    and not (o.welcome and private.welcome_taken(d.owner_id, auth.uid()))
  order by greatest(d.created_at, d.updated_at) desc
  limit 10;
end;
$$;
