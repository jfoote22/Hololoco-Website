-- Offer classes follow the kind of deal, offers go anywhere in the city, and epic offers renew.
--
-- The business says what kind of deal an offer is, and that sets how rare it is, with no room
-- for interpretation (the user's rule, 2026-12-08):
--   discount (money off, less than half) = common; half (half off or better, like buy one
--   get one) = uncommon; free (something free) = rare; repeat (free or off again and again,
--   like free coffee for a month) = epic. Legendary (mega prizes) stays closed.
-- Epic opens. An epic coupon renews: redeemed, it comes back for the next day (20 hours on),
-- until its uses (repeat_uses) or its days from first collecting (repeat_days) run out. It
-- can't be traded. Pins of a saved offer may stand anywhere within 25 km of the door.

alter table public.saved_offers
  add column deal_kind text not null default 'discount' check (deal_kind in ('discount', 'half', 'free', 'repeat')),
  add column repeat_uses smallint check (repeat_uses between 2 and 365),
  add column repeat_days smallint check (repeat_days between 2 and 365);
alter table public.offers
  add column deal_kind text check (deal_kind in ('discount', 'half', 'free', 'repeat')),
  add column repeat_uses smallint check (repeat_uses between 2 and 365),
  add column repeat_days smallint check (repeat_days between 2 and 365);

alter table public.inventory drop constraint inventory_source_check;
alter table public.inventory add constraint inventory_source_check
  check (source in ('capture', 'trade', 'pick_up', 'reward', 'ladder', 'pass_on', 'renew'));

update private.settings set value = 'common,uncommon,rare,epic' where name = 'offer_classes';

create function private.deal_rarity(p_kind text)
returns text
language sql immutable
set search_path = ''
as $$
  select case p_kind when 'half' then 'uncommon' when 'free' then 'rare' when 'repeat' then 'epic' else 'common' end;
$$;
revoke execute on function private.deal_rarity(text) from public, anon, authenticated;

create or replace function private.saved_offer_json(s public.saved_offers)
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', s.id, 'savings', s.savings, 'terms', s.terms, 'valueCents', s.value_cents,
    'decayPercent', s.decay_percent, 'decayDays', s.decay_days, 'perPerson', s.per_person,
    'tradeable', s.tradeable, 'objectId', s.object_id, 'updatedAt', s.updated_at,
    'dealKind', s.deal_kind, 'rarity', private.deal_rarity(s.deal_kind),
    'repeatUses', s.repeat_uses, 'repeatDays', s.repeat_days,
    'pins', (select count(*) from public.offers o join public.drops d on d.id = o.drop_id
             where o.saved_offer_id = s.id and not d.paused and d.review <> 'rejected'));
$$;

create or replace function public.save_offer(offer jsonb)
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
  v_kind text := coalesce(nullif(offer ->> 'dealKind', ''), 'discount');
  v_uses smallint := nullif(offer ->> 'repeatUses', '')::smallint;
  v_days smallint := nullif(offer ->> 'repeatDays', '')::smallint;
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
  -- Only an offer that comes again and again repeats, and it says for how long.
  if v_kind <> 'repeat' then
    v_uses := null;
    v_days := null;
  elsif v_uses is null and v_days is null then
    raise exception 'repeat_needs_limit' using errcode = 'P0001';
  end if;
  if v_id is null then
    if (select count(*) from public.saved_offers s where s.business_id = me) >= 100 then
      raise exception 'limit_saved_offers' using errcode = 'P0001';
    end if;
    insert into public.saved_offers (business_id, savings, terms, value_cents, decay_percent, decay_days,
                                     per_person, tradeable, object_id, deal_kind, repeat_uses, repeat_days)
    values (me, btrim(coalesce(offer ->> 'savings', '')), btrim(coalesce(offer ->> 'terms', '')), v_value, v_decay,
            coalesce(nullif(offer ->> 'decayDays', '')::smallint, 7),
            coalesce(nullif(offer ->> 'perPerson', '')::smallint, 1),
            coalesce((offer ->> 'tradeable')::boolean, true) and v_kind <> 'repeat', nullif(offer ->> 'objectId', ''),
            v_kind, v_uses, v_days)
    returning * into v_row;
  else
    update public.saved_offers s
    set savings = btrim(coalesce(offer ->> 'savings', '')), terms = btrim(coalesce(offer ->> 'terms', '')),
        value_cents = v_value, decay_percent = v_decay,
        decay_days = coalesce(nullif(offer ->> 'decayDays', '')::smallint, 7),
        per_person = coalesce(nullif(offer ->> 'perPerson', '')::smallint, 1),
        tradeable = coalesce((offer ->> 'tradeable')::boolean, true) and v_kind <> 'repeat',
        object_id = nullif(offer ->> 'objectId', ''), deal_kind = v_kind, repeat_uses = v_uses, repeat_days = v_days,
        updated_at = now()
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
      deal_kind = v_saved.deal_kind, repeat_uses = v_saved.repeat_uses, repeat_days = v_saved.repeat_days
  where o.drop_id = any (v_ids);
  return (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'review', d.review, 'lat', d.lat, 'lng', d.lng)
                                    order by array_position(v_ids, d.id)), '[]'::jsonb)
          from public.drops d where d.id = any (v_ids));
end;
$$;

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
  -- A renewed epic coupon is for the next day, at the soonest.
  if p_item.source = 'renew' and p_item.created_at > now() - interval '20 hours' then
    return 'too_soon';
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
  v_offer public.offers;
  v_renew public.inventory;
  v_use integer;
  v_until timestamptz;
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

  -- An epic offer renews: the same coupon comes back for the next day, until its uses or
  -- its days run out (counted from when it was first collected).
  if v_item.drop_id is not null then
    select * into v_offer from public.offers o where o.drop_id = v_item.drop_id and o.deal_kind = 'repeat';
    if v_offer.drop_id is not null then
      v_use := coalesce((v_item.snapshot -> 'renew' ->> 'use')::integer, 1);
      v_until := coalesce((v_item.snapshot -> 'renew' ->> 'until')::timestamptz,
                          case when v_offer.repeat_days is not null
                               then v_item.created_at + make_interval(days => v_offer.repeat_days) end);
      if (v_offer.repeat_uses is null or v_use < v_offer.repeat_uses) and (v_until is null or now() + interval '20 hours' < v_until) then
        insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
        values (v_item.owner_id, v_item.drop_id, v_item.business_id, 'offer', v_item.rarity, false,
                v_item.snapshot || jsonb_build_object('renew', jsonb_build_object(
                  'use', v_use + 1, 'of', v_offer.repeat_uses, 'until', v_until)),
                'renew', v_item.captured_by)
        returning * into v_renew;
      end if;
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
    'renewed', case when v_renew.id is not null then public.item_to_json(v_renew) end,
    'passOns', v_passes,
    'referredBy', (select coalesce(p.handle, p.display_name) from public.profiles p where p.id = v_referrer));
end;
$$;
