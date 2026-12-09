-- Saved offers: a business's bank of offers, and putting one on the map at several pins.
--
-- A business keeps the offers it gives (what people get, fine print, worth, trading, how
-- many per person, look) in saved_offers, made and changed from its business page with
-- ideas for its type of business. Putting one on the map (save_offer_pins) makes a drop at
-- each spot in one go; the pins share a pin_group, and remember the saved offer they came
-- from. A crowded spot is named (spot_crowded, with its number as the detail).
--
-- An offer's pins count as one offer for each person: "each person can claim" covers all of
-- them, capture XP comes once, and once someone has claimed it the other pins leave their
-- map (drop_shown), like a business's welcome pins.

create table public.saved_offers (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.profiles (id) on delete cascade,
  savings text not null check (char_length(savings) between 1 and 60),
  terms text not null default '' check (char_length(terms) <= 300),
  value_cents integer check (value_cents is null or value_cents between 1 and 100000000),
  decay_percent smallint not null default 0 check (decay_percent between 0 and 90),
  decay_days smallint not null default 7 check (decay_days between 1 and 365),
  per_person smallint not null default 1 check (per_person between 1 and 10),
  tradeable boolean not null default true,
  object_id text check (object_id is null or char_length(object_id) between 1 and 40),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint saved_offers_decay_needs_value check (decay_percent = 0 or value_cents is not null)
);
create index saved_offers_business on public.saved_offers (business_id, updated_at desc);
alter table public.saved_offers enable row level security;
create policy "Businesses see their saved offers" on public.saved_offers
  for select to authenticated using (business_id = (select auth.uid()));
revoke all on table public.saved_offers from anon;
revoke insert, update, delete on table public.saved_offers from authenticated;
grant select on table public.saved_offers to authenticated;

alter table public.offers
  add column pin_group uuid,
  add column saved_offer_id uuid references public.saved_offers (id) on delete set null;
create index offers_pin_group on public.offers (pin_group) where pin_group is not null;
create index offers_saved_offer on public.offers (saved_offer_id) where saved_offer_id is not null;

-- Whether someone has claimed as many of an offer as they may at its other pins.
create function private.pins_claimed(p_drop text, p_user uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p_user is not null and exists (
    select 1 from public.offers o
    where o.drop_id = p_drop and o.pin_group is not null
      and (select count(*) from public.inventory i join public.offers g on g.drop_id = i.drop_id
           where g.pin_group = o.pin_group and i.drop_id <> p_drop and i.captured_by = p_user
             and i.source = 'capture' and i.status <> 'discarded') >= o.per_person);
$$;
revoke execute on function private.pins_claimed(text, uuid) from public, anon, authenticated;

-- A saved offer as the business page shows it, with how many of its pins are out.
create function private.saved_offer_json(s public.saved_offers)
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', s.id, 'savings', s.savings, 'terms', s.terms, 'valueCents', s.value_cents,
    'decayPercent', s.decay_percent, 'decayDays', s.decay_days, 'perPerson', s.per_person,
    'tradeable', s.tradeable, 'objectId', s.object_id, 'updatedAt', s.updated_at,
    'pins', (select count(*) from public.offers o join public.drops d on d.id = o.drop_id
             where o.saved_offer_id = s.id and not d.paused and d.review <> 'rejected'));
$$;
revoke execute on function private.saved_offer_json(public.saved_offers) from public, anon, authenticated;

create function public.my_saved_offers()
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(private.saved_offer_json(s) order by s.updated_at desc), '[]'::jsonb)
  from public.saved_offers s where s.business_id = auth.uid();
$$;
revoke execute on function public.my_saved_offers() from public, anon;
grant execute on function public.my_saved_offers() to authenticated;

