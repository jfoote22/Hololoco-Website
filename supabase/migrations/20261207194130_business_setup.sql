-- Business setup: what a business does the first time it signs in on /business.
--
-- * businesses: what the setup asks (the type of business, a typical spend, the address and
--   its spot, one line about them), the answers so far while it's in progress, and when
--   it was finished.
-- * finish_business_setup(payload) does it all at once, or nothing: names the account as a
--   business, puts the welcome deal on the map (at the door, plus up to 10 more pins within
--   a 10-minute walk), saves the first-timer ladder (visit 1 is the welcome deal, with the
--   pass-ons for friends) and makes the first counter card. It needs a plan with offers.
-- * A welcome deal (offers.welcome) never loses value, can't be traded, and is for a first
--   visit only: someone who has been before can't redeem it.
-- * A pass-on goes to each friend once, ever. Before, a friend whose pass-on ran out or was
--   thrown away could be given another.

create table public.businesses (
  id uuid primary key references public.profiles (id) on delete cascade,
  business_type text not null default 'other'
    check (business_type in ('coffee', 'restaurant', 'bar', 'shop', 'games', 'fitness', 'beauty', 'other')),
  price_level text check (price_level in ('low', 'mid', 'high')),
  address text not null default '' check (char_length(address) <= 200),
  lat double precision check (lat between -85 and 85),
  lng double precision check (lng between -180 and 180),
  about text not null default '' check (char_length(about) <= 200),
  time_zone text,
  setup_draft jsonb,
  setup_done_at timestamptz,
  updated_at timestamptz not null default now()
);

alter table public.businesses enable row level security;
create policy "Businesses read their own row" on public.businesses
  for select to authenticated using (id = (select auth.uid()));
grant select on table public.businesses to authenticated;
-- Changes go through the functions below.

alter table public.offers add column welcome boolean not null default false;
alter table public.offers add constraint offers_welcome_keeps_value check (not welcome or decay_percent = 0);

-- The offer category and the ready-made look that go with each type of business.
create function private.business_category(p_type text)
returns text
language sql immutable
set search_path = ''
as $$
  select case p_type
    when 'coffee' then 'coffee' when 'restaurant' then 'food' when 'bar' then 'drinks'
    when 'shop' then 'shopping' when 'games' then 'fun' when 'fitness' then 'fitness'
    when 'beauty' then 'beauty' else 'other' end;
$$;

create function private.business_look(p_type text)
returns text
language sql immutable
set search_path = ''
as $$
  select case p_type
    when 'coffee' then 'cup' when 'restaurant' then 'burger' when 'games' then 'popcorn'
    when 'fitness' then 'heart' when 'beauty' then 'heart' else 'gift' end;
$$;

/** The signed-in account's business: its answers, whether the setup is done, and its offers. */
create function public.my_business()
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'name', p.display_name,
    'adultConfirmed', p.adult_confirmed_at is not null,
    'kind', p.kind,
    'type', b.business_type,
    'priceLevel', b.price_level,
    'address', coalesce(b.address, ''),
    'lat', b.lat,
    'lng', b.lng,
    'about', coalesce(b.about, ''),
    'timeZone', b.time_zone,
    'draft', b.setup_draft,
    'setupDone', b.setup_done_at is not null,
    'setupDoneAt', b.setup_done_at,
    'offers', (select count(*) from public.drops d where d.owner_id = p.id and d.type = 'offer'),
    'welcomeOffers', (select count(*) from public.drops d join public.offers o on o.drop_id = d.id
                      where d.owner_id = p.id and o.welcome))
  from public.profiles p
  left join public.businesses b on b.id = p.id
  where p.id = (select auth.uid());
$$;

/** Keeps the setup's answers while it's in progress, so it can be finished later or elsewhere. */
create function public.save_business_draft(draft jsonb)
returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if draft is not null and (jsonb_typeof(draft) <> 'object' or pg_column_size(draft) > 20000) then
    raise exception 'draft_too_big' using errcode = 'P0001';
  end if;
  insert into public.businesses as b (id, setup_draft, updated_at)
  values (me, draft, now())
  on conflict (id) do update set setup_draft = excluded.setup_draft, updated_at = now();
end;
$$;

/**
 * Finishes the setup: everything below happens, or nothing does.
 *
 * payload: { name, adult, type, priceLevel, address, lat, lng, about, timeZone,
 *            deal: { title, terms, spread },
 *            ladder: { on, steps: [visit 2, visit 3, visit 4], passOns } }
 */
