-- Pop-up offers, how long a collected coupon lasts, a whole offer on and off, and closing times.
--
-- * Pop-up timing (drops.timing 'popup'): a pin is on the map for short windows, popup_count
--   times a day for popup_minutes each, within the days and hours of its schedule blocks: at
--   set times (popup_times), or at random times that change every day (the same for
--   everyone, so nobody can camp a spot). Rare and epic offers are suggested pop-ups.
-- * Every drop says when it closes (closesAt), while it's open: the end of a one-time drop,
--   of today's hours, or of the current pop-up. For a countdown in the app.
-- * A collected coupon is good for a business-set number of days (offers.valid_days, 30 by
--   default for saved offers: 7, 14, 30, 90 or any), or until its value is almost gone
--   (expires_with_value: below a tenth of what it was worth). It's in the coupon's snapshot
--   as validUntil, which redeeming already checks. An offer that comes again and again
--   (epic) lasts as long as it repeats.
-- * set_offer_paused turns all of a saved offer's pins off or on at once.

alter table public.drops drop constraint drops_timing_check;
alter table public.drops add constraint drops_timing_check check (timing in ('always', 'once', 'weekly', 'popup'));
alter table public.drops
  add column popup_count smallint check (popup_count between 1 and 12),
  add column popup_minutes smallint check (popup_minutes between 5 and 180),
  add column popup_times time[];
alter table public.offers
  add column valid_days smallint check (valid_days between 1 and 365),
  add column expires_with_value boolean not null default false;
-- save_drop runs as the person saving, so they may write these columns of their own drops.
grant insert (popup_count, popup_minutes, popup_times), update (popup_count, popup_minutes, popup_times)
  on table public.drops to authenticated;
grant insert (valid_days, expires_with_value), update (valid_days, expires_with_value) on table public.offers to authenticated;
alter table public.saved_offers
  add column valid_days smallint default 30 check (valid_days between 1 and 365),
  add column expires_with_value boolean not null default false;

-- Today's pop-up windows for a drop (p_day is a date in its own time zone).
create function private.popup_windows(d public.drops, p_day date)
returns table (opens timestamptz, closes timestamptz)
language sql stable security definer
set search_path = ''
as $$
  -- At set times, on the days of its blocks.
  select (p_day + t) at time zone d.time_zone,
         (p_day + t + make_interval(mins => d.popup_minutes)) at time zone d.time_zone
  from unnest(d.popup_times) t
  where d.timing = 'popup' and d.popup_times is not null
    and exists (select 1 from public.schedule_blocks b
                where b.drop_id = d.id and extract(dow from p_day)::smallint = any (b.days))
  union all
  -- At random: popup_count windows inside each block's hours, new each day.
  select (p_day + b.start_time + make_interval(mins => (abs(hashtext(d.id || ':' || p_day::text || ':' || b.id || ':' || k))
                                                     % greatest(s.span - d.popup_minutes, 1))::integer)) at time zone d.time_zone,
         (p_day + b.start_time + make_interval(mins => (abs(hashtext(d.id || ':' || p_day::text || ':' || b.id || ':' || k))
                                                     % greatest(s.span - d.popup_minutes, 1))::integer + d.popup_minutes))
           at time zone d.time_zone
  from public.schedule_blocks b
  cross join lateral (select (extract(epoch from (case when b.end_time >= time '23:59' then interval '24 hours'
                                                       else b.end_time::interval end) - b.start_time::interval) / 60)::integer as span) s
  cross join generate_series(1, coalesce(d.popup_count, 0)) k
  where d.timing = 'popup' and d.popup_times is null and b.drop_id = d.id
    and extract(dow from p_day)::smallint = any (b.days);
$$;
revoke execute on function private.popup_windows(public.drops, date) from public, anon, authenticated;

-- When an open drop closes: the end of a one-time drop, of today's hours, or of the pop-up
-- it's in. Null when it's always on, or not open now.
create function private.drop_closes_at(d public.drops)
returns timestamptz
language sql stable security definer
set search_path = ''
as $$
  select case
    when not public.drop_is_open(d) then null
    when d.timing = 'once' then d.ends_at
    when d.timing = 'weekly' then (
      select max(case when b.end_time >= time '23:59'
                      then ((now() at time zone d.time_zone)::date + 1)::timestamp at time zone d.time_zone
                      else ((now() at time zone d.time_zone)::date + b.end_time) at time zone d.time_zone end)
      from public.schedule_blocks b
      where b.drop_id = d.id
        and extract(dow from now() at time zone d.time_zone)::smallint = any (b.days)
        and (now() at time zone d.time_zone)::time >= b.start_time
        and ((now() at time zone d.time_zone)::time < b.end_time or b.end_time >= time '23:59'))
    when d.timing = 'popup' then (
      select max(w.closes) from private.popup_windows(d, (now() at time zone d.time_zone)::date) w
      where now() >= w.opens and now() < w.closes)
  end;
