-- Collections (asked for 2026-11-29): sets of collectible objects that anyone can
-- make, each object a numbered, limited edition.
--
--  * A collection belongs to a person or a business: a title, a description, a
--    style (series, tiered, trail, limited or custom, the template the website
--    offers for its items' rarities and editions) and the name of its award.
--  * Its items are 3D object drops placed on the map. Each has its number in the
--    collection (3 of 10), a rarity (common, uncommon, rare, ultra rare or
--    legendary) and how many copies will ever exist. There's always a cap, set by
--    the plan: 10 copies an item on Free, 100 on Plus, 1,000 on Business and
--    Events; more by arrangement (staff). Once the first copy is out, the rarity
--    stays and the edition can't grow. When the last copy is captured, the drop
--    leaves the map (it's paused).
--  * Plans also cap collections and their items: Free 1 collection of up to 10,
--    Plus 5 of 25, Business and Events 25 of 50. Staff have no limits.
--  * Finishing a collection, holding one of each of its items at once (captured or
--    traded for), gives its award: a community award, numbered in the order people
--    finish, worth 100 XP, that can't be traded. The collection's maker names it.
--  * Copies and awards go on the bag's Collectibles shelf, which takes no space.

alter table public.plans
  add column collections integer not null default 1 check (collections between 0 and 10000),
  add column collection_items integer not null default 10 check (collection_items between 1 and 500),
  add column copies_per_item integer not null default 10 check (copies_per_item between 1 and 1000000);
update public.plans set collections = 1, collection_items = 10, copies_per_item = 10 where id = 'free';
update public.plans set collections = 5, collection_items = 25, copies_per_item = 100 where id = 'plus';
update public.plans set collections = 25, collection_items = 50, copies_per_item = 1000 where id in ('business', 'events');

create table public.collections (
  id text primary key default public.new_drop_id(),
  owner_id uuid not null references public.profiles (id) on delete cascade,
  title text not null check (char_length(btrim(title)) between 1 and 60),
  description text not null default '' check (char_length(description) <= 400),
  style text not null default 'series' check (style in ('series', 'tiered', 'trail', 'limited', 'custom')),
  award_title text not null check (char_length(btrim(award_title)) between 1 and 60),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index collections_owner_idx on public.collections (owner_id);

create table public.collectibles (
  drop_id text primary key references public.drops (id) on delete cascade,
  collection_id text not null references public.collections (id) on delete cascade,
  position smallint not null check (position between 1 and 500),
  rarity text not null check (rarity in ('common', 'uncommon', 'rare', 'ultra_rare', 'legendary')),
  copies integer not null check (copies between 1 and 1000000),
  -- Deferred, so taking an item out can renumber the ones after it.
  unique (collection_id, position) deferrable initially deferred
);
create index collectibles_collection_idx on public.collectibles (collection_id);

create table public.collection_awards (
  collection_id text not null references public.collections (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  number integer not null,
  item_id uuid references public.inventory (id) on delete set null,
  at timestamptz not null default now(),
  primary key (collection_id, user_id)
);
create index collection_awards_user_idx on public.collection_awards (user_id);

-- Read and changed only through the functions below.
alter table public.collections enable row level security;
alter table public.collectibles enable row level security;
alter table public.collection_awards enable row level security;
revoke all on table public.collections, public.collectibles, public.collection_awards from anon, authenticated;

-- Copies of a collectible carry its rarity, so the inventory takes all five.
alter table public.inventory drop constraint inventory_rarity_check;
alter table public.inventory add constraint inventory_rarity_check
  check (rarity in ('common', 'uncommon', 'rare', 'ultra_rare', 'legendary'));

alter table public.xp_log drop constraint xp_log_reason_check;
alter table public.xp_log add constraint xp_log_reason_check
  check (reason in ('capture', 'quest_stage', 'quest_complete', 'event_stop', 'event_complete', 'pick_up', 'collection_complete'));

-- Shelves (as in bag_shelves_and_copies), with collectibles: copies of a
-- collection's items, and its awards. They take no space.
create or replace function private.shelf_of(p_kind text, p_snapshot jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when jsonb_typeof(p_snapshot -> 'collectible') = 'object' or jsonb_typeof(p_snapshot -> 'award') = 'object' then 'collectibles'
    when p_kind = 'offer' then 'offers'
    when p_kind = 'object' then 'objects'
    when jsonb_typeof(p_snapshot -> 'found') = 'object' then 'events'
    else 'messages'
  end;
$$;

-- Numbering copies (as in bag_shelves_and_copies), and for a collectible: its
-- edition's cap, its rarity on the copy, and the map let go of after the last one.
create or replace function public.inventory_number_copy()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cap integer;
  v_rarity text;
begin
  if new.drop_id is not null and new.source in ('capture', 'reward') and new.copy_no is null then
    select k.copies, k.rarity into v_cap, v_rarity from public.collectibles k where k.drop_id = new.drop_id;
    insert into private.drop_copies as c (drop_id, copies) values (new.drop_id, 1)
    on conflict (drop_id) do update set copies = c.copies + 1
    returning c.copies into new.copy_no;
    if v_cap is not null then
      if new.copy_no > v_cap then
        raise exception 'all_collected' using errcode = 'P0001';
      end if;
      new.rarity := coalesce(new.rarity, v_rarity);
      if new.copy_no = v_cap then
        update public.drops d set paused = true where d.id = new.drop_id;
      end if;
    end if;
  end if;
  return new;
end;
$$;

-- A collection as its maker sees it: its items, and how many copies of each are out.
create function private.collection_json(c public.collections)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', c.id,
    'title', c.title,
    'description', c.description,
    'style', c.style,
    'awardTitle', c.award_title,
    'createdAt', c.created_at,
    'finished', (select count(*) from public.collection_awards a where a.collection_id = c.id),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
               'dropId', k.drop_id, 'title', d.title, 'position', k.position, 'rarity', k.rarity, 'copies', k.copies,
               'collected', coalesce((select dc.copies from private.drop_copies dc where dc.drop_id = k.drop_id), 0),
               'objectId', d.object_id, 'review', d.review, 'paused', d.paused)
             order by k.position)
      from public.collectibles k join public.drops d on d.id = k.drop_id
      where k.collection_id = c.id), '[]'::jsonb));