create function public.finish_business_setup(payload jsonb)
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
  v_pass_ons integer := coalesce((payload -> 'ladder' ->> 'passOns')::integer, 0);
  v_look text;
  v_drop jsonb;
  v_ids text[] := '{}';
  v_id text;
  v_tries integer;
  v_dist double precision;
  v_bearing double precision;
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
  if jsonb_typeof(v_steps) <> 'array' or jsonb_array_length(v_steps) <> 3 then
    raise exception 'ladder_needs_four' using errcode = 'P0001';
  end if;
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

  -- The welcome deal: one pin at the door, then the others somewhere 250 to 800 m away
  -- (a 10-minute walk). A spot that's already crowded is tried again elsewhere.
  v_look := private.business_look(v_type);
  for i in 0 .. v_spread loop
    v_tries := 0;
    v_id := null;
    while v_id is null and v_tries < 6 loop
      v_tries := v_tries + 1;
      v_dist := case when i = 0 then 0 else 250 + random() * 550 end;
      v_bearing := random() * 2 * pi();
      v_drop := jsonb_build_object(
        'type', 'offer',
        'title', v_title,
        'description', '',
        'objectId', v_look,
        'assetId', null,
        'placement', jsonb_build_object(
          'lat', round((v_lat + v_dist * cos(v_bearing) / 111320)::numeric, 7),
          'lng', round((v_lng + v_dist * sin(v_bearing) / (111320 * cos(radians(v_lat))))::numeric, 7),
          'height', 0, 'size', 4, 'turn', 0),
        'timeZone', v_tz,
        'timing', jsonb_build_object('kind', 'always'),
        'audience', 'everyone',
        'offer', jsonb_build_object(
          'savings', v_title, 'terms', v_terms, 'quantity', 100, 'perPerson', 1, 'rarity', 'common',
          'inQuests', false, 'kind', 'deal', 'category', private.business_category(v_type), 'tradeable', false,
          'valueCents', null, 'decayPercent', 0, 'decayDays', 7));
      begin
        v_id := public.save_drop(v_drop);
      exception when raise_exception then
        -- The door's own spot has to work; a crowded spot further out is tried again.
        if sqlerrm <> 'limit_crowded' or i = 0 then
          raise;
        end if;
      end;
    end loop;
    if v_id is not null then
      update public.offers o set welcome = true where o.drop_id = v_id;
      v_ids := v_ids || v_id;
    end if;
  end loop;

  -- The first-timer ladder: visit 1 is the welcome deal, then the three that bring them back.
  perform public.save_ladder(jsonb_build_object(
    'active', coalesce((payload -> 'ladder' ->> 'on')::boolean, true),
    'validDays', 30,
    'waitHours', 20,
    'passOns', v_pass_ons,
    'steps', jsonb_build_array(
      jsonb_build_object('step', 1, 'title', 'Your first visit', 'savings', v_title, 'terms', v_terms, 'look', v_look),
      jsonb_build_object('step', 2, 'title', 'Visit 2', 'savings', btrim(v_steps ->> 0), 'look', 'gift'),
      jsonb_build_object('step', 3, 'title', 'Visit 3', 'savings', btrim(v_steps ->> 1), 'look', 'gift'),
      jsonb_build_object('step', 4, 'title', 'Visit 4', 'savings', btrim(v_steps ->> 2), 'look', 'star'))));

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

revoke execute on function public.my_business() from public, anon;
revoke execute on function public.save_business_draft(jsonb) from public, anon;
revoke execute on function public.finish_business_setup(jsonb) from public, anon;
revoke execute on function private.business_category(text) from public, anon, authenticated;
revoke execute on function private.business_look(text) from public, anon, authenticated;
grant execute on function public.my_business() to authenticated;
grant execute on function public.save_business_draft(jsonb) to authenticated;
grant execute on function public.finish_business_setup(jsonb) to authenticated;

-- A welcome deal is for a first visit: someone who has been before can't redeem one.
create or replace function private.redeem_problem(p_item public.inventory)
returns text
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_regular public.regulars;
  v_ladder public.ladders;
