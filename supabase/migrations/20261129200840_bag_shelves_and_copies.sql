-- The bag's shelves, and numbered copies (asked for 2026-11-29, from the app).
--
--  * The bag has a shelf for each kind of thing: offers, objects, messages, and
--    events (the games, shows and giveaways around town that Hololoco found).
--    Collectibles come later. Only the tangible things, offers and objects, use
--    the bag's spaces (bag_slots, 10 to start). Events have their own 50
--    (event_slots), which add-ons can raise like the others. Messages take no
--    space: they're keepsakes.
--  * Every capture is a numbered copy. The first person to capture a drop gets
--    #1, the next #2, and so on, while the drop stays on the map for the next
--    person; the earlier the number, the earlier they were. The number stays with
--    the item through trades and pick-ups. An event reward is numbered among that
--    reward's copies. Picking your own drop back up isn't a copy, so it has none.
--    What's already been captured is numbered in the order it was captured.
--  * item_to_json adds shelf, copy and copies (how many copies there are so far);
--    player_json adds eventSlots and eventsHeld.

alter table public.player_stats
  add column event_slots smallint not null default 50 check (event_slots between 1 and 5000);

alter table public.inventory add column copy_no integer check (copy_no > 0);

-- How many copies of each drop have been made. Kept when a drop is deleted, so
-- its copies still say how many there were.
create table private.drop_copies (
  drop_id text primary key,
  copies integer not null default 0
);

