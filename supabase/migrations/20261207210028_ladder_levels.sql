-- The first-timer ladder's length and its last level, and where a new business's extra pins go.
--
-- * A ladder is the welcome deal (step 1) and then 1 to 10 levels (steps 2 to 11); the setup
--   starts with three. save_ladder takes the whole list, and levels taken off the end go.
-- * The last level can lose value over time (it needs a value in cents for that) and can
--   repeat for regulars: each time someone redeems it, they get it again. Both are off unless
--   the business turns them on. Every other ladder coupon keeps its full value.
-- * Each ladder coupon says how long the ladder is ('of') and whether it repeats.
-- * The business setup puts the extra welcome pins at the door with the first one, for the
--   business to move from Your drops. Spots picked at random could land on a street or a
--   freeway, or somewhere nobody is allowed to stand.

alter table public.ladder_steps drop constraint ladder_steps_step_check;
alter table public.ladder_steps add constraint ladder_steps_step_check check (step between 1 and 11);

alter table public.ladders
  add column repeat_last boolean not null default false,
  add column last_decay_percent smallint not null default 0 check (last_decay_percent between 0 and 90),
  add column last_decay_days smallint not null default 7 check (last_decay_days between 1 and 365);

-- A ladder coupon as it goes into someone's bag. Only the last level can lose value, and only
-- when it has a value; a pass-on (the welcome deal for a friend) never does.
create or replace function private.ladder_snapshot(p_business uuid, p_step smallint, p_valid_days integer, p_pass_on boolean)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'id', null,
    'type', 'offer',
    'title', s.title,
    'description', case when p_pass_on then 'For a friend''s first visit.' else '' end,
    'objectId', s.look,
    'asset', null,
    'found', null,
    'trail', null,
    'collectible', null,
    'timing', jsonb_build_object('kind', 'always'),
    'timeZone', coalesce((select d.time_zone from public.drops d where d.owner_id = p_business
                          group by d.time_zone order by count(*) desc limit 1), 'America/Chicago'),
    'createdAt', now(),
    'placement', (select jsonb_build_object('lat', c.lat, 'lng', c.lng, 'height', 0, 'size', 2, 'turn', 0)
                  from public.counters c where c.business_id = p_business and c.retired_at is null
                  order by c.created_at limit 1),
    'owner', jsonb_build_object('kind', p.kind, 'name', coalesce(p.display_name, 'A business'), 'verified', false),
    'offer', jsonb_build_object(
      'kind', 'deal', 'savings', s.savings, 'terms', s.terms, 'rarity', 'common', 'category', null,
      'inQuests', false, 'quantity', null, 'remaining', null, 'tradeable', false, 'perPersonLimit', 1,
      'valueCents', s.value_cents, 'valueSince', now(), 'valueNowCents', s.value_cents,
      'decayPercent', case when not p_pass_on and s.step = n.last and s.value_cents > 0
                           then coalesce(l.last_decay_percent, 0) else 0 end,
      'decayDays', case when not p_pass_on and s.step = n.last then coalesce(l.last_decay_days, 7) else 7 end),
    'ladder', jsonb_build_object('step', p_step, 'of', n.last, 'business', coalesce(p.display_name, 'the business'),
                                 'passOn', p_pass_on,
                                 'repeats', not p_pass_on and s.step = n.last and coalesce(l.repeat_last, false)),
    'validUntil', now() + make_interval(days => p_valid_days))
  from public.ladder_steps s
  join public.profiles p on p.id = s.business_id
  cross join (select max(s2.step) as last from public.ladder_steps s2 where s2.business_id = p_business) n
  left join public.ladders l on l.business_id = p_business
  where s.business_id = p_business and s.step = p_step;
$$;

-- Redeeming: the next level's coupon, as far as the ladder goes; past the end, the last level
-- again when it repeats and the coupon just redeemed was the last level.
create or replace function private.redeem_item(p_item public.inventory, p_redemption bigint)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_item public.inventory;
  v_worth integer := public.item_value_now(p_item.snapshot);
  v_referrer uuid;
  v_visit integer;
  v_ladder public.ladders;
  v_last integer;
  v_next public.inventory;
  v_pass public.inventory;
  v_passes jsonb := '[]'::jsonb;
