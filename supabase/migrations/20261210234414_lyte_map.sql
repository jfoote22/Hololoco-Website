-- Lyte: every deal on the map around you, not only the ones within sight (300 m). The same
-- rules as app_nearby's pins (live for you, shown to you), deals only, up to 10 km.

create or replace function public.lyte_map(lat double precision, lng double precision, radius_m integer default 8000)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.j order by x.dist), '[]'::jsonb)
  from (
    select public.drop_to_json(d) || jsonb_build_object(
             'distance', round(m.dist::numeric, 1),
             'captured', false,
             'mine', d.owner_id is not distinct from (select auth.uid())) as j,
           m.dist
    from public.drops d
    cross join lateral (select extensions.st_distance(d.geom::extensions.geography, private.point(lyte_map.lat, lyte_map.lng)) as dist) m
    where lyte_map.lat between -85 and 85 and lyte_map.lng between -180 and 180
      and d.type = 'offer'
      and extensions.st_dwithin(d.geom::extensions.geography, private.point(lyte_map.lat, lyte_map.lng),
                                least(greatest(coalesce(lyte_map.radius_m, 8000), 100), 10000))
      and private.drop_live_for(d, (select auth.uid()))
      and private.drop_shown(d.id, (select auth.uid()))
    order by m.dist
    limit 300
  ) x;
$$;

revoke all on function public.lyte_map(double precision, double precision, integer) from public;
grant execute on function public.lyte_map(double precision, double precision, integer) to anon, authenticated;