-- Which shelf an item goes on, from its kind and what the drop was.
create function private.shelf_of(p_kind text, p_snapshot jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_kind = 'offer' then 'offers'
    when p_kind = 'object' then 'objects'
    when jsonb_typeof(p_snapshot -> 'found') = 'object' then 'events'
    else 'messages'
  end;
$$;

-- Whose spaces a shelf uses: the bag's (offers and objects), the events' own, or none.
create function private.space_of(p_kind text, p_snapshot jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select case private.shelf_of(p_kind, p_snapshot)
    when 'offers' then 'bag'
    when 'objects' then 'bag'
    when 'events' then 'events'
  end;
$$;

-- The bag's spaces in use: offers and objects held.
create or replace function private.bag_used(p_user uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::integer from public.inventory i
  where i.owner_id = p_user and i.status = 'held' and private.space_of(i.kind, i.snapshot) = 'bag';
$$;

create function private.events_held(p_user uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::integer from public.inventory i
  where i.owner_id = p_user and i.status = 'held' and private.space_of(i.kind, i.snapshot) = 'events';
$$;

create function private.event_slots(p_user uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select s.event_slots from public.player_stats s where s.user_id = p_user), 50);
$$;

revoke execute on function private.shelf_of(text, jsonb) from public, anon, authenticated;
revoke execute on function private.space_of(text, jsonb) from public, anon, authenticated;
revoke execute on function private.events_held(uuid) from public, anon, authenticated;
revoke execute on function private.event_slots(uuid) from public, anon, authenticated;

-- The space check on the inventory (as in sight_and_bag), shelf by shelf.
create or replace function public.inventory_bag_check()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_space text := private.space_of(new.kind, new.snapshot);
begin
  -- The database's own jobs (an item nobody picked up going back to whoever left it)
  -- and trades, which check both sides first, aren't stopped here.
  if auth.uid() is null or coalesce(current_setting('hololoco.bagcheck', true), '') = 'off' or new.status <> 'held' then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.status = 'held' and old.owner_id = new.owner_id then
    return new;
  end if;
  if v_space = 'bag' and private.bag_used(new.owner_id) >= (private.player_limits(new.owner_id)).bag_slots then
    raise exception 'bag_full' using errcode = 'P0001';
  end if;
  if v_space = 'events' and private.events_held(new.owner_id) >= private.event_slots(new.owner_id) then
    raise exception 'events_full' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

-- Numbers each new copy of a drop: a capture or an event reward.
create function public.inventory_number_copy()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.drop_id is not null and new.source in ('capture', 'reward') and new.copy_no is null then
    insert into private.drop_copies as c (drop_id, copies) values (new.drop_id, 1)
    on conflict (drop_id) do update set copies = c.copies + 1
    returning c.copies into new.copy_no;
  end if;
  return new;
end;
$$;

revoke execute on function public.inventory_number_copy() from public, anon, authenticated;

-- After the space check (triggers run in name order), so a full bag uses no number.
create trigger inventory_number_copy
  before insert on public.inventory
  for each row execute function public.inventory_number_copy();

-- What's been captured already, numbered in the order it was captured. Everything
-- from a drop is a copy except your own drop picked back up (captured by its maker).
with numbered as (
  select i.id, row_number() over (partition by i.drop_id order by i.created_at, i.id) as n
  from public.inventory i
  where i.drop_id is not null and i.captured_by is distinct from i.business_id
)
update public.inventory i set copy_no = n.n from numbered n where n.id = i.id;

insert into private.drop_copies (drop_id, copies)
select i.drop_id, max(i.copy_no) from public.inventory i where i.copy_no is not null group by i.drop_id;

create or replace function public.item_to_json(i public.inventory)
returns jsonb
language sql
stable
security definer
set search_path = ''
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
    'redemption', (select jsonb_build_object('code', r.code, 'expiresAt', r.expires_at)
                   from public.redemptions r
                   where r.item_id = i.id and r.player_id = i.owner_id and r.confirmed_at is null and r.expires_at > now()
                   order by r.id desc limit 1),
    'onMap', (select jsonb_build_object('lat', l.lat, 'lng', l.lng, 'expiresAt', l.expires_at)
              from public.loose_items l where l.item_id = i.id));
$$;

create or replace function public.player_json(p_user uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'handle', p.handle,
    'name', p.display_name,
    'xp', coalesce(s.xp, 0),
    'points', coalesce(s.points, 0),
    'level', public.level_for(coalesce(s.xp, 0)),
    'levelXp', public.xp_for_level(public.level_for(coalesce(s.xp, 0))),
    'nextLevelXp', public.xp_for_level(public.level_for(coalesce(s.xp, 0)) + 1),
    'captures', coalesce(s.captures, 0),
    'sightMetres', coalesce(s.sight_m, 300),
    'bagSlots', coalesce(s.bag_slots, 10),
    'bagUsed', private.bag_used(p.id),
    'eventSlots', coalesce(s.event_slots, 50),
    'eventsHeld', private.events_held(p.id),
    'questsDone', (select count(*) from public.quest_progress g where g.user_id = p.id and g.completed_at is not null),
    'eventsDone', (select count(*) from public.event_progress g where g.user_id = p.id and g.completed_at is not null))
  from public.profiles p
  left join public.player_stats s on s.user_id = p.id
  where p.id = p_user;
$$;

create or replace function public.answer_trade(trade_id uuid, accept boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_trade public.trades;
  v_ok boolean;
  v_give integer;
  v_get integer;
  v_give_events integer;
  v_get_events integer;
begin
  select * into v_trade from public.trades t
  where t.id = answer_trade.trade_id and t.to_id = me and t.status = 'open' and t.expires_at > now()
  for update;
  if v_trade.id is null then
    raise exception 'trade_not_found' using errcode = 'P0001';
  end if;

  if not accept then
    update public.trades t set status = 'declined', decided_at = now() where t.id = v_trade.id;
    return jsonb_build_object('id', v_trade.id, 'status', 'declined');
  end if;

  perform 1 from public.inventory i join public.trade_items x on x.item_id = i.id
  where x.trade_id = v_trade.id for update of i;

  select bool_and(i.status = 'held' and i.tradeable
                  and i.owner_id = case x.side when 'give' then v_trade.from_id else v_trade.to_id end)
  into v_ok
  from public.trade_items x join public.inventory i on i.id = x.item_id
  where x.trade_id = v_trade.id;

  if not coalesce(v_ok, false) then
    update public.trades t set status = 'failed', decided_at = now() where t.id = v_trade.id;
    return jsonb_build_object('id', v_trade.id, 'status', 'failed');
  end if;

  -- Room on each side, shelf by shelf: offers and objects in the bag, events on theirs.
  select count(*) filter (where x.side = 'give' and private.space_of(i.kind, i.snapshot) = 'bag'),
         count(*) filter (where x.side = 'get' and private.space_of(i.kind, i.snapshot) = 'bag'),
         count(*) filter (where x.side = 'give' and private.space_of(i.kind, i.snapshot) = 'events'),
         count(*) filter (where x.side = 'get' and private.space_of(i.kind, i.snapshot) = 'events')
  into v_give, v_get, v_give_events, v_get_events
  from public.trade_items x join public.inventory i on i.id = x.item_id
  where x.trade_id = v_trade.id;
  if private.bag_used(v_trade.to_id) - v_get + v_give > (private.player_limits(v_trade.to_id)).bag_slots then
    raise exception 'bag_full' using errcode = 'P0001';
  end if;
  if private.bag_used(v_trade.from_id) - v_give + v_get > (private.player_limits(v_trade.from_id)).bag_slots then
    raise exception 'their_bag_full' using errcode = 'P0001';
  end if;
  if private.events_held(v_trade.to_id) - v_get_events + v_give_events > private.event_slots(v_trade.to_id) then
    raise exception 'events_full' using errcode = 'P0001';
  end if;
  if private.events_held(v_trade.from_id) - v_give_events + v_get_events > private.event_slots(v_trade.from_id) then
    raise exception 'their_events_full' using errcode = 'P0001';
  end if;

  delete from public.redemptions r
  where r.confirmed_at is null and r.item_id in (select x.item_id from public.trade_items x where x.trade_id = v_trade.id);
  perform set_config('hololoco.bagcheck', 'off', true);
  update public.inventory i set
    owner_id = case x.side when 'give' then v_trade.to_id else v_trade.from_id end,
    source = 'trade', for_trade = false, updated_at = now()
  from public.trade_items x
  where x.trade_id = v_trade.id and x.item_id = i.id;
  perform set_config('hololoco.bagcheck', '', true);
  update public.trades t set status = 'accepted', decided_at = now() where t.id = v_trade.id;
  return jsonb_build_object('id', v_trade.id, 'status', 'accepted');
end;
$$;