$$;
revoke execute on function private.drop_closes_at(public.drops) from public, anon, authenticated;

-- When a collected coupon of this offer stops being good: its days from now, or when its value
-- falls below a tenth of what it was worth (value drops from when the offer was posted).
create function private.coupon_valid_until(o public.offers)
returns timestamptz
language sql stable security definer
set search_path = ''
as $$
  select case
    when o.deal_kind = 'repeat' then null
    when o.expires_with_value and o.value_cents is not null and o.decay_percent between 1 and 90 then
      o.created_at + make_interval(days => o.decay_days * ceil(ln(0.1) / ln(1 - o.decay_percent / 100.0))::integer)
    when o.valid_days is not null then now() + make_interval(days => o.valid_days)
  end;
$$;
revoke execute on function private.coupon_valid_until(public.offers) from public, anon, authenticated;

-- All of a saved offer's pins off (paused) or back on.
create function public.set_offer_paused(saved_offer uuid, paused boolean)
returns integer
language plpgsql security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not exists (select 1 from public.saved_offers s where s.id = saved_offer and s.business_id = auth.uid()) then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
  update public.drops d set paused = set_offer_paused.paused
  from public.offers o
  where o.drop_id = d.id and o.saved_offer_id = saved_offer and d.owner_id = auth.uid();
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function public.set_offer_paused(uuid, boolean) from public, anon;
grant execute on function public.set_offer_paused(uuid, boolean) to authenticated;

create or replace function public.drop_is_open(d public.drops)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case d.timing
    when 'always' then true
    when 'once' then now() >= d.starts_at and now() < d.ends_at
    when 'popup' then exists (
      select 1 from private.popup_windows(d, (now() at time zone d.time_zone)::date) w
      where now() >= w.opens and now() < w.closes)
    else exists (
      select 1 from public.schedule_blocks b
      where b.drop_id = d.id
        and extract(dow from now() at time zone d.time_zone)::smallint = any (b.days)
        and (now() at time zone d.time_zone)::time >= b.start_time
        and ((now() at time zone d.time_zone)::time < b.end_time or b.end_time >= time '23:59')
    )
  end;
$$;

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
                'valueSince', o.created_at, 'validDays', o.valid_days, 'expiresWithValue', o.expires_with_value,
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
      when 'popup' then jsonb_build_object(
        'kind', 'popup',
        'count', d.popup_count,
        'minutes', d.popup_minutes,
        'times', (select jsonb_agg(to_char(t, 'HH24:MI') order by t) from unnest(d.popup_times) t),
        'blocks', coalesce((
          select jsonb_agg(jsonb_build_object(
                   'days', to_jsonb(b.days),
                   'start', to_char(b.start_time, 'HH24:MI'),
                   'end', to_char(b.end_time, 'HH24:MI')) order by b.id)
          from public.schedule_blocks b where b.drop_id = d.id), '[]'::jsonb))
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
    'closesAt', private.drop_closes_at(d),
    'createdAt', d.created_at
  );
$$;

create or replace function private.drop_snapshot(d public.drops)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select public.drop_to_json(d) - 'review' - 'reviewReason' - 'paused' - 'openNow' - 'closesAt' - 'audience'
    || coalesce((select jsonb_build_object('validUntil', private.coupon_valid_until(o)) from public.offers o
                 where o.drop_id = d.id and d.type = 'offer' and private.coupon_valid_until(o) is not null), '{}'::jsonb);
$$;

create or replace function public.save_drop(payload jsonb)
returns text
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_popup_count smallint;
  v_popup_minutes smallint;
  v_popup_times time[];
  v_id text := nullif(payload ->> 'id', '');
  v_type text := payload ->> 'type';
  v_tz text := payload ->> 'timeZone';
  v_timing text := payload -> 'timing' ->> 'kind';
  v_blocks jsonb := payload -> 'timing' -> 'blocks';
  v_object text := nullif(payload ->> 'objectId', '');
  v_asset uuid := nullif(payload ->> 'assetId', '')::uuid;
  v_offer jsonb := payload -> 'offer';
  v_start timestamptz;
  v_end timestamptz;
