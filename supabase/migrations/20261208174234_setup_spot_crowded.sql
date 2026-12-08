-- The business setup says which extra welcome pin landed on a crowded spot.
--
-- A spot that already has 20 public pins within 100 m takes no more (limit_crowded). Now
-- that the business places its extra pins itself, one can land in a busy spot, so
-- finish_business_setup names it: spot_crowded, with the pin's number (1 for the first
-- extra pin) as the error's detail. The website takes the business back to the pin map.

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
  v_spots jsonb := coalesce(payload -> 'deal' -> 'spots', '[]'::jsonb);
  v_spot jsonb;
  v_at_lat double precision;
  v_at_lng double precision;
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
  -- Where each extra pin goes: the business places them on the setup's map, each within a
  -- 10-minute walk of the door (800 m; a little more is let through for rounding). Without
  -- spots (a page from before this), every pin starts at the door.
  if jsonb_typeof(v_spots) <> 'array'
     or (jsonb_array_length(v_spots) > 0 and jsonb_array_length(v_spots) <> v_spread) then
    raise exception 'bad_spread' using errcode = 'P0001';
  end if;
  for v_spot in select s.value from jsonb_array_elements(v_spots) s loop
    continue when jsonb_typeof(v_spot) = 'null';
    if jsonb_typeof(v_spot) <> 'object'
       or coalesce(jsonb_typeof(v_spot -> 'lat'), '') <> 'number'
       or coalesce(jsonb_typeof(v_spot -> 'lng'), '') <> 'number'
       or (v_spot ->> 'lat')::double precision not between -85 and 85
       or (v_spot ->> 'lng')::double precision not between -180 and 180 then
      raise exception 'bad_spread' using errcode = 'P0001';
    end if;
    if extensions.st_distance(
         extensions.st_setsrid(extensions.st_makepoint((v_spot ->> 'lng')::double precision,
                                                       (v_spot ->> 'lat')::double precision), 4326)::extensions.geography,
         extensions.st_setsrid(extensions.st_makepoint(v_lng, v_lat), 4326)::extensions.geography) > 850 then
      raise exception 'spot_too_far' using errcode = 'P0001';
    end if;
  end loop;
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

  -- The welcome deal: the first pin at the door, and each extra one where the business placed
  -- it (at the door when it didn't). They can be moved later from Your drops.
  v_look := private.business_look(v_type);
  for i in 0 .. v_spread loop
    v_at_lat := v_lat;
    v_at_lng := v_lng;
    if i > 0 and jsonb_typeof(v_spots -> (i - 1)) = 'object' then
      v_at_lat := (v_spots -> (i - 1) ->> 'lat')::double precision;
      v_at_lng := (v_spots -> (i - 1) ->> 'lng')::double precision;
    end if;
    begin
      v_id := public.save_drop(jsonb_build_object(
        'type', 'offer',
        'title', v_title,
        'description', '',
        'objectId', v_look,
        'assetId', null,
        'placement', jsonb_build_object('lat', round(v_at_lat::numeric, 7), 'lng', round(v_at_lng::numeric, 7),
                                        'height', 0, 'size', 4, 'turn', 0),
        'timeZone', v_tz,
        'timing', jsonb_build_object('kind', 'always'),
        'audience', 'everyone',
        'offer', jsonb_build_object(
          'savings', v_title, 'terms', v_terms, 'quantity', 100, 'perPerson', 1, 'rarity', 'common',
          'inQuests', false, 'kind', 'deal', 'category', private.business_category(v_type), 'tradeable', false,
          'valueCents', null, 'decayPercent', 0, 'decayDays', 7)));
    exception when raise_exception then
      -- An extra pin on a spot that already has 20 pins within 100 m: say which one, so the
      -- business can move it. The door's own spot keeps the usual limit_crowded.
      if sqlerrm = 'limit_crowded' and i > 0 then
        raise exception 'spot_crowded' using errcode = 'P0001', detail = i::text;
      end if;
      raise;
    end;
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