-- Makes or changes a saved offer (with "id"). Losing value needs a value.
create function public.save_offer(offer jsonb)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_id uuid := nullif(offer ->> 'id', '')::uuid;
  v_value integer := nullif(offer ->> 'valueCents', '')::integer;
  v_decay smallint := coalesce(nullif(offer ->> 'decayPercent', '')::smallint, 0);
  v_row public.saved_offers;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if not coalesce((public.plan_of(me)).offers, false) then
    raise exception 'plan_needed' using errcode = 'P0001';
  end if;
  if v_value is null then
    v_decay := 0;
  end if;
  if v_id is null then
    if (select count(*) from public.saved_offers s where s.business_id = me) >= 100 then
      raise exception 'limit_saved_offers' using errcode = 'P0001';
    end if;
    insert into public.saved_offers (business_id, savings, terms, value_cents, decay_percent, decay_days,
                                     per_person, tradeable, object_id)
    values (me, btrim(coalesce(offer ->> 'savings', '')), btrim(coalesce(offer ->> 'terms', '')), v_value, v_decay,
            coalesce(nullif(offer ->> 'decayDays', '')::smallint, 7),
            coalesce(nullif(offer ->> 'perPerson', '')::smallint, 1),
            coalesce((offer ->> 'tradeable')::boolean, true), nullif(offer ->> 'objectId', ''))
    returning * into v_row;
  else
    update public.saved_offers s
    set savings = btrim(coalesce(offer ->> 'savings', '')), terms = btrim(coalesce(offer ->> 'terms', '')),
        value_cents = v_value, decay_percent = v_decay,
        decay_days = coalesce(nullif(offer ->> 'decayDays', '')::smallint, 7),
        per_person = coalesce(nullif(offer ->> 'perPerson', '')::smallint, 1),
        tradeable = coalesce((offer ->> 'tradeable')::boolean, true),
        object_id = nullif(offer ->> 'objectId', ''), updated_at = now()
    where s.id = v_id and s.business_id = me
    returning * into v_row;
    if v_row.id is null then
      raise exception 'not_found' using errcode = 'P0001';
    end if;
  end if;
  return private.saved_offer_json(v_row);
exception when check_violation then
  raise exception 'offer_incomplete' using errcode = 'P0001';
end;
$$;
revoke execute on function public.save_offer(jsonb) from public, anon;
grant execute on function public.save_offer(jsonb) to authenticated;

-- Takes a saved offer out of the bank. Its pins on the map stay until they're paused or deleted.
create function public.delete_saved_offer(offer_id uuid)
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  delete from public.saved_offers s where s.id = offer_id and s.business_id = auth.uid();
  if not found then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
end;
$$;
revoke execute on function public.delete_saved_offer(uuid) from public, anon;
grant execute on function public.delete_saved_offer(uuid) to authenticated;

-- Puts an offer on the map at each spot ([{lat, lng, quantity?}], 1 to 11), in one go: the
-- drop is as save_drop takes it, and each spot gets its own copy (with its own quantity,
-- when given). With more than one spot the pins share a pin_group. A crowded spot raises
-- spot_crowded with the spot's number (from 1) as the detail.
create function public.save_offer_pins(drop jsonb, spots jsonb, saved_offer uuid default null)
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
  if saved_offer is not null
     and not exists (select 1 from public.saved_offers s where s.id = saved_offer and s.business_id = me) then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
  for v_spot in select s.value from jsonb_array_elements(spots) s loop
    v_n := v_n + 1;
    if jsonb_typeof(v_spot) <> 'object'
       or coalesce(jsonb_typeof(v_spot -> 'lat'), '') <> 'number'
       or coalesce(jsonb_typeof(v_spot -> 'lng'), '') <> 'number' then
      raise exception 'bad_spread' using errcode = 'P0001';
    end if;
    v_input := jsonb_set(jsonb_set(drop - 'id', '{placement,lat}', v_spot -> 'lat'), '{placement,lng}', v_spot -> 'lng');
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
  set pin_group = case when v_n > 1 then v_group end, saved_offer_id = saved_offer
  where o.drop_id = any (v_ids);
  return (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'review', d.review, 'lat', d.lat, 'lng', d.lng)
                                    order by array_position(v_ids, d.id)), '[]'::jsonb)
          from public.drops d where d.id = any (v_ids));
end;
$$;
revoke execute on function public.save_offer_pins(jsonb, jsonb, uuid) from public, anon;
grant execute on function public.save_offer_pins(jsonb, jsonb, uuid) to authenticated;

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

  -- Claimed already at another of the offer's pins: say so, rather than that it isn't there.
  if v_drop.type = 'offer' and not v_own and private.pins_claimed(v_drop.id, me) then
    raise exception 'already_captured' using errcode = 'P0001';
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
