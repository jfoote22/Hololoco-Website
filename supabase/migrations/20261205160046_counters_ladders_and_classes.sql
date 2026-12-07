-- Counters, first-timer ladders, pass-on coupons, the weekly count, and five offer classes.
--
-- * Five offer classes: common, uncommon, rare, epic and legendary. Epic and legendary
--   stay closed (private.settings 'offer_classes') until the lawyer has looked at them.
-- * Counters: a business's counter cards. Each has a short code, printed as a QR code
--   (hololoco.com/c/<code>), and the place it stands. Scanned with a phone's camera it opens
--   the website, which counts the scan and points to the app; scanned in the app it redeems
--   a coupon, when the player is standing near it. The 6-digit code stays as a backup.
-- * Every redemption is a visit: regulars keeps each player's visits to each business, and
--   redemptions.visit_no says which visit it was, for the weekly count.
-- * Ladders: a business's four first-timer coupons. Redeeming visit 1 (any of its coupons)
--   gives visit 2's coupon, and so on up to 4. Visit 1 also gives pass-on coupons (step 1's
--   deal) to give to friends who've never been; referrals keeps who brought whom.
-- * Limits against abuse: a pass-on is for someone else, who has never redeemed there; one
--   coupon per visit at a business with a ladder (wait_hours between redemptions); ladder
--   coupons run out (valid_days); 20 redemptions a day per player; a scan needs the player
--   at the counter, and no mock location.
-- * billing_events: each return visit (and each friend's first visit), for billing later.

-- ===== Five offer classes ===================================================
alter table public.offers drop constraint offers_rarity_check;
alter table public.offers add constraint offers_rarity_check
  check (rarity in ('common', 'uncommon', 'rare', 'epic', 'legendary'));
alter table public.quest_stages drop constraint quest_stages_rarity_check;
alter table public.quest_stages add constraint quest_stages_rarity_check
  check (rarity in ('common', 'uncommon', 'rare', 'epic', 'legendary'));
alter table public.inventory drop constraint inventory_rarity_check;
alter table public.inventory add constraint inventory_rarity_check
  check (rarity in ('common', 'uncommon', 'rare', 'epic', 'ultra_rare', 'legendary'));

insert into private.settings (name, value) values ('offer_classes', 'common,uncommon,rare')
on conflict (name) do nothing;

/** Whether businesses may give an offer this class now. */
create or replace function private.offer_class_open(p_rarity text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select p_rarity = any (string_to_array(
    coalesce((select s.value from private.settings s where s.name = 'offer_classes'), 'common,uncommon,rare'), ','));
$$;

-- The five classes, in order, and which are open: for the website's and the app's pickers.
create or replace function public.offer_classes()
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_agg(jsonb_build_object('id', c, 'open', private.offer_class_open(c)) order by n)
  from unnest(array['common', 'uncommon', 'rare', 'epic', 'legendary']) with ordinality as t (c, n);
$$;
revoke execute on function public.offer_classes() from public;
grant execute on function public.offer_classes() to anon, authenticated;

create or replace function public.offers_before_write()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  standing text;
begin
  if tg_op = 'INSERT' then
    new.claimed := 0;
    new.created_at := now();
  elsif new.drop_id <> old.drop_id then
    raise exception 'not_allowed' using errcode = 'P0001';
  end if;
  new.updated_at := now();

  -- Epic and legendary wait for the lawyer: nobody picks a closed class, staff included.
  if (tg_op = 'INSERT' or new.rarity is distinct from old.rarity)
     and not private.offer_class_open(new.rarity)
     and coalesce(current_setting('hololoco.system', true), '') <> 'on' then
    raise exception 'class_not_open' using errcode = 'P0001';
  end if;

  if me is null or coalesce(current_setting('hololoco.system', true), '') = 'on' or public.is_staff() then
    return new;
  end if;

  standing := public.account_standing(me);
  if standing = 'suspended' then
    raise exception 'account_suspended' using errcode = 'P0001';
  end if;

  if tg_op = 'UPDATE' and standing <> 'good'
     and (new.savings <> old.savings or new.terms <> old.terms or new.rarity <> old.rarity) then
    perform set_config('hololoco.system', 'on', true);
    update public.drops d set review = 'pending', review_reason = null where d.id = new.drop_id;
    if private.automatic_check_on() then
      update public.drops d set check_state = 'queued', check_at = now(), check_attempts = 0
      where d.id = new.drop_id and d.check_state is distinct from 'queued';
    end if;
    perform set_config('hololoco.system', '', true);
  end if;
  return new;
end;
$$;

create or replace function private.capture_xp(p_type text, p_rarity text)
returns integer
language sql immutable set search_path = ''
as $$
  select case
    when p_type = 'message' then 5
    when p_type = 'object' then 10
    when p_rarity = 'legendary' then 600
    when p_rarity = 'epic' then 300
    when p_rarity = 'rare' then 150
    when p_rarity = 'uncommon' then 50
    else 20
  end;
$$;

create or replace function private.rarity_roll(p_drop text, p_rarity text, p_user uuid)
returns boolean
language sql stable set search_path = ''
as $$
  select case p_rarity
    when 'uncommon' then ((hashtext(coalesce(p_user::text, 'guest') || ':' || p_drop || ':' || current_date::text)::bigint % 100) + 100) % 100 < 60
    when 'rare' then ((hashtext(coalesce(p_user::text, 'guest') || ':' || p_drop || ':' || current_date::text)::bigint % 100) + 100) % 100 < 30
    when 'epic' then ((hashtext(coalesce(p_user::text, 'guest') || ':' || p_drop || ':' || current_date::text)::bigint % 100) + 100) % 100 < 15
    when 'legendary' then ((hashtext(coalesce(p_user::text, 'guest') || ':' || p_drop || ':' || current_date::text)::bigint % 100) + 100) % 100 < 5
    else true
  end;
$$;

-- ===== Counters =============================================================
create table public.counters (
  id text primary key check (id ~ '^[a-z2-9]{8}$'),
  business_id uuid not null references public.profiles (id) on delete cascade,
  name text not null check (char_length(name) between 1 and 60),
  lat double precision not null check (lat between -85 and 85),
  lng double precision not null check (lng between -180 and 180),
  created_at timestamptz not null default now(),
  retired_at timestamptz
);
create index counters_business_idx on public.counters (business_id);
alter table public.counters enable row level security;

-- Scans of a counter's QR code with a phone's camera (the website's page), one per visitor
-- a day; and installs of the app that came from it, one per phone.
create table public.counter_visits (
  id bigint generated always as identity primary key,
  counter_id text not null references public.counters (id) on delete cascade,
  kind text not null check (kind in ('scan', 'install')),
  visitor text not null check (char_length(visitor) between 8 and 64),
  day date not null default current_date
);
create unique index counter_visits_scan_idx on public.counter_visits (counter_id, visitor, day) where kind = 'scan';
create unique index counter_visits_install_idx on public.counter_visits (counter_id, visitor) where kind = 'install';
create index counter_visits_day_idx on public.counter_visits (counter_id, kind, day);
alter table public.counter_visits enable row level security;

-- Redemptions say how they were made (the code, or a scan at a counter) and which visit it was.
alter table public.redemptions alter column code drop not null;
alter table public.redemptions
  add column method text not null default 'code' check (method in ('code', 'scan')),
  add column counter_id text references public.counters (id) on delete set null,
  add column visit_no integer;
create index redemptions_counter_idx on public.redemptions (counter_id) where counter_id is not null;

/** A new counter code: 8 letters and digits, without the ones easy to misread (i, l, o, 0, 1). */
create or replace function private.new_counter_code()
returns text
language plpgsql volatile set search_path = ''
as $$
declare
  v_alphabet constant text := 'abcdefghjkmnpqrstuvwxyz23456789';
  v_bytes bytea;
  v_code text;
begin
  loop
    v_bytes := decode(replace(gen_random_uuid()::text, '-', ''), 'hex');
    v_code := '';
    for i in 0 .. 7 loop
      v_code := v_code || substr(v_alphabet, get_byte(v_bytes, i) % 31 + 1, 1);
    end loop;
    exit when not exists (select 1 from public.counters c where c.id = v_code);
  end loop;
  return v_code;
end;
$$;

/** The counter code in what a QR code holds: the code itself, or a link ending in it. */
create or replace function private.counter_code(p_text text)
returns text
language sql immutable set search_path = ''
as $$
  select substring(lower(regexp_replace(btrim(coalesce(p_text, '')), '[?#].*$', '')) from '([a-z2-9]{8})/*$');
$$;

create or replace function public.my_counters()
returns setof jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'id', c.id,
    'name', c.name,
    'lat', c.lat,
    'lng', c.lng,
    'createdAt', c.created_at,
    'scans', (select count(*) from public.counter_visits v where v.counter_id = c.id and v.kind = 'scan'),
    'scansThisWeek', (select count(*) from public.counter_visits v
                      where v.counter_id = c.id and v.kind = 'scan' and v.day > current_date - 7),
    'installs', (select count(*) from public.counter_visits v where v.counter_id = c.id and v.kind = 'install'),
    'redemptions', (select count(*) from public.redemptions r where r.counter_id = c.id and r.confirmed_at is not null))
  from public.counters c
  where c.business_id = (select auth.uid()) and c.retired_at is null
  order by c.created_at;
$$;
revoke execute on function public.my_counters() from public, anon;
grant execute on function public.my_counters() to authenticated;

-- A new counter card (counter_id null) or a change to one: its name and where it stands.
create or replace function public.save_counter(counter_id text, name text, lat double precision, lng double precision)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_name text := btrim(coalesce(save_counter.name, ''));
  v_row public.counters;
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
  if v_name = '' or char_length(v_name) > 60 then
    raise exception 'bad_name' using errcode = 'P0001';
  end if;
  if save_counter.lat is null or save_counter.lng is null
     or save_counter.lat not between -85 and 85 or save_counter.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;

  if save_counter.counter_id is null then
    if (select count(*) from public.counters c where c.business_id = me and c.retired_at is null) >= 10 then
      raise exception 'limit_counters' using errcode = 'P0001';
    end if;
    insert into public.counters (id, business_id, name, lat, lng)
    values (private.new_counter_code(), me, v_name, save_counter.lat, save_counter.lng)
    returning * into v_row;
  else
    update public.counters c set name = v_name, lat = save_counter.lat, lng = save_counter.lng
    where c.id = save_counter.counter_id and c.business_id = me and c.retired_at is null
    returning * into v_row;
    if v_row.id is null then
      raise exception 'counter_not_found' using errcode = 'P0001';
    end if;
  end if;
  return (select j from public.my_counters() j where j ->> 'id' = v_row.id);
end;
$$;
revoke execute on function public.save_counter(text, text, double precision, double precision) from public, anon;
grant execute on function public.save_counter(text, text, double precision, double precision) to authenticated;

-- Retiring a card stops its code working (print a new one if a card goes missing).
create or replace function public.retire_counter(counter_id text)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  update public.counters c set retired_at = now()
  where c.id = retire_counter.counter_id and c.business_id = (select auth.uid()) and c.retired_at is null;
  if not found then
    raise exception 'counter_not_found' using errcode = 'P0001';
  end if;
end;
$$;
revoke execute on function public.retire_counter(text) from public, anon;
grant execute on function public.retire_counter(text) to authenticated;

-- ===== Ladders, regulars and pass-ons =======================================
create table public.ladders (
  business_id uuid primary key references public.profiles (id) on delete cascade,
  active boolean not null default false,
  -- How long each ladder coupon lasts once it's given.
  valid_days smallint not null default 30 check (valid_days between 7 and 180),
  -- The least time between two redemptions at this business: one coupon a visit.
  wait_hours smallint not null default 20 check (wait_hours between 0 and 168),
  -- Pass-on coupons each first visit gives.
  pass_ons smallint not null default 1 check (pass_ons between 0 and 3),
  updated_at timestamptz not null default now()
);
alter table public.ladders enable row level security;

create table public.ladder_steps (
  business_id uuid not null references public.ladders (business_id) on delete cascade,
  step smallint not null check (step between 1 and 4),
  title text not null check (char_length(title) between 1 and 70),
  savings text not null check (char_length(savings) between 1 and 80),
  terms text not null default '' check (char_length(terms) <= 300),
  value_cents integer check (value_cents between 0 and 100000),
  look text not null default 'gift' references public.library_objects (id),
  primary key (business_id, step)
);
alter table public.ladder_steps enable row level security;

-- Each player's visits to each business: every redemption there is one.
create table public.regulars (
  business_id uuid not null references public.profiles (id) on delete cascade,
  player_id uuid not null references public.profiles (id) on delete cascade,
  visits integer not null default 0,
  first_at timestamptz not null default now(),
  last_at timestamptz not null default now(),
  referred_by uuid references public.profiles (id) on delete set null,
  primary key (business_id, player_id)
);
create index regulars_player_idx on public.regulars (player_id);
alter table public.regulars enable row level security;

-- Who brought whom: a pass-on coupon given, and when the friend redeemed it.
create table public.referrals (
  id bigint generated always as identity primary key,
  business_id uuid not null references public.profiles (id) on delete cascade,
  from_id uuid references public.profiles (id) on delete set null,
  to_id uuid references public.profiles (id) on delete set null,
  item_id uuid unique references public.inventory (id) on delete set null,
  given_at timestamptz not null default now(),
  redeemed_at timestamptz
);
create index referrals_business_idx on public.referrals (business_id, given_at desc);
create index referrals_from_idx on public.referrals (from_id);
create index referrals_to_idx on public.referrals (to_id);
alter table public.referrals enable row level security;

-- Each return visit, and each friend's first visit, for billing.
create table public.billing_events (
  id bigint generated always as identity primary key,
  business_id uuid not null references public.profiles (id) on delete cascade,
  redemption_id bigint,
  kind text not null check (kind in ('return', 'referred_first')),
  at timestamptz not null default now(),
  sent_at timestamptz,
  stripe_event text
);
create index billing_events_business_idx on public.billing_events (business_id, at);
create index billing_events_unsent_idx on public.billing_events (at) where sent_at is null;
alter table public.billing_events enable row level security;

alter table public.billing_events
  add constraint billing_events_redemption_fkey foreign key (redemption_id) references public.redemptions (id) on delete set null;

do $$
declare r record;
begin
  for r in select conname from pg_constraint
           where conrelid = 'public.inventory'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%source%'
  loop
    execute format('alter table public.inventory drop constraint %I', r.conname);
  end loop;
end $$;
alter table public.inventory add constraint inventory_source_check
  check (source in ('capture', 'trade', 'pick_up', 'reward', 'ladder', 'pass_on'));

-- The visits so far, from the redemptions already confirmed.
insert into public.regulars (business_id, player_id, visits, first_at, last_at)
select r.business_id, r.player_id, count(*), min(r.confirmed_at), max(r.confirmed_at)
from public.redemptions r
where r.confirmed_at is not null
group by r.business_id, r.player_id
on conflict do nothing;
update public.redemptions r set visit_no = n.visit_no
from (select x.id, row_number() over (partition by x.business_id, x.player_id order by x.confirmed_at, x.id) as visit_no
      from public.redemptions x where x.confirmed_at is not null) n
where r.id = n.id;

/** A ladder coupon as it goes in the bag: shaped like a drop's snapshot, with its step. */
create or replace function private.ladder_snapshot(p_business uuid, p_step smallint, p_valid_days integer, p_pass_on boolean)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'id', null,
    'type', 'offer',
    'title', s.title,
    'description', case when p_pass_on then 'For a friend''s first visit.' else '' end,
    'objectId', s.look,
    'asset', null,
    'found', null,
    'trail', null,
    'collectible', null,
    'timing', jsonb_build_object('kind', 'always'),
    'timeZone', coalesce((select d.time_zone from public.drops d where d.owner_id = p_business
                          group by d.time_zone order by count(*) desc limit 1), 'America/Chicago'),
    'createdAt', now(),
    'placement', (select jsonb_build_object('lat', c.lat, 'lng', c.lng, 'height', 0, 'size', 2, 'turn', 0)
                  from public.counters c where c.business_id = p_business and c.retired_at is null
                  order by c.created_at limit 1),
    'owner', jsonb_build_object('kind', p.kind, 'name', coalesce(p.display_name, 'A business'), 'verified', false),
    'offer', jsonb_build_object(
      'kind', 'deal', 'savings', s.savings, 'terms', s.terms, 'rarity', 'common', 'category', null,
      'inQuests', false, 'quantity', null, 'remaining', null, 'tradeable', false, 'perPersonLimit', 1,
      'valueCents', s.value_cents, 'valueSince', now(), 'valueNowCents', s.value_cents,
      'decayPercent', 0, 'decayDays', 7),
    'ladder', jsonb_build_object('step', p_step, 'of', 4, 'business', coalesce(p.display_name, 'the business'),
                                 'passOn', p_pass_on),
    'validUntil', now() + make_interval(days => p_valid_days))
  from public.ladder_steps s
  join public.profiles p on p.id = s.business_id
  where s.business_id = p_business and s.step = p_step;
$$;

/** Gives a player a ladder or pass-on coupon. It doesn't need a free space: it was earned. */
create or replace function private.grant_coupon(p_player uuid, p_business uuid, p_step smallint, p_source text,
                                                p_valid_days integer)
returns public.inventory
language plpgsql security definer set search_path = ''
as $$
declare
  v_snapshot jsonb := private.ladder_snapshot(p_business, p_step, p_valid_days, p_source = 'pass_on');
  v_item public.inventory;
begin
  if v_snapshot is null then
    return null;
  end if;
  perform set_config('hololoco.bagcheck', 'off', true);
  insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
  values (p_player, null, p_business, 'offer', 'common', false, v_snapshot, p_source, p_player)
  returning * into v_item;
  perform set_config('hololoco.bagcheck', '', true);
  return v_item;
end;
$$;

/** Why this coupon can't be redeemed now (an error code), or null when it can. */
create or replace function private.redeem_problem(p_item public.inventory)
returns text
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_regular public.regulars;
  v_ladder public.ladders;
begin
  if p_item.kind <> 'offer' then
    return 'not_an_offer';
  end if;
  if p_item.business_id is null then
    return 'offer_gone';
  end if;
  if p_item.business_id = p_item.owner_id then
    return 'own_offer';
  end if;
  if (p_item.snapshot ->> 'validUntil') is not null and (p_item.snapshot ->> 'validUntil')::timestamptz < now() then
    return 'coupon_expired';
  end if;
  select * into v_regular from public.regulars g where g.business_id = p_item.business_id and g.player_id = p_item.owner_id;
  if p_item.source = 'pass_on' then
    -- For a friend: not the one who earned it, and only someone who has never been.
    if p_item.captured_by = p_item.owner_id then
      return 'pass_on_for_friend';
    end if;
    if coalesce(v_regular.visits, 0) > 0 then
      return 'not_first_visit';
    end if;
  end if;
  select * into v_ladder from public.ladders l where l.business_id = p_item.business_id and l.active;
  if v_ladder.business_id is not null and v_regular.last_at > now() - make_interval(hours => v_ladder.wait_hours) then
    return 'too_soon';
  end if;
  if (select count(*) from public.redemptions r
      where r.player_id = p_item.owner_id and r.confirmed_at > now() - interval '1 day') >= 20 then
    return 'limit_redemptions';
  end if;
  return null;
end;
$$;

/**
 * Redeems a held coupon (its redemption row already made): counts the visit, records who
 * brought them, gives the next ladder coupon and the pass-ons, and logs it for billing.
 */
create or replace function private.redeem_item(p_item public.inventory, p_redemption bigint)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_item public.inventory;
  v_worth integer := public.item_value_now(p_item.snapshot);
  v_referrer uuid;
  v_visit integer;
  v_ladder public.ladders;
  v_next public.inventory;
  v_pass public.inventory;
  v_passes jsonb := '[]'::jsonb;
begin
  update public.inventory i set status = 'redeemed', redeemed_at = now(), for_trade = false, updated_at = now()
  where i.id = p_item.id and i.status = 'held'
  returning * into v_item;
  if v_item.id is null then
    raise exception 'item_not_available' using errcode = 'P0001';
  end if;

  if v_item.drop_id is not null then
    perform set_config('hololoco.system', 'on', true);
    update public.offers o set redeemed = o.redeemed + 1 where o.drop_id = v_item.drop_id;
    perform set_config('hololoco.system', '', true);
  end if;

  if v_item.source = 'pass_on' then
    update public.referrals f set redeemed_at = now(), to_id = v_item.owner_id
    where f.item_id = v_item.id and f.redeemed_at is null
    returning f.from_id into v_referrer;
  end if;

  insert into public.regulars as g (business_id, player_id, visits, referred_by)
  values (v_item.business_id, v_item.owner_id, 1, v_referrer)
  on conflict (business_id, player_id) do update set visits = g.visits + 1, last_at = now()
  returning g.visits into v_visit;
  update public.redemptions r set visit_no = v_visit where r.id = p_redemption;

  select * into v_ladder from public.ladders l where l.business_id = v_item.business_id and l.active;
  if v_ladder.business_id is not null then
    if v_visit between 1 and 3 then
      v_next := private.grant_coupon(v_item.owner_id, v_item.business_id, (v_visit + 1)::smallint, 'ladder', v_ladder.valid_days);
    end if;
    if v_visit = 1 then
      for k in 1 .. v_ladder.pass_ons loop
        v_pass := private.grant_coupon(v_item.owner_id, v_item.business_id, 1::smallint, 'pass_on', v_ladder.valid_days);
        if v_pass.id is not null then
          v_passes := v_passes || public.item_to_json(v_pass);
        end if;
      end loop;
    end if;
  end if;

  if v_visit >= 2 then
    insert into public.billing_events (business_id, redemption_id, kind) values (v_item.business_id, p_redemption, 'return');
  elsif v_referrer is not null then
    insert into public.billing_events (business_id, redemption_id, kind) values (v_item.business_id, p_redemption, 'referred_first');
  end if;

  return jsonb_build_object(
    'visit', v_visit,
    'valueNowCents', v_worth,
    'next', case when v_next.id is not null then public.item_to_json(v_next) end,
    'passOns', v_passes,
    'referredBy', (select coalesce(p.handle, p.display_name) from public.profiles p where p.id = v_referrer));
end;
$$;

create or replace function public.start_redemption(item_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_item public.inventory := private.my_item(start_redemption.item_id);
  v_problem text := private.redeem_problem(v_item);
  v_code text;
  v_bytes bytea;
  v_row public.redemptions;
begin
  if v_problem is not null then
    raise exception '%', v_problem using errcode = 'P0001';
  end if;

  select * into v_row from public.redemptions r
  where r.item_id = v_item.id and r.player_id = v_item.owner_id and r.confirmed_at is null and r.expires_at > now()
  order by r.id desc limit 1;

  if v_row.id is null then
    delete from public.redemptions r
    where r.business_id = v_item.business_id and r.confirmed_at is null and r.expires_at <= now();
    loop
      v_bytes := decode(replace(gen_random_uuid()::text, '-', ''), 'hex');
      v_code := lpad(((get_byte(v_bytes, 0) * 65536 + get_byte(v_bytes, 1) * 256 + get_byte(v_bytes, 2)) % 1000000)::text, 6, '0');
      exit when not exists (select 1 from public.redemptions r
                            where r.business_id = v_item.business_id and r.code = v_code and r.confirmed_at is null);
    end loop;
    insert into public.redemptions (item_id, player_id, business_id, code, expires_at)
    values (v_item.id, v_item.owner_id, v_item.business_id, v_code, now() + interval '10 minutes')
    returning * into v_row;
  end if;

  return jsonb_build_object(
    'code', v_row.code,
    'expiresAt', v_row.expires_at,
    'item', public.item_to_json(v_item),
    'business', (select coalesce(p.display_name, 'the business') from public.profiles p where p.id = v_item.business_id));
end;
$$;

create or replace function public.confirm_redemption(code text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_code text := regexp_replace(coalesce(confirm_redemption.code, ''), '[^0-9]', '', 'g');
  v_row public.redemptions;
  v_item public.inventory;
  v_problem text;
  v_result jsonb;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if v_code !~ '^[0-9]{6}$' then
    raise exception 'bad_code' using errcode = 'P0001';
  end if;
  select * into v_row from public.redemptions r
  where r.business_id = me and r.code = v_code and r.confirmed_at is null and r.expires_at > now()
  for update;
  if v_row.id is null then
    raise exception 'code_not_found' using errcode = 'P0001';
  end if;
  select * into v_item from public.inventory i
  where i.id = v_row.item_id and i.owner_id = v_row.player_id and i.status = 'held'
  for update;
  if v_item.id is null then
    raise exception 'code_not_found' using errcode = 'P0001';
  end if;
  v_problem := private.redeem_problem(v_item);
  if v_problem is not null then
    raise exception '%', v_problem using errcode = 'P0001';
  end if;
  update public.redemptions r set confirmed_at = now() where r.id = v_row.id;
  v_result := private.redeem_item(v_item, v_row.id);

  return jsonb_build_object(
    'title', v_item.snapshot ->> 'title',
    'savings', v_item.snapshot -> 'offer' ->> 'savings',
    'terms', v_item.snapshot -> 'offer' ->> 'terms',
    'valueNowCents', v_result -> 'valueNowCents',
    'visit', v_result -> 'visit',
    'referredBy', v_result -> 'referredBy',
    'player', (select coalesce(p.handle, p.display_name, 'A player') from public.profiles p where p.id = v_row.player_id),
    'at', now());
end;
$$;

-- Redeeming by scanning the counter's QR code: the player must be standing near it.
create or replace function public.redeem_at_counter(item_id uuid, counter_code text, lat double precision,
                                                    lng double precision, accuracy_m real default 10,
                                                    mock boolean default false)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_item public.inventory;
  v_counter public.counters;
  v_problem text;
  v_row public.redemptions;
  v_result jsonb;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  v_item := private.my_item(redeem_at_counter.item_id);
  select * into v_counter from public.counters c
  where c.id = private.counter_code(redeem_at_counter.counter_code) and c.retired_at is null;
  if v_counter.id is null then
    raise exception 'counter_unknown' using errcode = 'P0001';
  end if;
  if v_counter.business_id is distinct from v_item.business_id then
    raise exception 'wrong_counter' using errcode = 'P0001';
  end if;
  if redeem_at_counter.lat is null or redeem_at_counter.lng is null
     or redeem_at_counter.lat not between -85 and 85 or redeem_at_counter.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(redeem_at_counter.mock, false) and not private.testing(me) then
    raise exception 'mock_location' using errcode = 'P0001';
  end if;
  if coalesce(redeem_at_counter.accuracy_m, 1000) > 100 then
    raise exception 'location_unclear' using errcode = 'P0001';
  end if;
  if extensions.st_distance(private.point(v_counter.lat, v_counter.lng), private.point(redeem_at_counter.lat, redeem_at_counter.lng))
     > 150 + least(greatest(coalesce(redeem_at_counter.accuracy_m, 0), 0), 50) then
    raise exception 'too_far_from_counter' using errcode = 'P0001';
  end if;
  v_problem := private.redeem_problem(v_item);
  if v_problem is not null then
    raise exception '%', v_problem using errcode = 'P0001';
  end if;

  delete from public.redemptions r where r.item_id = v_item.id and r.confirmed_at is null;
  insert into public.redemptions (item_id, player_id, business_id, code, method, counter_id, expires_at, confirmed_at)
  values (v_item.id, me, v_item.business_id, null, 'scan', v_counter.id, now(), now())
  returning * into v_row;
  v_result := private.redeem_item(v_item, v_row.id);

  return v_result || jsonb_build_object(
    'title', v_item.snapshot ->> 'title',
    'savings', v_item.snapshot -> 'offer' ->> 'savings',
    'terms', v_item.snapshot -> 'offer' ->> 'terms',
    'business', (select coalesce(p.display_name, 'the business') from public.profiles p where p.id = v_item.business_id),
    'counter', v_counter.name,
    -- A short number staff can match on their screen at hololoco.com/business.
    'check', lpad((v_row.id % 1000)::text, 3, '0'),
    'at', now());
end;
$$;
revoke execute on function public.redeem_at_counter(uuid, text, double precision, double precision, real, boolean) from public, anon;
grant execute on function public.redeem_at_counter(uuid, text, double precision, double precision, real, boolean) to authenticated;

create or replace function public.recent_redemptions()
returns setof jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'at', r.confirmed_at,
    'title', i.snapshot ->> 'title',
    'savings', i.snapshot -> 'offer' ->> 'savings',
    'player', coalesce(p.handle, p.display_name, 'A player'),
    'method', r.method,
    'counter', (select c.name from public.counters c where c.id = r.counter_id),
    'check', case when r.method = 'scan' then lpad((r.id % 1000)::text, 3, '0') end,
    'visit', r.visit_no,
    'passOn', i.source = 'pass_on')
  from public.redemptions r
  join public.inventory i on i.id = r.item_id
  left join public.profiles p on p.id = r.player_id
  where r.business_id = (select auth.uid()) and r.confirmed_at > now() - interval '30 days'
  order by r.confirmed_at desc
  limit 100;
$$;

create or replace function public.item_to_json(i public.inventory)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'id', i.id,
    'kind', i.kind,
    'rarity', i.rarity,
    'title', i.snapshot ->> 'title',
    'status', i.status,
    'source', i.source,
    'tradeable', i.tradeable,
    'forTrade', i.for_trade,
    'dropId', i.drop_id,
    'shelf', private.shelf_of(i.kind, i.snapshot),
    'copy', i.copy_no,
    'copies', (select c.copies from private.drop_copies c where c.drop_id = i.drop_id),
    'drop', i.snapshot,
    'valueNowCents', case when i.status = 'held' or i.status = 'dropped' then public.item_value_now(i.snapshot) end,
    'at', i.created_at,
    'redeemedAt', i.redeemed_at,
    'validUntil', i.snapshot -> 'validUntil',
    'ladder', i.snapshot -> 'ladder',
    -- A pass-on you earned is for giving to a friend; one a friend gave you is yours to use.
    'passOn', case when i.source = 'pass_on' then
                case when i.captured_by = i.owner_id then 'give' else 'use' end end,
    'redemption', (select jsonb_build_object('code', r.code, 'expiresAt', r.expires_at)
                   from public.redemptions r
                   where r.item_id = i.id and r.player_id = i.owner_id and r.confirmed_at is null and r.expires_at > now()
                   order by r.id desc limit 1),
    -- Where it can be redeemed by scanning: the business's counters (the button needs you near one).
    'counters', case when i.kind = 'offer' and i.status = 'held' then
                  (select jsonb_agg(jsonb_build_object('lat', c.lat, 'lng', c.lng, 'name', c.name) order by c.created_at)
                   from public.counters c where c.business_id = i.business_id and c.retired_at is null) end,
    'onMap', (select jsonb_build_object('lat', l.lat, 'lng', l.lng, 'expiresAt', l.expires_at)
              from public.loose_items l where l.item_id = i.id));
$$;

-- Giving: a pass-on goes only to a friend who has never redeemed there, once.
create or replace function public.send_note(to_id uuid, body text default '', item_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_body text := btrim(coalesce(send_note.body, ''));
  v_item public.inventory;
  v_item_json jsonb;
  v_note public.notes;
  v_pass_on boolean := false;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if not private.are_friends(me, send_note.to_id) then
    raise exception 'not_friends' using errcode = 'P0001';
  end if;
  if v_body = '' and send_note.item_id is null then
    raise exception 'empty_note' using errcode = 'P0001';
  end if;
  if char_length(v_body) > 500 then
    raise exception 'note_too_long' using errcode = 'P0001';
  end if;
  if v_body ~* '(https?://|www\.)' then
    raise exception 'note_links' using errcode = 'P0001';
  end if;
  if (select count(*) from public.notes n where n.from_id = me and n.created_at > now() - interval '1 day') >= 200 then
    raise exception 'limit_notes' using errcode = 'P0001';
  end if;

  if send_note.item_id is not null then
    v_item := private.my_item(send_note.item_id);
    v_pass_on := v_item.source = 'pass_on';
    if v_pass_on then
      -- Passed on once, by the one who earned it, to someone who's never been.
      if v_item.captured_by is distinct from me then
        raise exception 'not_tradeable' using errcode = 'P0001';
      end if;
      if exists (select 1 from public.regulars g
                 where g.business_id = v_item.business_id and g.player_id = send_note.to_id and g.visits > 0) then
        raise exception 'already_a_customer' using errcode = 'P0001';
      end if;
      if exists (select 1 from public.inventory i
                 where i.owner_id = send_note.to_id and i.business_id = v_item.business_id
                   and i.source = 'pass_on' and i.status = 'held') then
        raise exception 'already_has_pass_on' using errcode = 'P0001';
      end if;
    elsif not v_item.tradeable then
      raise exception 'not_tradeable' using errcode = 'P0001';
    end if;
    -- Into their bag: a full bag (or full events) stops it here.
    begin
      update public.inventory i set owner_id = send_note.to_id, for_trade = false, updated_at = now()
      where i.id = v_item.id
      returning * into v_item;
    exception when raise_exception then
      if sqlerrm = 'bag_full' then
        raise exception 'their_bag_full' using errcode = 'P0001';
      elsif sqlerrm = 'events_full' then
        raise exception 'their_events_full' using errcode = 'P0001';
      end if;
      raise;
    end;
    delete from public.redemptions r where r.item_id = v_item.id and r.confirmed_at is null;
    if v_pass_on then
      insert into public.referrals (business_id, from_id, to_id, item_id)
      values (v_item.business_id, me, send_note.to_id, v_item.id);
    end if;
    v_item_json := public.item_to_json(v_item);
  end if;

  insert into public.notes (from_id, to_id, body, item, item_id)
  values (me, send_note.to_id, v_body, v_item_json, v_item.id)
  returning * into v_note;
  return private.note_json(v_note, me);
end;
$$;

-- The business's ladder, to edit on hololoco.com/business.
create or replace function public.my_ladder()
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'active', coalesce(l.active, false),
    'validDays', coalesce(l.valid_days, 30),
    'waitHours', coalesce(l.wait_hours, 20),
    'passOns', coalesce(l.pass_ons, 1),
    'steps', coalesce((select jsonb_agg(jsonb_build_object('step', s.step, 'title', s.title, 'savings', s.savings,
                                                           'terms', s.terms, 'valueCents', s.value_cents, 'look', s.look)
                                        order by s.step)
                       from public.ladder_steps s where s.business_id = (select auth.uid())), '[]'::jsonb))
  from (select 1) one
  left join public.ladders l on l.business_id = (select auth.uid());
$$;
revoke execute on function public.my_ladder() from public, anon;
grant execute on function public.my_ladder() to authenticated;

-- Saves the ladder: all four steps, and whether it's on.
create or replace function public.save_ladder(payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_step jsonb;
  v_n smallint;
  v_seen smallint[] := '{}';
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
  if jsonb_typeof(payload -> 'steps') <> 'array' or jsonb_array_length(payload -> 'steps') <> 4 then
    raise exception 'ladder_needs_four' using errcode = 'P0001';
  end if;

  insert into public.ladders as l (business_id, active, valid_days, wait_hours, pass_ons, updated_at)
  values (me, coalesce((payload ->> 'active')::boolean, false),
          coalesce((payload ->> 'validDays')::smallint, 30), coalesce((payload ->> 'waitHours')::smallint, 20),
          coalesce((payload ->> 'passOns')::smallint, 1), now())
  on conflict (business_id) do update set active = excluded.active, valid_days = excluded.valid_days,
    wait_hours = excluded.wait_hours, pass_ons = excluded.pass_ons, updated_at = now();

  for v_step in select * from jsonb_array_elements(payload -> 'steps') loop
    v_n := (v_step ->> 'step')::smallint;
    if v_n is null or v_n not between 1 and 4 or v_n = any (v_seen) then
      raise exception 'ladder_needs_four' using errcode = 'P0001';
    end if;
    v_seen := v_seen || v_n;
    if btrim(coalesce(v_step ->> 'title', '')) = '' or btrim(coalesce(v_step ->> 'savings', '')) = '' then
      raise exception 'ladder_step_empty' using errcode = 'P0001';
    end if;
    if v_step ->> 'title' ~* '(https?://|www\.)' or v_step ->> 'savings' ~* '(https?://|www\.)'
       or coalesce(v_step ->> 'terms', '') ~* '(https?://|www\.)' then
      raise exception 'no_links' using errcode = 'P0001';
    end if;
    insert into public.ladder_steps as s (business_id, step, title, savings, terms, value_cents, look)
    values (me, v_n, btrim(v_step ->> 'title'), btrim(v_step ->> 'savings'), btrim(coalesce(v_step ->> 'terms', '')),
            (v_step ->> 'valueCents')::integer, coalesce(nullif(v_step ->> 'look', ''), 'gift'))
    on conflict (business_id, step) do update set title = excluded.title, savings = excluded.savings,
      terms = excluded.terms, value_cents = excluded.value_cents, look = excluded.look;
  end loop;
  return public.my_ladder();
end;
$$;
revoke execute on function public.save_ladder(jsonb) from public, anon;
grant execute on function public.save_ladder(jsonb) to authenticated;

-- ===== The counter's page and the weekly count ==============================

-- What the website shows when someone scans a counter card with their camera.
create or replace function public.counter_page(code text)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'code', c.id,
    'counter', c.name,
    'business', coalesce(p.display_name, 'A Hololoco business'),
    'lat', c.lat,
    'lng', c.lng,
    'firstVisit', (select jsonb_build_object('title', s.title, 'savings', s.savings)
                   from public.ladder_steps s join public.ladders l on l.business_id = s.business_id
                   where s.business_id = c.business_id and s.step = 1 and l.active),
    'offers', coalesce((select jsonb_agg(x.j) from (
                          select jsonb_build_object('id', d.id, 'title', d.title, 'savings', o.savings, 'rarity', o.rarity) as j
                          from public.drops d join public.offers o on o.drop_id = d.id
                          where d.owner_id = c.business_id and public.drop_on_map(d) and not private.drop_hidden(d.id)
                          order by d.created_at desc limit 6) x), '[]'::jsonb))
  from public.counters c
  join public.profiles p on p.id = c.business_id
  where c.id = private.counter_code(counter_page.code) and c.retired_at is null;
$$;
revoke execute on function public.counter_page(text) from public;
grant execute on function public.counter_page(text) to anon, authenticated;

-- Counts a scan of the card (the website) or an install that came from it (the app).
create or replace function public.count_counter_visit(code text, kind text, visitor text)
returns boolean
language plpgsql security definer set search_path = ''
as $$
declare
  v_id text := private.counter_code(count_counter_visit.code);
begin
  if count_counter_visit.kind not in ('scan', 'install')
     or char_length(coalesce(count_counter_visit.visitor, '')) not between 8 and 64 then
    raise exception 'bad_visit' using errcode = 'P0001';
  end if;
  if not exists (select 1 from public.counters c where c.id = v_id and c.retired_at is null) then
    return false;
  end if;
  insert into public.counter_visits (counter_id, kind, visitor) values (v_id, count_counter_visit.kind, count_counter_visit.visitor)
  on conflict do nothing;
  return found;
end;
$$;
revoke execute on function public.count_counter_visit(text, text, text) from public;
grant execute on function public.count_counter_visit(text, text, text) to anon, authenticated;

-- The week's count for the signed-in business: new customers, return visits 2, 3 and 4,
-- friends brought by pass-ons, scans and installs, the longest pass-on chains, and the
-- eight weeks before it. Weeks start on Monday in the business's own time zone.
create or replace function public.business_week(weeks_ago integer default 0)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_counts jsonb;
  v_history jsonb;
  v_chains jsonb;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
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
    'customers', (select count(*) from public.regulars g where g.business_id = me and g.visits > 0),
    'regulars', (select count(*) from public.regulars g where g.business_id = me and g.visits >= 4),
    'chains', coalesce(v_chains, '[]'::jsonb),
    'history', coalesce(v_history, '[]'::jsonb));
end;
$$;
revoke execute on function public.business_week(integer) from public, anon;
grant execute on function public.business_week(integer) to authenticated;

revoke execute on function private.offer_class_open(text) from public, anon, authenticated;
revoke execute on function private.new_counter_code() from public, anon, authenticated;
revoke execute on function private.counter_code(text) from public, anon, authenticated;
revoke execute on function private.ladder_snapshot(uuid, smallint, integer, boolean) from public, anon, authenticated;
revoke execute on function private.grant_coupon(uuid, uuid, smallint, text, integer) from public, anon, authenticated;
revoke execute on function private.redeem_problem(public.inventory) from public, anon, authenticated;
revoke execute on function private.redeem_item(public.inventory, bigint) from public, anon, authenticated;