begin
  if not public.is_time_zone(v_tz) then
    raise exception 'bad_time_zone' using errcode = 'P0001';
  end if;
  if v_type = 'offer' and (v_offer is null or jsonb_typeof(v_offer) <> 'object'
                           or nullif(btrim(v_offer ->> 'savings'), '') is null) then
    raise exception 'offer_incomplete' using errcode = 'P0001';
  end if;

  if v_timing = 'once' then
    -- Local wall-clock times in the drop's zone.
    v_start := ((payload -> 'timing' ->> 'start')::timestamp) at time zone v_tz;
    v_end := ((payload -> 'timing' ->> 'end')::timestamp) at time zone v_tz;
  elsif v_timing in ('weekly', 'popup') then
    if jsonb_typeof(v_blocks) <> 'array' or jsonb_array_length(v_blocks) = 0 then
      raise exception 'schedule_empty' using errcode = 'P0001';
    end if;
    if jsonb_array_length(v_blocks) > 7 then
      raise exception 'schedule_too_long' using errcode = 'P0001';
    end if;
  end if;

  -- A pop-up: how many times a day, for how long, within the days and hours of its blocks; at
  -- set times, or at random times each day when there are none.
  if v_timing = 'popup' then
    v_popup_minutes := nullif(payload -> 'timing' ->> 'minutes', '')::smallint;
    if jsonb_typeof(payload -> 'timing' -> 'times') = 'array' and jsonb_array_length(payload -> 'timing' -> 'times') > 0 then
      v_popup_times := array(select (x)::time from jsonb_array_elements_text(payload -> 'timing' -> 'times') x order by 1);
      v_popup_count := cardinality(v_popup_times);
    else
      v_popup_count := nullif(payload -> 'timing' ->> 'count', '')::smallint;
    end if;
    if v_popup_minutes is null or v_popup_minutes not between 5 and 180
       or v_popup_count is null or v_popup_count not between 1 and 12 then
      raise exception 'popup_incomplete' using errcode = 'P0001';
    end if;
  end if;

  if v_id is null then
    insert into public.drops (type, title, description, object_id, asset_id, lat, lng, height, size, turn,
                              time_zone, timing, starts_at, ends_at, audience)
    values (v_type, btrim(payload ->> 'title'), btrim(coalesce(payload ->> 'description', '')),
            v_object, v_asset,
            (payload -> 'placement' ->> 'lat')::double precision,
            (payload -> 'placement' ->> 'lng')::double precision,
            (payload -> 'placement' ->> 'height')::real,
            (payload -> 'placement' ->> 'size')::real,
            (payload -> 'placement' ->> 'turn')::real,
            v_tz, v_timing, v_start, v_end, payload ->> 'audience')
    returning id into v_id;
  else
    update public.drops set
      type = v_type,
      title = btrim(payload ->> 'title'),
      description = btrim(coalesce(payload ->> 'description', '')),
      object_id = v_object,
      asset_id = v_asset,
      lat = (payload -> 'placement' ->> 'lat')::double precision,
      lng = (payload -> 'placement' ->> 'lng')::double precision,
      height = (payload -> 'placement' ->> 'height')::real,
      size = (payload -> 'placement' ->> 'size')::real,
      turn = (payload -> 'placement' ->> 'turn')::real,
      time_zone = v_tz,
      timing = v_timing,
      starts_at = v_start,
      ends_at = v_end,
      audience = payload ->> 'audience'
    where id = v_id
    returning id into v_id;

    if v_id is null then
      raise exception 'not_found' using errcode = 'P0001';
    end if;

    delete from public.schedule_blocks where drop_id = v_id;
  end if;

  update public.drops set
    popup_count = case when v_timing = 'popup' then v_popup_count end,
    popup_minutes = case when v_timing = 'popup' then v_popup_minutes end,
    popup_times = case when v_timing = 'popup' then v_popup_times end
  where id = v_id;

  if v_timing in ('weekly', 'popup') then
    insert into public.schedule_blocks (drop_id, days, start_time, end_time)
    select v_id,
           array(select (x)::smallint from jsonb_array_elements_text(b -> 'days') x),
           (b ->> 'start')::time,
           (b ->> 'end')::time
    from jsonb_array_elements(v_blocks) b;
  end if;

  if v_type = 'offer' then
    update public.offers set
      savings = btrim(v_offer ->> 'savings'),
      terms = btrim(coalesce(v_offer ->> 'terms', '')),
      quantity = (v_offer ->> 'quantity')::integer,
      per_person = (v_offer ->> 'perPerson')::smallint,
      rarity = coalesce(v_offer ->> 'rarity', 'common'),
      in_quests = coalesce((v_offer ->> 'inQuests')::boolean, false),
      kind = coalesce(v_offer ->> 'kind', 'deal'),
      category = coalesce(v_offer ->> 'category', 'other'),
      tradeable = coalesce((v_offer ->> 'tradeable')::boolean, true),
      value_cents = nullif(v_offer ->> 'valueCents', '')::integer,
      decay_percent = coalesce(nullif(v_offer ->> 'decayPercent', '')::smallint, 0),
      decay_days = coalesce(nullif(v_offer ->> 'decayDays', '')::smallint, 7),
      valid_days = nullif(v_offer ->> 'validDays', '')::smallint,
      expires_with_value = coalesce((v_offer ->> 'expiresWithValue')::boolean, false)
    where drop_id = v_id;
    if not found then
      insert into public.offers (drop_id, savings, terms, quantity, per_person, rarity, in_quests, kind, category, tradeable,
                                 value_cents, decay_percent, decay_days, valid_days, expires_with_value)
      values (v_id, btrim(v_offer ->> 'savings'), btrim(coalesce(v_offer ->> 'terms', '')),
              (v_offer ->> 'quantity')::integer, (v_offer ->> 'perPerson')::smallint,
              coalesce(v_offer ->> 'rarity', 'common'), coalesce((v_offer ->> 'inQuests')::boolean, false),
              coalesce(v_offer ->> 'kind', 'deal'), coalesce(v_offer ->> 'category', 'other'),
              coalesce((v_offer ->> 'tradeable')::boolean, true),
              nullif(v_offer ->> 'valueCents', '')::integer,
              coalesce(nullif(v_offer ->> 'decayPercent', '')::smallint, 0),
              coalesce(nullif(v_offer ->> 'decayDays', '')::smallint, 7),
              nullif(v_offer ->> 'validDays', '')::smallint,
              coalesce((v_offer ->> 'expiresWithValue')::boolean, false));
    end if;
  else
    delete from public.offers where drop_id = v_id;
  end if;

  return v_id;
