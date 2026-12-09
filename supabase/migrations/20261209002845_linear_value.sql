-- An offer loses value by the same amount every period: its share of the ORIGINAL value, not
-- of what's left (the user's rule, 2026-12-08). $20 losing 25% a day is $15, $10, $5, then $0
-- after 4 days. Before, each period took its share of what was left, so it never reached $0.
-- "Until its value runs out" now ends exactly when the value reaches $0.

create or replace function public.offer_value_now(p_value integer, p_percent integer, p_days integer, p_since timestamptz)
returns integer
language sql
stable
set search_path = ''
as $$
  select case
    when p_value is null then null
    when coalesce(p_percent, 0) <= 0 or p_since is null then p_value
    else greatest(0, round(p_value * (1 - p_percent / 100.0
           * floor(greatest(extract(epoch from now() - p_since), 0) / 86400.0 / greatest(p_days, 1)))))::integer
  end;
$$;

-- When a collected coupon of this offer stops being good: its days from now, or when its value
-- reaches $0 (value drops from when the offer was posted).
create or replace function private.coupon_valid_until(o public.offers)
returns timestamptz
language sql stable security definer
set search_path = ''
as $$
  select case
    when o.deal_kind = 'repeat' then null
    when o.expires_with_value and o.value_cents is not null and o.decay_percent between 1 and 100 then
      o.created_at + make_interval(days => o.decay_days * ceil(100.0 / o.decay_percent)::integer)
    when o.valid_days is not null then now() + make_interval(days => o.valid_days)
  end;
$$;