begin
  update public.inventory i set status = 'redeemed', redeemed_at = now(), for_trade = false, updated_at = now()
  where i.id = p_item.id and i.status = 'held'
  returning * into v_item;
  if v_item.id is null then
    raise exception 'item_not_available' using errcode = 'P0001';
  end if;

  if v_item.drop_id is not null then
    perform set_config('hololoco.system', 'on', true);
    update public.offers o set redeemed = o.redeemed + 1 where o.drop_id = v_item.drop_id;
    perform set_config('hololoco.system', '', true);
  end if;

  if v_item.source = 'pass_on' then
    update public.referrals f set redeemed_at = now(), to_id = v_item.owner_id
    where f.item_id = v_item.id and f.redeemed_at is null
    returning f.from_id into v_referrer;
  end if;

  insert into public.regulars as g (business_id, player_id, visits, referred_by)
  values (v_item.business_id, v_item.owner_id, 1, v_referrer)
  on conflict (business_id, player_id) do update set visits = g.visits + 1, last_at = now()
  returning g.visits into v_visit;
  update public.redemptions r set visit_no = v_visit where r.id = p_redemption;

  select * into v_ladder from public.ladders l where l.business_id = v_item.business_id and l.active;
  if v_ladder.business_id is not null then
    select max(s.step) into v_last from public.ladder_steps s where s.business_id = v_item.business_id;
    if v_visit + 1 <= v_last then
      v_next := private.grant_coupon(v_item.owner_id, v_item.business_id, (v_visit + 1)::smallint, 'ladder', v_ladder.valid_days);
    elsif v_ladder.repeat_last and v_item.source = 'ladder'
          and (v_item.snapshot -> 'ladder' ->> 'step')::integer = v_last then
      v_next := private.grant_coupon(v_item.owner_id, v_item.business_id, v_last::smallint, 'ladder', v_ladder.valid_days);
    end if;
    if v_visit = 1 then
      for k in 1 .. v_ladder.pass_ons loop
        v_pass := private.grant_coupon(v_item.owner_id, v_item.business_id, 1::smallint, 'pass_on', v_ladder.valid_days);
        if v_pass.id is not null then
          v_passes := v_passes || public.item_to_json(v_pass);
        end if;
      end loop;
    end if;
  end if;

  if v_visit >= 2 then
    insert into public.billing_events (business_id, redemption_id, kind) values (v_item.business_id, p_redemption, 'return');
  elsif v_referrer is not null then
    insert into public.billing_events (business_id, redemption_id, kind) values (v_item.business_id, p_redemption, 'referred_first');
  end if;

  return jsonb_build_object(
    'visit', v_visit,
    'valueNowCents', v_worth,
    'next', case when v_next.id is not null then public.item_to_json(v_next) end,
    'passOns', v_passes,
    'referredBy', (select coalesce(p.handle, p.display_name) from public.profiles p where p.id = v_referrer));
end;
$$;

create or replace function public.my_ladder()
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'active', coalesce(l.active, false),
    'validDays', coalesce(l.valid_days, 30),
    'waitHours', coalesce(l.wait_hours, 20),
    'passOns', coalesce(l.pass_ons, 1),
    'repeatLast', coalesce(l.repeat_last, false),
    'lastDecayPercent', coalesce(l.last_decay_percent, 0),
    'lastDecayDays', coalesce(l.last_decay_days, 7),
    'steps', coalesce((select jsonb_agg(jsonb_build_object('step', s.step, 'title', s.title, 'savings', s.savings,
                                                           'terms', s.terms, 'valueCents', s.value_cents, 'look', s.look)
                                        order by s.step)
                       from public.ladder_steps s where s.business_id = (select auth.uid())), '[]'::jsonb))
  from (select 1) one
  left join public.ladders l on l.business_id = (select auth.uid());
$$;

