-- Lyte: the wide deal search was slow (seconds): drop_to_json is heavy for each of dozens of
-- pins, and the app asks often. It now builds only what a deal's pin and card need, and
-- runs the per-pin checks only on the few deals inside the circle.

create or replace function public.lyte_map(lat double precision, lng double precision, radius_m integer default 8000)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with here as (
    select private.point(lyte_map.lat, lyte_map.lng) as at,
           least(greatest(coalesce(lyte_map.radius_m, 8000), 100), 10000)::double precision as within,
           (select auth.uid()) as me
  ),
  near as materialized (
    select d.id, extensions.st_distance(d.geom::extensions.geography, h.at) as dist
    from public.drops d, here h
    where lyte_map.lat between -85 and 85 and lyte_map.lng between -180 and 180
      and d.type = 'offer'
      -- A box first (cheap), then the circle.
      and d.lat between lyte_map.lat - h.within / 111000.0 and lyte_map.lat + h.within / 111000.0
      and d.lng between lyte_map.lng - h.within / (111000.0 * cos(radians(lyte_map.lat)))
                    and lyte_map.lng + h.within / (111000.0 * cos(radians(lyte_map.lat)))
      and extensions.st_dwithin(d.geom::extensions.geography, h.at, h.within)
    order by 2
    limit 300
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', d.id,
           'type', d.type,
           'title', d.title,
           'description', coalesce(d.description, ''),
           'objectId', d.object_id,
           'placement', jsonb_build_object('lat', d.lat, 'lng', d.lng, 'height', d.height, 'size', d.size, 'turn', d.turn),
           'owner', jsonb_build_object('kind', p.kind, 'name', coalesce(p.display_name, 'A business')),
           'offer', jsonb_build_object(
             'savings', o.savings, 'terms', o.terms, 'rarity', o.rarity,
             'remaining', case when o.quantity is not null then greatest(o.quantity - o.claimed, 0) end,
             'valueNowCents', public.offer_value_now(o.value_cents, o.decay_percent, o.decay_days, o.created_at),
             'decayPercent', o.decay_percent, 'decayDays', o.decay_days, 'secret', coalesce(o.secret, false)),
           'distance', round(n.dist::numeric, 1),
           'captured', false,
           'mine', d.owner_id is not distinct from h.me) order by n.dist), '[]'::jsonb)
  from near n
  cross join here h
  join public.drops d on d.id = n.id
  join public.offers o on o.drop_id = d.id
  join public.profiles p on p.id = d.owner_id
  where private.drop_live_for(d, h.me)
    and private.drop_shown(d.id, h.me);
$$;
