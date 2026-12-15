-- Lyte: a business reads back its thank-you coupon's settings (lyte_save_thanks writes them).

create or replace function public.lyte_thanks()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'hasLadder', l.business_id is not null,
    'on', coalesce(l.thanks_on, false),
    'title', l.thanks_title,
    'savings', l.thanks_savings,
    'terms', l.thanks_terms,
    'valueCents', l.thanks_value_cents)
  from (select (select auth.uid()) as me) m
  left join public.ladders l on l.business_id = m.me
  where m.me is not null;
$$;

revoke all on function public.lyte_thanks() from public, anon;
grant execute on function public.lyte_thanks() to authenticated;
