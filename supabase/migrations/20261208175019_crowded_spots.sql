-- Which of the setup's extra welcome pins stand on a crowded spot, while they're placed.
--
-- A spot that already has 20 public pins within 100 m takes no more (limit_crowded, checked
-- when a drop is saved). The setup's pin map asks this as each pin is placed, so a busy spot
-- shows at once instead of when the business goes live. It reads only what the map shows
-- anyway (approved public pins), and takes at most 11 spots.

create function public.crowded_spots(spots jsonb)
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(
           (select count(*) >= 20
            from public.drops d
            where d.audience = 'everyone'
              and d.review = 'approved'
              and not d.paused
              and extensions.st_dwithin(
                    d.geom::extensions.geography,
                    extensions.st_setsrid(extensions.st_makepoint((s.spot ->> 'lng')::double precision,
                                                                  (s.spot ->> 'lat')::double precision), 4326)::extensions.geography,
                    100))
           order by s.n), '[]'::jsonb)
  from jsonb_array_elements(case when jsonb_typeof(spots) = 'array' and jsonb_array_length(spots) <= 11
                                 then spots else '[]'::jsonb end) with ordinality as s(spot, n);
$$;

revoke execute on function public.crowded_spots(jsonb) from public, anon;
grant execute on function public.crowded_spots(jsonb) to authenticated;
