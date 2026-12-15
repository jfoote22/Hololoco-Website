-- Lyte: the deals you've kept, as pins. A deal you've saved or redeemed leaves the Business
-- filter and shows under Mine, even a welcome deal the map no longer sends you.

create or replace function public.lyte_kept()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(public.drop_to_json(d) || jsonb_build_object('kept', k.state, 'mine', false)
                            order by k.at desc), '[]'::jsonb)
  from (
    select * from (
      select distinct on (i.drop_id) i.drop_id,
             case when i.status = 'held' then 'saved' else 'redeemed' end as state,
             i.updated_at as at
      from public.inventory i
      where i.owner_id = (select auth.uid()) and i.kind = 'offer' and i.drop_id is not null
        and i.status in ('held', 'redeemed')
      -- One you still hold beats one you used.
      order by i.drop_id, (i.status = 'held') desc, i.updated_at desc
    ) latest
    order by latest.at desc
    limit 200
  ) k
  join public.drops d on d.id = k.drop_id;
$$;

revoke all on function public.lyte_kept() from public, anon;
grant execute on function public.lyte_kept() to authenticated;
