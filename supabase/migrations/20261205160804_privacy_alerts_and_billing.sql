-- Privacy consent, deleting your own account, nearby deals for the app's alerts, billing,
-- and the weekly count email.
--
-- * profiles.privacy_version / privacy_at: which privacy notice someone agreed to, and when.
-- * delete_my_account(): removes the signed-in person and everything of theirs (every
--   table's rows go with the profile). App stores require a way to do this.
-- * deals_near(): the newest offers within 2 km of a rough spot, for the app's alerts when
--   it's closed. The phone sends a spot rounded to about a kilometre and keeps the rest.
-- * billing: each business's plan with Stripe ($20 a month, or $0 plus $2 per return
--   visit), founding spots (free through March 31), and how many guarantee months
--   (a month with no returns is free) are used. Closed until Stripe is set up
--   (private.settings 'billing_open').
-- * The weekly count email: weekly_reports() gives each business's week to the
--   weekly-email Edge Function, which play_upkeep calls on Mondays once it's switched on.

alter table public.profiles
  add column privacy_version smallint,
  add column privacy_at timestamptz,
  add column weekly_email boolean not null default true;

create or replace function public.accept_privacy(version integer)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  update public.profiles p set privacy_version = accept_privacy.version, privacy_at = now()
  where p.id = auth.uid();
end;
$$;
revoke execute on function public.accept_privacy(integer) from public, anon;
grant execute on function public.accept_privacy(integer) to authenticated;

-- Deletes the signed-in account. Its drops, items, notes, friends, plans and history all
-- go with it; coupons other people hold from its drops stay theirs.
create or replace function public.delete_my_account()
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  delete from auth.users u where u.id = me;
end;
$$;
revoke execute on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;

-- Up to ten offers within 2 km of a spot, new or changed since a time (three days by
-- default): what the app checks, now and then, to tell someone about deals nearby.
create or replace function public.deals_near(lat double precision, lng double precision, since timestamptz default null)
returns setof jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if deals_near.lat is null or deals_near.lng is null
     or deals_near.lat not between -85 and 85 or deals_near.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  return query
  select jsonb_build_object(
    'id', d.id,
    'title', d.title,
    'savings', o.savings,
    'rarity', o.rarity,
    'business', coalesce(p.display_name, 'A business'),
    'lat', d.lat,
    'lng', d.lng,
    'at', greatest(d.created_at, d.updated_at))
  from public.drops d
  join public.offers o on o.drop_id = d.id
  join public.profiles p on p.id = d.owner_id
  where d.lat between deals_near.lat - 0.02 and deals_near.lat + 0.02
    and d.lng between deals_near.lng - 0.03 and deals_near.lng + 0.03
    and extensions.st_distance(d.geom::extensions.geography, private.point(deals_near.lat, deals_near.lng)) <= 2000
    and greatest(d.created_at, d.updated_at) > coalesce(deals_near.since, now() - interval '3 days')
    and d.audience = 'everyone'
    and public.drop_on_map(d)
    and not private.drop_hidden(d.id)
  order by greatest(d.created_at, d.updated_at) desc
  limit 10;
end;
$$;
revoke execute on function public.deals_near(double precision, double precision, timestamptz) from public;
grant execute on function public.deals_near(double precision, double precision, timestamptz) to anon, authenticated;

-- ===== Billing ==============================================================
create table public.billing (
  business_id uuid primary key references public.profiles (id) on delete cascade,
  choice text check (choice in ('monthly', 'per_return')),
  stripe_customer text unique,
  stripe_subscription text unique,
  status text not null default 'none'
    check (status in ('none', 'trialing', 'active', 'past_due', 'unpaid', 'canceled', 'incomplete')),
  period_end timestamptz,
  founding boolean not null default false,
  founding_at timestamptz,
  free_until timestamptz,
  -- Months on the monthly plan made free because nobody came back (the guarantee).
  guarantee_used smallint not null default 0,
  updated_at timestamptz not null default now()
);
alter table public.billing enable row level security;