/** The whole ladder: the welcome deal and 1 to 10 levels, steps 1 to n with none missing. */
create or replace function public.save_ladder(payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_step jsonb;
  v_n smallint;
  v_count integer;
  v_seen smallint[] := '{}';
  v_decay smallint := coalesce((payload ->> 'lastDecayPercent')::smallint, 0);
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if not coalesce((public.plan_of(me)).offers, false) then
    raise exception 'plan_needed' using errcode = 'P0001';
  end if;
  if public.account_standing(me) = 'suspended' then
    raise exception 'account_suspended' using errcode = 'P0001';
  end if;
  if jsonb_typeof(payload -> 'steps') <> 'array' then
    raise exception 'ladder_steps' using errcode = 'P0001';
  end if;
  v_count := jsonb_array_length(payload -> 'steps');
  if v_count not between 2 and 11 then
    raise exception 'ladder_steps' using errcode = 'P0001';
  end if;

  insert into public.ladders as l (business_id, active, valid_days, wait_hours, pass_ons, repeat_last,
                                   last_decay_percent, last_decay_days, updated_at)
  values (me, coalesce((payload ->> 'active')::boolean, false),
          coalesce((payload ->> 'validDays')::smallint, 30), coalesce((payload ->> 'waitHours')::smallint, 20),
          coalesce((payload ->> 'passOns')::smallint, 1), coalesce((payload ->> 'repeatLast')::boolean, false),
          v_decay, coalesce((payload ->> 'lastDecayDays')::smallint, 7), now())
  on conflict (business_id) do update set active = excluded.active, valid_days = excluded.valid_days,
    wait_hours = excluded.wait_hours, pass_ons = excluded.pass_ons, repeat_last = excluded.repeat_last,
    last_decay_percent = excluded.last_decay_percent, last_decay_days = excluded.last_decay_days, updated_at = now();

  for v_step in select * from jsonb_array_elements(payload -> 'steps') loop
    v_n := (v_step ->> 'step')::smallint;
    if v_n is null or v_n not between 1 and v_count or v_n = any (v_seen) then
      raise exception 'ladder_steps' using errcode = 'P0001';
    end if;
    v_seen := v_seen || v_n;
    if btrim(coalesce(v_step ->> 'title', '')) = '' or btrim(coalesce(v_step ->> 'savings', '')) = '' then
      raise exception 'ladder_step_empty' using errcode = 'P0001';
    end if;
    if v_step ->> 'title' ~* '(https?://|www\.)' or v_step ->> 'savings' ~* '(https?://|www\.)'
       or coalesce(v_step ->> 'terms', '') ~* '(https?://|www\.)' then
      raise exception 'no_links' using errcode = 'P0001';
    end if;
    insert into public.ladder_steps as s (business_id, step, title, savings, terms, value_cents, look)
    values (me, v_n, btrim(v_step ->> 'title'), btrim(v_step ->> 'savings'), btrim(coalesce(v_step ->> 'terms', '')),
            (v_step ->> 'valueCents')::integer, coalesce(nullif(v_step ->> 'look', ''), 'gift'))
    on conflict (business_id, step) do update set title = excluded.title, savings = excluded.savings,
      terms = excluded.terms, value_cents = excluded.value_cents, look = excluded.look;
  end loop;

  -- Levels taken off the end go.
  delete from public.ladder_steps s where s.business_id = me and s.step > v_count;

  -- Losing value is worked out from a value, so the last level needs one.
  if v_decay > 0 and coalesce((select s.value_cents from public.ladder_steps s
                                where s.business_id = me and s.step = v_count), 0) <= 0 then
    raise exception 'decay_needs_value' using errcode = 'P0001';
  end if;
  return public.my_ladder();
end;
$$;

/**
 * Finishes the setup: everything below happens, or nothing does.
 *
 * payload: { name, adult, type, priceLevel, address, lat, lng, about, timeZone,
 *            deal: { title, terms, spread },
 *            ladder: { on, steps: [visit 2, visit 3, ...], passOns,
 *                      repeatLast, lastValueCents, lastDecayPercent, lastDecayDays } }
 */
create or replace function public.finish_business_setup(payload jsonb)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_name text := btrim(coalesce(payload ->> 'name', ''));
  v_type text := coalesce(payload ->> 'type', 'other');
  v_lat double precision := (payload ->> 'lat')::double precision;
  v_lng double precision := (payload ->> 'lng')::double precision;
  v_tz text := coalesce(nullif(payload ->> 'timeZone', ''), 'America/Chicago');
  v_title text := btrim(coalesce(payload -> 'deal' ->> 'title', ''));
  v_terms text := btrim(coalesce(payload -> 'deal' ->> 'terms', ''));
  v_spread integer := coalesce((payload -> 'deal' ->> 'spread')::integer, 0);
  v_steps jsonb := payload -> 'ladder' -> 'steps';
  v_levels integer;
  v_pass_ons integer := coalesce((payload -> 'ladder' ->> 'passOns')::integer, 0);
  v_ladder_steps jsonb;
  v_look text;
  v_ids text[] := '{}';
  v_id text;
  v_counter jsonb;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if not coalesce((public.plan_of(me)).offers, false) then
    raise exception 'plan_needed' using errcode = 'P0001';
  end if;
  if public.account_standing(me) = 'suspended' then
    raise exception 'account_suspended' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.businesses b where b.id = me and b.setup_done_at is not null) then
    raise exception 'setup_done' using errcode = 'P0001';
  end if;
  if char_length(v_name) not between 1 and 40 then
    raise exception 'bad_name' using errcode = 'P0001';
  end if;
  if coalesce((payload ->> 'adult')::boolean, false) is not true
     and not exists (select 1 from public.profiles p where p.id = me and p.adult_confirmed_at is not null) then
    raise exception 'adult_needed' using errcode = 'P0001';
  end if;
  if v_type not in ('coffee', 'restaurant', 'bar', 'shop', 'games', 'fitness', 'beauty', 'other') then
    raise exception 'bad_type' using errcode = 'P0001';
  end if;
  if v_lat is null or v_lng is null or v_lat not between -85 and 85 or v_lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if char_length(v_title) not between 1 and 70 then
    raise exception 'deal_empty' using errcode = 'P0001';
  end if;
  if v_spread not between 0 and 10 then
    raise exception 'bad_spread' using errcode = 'P0001';
  end if;
  if jsonb_typeof(v_steps) <> 'array' or jsonb_array_length(v_steps) not between 1 and 10 then
    raise exception 'ladder_steps' using errcode = 'P0001';
  end if;
  v_levels := jsonb_array_length(v_steps);
  if v_pass_ons not between 0 and 3 then
    raise exception 'bad_pass_ons' using errcode = 'P0001';
  end if;

  -- The account: its name, that it's 18 or older, and that it's a business.
  perform set_config('hololoco.system', 'on', true);
  update public.profiles p
  set display_name = v_name,
      adult_confirmed_at = coalesce(p.adult_confirmed_at, now()),
      kind = 'business'
  where p.id = me;
  perform set_config('hololoco.system', '', true);

  insert into public.businesses as b (id, business_type, price_level, address, lat, lng, about, time_zone,
                                      setup_draft, setup_done_at, updated_at)
  values (me, v_type, nullif(payload ->> 'priceLevel', ''), left(btrim(coalesce(payload ->> 'address', '')), 200),
          v_lat, v_lng, left(btrim(coalesce(payload ->> 'about', '')), 200), v_tz, null, now(), now())
  on conflict (id) do update set business_type = excluded.business_type, price_level = excluded.price_level,
    address = excluded.address, lat = excluded.lat, lng = excluded.lng, about = excluded.about,
    time_zone = excluded.time_zone, setup_draft = null, setup_done_at = now(), updated_at = now();

  -- The welcome deal: every pin starts at the door. The business moves the extra ones to
  -- nearby spots from Your drops.
  v_look := private.business_look(v_type);
  for i in 0 .. v_spread loop
    v_id := public.save_drop(jsonb_build_object(
      'type', 'offer',
      'title', v_title,
      'description', '',
      'objectId', v_look,
      'assetId', null,
      'placement', jsonb_build_object('lat', round(v_lat::numeric, 7), 'lng', round(v_lng::numeric, 7),
                                      'height', 0, 'size', 4, 'turn', 0),
      'timeZone', v_tz,
      'timing', jsonb_build_object('kind', 'always'),
      'audience', 'everyone',
      'offer', jsonb_build_object(
        'savings', v_title, 'terms', v_terms, 'quantity', 100, 'perPerson', 1, 'rarity', 'common',
        'inQuests', false, 'kind', 'deal', 'category', private.business_category(v_type), 'tradeable', false,
        'valueCents', null, 'decayPercent', 0, 'decayDays', 7)));
    update public.offers o set welcome = true where o.drop_id = v_id;
    v_ids := v_ids || v_id;
  end loop;

  -- The first-timer ladder: visit 1 is the welcome deal, then each level that brings them back.
  v_ladder_steps := jsonb_build_array(
    jsonb_build_object('step', 1, 'title', 'Your first visit', 'savings', v_title, 'terms', v_terms, 'look', v_look));
  for k in 0 .. v_levels - 1 loop
    v_ladder_steps := v_ladder_steps || jsonb_build_array(jsonb_build_object(
      'step', k + 2,
      'title', 'Visit ' || (k + 2),
      'savings', btrim(coalesce(v_steps ->> k, '')),
      'look', case when k = v_levels - 1 then 'star' else 'gift' end,
      'valueCents', case when k = v_levels - 1 then (payload -> 'ladder' ->> 'lastValueCents')::integer end));
  end loop;
  perform public.save_ladder(jsonb_build_object(
    'active', coalesce((payload -> 'ladder' ->> 'on')::boolean, true),
    'validDays', 30,
    'waitHours', 20,
    'passOns', v_pass_ons,
    'repeatLast', coalesce((payload -> 'ladder' ->> 'repeatLast')::boolean, false),
    'lastDecayPercent', coalesce((payload -> 'ladder' ->> 'lastDecayPercent')::smallint, 0),
    'lastDecayDays', coalesce((payload -> 'ladder' ->> 'lastDecayDays')::smallint, 7),
    'steps', v_ladder_steps));

  -- The first counter card, at the door, unless there's one already.
  select j into v_counter from public.my_counters() j limit 1;
  if v_counter is null then
    v_counter := public.save_counter(null, 'Front counter', v_lat, v_lng);
  end if;

  return jsonb_build_object(
    'drops', (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'review', d.review, 'lat', d.lat, 'lng', d.lng)
                                        order by array_position(v_ids, d.id)), '[]'::jsonb)
              from public.drops d where d.id = any (v_ids)),
    'counter', v_counter,
    'business', public.my_business());
end;
$$;