begin
  if p_item.kind <> 'offer' then
    return 'not_an_offer';
  end if;
  if p_item.business_id is null then
    return 'offer_gone';
  end if;
  if p_item.business_id = p_item.owner_id then
    return 'own_offer';
  end if;
  if (p_item.snapshot ->> 'validUntil') is not null and (p_item.snapshot ->> 'validUntil')::timestamptz < now() then
    return 'coupon_expired';
  end if;
  select * into v_regular from public.regulars g where g.business_id = p_item.business_id and g.player_id = p_item.owner_id;
  if p_item.source = 'pass_on' then
    -- For a friend: not the one who earned it, and only someone who has never been.
    if p_item.captured_by = p_item.owner_id then
      return 'pass_on_for_friend';
    end if;
    if coalesce(v_regular.visits, 0) > 0 then
      return 'not_first_visit';
    end if;
  end if;
  if p_item.drop_id is not null and coalesce(v_regular.visits, 0) > 0
     and exists (select 1 from public.offers o where o.drop_id = p_item.drop_id and o.welcome) then
    return 'not_first_visit';
  end if;
  select * into v_ladder from public.ladders l where l.business_id = p_item.business_id and l.active;
  if v_ladder.business_id is not null and v_regular.last_at > now() - make_interval(hours => v_ladder.wait_hours) then
    return 'too_soon';
  end if;
  if (select count(*) from public.redemptions r
      where r.player_id = p_item.owner_id and r.confirmed_at > now() - interval '1 day') >= 20 then
    return 'limit_redemptions';
  end if;
  return null;
end;
$$;

-- A pass-on goes to each friend once, ever: someone this business's pass-on was given to
-- before can't be given another, even if theirs ran out or was thrown away.
create or replace function public.send_note(to_id uuid, body text default '', item_id uuid default null)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_body text := btrim(coalesce(send_note.body, ''));
  v_item public.inventory;
  v_item_json jsonb;
  v_note public.notes;
  v_pass_on boolean := false;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if not private.are_friends(me, send_note.to_id) then
    raise exception 'not_friends' using errcode = 'P0001';
  end if;
  if v_body = '' and send_note.item_id is null then
    raise exception 'empty_note' using errcode = 'P0001';
  end if;
  if char_length(v_body) > 500 then
    raise exception 'note_too_long' using errcode = 'P0001';
  end if;
  if v_body ~* '(https?://|www\.)' then
    raise exception 'note_links' using errcode = 'P0001';
  end if;
  if (select count(*) from public.notes n where n.from_id = me and n.created_at > now() - interval '1 day') >= 200 then
    raise exception 'limit_notes' using errcode = 'P0001';
  end if;

  if send_note.item_id is not null then
    v_item := private.my_item(send_note.item_id);
    v_pass_on := v_item.source = 'pass_on';
    if v_pass_on then
      -- Passed on once, by the one who earned it, to someone who's never been.
      if v_item.captured_by is distinct from me then
        raise exception 'not_tradeable' using errcode = 'P0001';
      end if;
      if exists (select 1 from public.regulars g
                 where g.business_id = v_item.business_id and g.player_id = send_note.to_id and g.visits > 0) then
        raise exception 'already_a_customer' using errcode = 'P0001';
      end if;
      -- One per friend, ever: held now, or given before.
      if exists (select 1 from public.inventory i
                 where i.owner_id = send_note.to_id and i.business_id = v_item.business_id
                   and i.source = 'pass_on' and i.status = 'held')
         or exists (select 1 from public.referrals f
                    where f.business_id = v_item.business_id and f.to_id = send_note.to_id) then
        raise exception 'already_has_pass_on' using errcode = 'P0001';
      end if;
    elsif not v_item.tradeable then
      raise exception 'not_tradeable' using errcode = 'P0001';
    end if;
    -- Into their bag: a full bag (or full events) stops it here.
    begin
      update public.inventory i set owner_id = send_note.to_id, for_trade = false, updated_at = now()
      where i.id = v_item.id
      returning * into v_item;
    exception when raise_exception then
      if sqlerrm = 'bag_full' then
        raise exception 'their_bag_full' using errcode = 'P0001';
      elsif sqlerrm = 'events_full' then
        raise exception 'their_events_full' using errcode = 'P0001';
      end if;
      raise;
    end;
    delete from public.redemptions r where r.item_id = v_item.id and r.confirmed_at is null;
    if v_pass_on then
      insert into public.referrals (business_id, from_id, to_id, item_id)
      values (v_item.business_id, me, send_note.to_id, v_item.id);
    end if;
    v_item_json := public.item_to_json(v_item);
  end if;

  insert into public.notes (from_id, to_id, body, item, item_id)
  values (me, send_note.to_id, v_body, v_item_json, v_item.id)
  returning * into v_note;
  return private.note_json(v_note, me);
end;
$$;