end;
$$;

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
    'validDays', s.valid_days, 'expiresWithValue', s.expires_with_value,
    'pausedPins', (select count(*) from public.offers o join public.drops d on d.id = o.drop_id
                   where o.saved_offer_id = s.id and d.paused),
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
  v_valid smallint := coalesce(nullif(offer ->> 'validDays', '')::smallint, 30);
  v_with_value boolean := coalesce((offer ->> 'expiresWithValue')::boolean, false);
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
  -- Running out with its value needs a value that drops; an offer that comes again and again
  -- lasts as long as it repeats.
  if v_with_value and (v_value is null or v_decay = 0) then
    raise exception 'expiry_needs_decay' using errcode = 'P0001';
  end if;
  if v_kind = 'repeat' then
    v_valid := null;
    v_with_value := false;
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
                                     per_person, tradeable, object_id, deal_kind, repeat_uses, repeat_days,
                                     valid_days, expires_with_value)
    values (me, btrim(coalesce(offer ->> 'savings', '')), btrim(coalesce(offer ->> 'terms', '')), v_value, v_decay,
            coalesce(nullif(offer ->> 'decayDays', '')::smallint, 7),
            coalesce(nullif(offer ->> 'perPerson', '')::smallint, 1),
            coalesce((offer ->> 'tradeable')::boolean, true) and v_kind <> 'repeat', nullif(offer ->> 'objectId', ''),
            v_kind, v_uses, v_days, v_valid, v_with_value)
    returning * into v_row;
  else
    update public.saved_offers s
    set savings = btrim(coalesce(offer ->> 'savings', '')), terms = btrim(coalesce(offer ->> 'terms', '')),
        value_cents = v_value, decay_percent = v_decay,
        decay_days = coalesce(nullif(offer ->> 'decayDays', '')::smallint, 7),
        per_person = coalesce(nullif(offer ->> 'perPerson', '')::smallint, 1),
        tradeable = coalesce((offer ->> 'tradeable')::boolean, true) and v_kind <> 'repeat',
        object_id = nullif(offer ->> 'objectId', ''), deal_kind = v_kind, repeat_uses = v_uses, repeat_days = v_days,
        valid_days = v_valid, expires_with_value = v_with_value,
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
    -- How long a collected coupon is good for comes from the saved offer too.
    v_drop := jsonb_set(jsonb_set(v_drop, '{offer,validDays}', coalesce(to_jsonb(v_saved.valid_days), 'null'::jsonb)),
                        '{offer,expiresWithValue}', to_jsonb(v_saved.expires_with_value));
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
