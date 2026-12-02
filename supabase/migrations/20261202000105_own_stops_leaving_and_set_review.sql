-- Your own stop in someone else's quest, leaving a quest, and community sets that
-- wait for review (asked for 2026-12-01).
--
--  * A drop of yours that's a stop in a quest someone else made (one of Hololoco's
--    own quests, or a friend's shared quest) can be picked up when you're there, and
--    it counts toward the quest. To keep it from being a way to farm: no XP for it
--    (stage XP included), it doesn't use up the coupon's stock, and the copy can't
--    be traded, given, left on the map or redeemed. Finishing the quest still earns
--    what finishing earns, since everything else in it was someone else's. A hunt or
--    community set is always its maker's own drops, so its maker still can't play it.
--  * Leaving a quest, hunt or community set (leave_quest): it drops off your
--    "You're on" list, and a hunt's next stop leaves your map. What you collected
--    still counts if you come back (leave_quest with leave = false).
--  * Community sets (trails of kind 'tour') made by anyone but staff wait for staff
--    to approve them. Until then the set isn't listed, its stops aren't shown from
--    afar or named as part of it, and finishing it gives no award; its drops are
--    still ordinary drops. Changing its name, words, award or kind, or adding a stop,
--    sends it back. Hunts don't need approval.

-- ---------------------------------------------------------------------------
-- Your own stop
-- ---------------------------------------------------------------------------

