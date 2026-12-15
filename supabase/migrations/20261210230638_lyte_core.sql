-- HOLOLOCO Lyte: the thin loyalty loop. Everything here is new and named lyte_*, so the
-- full app and website (branch main) keep working on the same database.
--
--   Save        lyte_save / lyte_unsave / lyte_saved: any offer on the map, no distance,
--               no bag limit (source 'save'). Counts as holding it, like a capture.
--   Redeem      lyte_redeem: from a saved deal or straight from a pin, at a counter, by
--               scanning its card or typing the card's 6-digit backup code; 150 m.
--               Failures come back as { ok: false, error } so they can be counted, and
--               rapid retries are refused (slow_down).
--   Share       lyte_share / lyte_open_share: a short link to a pin. When the friend's
--               first redemption at that business came through the link, the sharer
--               gets the business's thank-you coupon (if it has one turned on).
--   Blasts      lyte_send_blast: a business sends a short-lived deal (24/48/72 h, value
--               stepping down each day) to people who redeemed or saved there; one every
--               3 days. Its numbers are in lyte_business_stats.
--   Gift        lyte_gift: the nearest welcome deal, for a new player's first pin.
--   Ladder      lyte_ladder: where you are on a business's ladder and the next reward.
--   Numbers     lyte_business_stats: new vs returning, per offer, a daily timeline,
--               blasts and shares.

-- ---------------------------------------------------------------- columns

alter table public.inventory drop constraint inventory_source_check;
alter table public.inventory add constraint inventory_source_check check (source = any (array[
  'capture', 'trade', 'pick_up', 'reward', 'ladder', 'pass_on', 'renew', 'daily', 'streak',
  'level', 'quest', 'visit', 'save', 'thanks', 'blast']));

-- The 6-digit number printed under a counter card's QR code, for when the camera can't scan it.
create or replace function private.new_backup_code()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_code text;
begin
  loop
    v_code := lpad((floor(random() * 1000000))::integer::text, 6, '0');
    exit when not exists (select 1 from public.counters c where c.backup_code = v_code);
  end loop;
  return v_code;
end;
$$;

alter table public.counters add column backup_code text;
update public.counters set backup_code = private.new_backup_code() where backup_code is null;
alter table public.counters alter column backup_code set default private.new_backup_code();
alter table public.counters alter column backup_code set not null;
alter table public.counters add constraint counters_backup_code_check check (backup_code ~ '^[0-9]{6}$');
create unique index counters_backup_code_key on public.counters (backup_code);

-- What a redemption came from.
alter table public.redemptions add column drop_id text references public.drops(id) on delete set null;
alter table public.redemptions add column within_radius boolean;
alter table public.redemptions add column share_code text;
alter table public.redemptions add column blast_id bigint;
alter table public.redemptions add column first_visit boolean generated always as (visit_no = 1) stored;

-- A business's thank-you coupon for someone who sent a friend.
alter table public.ladders add column thanks_on boolean not null default false;
alter table public.ladders add column thanks_title text check (char_length(thanks_title) <= 80);
alter table public.ladders add column thanks_savings text check (char_length(thanks_savings) <= 80);
alter table public.ladders add column thanks_terms text check (char_length(thanks_terms) <= 300);
alter table public.ladders add column thanks_value_cents integer check (thanks_value_cents >= 0);

-- ---------------------------------------------------------------- tables

create table public.share_links (
  code text primary key check (code ~ '^[a-z2-9]{8}$'),
  from_id uuid not null references public.profiles(id) on delete cascade,
  drop_id text not null references public.drops(id) on delete cascade,
  opens integer not null default 0,
  created_at timestamptz not null default now(),
  unique (from_id, drop_id)
);
alter table public.share_links enable row level security;