$$;

revoke execute on function private.collection_json(public.collections) from public, anon, authenticated;

-- The signed-in person's collections, and what their plan allows (null: no limit).
create function public.my_collections()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'limits', jsonb_build_object(
      'collections', case when p.is_staff then null else pl.collections end,
      'items', case when p.is_staff then null else pl.collection_items end,
      'copies', case when p.is_staff then null else pl.copies_per_item end),
    'collections', coalesce((select jsonb_agg(private.collection_json(c) order by c.created_at desc)
                             from public.collections c where c.owner_id = p.id), '[]'::jsonb))
  from public.profiles p
  cross join lateral public.plan_of(p.id) pl
  where p.id = (select auth.uid());
$$;

-- Makes a collection, or changes one: {id?, title, description, style, awardTitle}.
create function public.save_collection(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_id text := nullif(btrim(coalesce(payload ->> 'id', '')), '');
  v_title text := btrim(coalesce(payload ->> 'title', ''));
  v_description text := btrim(coalesce(payload ->> 'description', ''));
  v_style text := coalesce(payload ->> 'style', 'series');
  v_award text := btrim(coalesce(payload ->> 'awardTitle', ''));
  v_staff boolean;
  v_row public.collections;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  select coalesce(p.is_staff, false) into v_staff from public.profiles p where p.id = me;
  if not v_staff and public.account_standing(me) = 'suspended' then
    raise exception 'account_suspended' using errcode = 'P0001';
  end if;
  if v_title = '' or char_length(v_title) > 60 then
    raise exception 'collection_title' using errcode = 'P0001';
  end if;
  if char_length(v_description) > 400 then
    raise exception 'collection_description' using errcode = 'P0001';
  end if;
  if v_style not in ('series', 'tiered', 'trail', 'limited', 'custom') then
    raise exception 'bad_style' using errcode = 'P0001';
  end if;
  if v_award = '' then
    v_award := left(v_title, 51) || ' complete';
  end if;
  if char_length(v_award) > 60 then
    raise exception 'award_title' using errcode = 'P0001';
  end if;

  if v_id is null then
    if not v_staff and (select count(*) from public.collections c where c.owner_id = me) >= (public.plan_of(me)).collections then
      raise exception 'limit_collections' using errcode = 'P0001';
    end if;
    insert into public.collections (owner_id, title, description, style, award_title)
    values (me, v_title, v_description, v_style, v_award)
    returning * into v_row;
  else
    if v_style = 'limited' and (select count(*) from public.collectibles k where k.collection_id = v_id) > 1 then
      raise exception 'limited_one_item' using errcode = 'P0001';
    end if;
    update public.collections c set
      title = v_title, description = v_description, style = v_style, award_title = v_award, updated_at = now()
    where c.id = v_id and c.owner_id = me
    returning * into v_row;
    if v_row.id is null then
      raise exception 'not_found' using errcode = 'P0001';
    end if;
  end if;
  return private.collection_json(v_row);
end;
$$;

-- Deletes a collection nobody has collected from yet. Its drops stay, as plain objects.
create function public.delete_collection(collection_id text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if not exists (select 1 from public.collections c where c.id = delete_collection.collection_id and c.owner_id = me) then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.collectibles k join private.drop_copies dc on dc.drop_id = k.drop_id
             where k.collection_id = delete_collection.collection_id and dc.copies > 0) then
    raise exception 'collection_in_use' using errcode = 'P0001';
  end if;
  delete from public.collections c where c.id = delete_collection.collection_id;
end;
$$;

-- Makes one of your object drops an item in one of your collections, or changes
-- its rarity or edition. Returns the collection.
create function public.set_collectible(drop_id text, collection_id text, rarity text, copies integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_drop public.drops;
  v_collection public.collections;
  v_was public.collectibles;
  v_staff boolean;
  v_plan public.plans;
  v_out integer;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  select * into v_drop from public.drops d where d.id = set_collectible.drop_id and d.owner_id = me;
  if v_drop.id is null then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
  if v_drop.type <> 'object' then
    raise exception 'collectible_objects_only' using errcode = 'P0001';
  end if;
  select * into v_collection from public.collections c where c.id = set_collectible.collection_id and c.owner_id = me for update;
  if v_collection.id is null then
    raise exception 'collection_not_found' using errcode = 'P0001';
  end if;
  if set_collectible.rarity is null or set_collectible.rarity not in ('common', 'uncommon', 'rare', 'ultra_rare', 'legendary') then
    raise exception 'bad_rarity' using errcode = 'P0001';
  end if;
  select coalesce(p.is_staff, false) into v_staff from public.profiles p where p.id = me;
  v_plan := public.plan_of(me);
  if set_collectible.copies is null or set_collectible.copies < 1 or set_collectible.copies > 1000000 then
    raise exception 'bad_copies' using errcode = 'P0001';
  end if;
  if not v_staff and set_collectible.copies > v_plan.copies_per_item then
    raise exception 'limit_copies' using errcode = 'P0001';
  end if;

  v_out := coalesce((select dc.copies from private.drop_copies dc where dc.drop_id = v_drop.id), 0);
  select * into v_was from public.collectibles k where k.drop_id = v_drop.id for update;

  if v_was.drop_id is not null and v_out > 0 then
    -- Copies are out: its collection and rarity stay, and the edition can only end sooner.
    if v_was.collection_id <> v_collection.id or v_was.rarity <> set_collectible.rarity then
      raise exception 'collectible_in_use' using errcode = 'P0001';
    end if;
    if set_collectible.copies > v_was.copies then
      raise exception 'edition_closed' using errcode = 'P0001';
    end if;
    if set_collectible.copies < v_out then
      raise exception 'copies_below_collected' using errcode = 'P0001';
    end if;
  end if;

  if v_was.drop_id is not null and v_was.collection_id = v_collection.id then
    update public.collectibles k set rarity = set_collectible.rarity, copies = set_collectible.copies
    where k.drop_id = v_drop.id;
  else
    if v_was.drop_id is not null then
      perform private.take_out_collectible(v_drop.id);
    end if;
    if v_collection.style = 'limited' and exists (select 1 from public.collectibles k where k.collection_id = v_collection.id) then
      raise exception 'limited_one_item' using errcode = 'P0001';
    end if;
    if not v_staff and (select count(*) from public.collectibles k where k.collection_id = v_collection.id) >= v_plan.collection_items then
      raise exception 'limit_collection_items' using errcode = 'P0001';
    end if;
    insert into public.collectibles (drop_id, collection_id, position, rarity, copies)
    values (v_drop.id, v_collection.id,
            coalesce((select max(k.position) from public.collectibles k where k.collection_id = v_collection.id), 0) + 1,
            set_collectible.rarity, set_collectible.copies);
  end if;
  return private.collection_json(v_collection);
end;
$$;

-- Takes an item out of its collection, and numbers the ones after it down by one.
create function private.take_out_collectible(p_drop text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_was public.collectibles;
begin
  delete from public.collectibles k where k.drop_id = p_drop returning * into v_was;
  if v_was.drop_id is not null then
    update public.collectibles k set position = k.position - 1
    where k.collection_id = v_was.collection_id and k.position > v_was.position;
  end if;
end;
$$;

revoke execute on function private.take_out_collectible(text) from public, anon, authenticated;

-- Makes a drop a plain object again, while nobody has collected a copy.
create function public.unset_collectible(drop_id text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if not exists (select 1 from public.collectibles k join public.drops d on d.id = k.drop_id
                 where k.drop_id = unset_collectible.drop_id and d.owner_id = me) then
    return;
  end if;
  if coalesce((select dc.copies from private.drop_copies dc where dc.drop_id = unset_collectible.drop_id), 0) > 0 then
    raise exception 'collectible_in_use' using errcode = 'P0001';
  end if;
  perform private.take_out_collectible(unset_collectible.drop_id);
end;
$$;

-- Finishing a collection: whenever someone comes to hold a copy of an item (a
-- capture, a trade, a pick-up), see whether they now hold one of each.
create function public.inventory_collection_award()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_collection public.collections;
  v_total integer;
  v_have integer;
  v_number integer;
  v_maker text;
  v_item public.inventory;
begin
  if new.drop_id is null or new.status <> 'held' then
    return new;
  end if;
  select c.* into v_collection
  from public.collectibles k join public.collections c on c.id = k.collection_id
  where k.drop_id = new.drop_id;
  -- Not a collectible, or the maker's own (taking back their drops doesn't count).
  if v_collection.id is null or v_collection.owner_id = new.owner_id then
    return new;
  end if;
  if exists (select 1 from public.collection_awards a where a.collection_id = v_collection.id and a.user_id = new.owner_id) then
    return new;
  end if;
  select count(*) into v_total from public.collectibles k where k.collection_id = v_collection.id;
  select count(distinct k.drop_id) into v_have
  from public.inventory i join public.collectibles k on k.drop_id = i.drop_id
  where k.collection_id = v_collection.id and i.owner_id = new.owner_id and i.status = 'held';
  if v_total = 0 or v_have < v_total then
    return new;
  end if;

  -- Numbered in the order people finish.
  perform 1 from public.collections c where c.id = v_collection.id for update;
  select count(*) + 1 into v_number from public.collection_awards a where a.collection_id = v_collection.id;
  select coalesce(p.display_name, 'Someone') into v_maker from public.profiles p where p.id = v_collection.owner_id;
  insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by, copy_no)
  values (new.owner_id, null, v_collection.owner_id, 'object', null, false,
          jsonb_build_object(
            'type', 'object', 'title', v_collection.award_title,
            'description', 'For finishing ' || v_collection.title || '.',
            'objectId', 'star',
            'owner', jsonb_build_object('name', v_maker, 'kind', null, 'verified', false),
            'award', jsonb_build_object('collectionId', v_collection.id, 'collection', v_collection.title,
                                        'number', v_number, 'count', v_total)),
          'reward', new.owner_id, v_number)
  returning * into v_item;
  insert into public.collection_awards (collection_id, user_id, number, item_id)
  values (v_collection.id, new.owner_id, v_number, v_item.id);
  insert into public.player_stats (user_id) values (new.owner_id) on conflict (user_id) do nothing;
  perform private.award(new.owner_id, 100, 0, 'collection_complete', null);
  return new;
end;
$$;

revoke execute on function public.inventory_collection_award() from public, anon, authenticated;

create trigger inventory_collection_award
  after insert or update of owner_id, status on public.inventory
  for each row execute function public.inventory_collection_award();

revoke execute on function public.my_collections() from public, anon;
revoke execute on function public.save_collection(jsonb) from public, anon;
revoke execute on function public.delete_collection(text) from public, anon;
revoke execute on function public.set_collectible(text, text, text, integer) from public, anon;
revoke execute on function public.unset_collectible(text) from public, anon;
grant execute on function public.my_collections() to authenticated;
grant execute on function public.save_collection(jsonb) to authenticated;
grant execute on function public.delete_collection(text) to authenticated;
grant execute on function public.set_collectible(text, text, text, integer) to authenticated;
grant execute on function public.unset_collectible(text) to authenticated;

-- Drops say when they're a collectible (as in found_events, plus `collectible`).
create or replace function public.drop_to_json(d public.drops)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', d.id,
    'type', d.type,
    'title', d.title,
    'description', d.description,
    'objectId', d.object_id,
    'asset', (select jsonb_build_object(
                'id', a.id, 'kind', a.kind, 'status', a.status,
                'model', a.public_model_path, 'thumbnail', a.public_thumbnail_path, 'photo', a.public_photo_path)
              from public.assets a where a.id = d.asset_id),
    'offer', (select jsonb_build_object(
                'savings', o.savings, 'terms', o.terms, 'quantity', o.quantity,
                'remaining', greatest(o.quantity - o.claimed, 0), 'perPersonLimit', o.per_person,
                'rarity', o.rarity, 'inQuests', o.in_quests,
                'kind', o.kind, 'category', o.category, 'tradeable', o.tradeable,
                'valueCents', o.value_cents, 'decayPercent', o.decay_percent, 'decayDays', o.decay_days,
                'valueSince', o.created_at,
                'valueNowCents', public.offer_value_now(o.value_cents, o.decay_percent, o.decay_days, o.created_at))
              from public.offers o where o.drop_id = d.id and d.type = 'offer'),
    'found', (select public.found_public_json(e) from public.found_events e where e.id = d.found_event_id),
    'collectible', (select jsonb_build_object(
                      'collectionId', c.id, 'collection', c.title, 'style', c.style, 'position', k.position,
                      'count', (select count(*) from public.collectibles x where x.collection_id = c.id),
                      'rarity', k.rarity, 'copies', k.copies,
                      'remaining', greatest(k.copies - coalesce((select dc.copies from private.drop_copies dc where dc.drop_id = d.id), 0), 0))
                    from public.collectibles k join public.collections c on c.id = k.collection_id
                    where k.drop_id = d.id and d.type = 'object'),
    'placement', jsonb_build_object('lat', d.lat, 'lng', d.lng, 'height', d.height, 'size', d.size, 'turn', d.turn),
    'timeZone', d.time_zone,
    'timing', case d.timing
      when 'always' then jsonb_build_object('kind', 'always')
      when 'once' then jsonb_build_object(
        'kind', 'once',
        'start', to_char(d.starts_at at time zone d.time_zone, 'YYYY-MM-DD"T"HH24:MI'),
        'end', to_char(d.ends_at at time zone d.time_zone, 'YYYY-MM-DD"T"HH24:MI'))
      else jsonb_build_object(
        'kind', 'weekly',
        'blocks', coalesce((
          select jsonb_agg(jsonb_build_object(
                   'days', to_jsonb(b.days),
                   'start', to_char(b.start_time, 'HH24:MI'),
                   'end', to_char(b.end_time, 'HH24:MI')) order by b.id)
          from public.schedule_blocks b where b.drop_id = d.id), '[]'::jsonb))
    end,
    'audience', d.audience,
    'owner', (select jsonb_build_object('name', coalesce(p.display_name, 'Someone'), 'kind', p.kind, 'verified', false)
              from public.profiles p where p.id = d.owner_id),
    'review', d.review,
    'reviewReason', d.review_reason,
    'paused', d.paused,
    'openNow', public.drop_is_open(d),
    'createdAt', d.created_at
  );
$$;