insert into private.settings (name, value) values
  ('billing_open', 'off'),
  ('founding_spots', '20'),
  ('founding_opens', '2027-02-01T06:00:00Z'),
  ('founding_until', '2027-04-01T05:00:00Z'),
  ('monthly_cents', '2000'),
  ('return_cents', '200'),
  ('bill_referred_first', 'off'),
  ('guarantee_months', '3'),
  ('weekly_email', 'off')
on conflict (name) do nothing;

create or replace function private.setting(p_name text, p_default text default null)
returns text
language sql stable security definer set search_path = ''
as $$
  select coalesce((select s.value from private.settings s where s.name = p_name), p_default);
$$;

/** The business's billing, with this period's billable visits and what they'd cost. */
create or replace function private.billing_json(p_business uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  with b as (select * from public.billing x where x.business_id = p_business),
  period as (
    select coalesce((select b.period_end - interval '1 month' from b where b.period_end > now()),
                    date_trunc('month', now())) as start),
  counts as (
    select count(*) filter (where e.kind = 'return') as returns,
           count(*) filter (where e.kind = 'referred_first') as referred
    from public.billing_events e, period
    where e.business_id = p_business and e.at >= period.start)
  select jsonb_build_object(
    'open', private.setting('billing_open', 'off') = 'on',
    'choice', (select b.choice from b),
    'status', coalesce((select b.status from b), 'none'),
    'periodEnd', (select b.period_end from b),
    'founding', coalesce((select b.founding from b), false),
    'freeUntil', (select b.free_until from b),
    'foundingOpens', private.setting('founding_opens')::timestamptz,
    'foundingUntil', private.setting('founding_until')::timestamptz,
    'foundingSpotsLeft', greatest(private.setting('founding_spots', '20')::integer
                                  - (select count(*) from public.billing x where x.founding), 0),
    'monthlyCents', private.setting('monthly_cents', '2000')::integer,
    'returnCents', private.setting('return_cents', '200')::integer,
    'billReferredFirst', private.setting('bill_referred_first', 'off') = 'on',
    'guaranteeMonths', private.setting('guarantee_months', '3')::integer,
    'guaranteeUsed', coalesce((select b.guarantee_used from b), 0),
    'periodStart', (select period.start from period),
    'returns', counts.returns,
    'referredFirstVisits', counts.referred,
    'estimateCents', case when (select b.choice from b) = 'per_return'
                       then (counts.returns + case when private.setting('bill_referred_first', 'off') = 'on'
                                                   then counts.referred else 0 end)
                            * private.setting('return_cents', '200')::integer
                     end)
  from counts, period;
$$;

create or replace function public.my_billing()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  return private.billing_json(auth.uid());
end;
$$;
revoke execute on function public.my_billing() from public, anon;
grant execute on function public.my_billing() to authenticated;

-- One of the founding spots: free through March 31, for the first twenty businesses.
create or replace function public.claim_founding_spot()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if public.account_standing(me) = 'suspended' then
    raise exception 'account_suspended' using errcode = 'P0001';
  end if;
  if now() < private.setting('founding_opens')::timestamptz and not public.is_staff() then
    raise exception 'founding_not_open' using errcode = 'P0001';
  end if;
  if now() >= private.setting('founding_until')::timestamptz then
    raise exception 'founding_over' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.billing b where b.business_id = me and b.founding) then
    return private.billing_json(me);
  end if;
  -- One at a time, so the last spot goes to one business.
  lock table public.billing in share row exclusive mode;
  if (select count(*) from public.billing b where b.founding) >= private.setting('founding_spots', '20')::integer then
    raise exception 'founding_full' using errcode = 'P0001';
  end if;
  insert into public.billing as b (business_id, founding, founding_at, free_until)
  values (me, true, now(), private.setting('founding_until')::timestamptz)
  on conflict (business_id) do update set founding = true, founding_at = now(), free_until = excluded.free_until,
    updated_at = now();
  -- A founding business gets the Business plan to try everything, until the spots end.
  perform set_config('hololoco.system', 'on', true);
  update public.profiles p set plan = 'business', plan_until = private.setting('founding_until')::timestamptz
  where p.id = me and (p.plan is null or p.plan = 'free');
  perform set_config('hololoco.system', '', true);
  return private.billing_json(me);