-- Is this drop the player's own, and a stop in a quest someone else made that the
-- player can play?
create function private.own_stop(p_drop text, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user is not null
    and exists (select 1 from public.drops d where d.id = p_drop and d.owner_id = p_user)
    and (exists (select 1 from public.quest_stages s join public.quests q on q.id = s.quest_id
                 where s.drop_id = p_drop and q.status = 'active')
         or exists (select 1 from public.player_quest_stops s join public.player_quests q on q.id = s.quest_id
                    where s.drop_id = p_drop and q.owner_id <> p_user and private.player_quest_visible(q, p_user)));
$$;

revoke execute on function private.own_stop(text, uuid) from public, anon, authenticated;

-- Capturing (as in player_quests): your own stop in someone else's quest.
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
  select count(*), count(*) filter (where i.status <> 'discarded') into v_ever, v_kept
  from public.inventory i
  where i.drop_id = v_drop.id and i.captured_by = me and i.source = 'capture';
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

-- Redeeming (as in play): not a copy of your own coupon.
create or replace function public.start_redemption(item_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item public.inventory := private.my_item(start_redemption.item_id);
  v_code text;
  v_bytes bytea;
  v_row public.redemptions;
begin
  if v_item.kind <> 'offer' then
    raise exception 'not_an_offer' using errcode = 'P0001';
  end if;
  if v_item.business_id is null then
    raise exception 'offer_gone' using errcode = 'P0001';
  end if;
  if v_item.business_id = v_item.owner_id then
    raise exception 'own_offer' using errcode = 'P0001';
  end if;

  select * into v_row from public.redemptions r
  where r.item_id = v_item.id and r.player_id = v_item.owner_id and r.confirmed_at is null and r.expires_at > now()
  order by r.id desc limit 1;

  if v_row.id is null then
    delete from public.redemptions r
    where r.business_id = v_item.business_id and r.confirmed_at is null and r.expires_at <= now();
    loop
      v_bytes := decode(replace(gen_random_uuid()::text, '-', ''), 'hex');
      v_code := lpad(((get_byte(v_bytes, 0) * 65536 + get_byte(v_bytes, 1) * 256 + get_byte(v_bytes, 2)) % 1000000)::text, 6, '0');
      exit when not exists (select 1 from public.redemptions r
                            where r.business_id = v_item.business_id and r.code = v_code and r.confirmed_at is null);
    end loop;
    insert into public.redemptions (item_id, player_id, business_id, code, expires_at)
    values (v_item.id, v_item.owner_id, v_item.business_id, v_code, now() + interval '10 minutes')
    returning * into v_row;
  end if;

  return jsonb_build_object(
    'code', v_row.code,
    'expiresAt', v_row.expires_at,
    'item', public.item_to_json(v_item),
    'business', (select coalesce(p.display_name, 'the business') from public.profiles p where p.id = v_item.business_id));
end;
$$;

-- ---------------------------------------------------------------------------
-- Leaving
-- ---------------------------------------------------------------------------

-- What a player has left: one of Hololoco's quests (quest), a quest a player made
-- (player_quest), or a hunt or community set (trail).
create table public.left_quests (
  user_id uuid not null references public.profiles (id) on delete cascade,
  kind text not null check (kind in ('quest', 'player_quest', 'trail')),
  quest_id text not null,
  at timestamptz not null default now(),
  primary key (user_id, kind, quest_id)
);

alter table public.left_quests enable row level security;
revoke all on table public.left_quests from anon, authenticated;

create function private.has_left(p_kind text, p_quest text, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user is not null
    and exists (select 1 from public.left_quests l where l.user_id = p_user and l.kind = p_kind and l.quest_id = p_quest);
$$;

revoke execute on function private.has_left(text, text, uuid) from public, anon, authenticated;

-- Leaves one you're on (leave = true), or comes back to it (leave = false).
create function public.leave_quest(kind text, quest_id text, leave boolean default true)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_player_quest public.player_quests;
  v_trail public.trails;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if leave_quest.kind is null or leave_quest.kind not in ('quest', 'player_quest', 'trail') then
    raise exception 'bad_kind' using errcode = 'P0001';
  end if;
  if not coalesce(leave_quest.leave, true) then
    delete from public.left_quests l
    where l.user_id = me and l.kind = leave_quest.kind and l.quest_id = leave_quest.quest_id;
    return;
  end if;

  if leave_quest.kind = 'quest' then
    if not exists (select 1 from public.quest_progress g where g.quest_id = leave_quest.quest_id and g.user_id = me) then
      raise exception 'quest_not_found' using errcode = 'P0001';
    end if;
    if exists (select 1 from public.quest_progress g
               where g.quest_id = leave_quest.quest_id and g.user_id = me and g.completed_at is not null) then
      raise exception 'quest_finished' using errcode = 'P0001';
    end if;
  elsif leave_quest.kind = 'player_quest' then
    select * into v_player_quest from public.player_quests q where q.id = leave_quest.quest_id;
    if v_player_quest.id is null or not private.player_quest_visible(v_player_quest, me) then
      raise exception 'quest_not_found' using errcode = 'P0001';
    end if;
    if exists (select 1 from public.player_quest_finishes f where f.quest_id = v_player_quest.id and f.user_id = me) then
      raise exception 'quest_finished' using errcode = 'P0001';
    end if;
  else
    select * into v_trail from public.trails t where t.id = leave_quest.quest_id;
    if v_trail.id is null or v_trail.owner_id = me then
      raise exception 'trail_not_found' using errcode = 'P0001';
    end if;
    if exists (select 1 from public.trail_awards a where a.trail_id = v_trail.id and a.user_id = me) then
      raise exception 'quest_finished' using errcode = 'P0001';
    end if;
  end if;

  insert into public.left_quests (user_id, kind, quest_id) values (me, leave_quest.kind, leave_quest.quest_id)
  on conflict do nothing;
end;
$$;

-- Hololoco's quests the player has started (as in play), and whether they left.
create or replace function public.my_quests()
returns setof jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select public.quest_to_json(q) || jsonb_build_object(
    'progress', jsonb_build_object('stage', g.stage, 'startedAt', g.started_at, 'completedAt', g.completed_at),
    'left', private.has_left('quest', q.id, g.user_id))
  from public.quest_progress g join public.quests q on q.id = g.quest_id
  where g.user_id = (select auth.uid())
  order by g.completed_at is not null, g.updated_at desc
  limit 100;
$$;

-- A quest a player made, as a player sees it (as in player_quests), and whether they left.
create or replace function private.player_quest_json(q public.player_quests, p_user uuid, p_here extensions.geography)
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
    'left', private.has_left('player_quest', q.id, p_user),
    'stops', coalesce((
      select jsonb_agg(jsonb_build_object(
               'position', s.position, 'dropId', d.id, 'title', d.title,
               'business', (select coalesce(p.display_name, 'A business') from public.profiles p where p.id = d.owner_id),
               'rarity', o.rarity, 'savings', o.savings, 'lat', d.lat, 'lng', d.lng,
               'live', public.drop_on_map(d),
               'yours', d.owner_id = p_user,
               'done', exists (select 1 from public.inventory i
                               where i.drop_id = d.id and i.captured_by = p_user and i.source = 'capture'))
             order by s.position)
      from public.player_quest_stops s
      join public.drops d on d.id = s.drop_id
      left join public.offers o on o.drop_id = d.id
      where s.quest_id = q.id), '[]'::jsonb),
    'next', (select public.drop_to_json(d) || jsonb_build_object(
                      'distance', round(extensions.st_distance(d.geom::extensions.geography, p_here)::numeric, 1),
                      'captured', false, 'mine', d.owner_id = p_user,
                      'ownStop', d.owner_id = p_user and private.own_stop(d.id, p_user))
             from public.player_quest_stops s join public.drops d on d.id = s.drop_id
             where s.quest_id = q.id and s.position = r.reached + 1 and public.drop_on_map(d)))
  from (select private.player_quest_reached(q.id, p_user) as reached) r,
       (select count(*)::integer as n from public.player_quest_stops s where s.quest_id = q.id) c;
$$;

-- ---------------------------------------------------------------------------
-- Community sets wait for review
-- ---------------------------------------------------------------------------

alter table public.trails
  add column review text not null default 'approved' check (review in ('pending', 'approved', 'rejected')),
  add column review_reason text check (char_length(review_reason) <= 300),
  add column reviewed_at timestamptz;

create index trails_pending_idx on public.trails (updated_at) where review = 'pending';

-- A hunt or set on the website and in the maker's app (as in friends_and_tours),
-- with its review.
create or replace function private.trail_json(t public.trails)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', t.id,
    'title', t.title,
    'kind', t.kind,
    'description', t.description,
    'awardTitle', t.award_title,
    'review', t.review,
    'reviewReason', t.review_reason,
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

-- Makes a hunt or set, or changes one (as in friends_and_tours). Someone other than
-- staff making a community set, or changing one, sends it for review.
create or replace function public.save_trail(payload jsonb)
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
  v_kind text := coalesce(payload ->> 'kind', 'trail');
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
  if v_kind not in ('trail', 'tour') then
    raise exception 'bad_kind' using errcode = 'P0001';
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
    insert into public.trails (owner_id, title, description, award_title, kind, review)
    values (me, v_title, v_description, v_award, v_kind,
            case when v_kind = 'tour' and not v_staff then 'pending' else 'approved' end)
    returning * into v_row;
  else
    update public.trails t
    set title = v_title, description = v_description, award_title = v_award, kind = v_kind, updated_at = now(),
        review = case
          when v_kind <> 'tour' or v_staff then 'approved'
          when (t.title, t.description, t.award_title, t.kind) is distinct from (v_title, v_description, v_award, v_kind)
            then 'pending'
          else t.review end,
        review_reason = case
          when v_kind <> 'tour' or v_staff then null
          when (t.title, t.description, t.award_title, t.kind) is distinct from (v_title, v_description, v_award, v_kind)
            then null
          else t.review_reason end
    where t.id = v_id and t.owner_id = me
    returning * into v_row;
    if v_row.id is null then
      raise exception 'trail_not_found' using errcode = 'P0001';
    end if;
  end if;
  return private.trail_json(v_row);
end;
$$;

-- A hunt's or set's stops, in order (as in trails). Adding a stop to a community
-- set sends it back for review, unless its maker is staff.
create or replace function public.set_trail_stops(trail_id text, drop_ids text[])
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
  v_added boolean;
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
  v_added := exists (select 1 from unnest(set_trail_stops.drop_ids) x
                     where not exists (select 1 from public.trail_stops s where s.trail_id = v_trail.id and s.drop_id = x));

  delete from public.trail_stops s where s.trail_id = v_trail.id;
  insert into public.trail_stops (drop_id, trail_id, position)
  select u.x, v_trail.id, u.n
  from unnest(set_trail_stops.drop_ids) with ordinality as u(x, n);
  update public.trails t set
    updated_at = now(),
    review = case when v_added and t.kind = 'tour' and not v_staff then 'pending' else t.review end,
    review_reason = case when v_added and t.kind = 'tour' and not v_staff then null else t.review_reason end
  where t.id = v_trail.id
  returning * into v_trail;
  return private.trail_json(v_trail);
end;
$$;

-- Staff: community sets waiting for review, oldest change first.
create function public.staff_trail_reviews()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_staff() then
    raise exception 'not_staff' using errcode = 'P0001';
  end if;
  return coalesce((
    select jsonb_agg(private.trail_json(t) || jsonb_build_object(
             'updatedAt', t.updated_at,
             'maker', jsonb_build_object('id', p.id, 'name', coalesce(p.handle, p.display_name, 'Someone'),
                                         'strikes', p.strikes, 'since', p.created_at))
           order by t.updated_at)
    from public.trails t join public.profiles p on p.id = t.owner_id
    where t.review = 'pending'), '[]'::jsonb);
end;
$$;

-- Staff: approve a community set, or turn it down with a reason for its maker.
create function public.review_trail(trail_id text, approve boolean, reason text default '')
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_staff() then
    raise exception 'not_staff' using errcode = 'P0001';
  end if;
  if char_length(btrim(coalesce(review_trail.reason, ''))) > 300 then
    raise exception 'reason_too_long' using errcode = 'P0001';
  end if;
  update public.trails t set
    review = case when coalesce(review_trail.approve, false) then 'approved' else 'rejected' end,
    review_reason = case when coalesce(review_trail.approve, false) then null
                         else nullif(btrim(coalesce(review_trail.reason, '')), '') end,
    reviewed_at = now()
  where t.id = review_trail.trail_id and t.review = 'pending';
  if not found then
    raise exception 'trail_not_found' using errcode = 'P0001';
  end if;
end;
$$;

-- Finishing a hunt or set (as in trails): not one waiting for review.
create or replace function public.inventory_trail_award()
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
  if v_trail.id is null or v_trail.owner_id = new.captured_by or v_trail.review <> 'approved' then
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

-- A hunt or set as a player sees it (as in friends_and_tours), and whether they left.
create or replace function private.trail_play_json(t public.trails, p_user uuid, p_here extensions.geography)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', t.id,
    'kind', t.kind,
    'title', t.title,
    'description', t.description,
    'awardTitle', t.award_title,
    'owner', (select jsonb_build_object('name', coalesce(p.display_name, 'Someone'), 'kind', p.kind)
              from public.profiles p where p.id = t.owner_id),
    'count', c.n,
    'reached', r.reached,
    'left', private.has_left('trail', t.id, p_user),
    'award', (select jsonb_build_object('number', a.number, 'at', a.at)
              from public.trail_awards a where a.trail_id = t.id and a.user_id = p_user),
    'stops', coalesce((
      select jsonb_agg(jsonb_build_object(
               'position', s.position,
               'title', case when t.kind = 'tour' or s.position <= r.reached + 1 then d.title end,
               'done', case when t.kind = 'tour'
                         then exists (select 1 from public.inventory i
                                      where i.drop_id = s.drop_id and i.captured_by = p_user and i.source = 'capture')
                         else s.position <= r.reached end,
               'lat', case when t.kind = 'tour' then d.lat end,
               'lng', case when t.kind = 'tour' then d.lng end) order by s.position)
      from public.trail_stops s join public.drops d on d.id = s.drop_id
      where s.trail_id = t.id), '[]'::jsonb),
    'next', (select public.drop_to_json(d) || jsonb_build_object(
                      'distance', round(extensions.st_distance(d.geom::extensions.geography, p_here)::numeric, 1),
                      'captured', false, 'mine', false)
             from public.trail_stops s join public.drops d on d.id = s.drop_id
             where s.trail_id = t.id and public.drop_on_map(d)
               and case when t.kind = 'tour'
                     then not exists (select 1 from public.inventory i
                                      where i.drop_id = s.drop_id and i.captured_by = p_user and i.source = 'capture')
                     else s.position = r.reached + 1 end
             order by extensions.st_distance(d.geom::extensions.geography, p_here)
             limit 1))
  from (select private.trail_reached(t.id, p_user) as reached) r,
       (select count(*)::integer as n from public.trail_stops s where s.trail_id = t.id) c;
$$;

-- Hunts and sets around, and the ones you're on (as in trails): not a set waiting
-- for review, and the ones you left after the ones you're on.
create or replace function public.app_trails(lat double precision, lng double precision)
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
      select private.trail_play_json(tr, me, v_here) as j,
             r.reached > 0 and not private.has_left('trail', tr.id, me) as started, m.dist
      from public.trails tr
      join public.trail_stops s1 on s1.trail_id = tr.id and s1.position = 1
      join public.drops d1 on d1.id = s1.drop_id
      cross join lateral (select private.trail_reached(tr.id, me) as reached) r
      cross join lateral (select extensions.st_distance(d1.geom::extensions.geography, v_here) as dist) m
      where (me is null or tr.owner_id <> me)
        and tr.review = 'approved'
        and not exists (select 1 from public.profiles p where p.id = tr.owner_id and p.strikes >= 3)
        and (r.reached > 0 or (m.dist <= 10000 and public.drop_on_map(d1)))
      order by r.reached > 0 desc, m.dist
      limit 50) x), '[]'::jsonb);
