-- Lyte: the Saved list says which deals can't be redeemed yet, why, and from when, so the
-- app can dim their Redeem button ("Ready tomorrow 9 AM", "Expired", ...).

-- When a deal held back by the business's wait (too_soon) can be redeemed.
create or replace function private.lyte_ready_at(p_item public.inventory)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select nullif(greatest(
    -- One redemption a visit: the wait after your last visit there.
    case when l.business_id is not null and g.last_at is not null
         then g.last_at + coalesce(make_interval(mins => l.wait_minutes), make_interval(hours => l.wait_hours)) end,
    -- A coupon that came back is for the next day.
    case when p_item.source = 'renew'
         then p_item.created_at + coalesce(make_interval(mins => l.wait_minutes), interval '20 hours') end,
    '-infinity'::timestamptz), '-infinity'::timestamptz)
  from (select 1) one
  left join public.ladders l on l.business_id = p_item.business_id and l.active
  left join public.regulars g on g.business_id = p_item.business_id and g.player_id = p_item.owner_id;
$$;

create or replace function public.lyte_saved()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(public.item_to_json(i) || jsonb_build_object(
           'business', i.business_id,
           'ladderNow', public.lyte_ladder(i.business_id),
           'blastEndsAt', i.snapshot -> 'blast' -> 'endsAt',
           -- Why it can't be redeemed now (null when it can), and from when, if it's a wait.
           'notNow', private.redeem_problem(i),
           'readyAt', case when private.redeem_problem(i) = 'too_soon' then private.lyte_ready_at(i) end)
         order by (i.snapshot ->> 'validUntil') is null, (i.snapshot ->> 'validUntil')::timestamptz, i.created_at desc), '[]'::jsonb)
  from public.inventory i
  where i.owner_id = (select auth.uid()) and i.kind = 'offer' and i.status = 'held'
    and ((i.snapshot ->> 'validUntil') is null or (i.snapshot ->> 'validUntil')::timestamptz > now() - interval '1 day');
$$;

revoke all on function private.lyte_ready_at(public.inventory) from public, anon, authenticated;