end;
$$;
revoke execute on function public.claim_founding_spot() from public, anon;
grant execute on function public.claim_founding_spot() to authenticated;

-- ===== The weekly count, for one business and for the email ===================

create or replace function private.business_week_for(me uuid, weeks_ago integer default 0)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_counts jsonb;
  v_history jsonb;
  v_chains jsonb;
begin
  v_tz := coalesce((select d.time_zone from public.drops d where d.owner_id = me
                    group by d.time_zone order by count(*) desc limit 1), 'America/Chicago');
  v_start := (date_trunc('week', now() at time zone v_tz)
              - make_interval(weeks => greatest(least(coalesce(weeks_ago, 0), 52), 0))) at time zone v_tz;
  v_end := v_start + interval '7 days';

  select jsonb_build_object(
    'newCustomers', count(*) filter (where r.visit_no = 1),
    'visit2', count(*) filter (where r.visit_no = 2),
    'visit3', count(*) filter (where r.visit_no = 3),
    'visit4', count(*) filter (where r.visit_no = 4),
    'moreVisits', count(*) filter (where r.visit_no >= 5),
    'referred', count(*) filter (where r.visit_no = 1 and i.source = 'pass_on'),
    'scanned', count(*) filter (where r.method = 'scan'),
    'redemptions', count(*))
  into v_counts
  from public.redemptions r
  join public.inventory i on i.id = r.item_id
  where r.business_id = me and r.confirmed_at >= v_start and r.confirmed_at < v_end;

  select jsonb_agg(jsonb_build_object('from', w.start, 'newCustomers', w.fresh, 'returns', w.back) order by w.start)
  into v_history
  from (
    select s.start,
           count(r.id) filter (where r.visit_no = 1) as fresh,
           count(r.id) filter (where r.visit_no >= 2) as back
    from generate_series(v_start - interval '8 weeks', v_start - interval '1 week', interval '1 week') as s (start)
    left join public.redemptions r
      on r.business_id = me and r.confirmed_at >= s.start and r.confirmed_at < s.start + interval '7 days'
    group by s.start) w;

  -- Chains of friends bringing friends: each starts with someone nobody brought.
  with recursive chain as (
    select array[f.from_id, f.to_id] as path, f.to_id as tail
    from public.referrals f
    where f.business_id = me and f.redeemed_at is not null and f.from_id is not null and f.to_id is not null
      and not exists (select 1 from public.referrals g
                      where g.business_id = me and g.redeemed_at is not null and g.to_id = f.from_id)
    union all
    select c.path || f.to_id, f.to_id
    from chain c
    join public.referrals f on f.business_id = me and f.redeemed_at is not null and f.from_id = c.tail
    where f.to_id is not null and not f.to_id = any (c.path) and cardinality(c.path) < 20
  ), ends as (
    select c.path from chain c
    where not exists (select 1 from public.referrals f
                      where f.business_id = me and f.redeemed_at is not null and f.from_id = c.tail
                        and f.to_id is not null and not f.to_id = any (c.path))
    order by cardinality(c.path) desc
    limit 5
  )
  select jsonb_agg((select jsonb_agg(coalesce(p.handle, p.display_name, 'Someone') order by o.n)
                    from unnest(e.path) with ordinality as o (id, n)
                    left join public.profiles p on p.id = o.id))
  into v_chains
  from ends e;

  return v_counts || jsonb_build_object(
    'from', v_start,
    'to', v_end,
    'timeZone', v_tz,
    'passOnsGiven', (select count(*) from public.referrals f
                     where f.business_id = me and f.given_at >= v_start and f.given_at < v_end),
    'passOnsRedeemed', (select count(*) from public.referrals f
                        where f.business_id = me and f.redeemed_at >= v_start and f.redeemed_at < v_end),
    'scans', (select count(*) from public.counter_visits v join public.counters c on c.id = v.counter_id
              where c.business_id = me and v.kind = 'scan'
                and v.day >= (v_start at time zone v_tz)::date and v.day < (v_end at time zone v_tz)::date),
    'installs', (select count(*) from public.counter_visits v join public.counters c on c.id = v.counter_id
                 where c.business_id = me and v.kind = 'install'
                   and v.day >= (v_start at time zone v_tz)::date and v.day < (v_end at time zone v_tz)::date),
    'customers', (select count(*) from public.regulars g where g.business_id = me and g.visits > 0),
    'regulars', (select count(*) from public.regulars g where g.business_id = me and g.visits >= 4),
    'chains', coalesce(v_chains, '[]'::jsonb),
    'history', coalesce(v_history, '[]'::jsonb));