end;
$$;

-- Drops (as in friends_and_tours): a stop names its set only once the set is
-- approved, except to the set's maker.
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
                'trailId', t.id, 'trail', t.title, 'kind', t.kind, 'position', s.position,
                'count', (select count(*) from public.trail_stops x where x.trail_id = t.id),
                'review', t.review)
              from public.trail_stops s join public.trails t on t.id = s.trail_id
              where s.drop_id = d.id and (t.review = 'approved' or t.owner_id = (select auth.uid()))),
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

-- Nearby (as in friends_and_tours): `ownStop` on your own stop in someone else's
-- quest; from afar, nothing of a set waiting for review, and no next stop of a
-- hunt you left.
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
    'social', case when me is not null then jsonb_build_object(
      'requests', (select count(*) from public.friend_requests r where r.to_id = me),
      'unread', (select count(*) from public.notes n
                 where n.to_id = me and n.read_at is null and not n.hidden
                   and private.are_friends(n.from_id, me))) end,
    'player', case when me is not null then public.player_json(me) end);
end;
$$;

revoke execute on function public.leave_quest(text, text, boolean) from public, anon;
revoke execute on function public.staff_trail_reviews() from public, anon;
revoke execute on function public.review_trail(text, boolean, text) from public, anon;
grant execute on function public.leave_quest(text, text, boolean) to authenticated;
grant execute on function public.staff_trail_reviews() to authenticated;
grant execute on function public.review_trail(text, boolean, text) to authenticated;