-- One thank-you per friend per business.
create table public.share_credits (
  to_id uuid not null references public.profiles(id) on delete cascade,
  business_id uuid not null references public.profiles(id) on delete cascade,
  from_id uuid not null references public.profiles(id) on delete cascade,
  code text references public.share_links(code) on delete set null,
  redemption_id bigint references public.redemptions(id) on delete set null,
  item_id uuid references public.inventory(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (to_id, business_id)
);
alter table public.share_credits enable row level security;

create table public.blasts (
  id bigint generated always as identity primary key,
  business_id uuid not null references public.profiles(id) on delete cascade,
  title text not null check (char_length(title) between 1 and 80),
  savings text not null check (char_length(savings) between 1 and 80),
  terms text not null default '' check (char_length(terms) <= 300),
  value_cents integer check (value_cents >= 0),
  hours smallint not null check (hours in (24, 48, 72)),
  audience text not null check (audience in ('redeemed', 'saved')),
  sent integer not null default 0,
  created_at timestamptz not null default now(),
  ends_at timestamptz not null
);
create index blasts_business on public.blasts (business_id, created_at desc);
alter table public.blasts enable row level security;

-- Every redeem attempt, for slowing down rapid retries (and guessing backup codes).
create table private.redeem_attempts (
  id bigint generated always as identity primary key,
  player_id uuid not null,
  at timestamptz not null default now(),
  ok boolean not null,
  error text
);
create index redeem_attempts_player on private.redeem_attempts (player_id, at desc);

-- ---------------------------------------------------------------- saved counts as holding

-- A saved welcome deal is held, like a captured one: the business's welcome pins leave the map.
create or replace function private.welcome_taken(p_business uuid, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user is not null and p_user <> p_business and (
    -- Been there: a welcome deal is for a first visit.
    exists (select 1 from public.regulars g where g.business_id = p_business and g.player_id = p_user)
    -- Has its welcome deal (captured or saved), or used it.
    or exists (select 1 from public.inventory i join public.offers o on o.drop_id = i.drop_id
               where i.business_id = p_business and i.captured_by = p_user and i.source in ('capture', 'save')
                 and i.status <> 'discarded' and o.welcome)
    -- Holds a friend's pass-on for it: that's their first-visit coupon.
    or exists (select 1 from public.referrals r join public.inventory i on i.id = r.item_id
               where r.business_id = p_business and r.to_id = p_user and i.owner_id = p_user and i.status = 'held'));
$$;

create or replace function private.pins_claimed(p_drop text, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user is not null and exists (
    select 1 from public.offers o
    where o.drop_id = p_drop and o.pin_group is not null
      and (select count(*) from public.inventory i join public.offers g on g.drop_id = i.drop_id
           where g.pin_group = o.pin_group and i.drop_id <> p_drop and i.captured_by = p_user
             and i.source in ('capture', 'save') and i.status <> 'discarded') >= o.per_person);
$$;

-- ---------------------------------------------------------------- helpers

-- A coupon's snapshot from a business's own words (thank-you coupons and blasts), shaped
-- like a ladder coupon's.
create or replace function private.lyte_snapshot(
  p_business uuid, p_title text, p_savings text, p_terms text, p_value_cents integer,
  p_until timestamptz, p_decay_percent integer, p_decay_days integer, p_description text, p_extra jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', null,
    'type', 'offer',
    'title', p_title,
    'description', coalesce(p_description, ''),
    'objectId', null,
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
      'kind', 'deal', 'savings', p_savings, 'terms', coalesce(p_terms, ''), 'rarity', 'common', 'category', null,
      'inQuests', false, 'quantity', null, 'remaining', null, 'tradeable', false, 'perPersonLimit', 1,
      'valueCents', p_value_cents, 'valueSince', now(), 'valueNowCents', p_value_cents,
      'decayPercent', coalesce(p_decay_percent, 0), 'decayDays', coalesce(p_decay_days, 7)),
    'validUntil', p_until) || coalesce(p_extra, '{}'::jsonb)
  from public.profiles p where p.id = p_business;
$$;

-- Where a player stands on a business's ladder: visits so far, and the next reward.
create or replace function public.lyte_ladder(business_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select case when l.business_id is null then null else jsonb_build_object(
    'business', coalesce(p.display_name, 'the business'),
    'visits', coalesce(g.visits, 0),
    'steps', (select count(*) from public.ladder_steps s where s.business_id = l.business_id),
    'level', least(coalesce(g.visits, 0), (select count(*) from public.ladder_steps s where s.business_id = l.business_id)),
    'next', (select jsonb_build_object('step', s.step, 'title', s.title, 'savings', s.savings)
             from public.ladder_steps s
             where s.business_id = l.business_id
               and s.step = case when coalesce(g.visits, 0) + 1 <= (select max(x.step) from public.ladder_steps x where x.business_id = l.business_id)
                                 then coalesce(g.visits, 0) + 1
                                 when l.repeat_last then (select max(x.step) from public.ladder_steps x where x.business_id = l.business_id) end))
  end
  from public.ladders l
  join public.profiles p on p.id = l.business_id
  left join public.regulars g on g.business_id = l.business_id and g.player_id = (select auth.uid())
  where l.business_id = lyte_ladder.business_id and l.active;
$$;

-- Saves an offer for a player: no distance and no bag limit, but the offer's own rules
-- (live, welcome once, per-person limit, stock) still hold. Raises on a problem.
create or replace function private.lyte_take(p_player uuid, p_drop text, p_share text)
returns public.inventory
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_drop public.drops;
  v_offer public.offers;
  v_kept integer;
  v_item public.inventory;
  v_share text;
begin
  select * into v_drop from public.drops d where d.id = p_drop;
  if v_drop.id is null or v_drop.type <> 'offer' or not private.drop_live_for(v_drop, p_player) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;
  if v_drop.owner_id = p_player then
    raise exception 'own_drop' using errcode = 'P0001';
  end if;
  select * into v_offer from public.offers o where o.drop_id = v_drop.id;
  if v_offer.welcome and private.welcome_taken(v_drop.owner_id, p_player) then
    raise exception 'welcome_taken' using errcode = 'P0001';
  end if;
  if private.pins_claimed(v_drop.id, p_player) then
    raise exception 'already_saved' using errcode = 'P0001';
  end if;
  if not private.drop_shown_base(v_drop.id, p_player) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;

  select count(*) into v_kept
  from public.inventory i
  where i.captured_by = p_player and i.source in ('capture', 'save') and i.status <> 'discarded'
    and (i.drop_id = v_drop.id
         or (coalesce(v_offer.welcome, false) and i.business_id = v_drop.owner_id
             and exists (select 1 from public.offers w where w.drop_id = i.drop_id and w.welcome))
         or (v_offer.pin_group is not null
             and exists (select 1 from public.offers g where g.drop_id = i.drop_id and g.pin_group = v_offer.pin_group)));
  if v_kept >= coalesce(v_offer.per_person, 1) then
    raise exception 'already_saved' using errcode = 'P0001';
  end if;
  if (select count(*) from public.inventory i
      where i.captured_by = p_player and i.source = 'save' and i.created_at > now() - interval '1 day') >= 100 then
    raise exception 'limit_saves' using errcode = 'P0001';
  end if;
  if not private.change_stock(v_drop.id, 1) then
    raise exception 'sold_out' using errcode = 'P0001';
  end if;

  select s.code into v_share from public.share_links s where s.code = lower(btrim(p_share)) and s.from_id <> p_player;
  perform set_config('hololoco.bagcheck', 'off', true);
  insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
  values (p_player, v_drop.id, v_drop.owner_id, 'offer', v_offer.rarity, false,
          private.drop_snapshot(v_drop) || case when v_share is not null then jsonb_build_object('shareCode', v_share) else '{}'::jsonb end,
          'save', p_player)
  returning * into v_item;
  perform set_config('hololoco.bagcheck', '', true);
  return v_item;
end;
$$;

-- ---------------------------------------------------------------- save

create or replace function public.lyte_save(drop_id text, share text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_item public.inventory;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  insert into public.player_stats (user_id) values (me) on conflict (user_id) do nothing;
  perform 1 from public.player_stats s where s.user_id = me for update;
  -- Saved already: say so, and hand it back.
  select * into v_item from public.inventory i
  where i.owner_id = me and i.drop_id = lyte_save.drop_id and i.status = 'held' and i.kind = 'offer'
  order by i.created_at desc limit 1;
  if v_item.id is null then
    v_item := private.lyte_take(me, lyte_save.drop_id, lyte_save.share);
  end if;
  return public.item_to_json(v_item);
end;
$$;

-- Takes a saved deal off the list (it goes back into the offer's stock).
create or replace function public.lyte_unsave(item_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_item public.inventory := private.my_item(lyte_unsave.item_id);
begin
  update public.inventory i set status = 'discarded', for_trade = false, updated_at = now() where i.id = v_item.id;
  if v_item.source = 'save' then
    perform private.change_stock(v_item.drop_id, -1);
  end if;
end;
$$;

-- The saved list: every deal you hold, soonest to expire first, each with its ladder.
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
           'blastEndsAt', i.snapshot -> 'blast' -> 'endsAt')
         order by (i.snapshot ->> 'validUntil') is null, (i.snapshot ->> 'validUntil')::timestamptz, i.created_at desc), '[]'::jsonb)
  from public.inventory i
  where i.owner_id = (select auth.uid()) and i.kind = 'offer' and i.status = 'held'
    and ((i.snapshot ->> 'validUntil') is null or (i.snapshot ->> 'validUntil')::timestamptz > now() - interval '1 day');
$$;

-- ---------------------------------------------------------------- redeem

create or replace function public.lyte_redeem(
  drop_id text default null, item_id uuid default null, counter text default null,
  lat double precision default null, lng double precision default null,
  accuracy_m real default 10, mock boolean default false, share text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_counter public.counters;
  v_method text;
  v_typed text := btrim(coalesce(lyte_redeem.counter, ''));
  v_item public.inventory;
  v_problem text;
  v_row public.redemptions;
  v_result jsonb;
  v_share text;
  v_link public.share_links;
  v_ladder public.ladders;
  v_thanks public.inventory;
  v_error text;
begin
  if me is null then
    return jsonb_build_object('ok', false, 'error', 'sign_in_needed');
  end if;
  if (select count(*) from private.redeem_attempts a
      where a.player_id = me and not a.ok and a.at > now() - interval '2 minutes') >= 5 then
    return jsonb_build_object('ok', false, 'error', 'slow_down');
  end if;

  begin
    -- The counter: its card's link or code (scanned), or the 6 digits under it (typed).
    if v_typed ~ '^[0-9]{6}$' then
      v_method := 'code';
      select * into v_counter from public.counters c where c.backup_code = v_typed and c.retired_at is null;
    else
      v_method := 'scan';
      select * into v_counter from public.counters c
      where c.id = private.counter_code(v_typed) and c.retired_at is null;
    end if;
    if v_counter.id is null then
      raise exception 'counter_unknown' using errcode = 'P0001';
    end if;
    if lyte_redeem.lat is null or lyte_redeem.lng is null
       or lyte_redeem.lat not between -85 and 85 or lyte_redeem.lng not between -180 and 180 then
      raise exception 'bad_location' using errcode = 'P0001';
    end if;
    if coalesce(lyte_redeem.mock, false) and not private.testing(me) then
      raise exception 'mock_location' using errcode = 'P0001';
    end if;
    if coalesce(lyte_redeem.accuracy_m, 1000) > 100 then
      raise exception 'location_unclear' using errcode = 'P0001';
    end if;
    if extensions.st_distance(private.point(v_counter.lat, v_counter.lng), private.point(lyte_redeem.lat, lyte_redeem.lng))
       > 150 + least(greatest(coalesce(lyte_redeem.accuracy_m, 0), 0), 50) then
      raise exception 'too_far_from_counter' using errcode = 'P0001';
    end if;

    -- The deal: one you saved, or straight from its pin (saved and used in one go).
    if lyte_redeem.item_id is not null then
      v_item := private.my_item(lyte_redeem.item_id);
    else
      select * into v_item from public.inventory i
      where i.owner_id = me and i.drop_id = lyte_redeem.drop_id and i.status = 'held' and i.kind = 'offer'
      order by i.created_at limit 1
      for update;
      if v_item.id is null then
        v_item := private.lyte_take(me, lyte_redeem.drop_id, lyte_redeem.share);
      end if;
    end if;
    if v_counter.business_id is distinct from v_item.business_id then
      raise exception 'wrong_counter' using errcode = 'P0001';
    end if;
    v_problem := private.redeem_problem(v_item);
    if v_problem is not null then
      raise exception '%', v_problem using errcode = 'P0001';
    end if;

    select s.* into v_link from public.share_links s
    where s.code = coalesce(v_item.snapshot ->> 'shareCode', lower(btrim(lyte_redeem.share))) and s.from_id <> me;
    v_share := v_link.code;

    delete from public.redemptions r where r.item_id = v_item.id and r.confirmed_at is null;
    insert into public.redemptions (item_id, player_id, business_id, code, method, counter_id, expires_at, confirmed_at,
                                    drop_id, within_radius, share_code, blast_id)
    values (v_item.id, me, v_item.business_id, null, v_method, v_counter.id, now(), now(),
            v_item.drop_id, true, v_share, nullif(v_item.snapshot -> 'blast' ->> 'id', '')::bigint)
    returning * into v_row;
    v_result := private.redeem_item(v_item, v_row.id);

    -- A friend's first visit through a share link: the sharer's thank-you, once.
    if v_share is not null and (v_result ->> 'visit')::integer = 1 then
      select * into v_ladder from public.ladders l where l.business_id = v_item.business_id;
      insert into public.share_credits (to_id, business_id, from_id, code, redemption_id)
      values (me, v_item.business_id, v_link.from_id, v_share, v_row.id)
      on conflict do nothing;
      if found and coalesce(v_ladder.thanks_on, false) and v_ladder.thanks_savings is not null then
        perform set_config('hololoco.bagcheck', 'off', true);
        insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
        values (v_link.from_id, null, v_item.business_id, 'offer', 'common', false,
                private.lyte_snapshot(v_item.business_id, coalesce(v_ladder.thanks_title, 'Thank you'), v_ladder.thanks_savings,
                                      v_ladder.thanks_terms, v_ladder.thanks_value_cents,
                                      now() + make_interval(days => coalesce(v_ladder.valid_days, 30)), 0, 7,
                                      'Thanks for sending a friend.', jsonb_build_object('thanks', true)),
                'thanks', v_link.from_id)
        returning * into v_thanks;
        perform set_config('hololoco.bagcheck', '', true);
        update public.share_credits c set item_id = v_thanks.id where c.to_id = me and c.business_id = v_item.business_id;
      end if;
    end if;

    insert into private.redeem_attempts (player_id, ok) values (me, true);
    return v_result || jsonb_build_object(
      'ok', true,
      'method', v_method,
      'firstVisit', (v_result ->> 'visit')::integer = 1,
      'title', v_item.snapshot ->> 'title',
      'savings', v_item.snapshot -> 'offer' ->> 'savings',
      'terms', v_item.snapshot -> 'offer' ->> 'terms',
      'business', (select coalesce(p.display_name, 'the business') from public.profiles p where p.id = v_item.business_id),
      'counter', v_counter.name,
      'check', lpad((v_row.id % 1000)::text, 3, '0'),
      'ladderNow', public.lyte_ladder(v_item.business_id),
      'at', now());
  exception when sqlstate 'P0001' then
    v_error := sqlerrm;
  end;

  insert into private.redeem_attempts (player_id, ok, error) values (me, false, v_error);
  return jsonb_build_object('ok', false, 'error', v_error);
end;
$$;

-- ---------------------------------------------------------------- share

create or replace function public.lyte_share(drop_id text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_code text;
  v_drop public.drops;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  select * into v_drop from public.drops d where d.id = lyte_share.drop_id;
  if v_drop.id is null or v_drop.type <> 'offer' then
    raise exception 'not_available' using errcode = 'P0001';
  end if;
  select s.code into v_code from public.share_links s where s.from_id = me and s.drop_id = v_drop.id;
  if v_code is null then
    if (select count(*) from public.share_links s where s.from_id = me and s.created_at > now() - interval '1 day') >= 50 then
      raise exception 'limit_shares' using errcode = 'P0001';
    end if;
    loop
      v_code := (select string_agg(substr('abcdefghijkmnpqrstuvwxyz23456789', 1 + floor(random() * 32)::integer, 1), '')
                 from generate_series(1, 8));
      exit when not exists (select 1 from public.share_links s where s.code = v_code);
    end loop;
    insert into public.share_links (code, from_id, drop_id) values (v_code, me, v_drop.id);
  end if;
  return jsonb_build_object('code', v_code, 'dropId', v_drop.id, 'title', v_drop.title,
                            'business', (select coalesce(p.display_name, 'a business') from public.profiles p where p.id = v_drop.owner_id));
end;
$$;

-- Opening a share link (anyone, signed in or not): which pin, and who sent it.
create or replace function public.lyte_open_share(code text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_link public.share_links;
begin
  update public.share_links s set opens = s.opens + 1
  where s.code = lower(btrim(lyte_open_share.code))
    and s.from_id is distinct from (select auth.uid())
  returning * into v_link;
  if v_link.code is null then
    select * into v_link from public.share_links s where s.code = lower(btrim(lyte_open_share.code));
  end if;
  if v_link.code is null then
    return null;
  end if;
  return jsonb_build_object(
    'code', v_link.code,
    'dropId', v_link.drop_id,
    'from', (select coalesce(p.handle, p.display_name, 'A friend') from public.profiles p where p.id = v_link.from_id),
    'drop', public.public_drop(v_link.drop_id));
end;
$$;

-- ---------------------------------------------------------------- gift

-- A new player's first pin: the nearest welcome deal within 3 km that they could save.
create or replace function public.lyte_gift(lat double precision, lng double precision)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('dropId', d.id, 'title', d.title, 'savings', o.savings,
                            'business', coalesce(p.display_name, 'A business'),
                            'distanceM', round(extensions.st_distance(d.geom::extensions.geography, private.point(lyte_gift.lat, lyte_gift.lng))))
  from public.drops d
  join public.offers o on o.drop_id = d.id
  join public.profiles p on p.id = d.owner_id
  where lyte_gift.lat between -85 and 85 and lyte_gift.lng between -180 and 180
    and d.type = 'offer' and o.welcome and not coalesce(o.secret, false)
    and extensions.st_dwithin(d.geom::extensions.geography, private.point(lyte_gift.lat, lyte_gift.lng), 3000)
    and private.drop_live_for(d, (select auth.uid()))
    and private.drop_shown_base(d.id, (select auth.uid()))
    and (o.quantity is null or o.claimed < o.quantity)
  order by extensions.st_distance(d.geom::extensions.geography, private.point(lyte_gift.lat, lyte_gift.lng))
  limit 1;
$$;

-- ---------------------------------------------------------------- blasts

create or replace function public.lyte_send_blast(payload jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_hours smallint := coalesce((payload ->> 'hours')::smallint, 48);
  v_audience text := coalesce(payload ->> 'audience', 'redeemed');
  v_value integer := nullif(payload ->> 'valueCents', '')::integer;
  v_blast public.blasts;
  v_days integer;
  v_sent integer;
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
  if exists (select 1 from public.blasts b where b.business_id = me and b.created_at > now() - interval '3 days')
     and not private.testing(me) then
    raise exception 'blast_too_soon' using errcode = 'P0001';
  end if;
  if v_hours not in (24, 48, 72) or v_audience not in ('redeemed', 'saved') then
    raise exception 'blast_bad' using errcode = 'P0001';
  end if;
  if nullif(btrim(payload ->> 'savings'), '') is null then
    raise exception 'blast_savings' using errcode = 'P0001';
  end if;

  insert into public.blasts (business_id, title, savings, terms, value_cents, hours, audience, ends_at)
  values (me, coalesce(nullif(btrim(payload ->> 'title'), ''), btrim(payload ->> 'savings')), btrim(payload ->> 'savings'),
          coalesce(btrim(payload ->> 'terms'), ''), v_value, v_hours, v_audience, now() + make_interval(hours => v_hours))
  returning * into v_blast;

  -- Only ever down: the value steps down each day and is gone when the window closes.
  v_days := v_hours / 24;
  perform set_config('hololoco.bagcheck', 'off', true);
  insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
  select a.player_id, null, me, 'offer', 'common', false,
         private.lyte_snapshot(me, v_blast.title, v_blast.savings, v_blast.terms, v_blast.value_cents, v_blast.ends_at,
                               case when v_days > 1 and v_blast.value_cents > 0 then 100 / v_days else 0 end, 1,
                               'A deal for the people who come here. It drops in value each day and ends soon.',
                               jsonb_build_object('blast', jsonb_build_object('id', v_blast.id, 'endsAt', v_blast.ends_at))),
         'blast', a.player_id
  from (select g.player_id from public.regulars g where g.business_id = me and g.visits > 0
        union
        select i.captured_by from public.inventory i
        where v_audience = 'saved' and i.business_id = me and i.source in ('capture', 'save') and i.captured_by is not null) a
  where a.player_id <> me;
  get diagnostics v_sent = row_count;
  perform set_config('hololoco.bagcheck', '', true);

  update public.blasts b set sent = v_sent where b.id = v_blast.id;
  return jsonb_build_object('id', v_blast.id, 'sent', v_sent, 'endsAt', v_blast.ends_at);
end;
$$;

-- ---------------------------------------------------------------- business numbers

create or replace function public.lyte_business_stats(days integer default 30)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with r as (
    select r.*, coalesce(d.title, i.snapshot ->> 'title', 'A coupon') as offer_title
    from public.redemptions r
    left join public.drops d on d.id = r.drop_id
    left join public.inventory i on i.id = r.item_id
    where r.business_id = (select auth.uid()) and r.confirmed_at is not null
      and r.confirmed_at > now() - make_interval(days => least(greatest(lyte_business_stats.days, 1), 365))
  )
  select jsonb_build_object(
    'days', least(greatest(lyte_business_stats.days, 1), 365),
    'total', (select count(*) from r),
    'new', (select count(*) from r where r.visit_no = 1),
    'returning', (select count(*) from r where r.visit_no > 1),
    'byScan', (select count(*) from r where r.method = 'scan'),
    'byCode', (select count(*) from r where r.method = 'code'),
    'fromShares', (select count(*) from r where r.share_code is not null),
    'fromBlasts', (select count(*) from r where r.blast_id is not null),
    'saves', (select count(*) from public.inventory i
              where i.business_id = (select auth.uid()) and i.source = 'save'
                and i.created_at > now() - make_interval(days => least(greatest(lyte_business_stats.days, 1), 365))),
    'offers', coalesce((select jsonb_agg(jsonb_build_object('title', x.offer_title, 'total', x.total, 'new', x.fresh, 'returning', x.back)
                                         order by x.total desc)
                        from (select r.offer_title, count(*) total, count(*) filter (where r.visit_no = 1) fresh,
                                     count(*) filter (where r.visit_no > 1) back
                              from r group by r.offer_title) x), '[]'::jsonb),
    'timeline', coalesce((select jsonb_agg(jsonb_build_object('day', x.day, 'new', x.fresh, 'returning', x.back) order by x.day)
                          from (select (r.confirmed_at at time zone 'America/Chicago')::date as day,
                                       count(*) filter (where r.visit_no = 1) fresh, count(*) filter (where r.visit_no > 1) back
                                from r group by 1) x), '[]'::jsonb),
    'blasts', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'title', b.title, 'savings', b.savings, 'hours', b.hours,
                                                             'audience', b.audience, 'sent', b.sent, 'createdAt', b.created_at,
                                                             'endsAt', b.ends_at,
                                                             'redeemed', (select count(*) from public.redemptions x
                                                                          where x.blast_id = b.id and x.confirmed_at is not null))
                                         order by b.created_at desc)
                        from (select * from public.blasts b where b.business_id = (select auth.uid())
                              order by b.created_at desc limit 20) b), '[]'::jsonb),
    'nextBlastAt', (select max(b.created_at) + interval '3 days' from public.blasts b
                    where b.business_id = (select auth.uid()) and b.created_at > now() - interval '3 days'),
    'shares', jsonb_build_object(
      'links', (select count(*) from public.share_links s join public.drops d on d.id = s.drop_id where d.owner_id = (select auth.uid())),
      'opens', (select coalesce(sum(s.opens), 0) from public.share_links s join public.drops d on d.id = s.drop_id where d.owner_id = (select auth.uid())),
      'friendsCame', (select count(*) from public.share_credits c where c.business_id = (select auth.uid())),
      'thanksGiven', (select count(*) from public.share_credits c where c.business_id = (select auth.uid()) and c.item_id is not null)))
  where (select auth.uid()) is not null;
$$;

-- The thank-you coupon's settings (the rest of the ladder is saved by save_ladder).
create or replace function public.lyte_save_thanks(payload jsonb)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if not coalesce((public.plan_of(me)).offers, false) then
    raise exception 'plan_needed' using errcode = 'P0001';
  end if;
  if coalesce((payload ->> 'on')::boolean, false) and nullif(btrim(payload ->> 'savings'), '') is null then
    raise exception 'thanks_savings' using errcode = 'P0001';
  end if;
  update public.ladders l set
    thanks_on = coalesce((payload ->> 'on')::boolean, false),
    thanks_title = nullif(btrim(payload ->> 'title'), ''),
    thanks_savings = nullif(btrim(payload ->> 'savings'), ''),
    thanks_terms = nullif(btrim(payload ->> 'terms'), ''),
    thanks_value_cents = nullif(payload ->> 'valueCents', '')::integer,
    updated_at = now()
  where l.business_id = me;
  if not found then
    raise exception 'ladder_needed' using errcode = 'P0001';
  end if;
end;
$$;

-- The business's counters, with each card's backup code (my_counters stays as it is).
create or replace function public.lyte_counter_codes()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(c.id, c.backup_code), '{}'::jsonb)
  from public.counters c
  where c.business_id = (select auth.uid()) and c.retired_at is null;
$$;

-- ---------------------------------------------------------------- grants

revoke all on function private.new_backup_code() from public, anon, authenticated;
revoke all on function private.lyte_snapshot(uuid, text, text, text, integer, timestamptz, integer, integer, text, jsonb) from public, anon, authenticated;
revoke all on function private.lyte_take(uuid, text, text) from public, anon, authenticated;

revoke all on function public.lyte_ladder(uuid) from public, anon;
revoke all on function public.lyte_save(text, text) from public, anon;
revoke all on function public.lyte_unsave(uuid) from public, anon;
revoke all on function public.lyte_saved() from public, anon;
revoke all on function public.lyte_redeem(text, uuid, text, double precision, double precision, real, boolean, text) from public, anon;
revoke all on function public.lyte_share(text) from public, anon;
revoke all on function public.lyte_open_share(text) from public;
revoke all on function public.lyte_gift(double precision, double precision) from public;
revoke all on function public.lyte_send_blast(jsonb) from public, anon;
revoke all on function public.lyte_business_stats(integer) from public, anon;
revoke all on function public.lyte_save_thanks(jsonb) from public, anon;
revoke all on function public.lyte_counter_codes() from public, anon;

grant execute on function public.lyte_ladder(uuid) to authenticated;
grant execute on function public.lyte_save(text, text) to authenticated;
grant execute on function public.lyte_unsave(uuid) to authenticated;
grant execute on function public.lyte_saved() to authenticated;
grant execute on function public.lyte_redeem(text, uuid, text, double precision, double precision, real, boolean, text) to authenticated;
grant execute on function public.lyte_share(text) to authenticated;
grant execute on function public.lyte_open_share(text) to anon, authenticated;
grant execute on function public.lyte_gift(double precision, double precision) to anon, authenticated;
grant execute on function public.lyte_send_blast(jsonb) to authenticated;
grant execute on function public.lyte_business_stats(integer) to authenticated;
grant execute on function public.lyte_save_thanks(jsonb) to authenticated;
grant execute on function public.lyte_counter_codes() to authenticated;

-- The new tables are only read and written through the functions above.
revoke all on table public.share_links, public.share_credits, public.blasts from anon, authenticated;