end;
$$;

create or replace function public.business_week(weeks_ago integer default 0)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  return private.business_week_for(auth.uid(), business_week.weeks_ago);
end;
$$;

create or replace function public.set_weekly_email(enabled boolean)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  update public.profiles p set weekly_email = coalesce(set_weekly_email.enabled, true) where p.id = auth.uid();
end;
$$;
revoke execute on function public.set_weekly_email(boolean) from public, anon;
grant execute on function public.set_weekly_email(boolean) to authenticated;

-- Last week, for each business that has a counter card or a ladder and wants the email
-- (it goes out even when it's all zeros). For the weekly-email Edge Function only.
create or replace function public.weekly_reports()
returns setof jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'business', p.id,
    'name', coalesce(p.display_name, 'your business'),
    'email', u.email,
    'week', private.business_week_for(p.id, 1))
  from public.profiles p
  join auth.users u on u.id = p.id
  where p.weekly_email and u.email is not null
    and (exists (select 1 from public.counters c where c.business_id = p.id and c.retired_at is null)
         or exists (select 1 from public.ladders l where l.business_id = p.id and l.active));
$$;
revoke execute on function public.weekly_reports() from public, anon, authenticated;
grant execute on function public.weekly_reports() to service_role;

-- Calls an Edge Function from the database's own jobs (no user, no key: each function
-- does only what's due, so an extra call does nothing).
create or replace function private.call_function(p_name text, p_body jsonb)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_url text;
begin
  select s.decrypted_secret into v_url from vault.decrypted_secrets s where s.name = 'project_url';
  if v_url is null then
    return;
  end if;
  perform net.http_post(
    url := rtrim(v_url, '/') || '/functions/v1/' || p_name,
    body := p_body,
    headers := jsonb_build_object('Content-Type', 'application/json'),
    timeout_milliseconds := 10000);
exception when others then
  raise warning 'call_function %: %', p_name, sqlerrm;
end;
$$;

-- The daily upkeep also sends billing usage to Stripe (once billing is open) and, on
-- Mondays, the weekly count emails (once they're switched on). No new timers.
create or replace function private.play_upkeep()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_returned integer;
  v_expired integer;
begin
  with gone as (
    delete from public.loose_items l where l.expires_at <= now() returning l.item_id, l.dropped_by
  )
  update public.inventory i set owner_id = gone.dropped_by, status = 'held', updated_at = now()
  from gone where i.id = gone.item_id and i.status = 'dropped';
  get diagnostics v_returned = row_count;

  update public.trades t set status = 'expired', decided_at = now() where t.status = 'open' and t.expires_at <= now();
  get diagnostics v_expired = row_count;

  delete from public.redemptions r where r.confirmed_at is null and r.expires_at < now() - interval '1 day';

  if private.setting('billing_open', 'off') = 'on' then
    perform private.call_function('billing', jsonb_build_object('action', 'sync'));
  end if;
  if private.setting('weekly_email', 'off') = 'on' and extract(isodow from now()) = 1 then
    perform private.call_function('weekly-email', jsonb_build_object('action', 'send'));
  end if;
  return jsonb_build_object('returned', v_returned, 'tradesExpired', v_expired);
end;
$$;

revoke execute on function private.setting(text, text) from public, anon, authenticated;
revoke execute on function private.billing_json(uuid) from public, anon, authenticated;
revoke execute on function private.business_week_for(uuid, integer) from public, anon, authenticated;
revoke execute on function private.call_function(text, jsonb) from public, anon, authenticated;
