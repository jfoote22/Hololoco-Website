-- Friends, and tours (asked for 2026-11-30).
--
-- Friends
--  * Players become friends by request: one sends a request to the other's
--    trading name (handle), and the other accepts or declines. Asking someone who
--    already asked you makes you friends. Either can unfriend. Anyone can block
--    anyone: that ends the friendship and any requests, and the blocked player
--    can't find them to ask again.
--  * Friends send each other notes: short text (500 characters, no links), and a
--    note can carry an item from the bag as a gift, if it can be traded. Strangers
--    can never send notes. Whoever gets a note can report it, which hides it from
--    them and keeps it for staff.
--  * A drop can be for friends only (audience 'friends'): its maker's friends see
--    and capture it in the app, nobody else does, and the website's public map
--    leaves it out. An item left on the map can be for friends only too.
--  * app_nearby says which drops and items are a friend's (`friend`), and how many
--    friend requests and unread notes are waiting (`social`).
--
-- Tours
--  * A trail now has a kind. A trail, as before, is a scavenger hunt: each stop
--    shows once the one before is captured. A tour is open: every stop shows on
--    the map from afar (up to 10 km), to visit in any order; the order of its stops
--    is the suggested path. Capturing every stop finishes it, with its award.

alter table public.drops drop constraint drops_audience_check;
alter table public.drops add constraint drops_audience_check check (audience in ('everyone', 'link', 'friends'));

alter table public.trails add column kind text not null default 'trail' check (kind in ('trail', 'tour'));

alter table public.loose_items add column for_friends boolean not null default false;

create table public.friend_requests (
  from_id uuid not null references public.profiles (id) on delete cascade,
  to_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (from_id, to_id),
  check (from_id <> to_id)
);
create index friend_requests_to_idx on public.friend_requests (to_id);

-- Two rows a friendship, one each way.
create table public.friends (
  user_id uuid not null references public.profiles (id) on delete cascade,
  friend_id uuid not null references public.profiles (id) on delete cascade,
  since timestamptz not null default now(),
  primary key (user_id, friend_id),
  check (user_id <> friend_id)
);
create index friends_friend_idx on public.friends (friend_id);

create table public.blocks (
  user_id uuid not null references public.profiles (id) on delete cascade,
  blocked_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, blocked_id),
  check (user_id <> blocked_id)
);
create index blocks_blocked_idx on public.blocks (blocked_id);

create table public.notes (
  id uuid primary key default gen_random_uuid(),
  from_id uuid not null references public.profiles (id) on delete cascade,
  to_id uuid not null references public.profiles (id) on delete cascade,
  body text not null default '' check (char_length(body) <= 500),
  -- A gift: the item as it was when sent.
  item jsonb,
  item_id uuid references public.inventory (id) on delete set null,
  created_at timestamptz not null default now(),
  read_at timestamptz,
  -- Reported by whoever got it, which hides it from them.
  hidden boolean not null default false
);
create index notes_to_idx on public.notes (to_id, created_at desc);
create index notes_from_idx on public.notes (from_id, created_at desc);

create table public.note_reports (
  note_id uuid not null references public.notes (id) on delete cascade,
  reporter_id uuid not null references public.profiles (id) on delete cascade,
  reason text not null default '' check (char_length(reason) <= 300),
  created_at timestamptz not null default now(),
  primary key (note_id, reporter_id)
);

-- Read and changed only through the functions below.
alter table public.friend_requests enable row level security;
alter table public.friends enable row level security;
alter table public.blocks enable row level security;
alter table public.notes enable row level security;
alter table public.note_reports enable row level security;
revoke all on table public.friend_requests, public.friends, public.blocks, public.notes, public.note_reports
  from anon, authenticated;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

create function private.are_friends(a uuid, b uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select a is not null and b is not null
    and exists (select 1 from public.friends f where f.user_id = a and f.friend_id = b);
$$;

-- On the map for this player: what drop_on_map says, and friends-only drops for
-- their maker and the maker's friends.
create function private.drop_live_for(d public.drops, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select d.review = 'approved' and not d.paused and public.drop_is_open(d)
    and not exists (select 1 from public.profiles p where p.id = d.owner_id and p.strikes >= 3)
    and (d.audience = 'everyone'
         or (d.audience = 'friends' and p_user is not null
             and (d.owner_id = p_user or private.are_friends(d.owner_id, p_user))));
$$;

create function private.befriend(a uuid, b uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.friends (user_id, friend_id) values (a, b), (b, a) on conflict do nothing;
  delete from public.friend_requests r where (r.from_id = a and r.to_id = b) or (r.from_id = b and r.to_id = a);
$$;

-- A player as friends see them: their trading name, or the name on their drops.
create function private.player_card(p_user uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', p.id, 'handle', p.handle, 'name', coalesce(p.handle, p.display_name, 'A player'))
  from public.profiles p where p.id = p_user;
$$;

create function private.note_json(n public.notes, p_me uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('id', n.id, 'mine', n.from_id = p_me, 'body', n.body, 'item', n.item,
                            'at', n.created_at, 'read', n.read_at is not null);
$$;

revoke execute on function private.are_friends(uuid, uuid) from public, anon, authenticated;
revoke execute on function private.drop_live_for(public.drops, uuid) from public, anon, authenticated;
revoke execute on function private.befriend(uuid, uuid) from public, anon, authenticated;
revoke execute on function private.player_card(uuid) from public, anon, authenticated;
revoke execute on function private.note_json(public.notes, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Tours (and trails)
-- ---------------------------------------------------------------------------

-- How far along a player is: a trail's stops captured in a row from the first, or
-- a tour's stops captured in any order. Stops captured before, even before it
-- existed, count.
create or replace function private.trail_reached(p_trail text, p_user uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_user is null then 0
    when (select t.kind from public.trails t where t.id = p_trail) = 'tour' then
      (select count(*)::integer
       from public.trail_stops s
       where s.trail_id = p_trail
         and exists (select 1 from public.inventory i
                     where i.drop_id = s.drop_id and i.captured_by = p_user and i.source = 'capture'))
    else coalesce(
      (select min(s.position)::integer - 1
       from public.trail_stops s
       where s.trail_id = p_trail
         and not exists (select 1 from public.inventory i
                         where i.drop_id = s.drop_id and i.captured_by = p_user and i.source = 'capture')),
      (select count(*)::integer from public.trail_stops s where s.trail_id = p_trail))
  end;
$$;

-- Left off the website's public map and search (as in trails): a trail's stops
-- after the first (a tour's all show), and collectibles hidden until in range.
create or replace function private.drop_hidden(p_drop text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when exists (select 1 from public.trail_stops t where t.drop_id = p_drop)
      then exists (select 1 from public.trail_stops t join public.trails tr on tr.id = t.trail_id
                   where t.drop_id = p_drop and t.position > 1 and tr.kind = 'trail')
    else exists (select 1 from public.collectibles k where k.drop_id = p_drop and not k.on_map)
  end;
$$;

-- Does this drop show up for this player (as in trails)? Only a trail's later
-- stops wait for the stop before; a tour's all show.
create or replace function private.drop_shown(p_drop text, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when exists (select 1 from public.trail_stops t join public.trails tr on tr.id = t.trail_id
                 where t.drop_id = p_drop and t.position > 1 and tr.kind = 'trail')
      then exists (select 1 from public.drops d where d.id = p_drop and d.owner_id = p_user)
        or exists (select 1 from public.trail_stops t
                   where t.drop_id = p_drop and private.trail_reached(t.trail_id, p_user) >= t.position - 1)
    when exists (select 1 from public.quest_stages s join public.quests q on q.id = s.quest_id
                 where s.drop_id = p_drop and q.status = 'active' and s.position > 1)
      then exists (select 1 from public.quest_stages s
                   join public.quests q on q.id = s.quest_id
                   join public.quest_progress g on g.quest_id = q.id and g.user_id = p_user
                   where s.drop_id = p_drop and q.status = 'active' and g.stage >= s.position - 1)
    when exists (select 1 from public.event_stops es join public.events e on e.id = es.event_id
                 where es.drop_id = p_drop and private.event_live(e))
      then true
    else coalesce((select private.rarity_roll(p_drop, o.rarity, p_user)
                   from public.offers o join public.drops d on d.id = o.drop_id
                   where o.drop_id = p_drop and d.type = 'offer'), true)
  end;
$$;

-- A trail or tour as a player sees it (as in trails, with tours): a tour's stops
-- all have their names and places, each done or not, and its next stop is the
-- nearest one not captured yet.
create or replace function private.trail_play_json(t public.trails, p_user uuid, p_here extensions.geography)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', t.id,
    'kind', t.kind,
    'title', t.title,
    'description', t.description,
    'awardTitle', t.award_title,
    'owner', (select jsonb_build_object('name', coalesce(p.display_name, 'Someone'), 'kind', p.kind)
              from public.profiles p where p.id = t.owner_id),
    'count', c.n,
    'reached', r.reached,
    'award', (select jsonb_build_object('number', a.number, 'at', a.at)
              from public.trail_awards a where a.trail_id = t.id and a.user_id = p_user),
    'stops', coalesce((
      select jsonb_agg(jsonb_build_object(
               'position', s.position,
               'title', case when t.kind = 'tour' or s.position <= r.reached + 1 then d.title end,
               'done', case when t.kind = 'tour'
                         then exists (select 1 from public.inventory i
                                      where i.drop_id = s.drop_id and i.captured_by = p_user and i.source = 'capture')
                         else s.position <= r.reached end,
               'lat', case when t.kind = 'tour' then d.lat end,
               'lng', case when t.kind = 'tour' then d.lng end) order by s.position)
      from public.trail_stops s join public.drops d on d.id = s.drop_id
      where s.trail_id = t.id), '[]'::jsonb),
    'next', (select public.drop_to_json(d) || jsonb_build_object(
                      'distance', round(extensions.st_distance(d.geom::extensions.geography, p_here)::numeric, 1),
                      'captured', false, 'mine', false)
             from public.trail_stops s join public.drops d on d.id = s.drop_id
             where s.trail_id = t.id and public.drop_on_map(d)
               and case when t.kind = 'tour'
                     then not exists (select 1 from public.inventory i
                                      where i.drop_id = s.drop_id and i.captured_by = p_user and i.source = 'capture')
                     else s.position = r.reached + 1 end
             order by extensions.st_distance(d.geom::extensions.geography, p_here)
             limit 1))
  from (select private.trail_reached(t.id, p_user) as reached) r,
       (select count(*)::integer as n from public.trail_stops s where s.trail_id = t.id) c;
$$;

-- ---------------------------------------------------------------------------
-- Friends
-- ---------------------------------------------------------------------------

-- The signed-in player's friends (with unread notes and the last one), the
-- requests waiting each way, and who they've blocked.
create function public.my_friends()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'handle', (select p.handle from public.profiles p where p.id = me.id),
    'friends', coalesce((
      select jsonb_agg(private.player_card(f.friend_id) || jsonb_build_object(
               'since', f.since,
               'unread', (select count(*) from public.notes n
                          where n.from_id = f.friend_id and n.to_id = me.id and n.read_at is null and not n.hidden),
               'last', l.note)
             order by coalesce(l.at, f.since) desc)
      from public.friends f
      left join lateral (
        select jsonb_build_object('body', n.body, 'at', n.created_at, 'mine', n.from_id = me.id, 'gift', n.item is not null) as note,
               n.created_at as at
        from public.notes n
        where ((n.from_id = me.id and n.to_id = f.friend_id) or (n.from_id = f.friend_id and n.to_id = me.id and not n.hidden))
        order by n.created_at desc
        limit 1) l on true
      where f.user_id = me.id), '[]'::jsonb),
    'incoming', coalesce((select jsonb_agg(private.player_card(r.from_id) || jsonb_build_object('at', r.created_at)
                                           order by r.created_at desc)
                          from public.friend_requests r where r.to_id = me.id), '[]'::jsonb),
    'outgoing', coalesce((select jsonb_agg(private.player_card(r.to_id) || jsonb_build_object('at', r.created_at)
                                           order by r.created_at desc)
                          from public.friend_requests r where r.from_id = me.id), '[]'::jsonb),
    'blocked', coalesce((select jsonb_agg(private.player_card(b.blocked_id) order by b.created_at desc)
                         from public.blocks b where b.user_id = me.id), '[]'::jsonb))
  from (select (select auth.uid()) as id) me
  where me.id is not null;
$$;

-- Asks a player to be friends, by their trading name. If they asked first, you're friends now.
create function public.request_friend(handle text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_them uuid;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  select p.id into v_them from public.profiles p where p.handle = lower(btrim(coalesce(request_friend.handle, '')));
  -- Someone who blocked you can't be found.
  if v_them is null or exists (select 1 from public.blocks b where b.user_id = v_them and b.blocked_id = me) then
    raise exception 'player_not_found' using errcode = 'P0001';
  end if;
  if v_them = me then
    raise exception 'own_handle' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.blocks b where b.user_id = me and b.blocked_id = v_them) then
    raise exception 'player_blocked' using errcode = 'P0001';
  end if;
  if private.are_friends(me, v_them) then
    raise exception 'already_friends' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.friend_requests r where r.from_id = v_them and r.to_id = me) then
    perform private.befriend(me, v_them);
    return public.my_friends();
  end if;
  if (select count(*) from public.friend_requests r where r.from_id = me) >= 50 then
    raise exception 'limit_requests' using errcode = 'P0001';
  end if;
  insert into public.friend_requests (from_id, to_id) values (me, v_them) on conflict do nothing;
  return public.my_friends();
end;
$$;

-- Accepts or declines a friend request.
create function public.answer_friend(user_id uuid, accept boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if not exists (select 1 from public.friend_requests r where r.from_id = answer_friend.user_id and r.to_id = me) then
    raise exception 'request_not_found' using errcode = 'P0001';
  end if;
  if coalesce(answer_friend.accept, false) then
    perform private.befriend(me, answer_friend.user_id);
  else
    delete from public.friend_requests r where r.from_id = answer_friend.user_id and r.to_id = me;
  end if;
  return public.my_friends();
end;
$$;

-- Unfriends a player, or takes back a request to them.
create function public.remove_friend(user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  delete from public.friends f
  where (f.user_id = me and f.friend_id = remove_friend.user_id) or (f.user_id = remove_friend.user_id and f.friend_id = me);
  delete from public.friend_requests r
  where (r.from_id = me and r.to_id = remove_friend.user_id) or (r.from_id = remove_friend.user_id and r.to_id = me);
  return public.my_friends();
end;
$$;

-- Blocks a player: no friendship, no requests, no notes, and they can't find you.
create function public.block_player(user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if block_player.user_id is null or block_player.user_id = me
     or not exists (select 1 from public.profiles p where p.id = block_player.user_id) then
    raise exception 'player_not_found' using errcode = 'P0001';
  end if;
  insert into public.blocks (user_id, blocked_id) values (me, block_player.user_id) on conflict do nothing;
  perform public.remove_friend(block_player.user_id);
  return public.my_friends();
end;
$$;

create function public.unblock_player(user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.blocks b where b.user_id = auth.uid() and b.blocked_id = unblock_player.user_id;
  return public.my_friends();
end;
$$;

-- Sends a friend a note: text, an item from the bag as a gift, or both.
create function public.send_note(to_id uuid, body text default '', item_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_body text := btrim(coalesce(send_note.body, ''));
  v_item public.inventory;
  v_item_json jsonb;
  v_note public.notes;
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
    if not v_item.tradeable then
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
    v_item_json := public.item_to_json(v_item);
  end if;

  insert into public.notes (from_id, to_id, body, item, item_id)
  values (me, send_note.to_id, v_body, v_item_json, v_item.id)
  returning * into v_note;
  return private.note_json(v_note, me);
end;
$$;

-- The notes with one friend, oldest first (the last 100), and marks theirs read.
create function public.my_notes(friend_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if not private.are_friends(me, my_notes.friend_id) then
    raise exception 'not_friends' using errcode = 'P0001';
  end if;
  update public.notes n set read_at = now()
  where n.from_id = my_notes.friend_id and n.to_id = me and n.read_at is null;
  return jsonb_build_object(
    'friend', private.player_card(my_notes.friend_id),
    'notes', coalesce((
      select jsonb_agg(x.j order by x.at)
      from (select private.note_json(n, me) as j, n.created_at as at
            from public.notes n
            where (n.from_id = me and n.to_id = my_notes.friend_id)
               or (n.from_id = my_notes.friend_id and n.to_id = me and not n.hidden)
            order by n.created_at desc
            limit 100) x), '[]'::jsonb));
end;
$$;

-- Reports a note you got: it's hidden from you and kept for staff.
create function public.report_note(note_id uuid, reason text default '')
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if not exists (select 1 from public.notes n where n.id = report_note.note_id and n.to_id = me) then
    raise exception 'note_not_found' using errcode = 'P0001';
  end if;
  insert into public.note_reports (note_id, reporter_id, reason)
  values (report_note.note_id, me, left(btrim(coalesce(report_note.reason, '')), 300))
  on conflict do nothing;
  update public.notes n set hidden = true where n.id = report_note.note_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Copied from earlier migrations, with friends (and tours) in them
-- ---------------------------------------------------------------------------

-- Capturing (as in testers_and_mock_locations): a friends-only drop, for its maker's friends.
create or replace function public.capture(drop_id text, lat double precision, lng double precision, accuracy_m real default 10,
                               mock boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_testing boolean := private.testing(auth.uid());
  v_drop public.drops;
  v_offer public.offers;
  v_stats public.player_stats;
  v_here extensions.geography;
  v_seconds double precision;
  v_limit integer := 1;
  v_take boolean := false;
  v_sold_out boolean := false;
  v_stage record;
  v_progress public.quest_progress;
  v_advance boolean := false;
  v_event record;
  v_event_ids text[] := '{}';
  v_found text[];
  v_total integer;
  v_item public.inventory;
  v_reward public.inventory;
  v_xp integer := 0;
  v_points integer := 0;
  v_gain integer;
  v_ever integer;
  v_kept integer;
  v_quest_json jsonb;
  v_events_json jsonb := '[]'::jsonb;
  v_rewards_json jsonb := '[]'::jsonb;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if capture.lat is null or capture.lng is null
     or capture.lat not between -85 and 85 or capture.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(capture.mock, false) and not private.testing(me) then
    raise exception 'mock_location' using errcode = 'P0001';
  end if;
  if coalesce(capture.accuracy_m, 1000) > 100 then
    raise exception 'location_unclear' using errcode = 'P0001';
  end if;
  v_here := private.point(capture.lat, capture.lng);

  -- One capture at a time per player.
  insert into public.player_stats (user_id) values (me) on conflict (user_id) do nothing;
  select * into v_stats from public.player_stats s where s.user_id = me for update;

  select * into v_drop from public.drops d where d.id = capture.drop_id;
  if v_drop.id is null or not private.drop_live_for(v_drop, me) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;
  if v_drop.owner_id = me then
    raise exception 'own_drop' using errcode = 'P0001';
  end if;

  if extensions.st_distance(v_drop.geom::extensions.geography, v_here)
     > 40 + least(greatest(coalesce(capture.accuracy_m, 0), 0), 30) then
    raise exception 'too_far' using errcode = 'P0001';
  end if;

  -- In test mode a tester may jump from place to place.
  if v_stats.last_capture_at > now() - interval '1 hour' and not v_testing then
    v_seconds := greatest(extract(epoch from now() - v_stats.last_capture_at), 1);
    if extensions.st_distance(private.point(v_stats.last_lat, v_stats.last_lng), v_here) / v_seconds > 70 then
      raise exception 'moving_too_fast' using errcode = 'P0001';
    end if;
  end if;

  if (select count(*) from public.inventory i
      where i.captured_by = me and i.source = 'capture' and i.created_at > now() - interval '1 day') >= 100 then
    raise exception 'limit_captures' using errcode = 'P0001';
  end if;

  -- Its quest stage, if it's in an active quest.
  select s.quest_id, s.position, q.stage_count into v_stage
  from public.quest_stages s join public.quests q on q.id = s.quest_id
  where s.drop_id = v_drop.id and q.status = 'active'
  limit 1;
  if v_stage.quest_id is not null then
    select * into v_progress from public.quest_progress g
    where g.quest_id = v_stage.quest_id and g.user_id = me for update;
    if v_stage.position > 1 and coalesce(v_progress.stage, 0) < v_stage.position - 1 then
      raise exception 'quest_locked' using errcode = 'P0001';
    end if;
    v_advance := coalesce(v_progress.stage, 0) = v_stage.position - 1 and v_progress.completed_at is null;
  end if;

  if not private.drop_shown(v_drop.id, me) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;

  -- Events it's a stop of, where it's the player's next find.
  for v_event in
    select e.id, e.format, es.position,
           coalesce(g.found, '{}') as found_ids
    from public.event_stops es
    join public.events e on e.id = es.event_id
    left join public.event_progress g on g.event_id = e.id and g.user_id = me
    where es.drop_id = v_drop.id and private.event_live(e)
      and g.completed_at is null
      and not (v_drop.id = any (coalesce(g.found, '{}')))
  loop
    if v_event.format = 'hunt' or v_event.position = coalesce(array_length(v_event.found_ids, 1), 0) + 1 then
      v_event_ids := v_event_ids || v_event.id;
    end if;
  end loop;

  -- A new item?
  if v_drop.type = 'offer' then
    select * into v_offer from public.offers o where o.drop_id = v_drop.id;
    v_limit := v_offer.per_person;
  end if;
  -- What they threw away doesn't count: it can be captured again. Everything
  -- else they got from it does: held, left on the map, redeemed or traded.
  select count(*), count(*) filter (where i.status <> 'discarded') into v_ever, v_kept
  from public.inventory i
  where i.drop_id = v_drop.id and i.captured_by = me and i.source = 'capture';
  if v_kept < v_limit then
    if v_drop.type = 'offer' then
      v_take := private.change_stock(v_drop.id, 1);
      v_sold_out := not v_take;
    else
      v_take := true;
    end if;
  end if;

  if not v_take and not v_advance and cardinality(v_event_ids) = 0 then
    raise exception '%', case when v_sold_out then 'sold_out' else 'already_captured' end using errcode = 'P0001';
  end if;

  if v_take then
    insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
    values (me, v_drop.id, v_drop.owner_id, v_drop.type, v_offer.rarity, coalesce(v_offer.tradeable, true),
            private.drop_snapshot(v_drop), 'capture', me)
    returning * into v_item;
    -- XP once for each capture allowed: capturing again what they threw away earns none.
    if v_ever < v_limit then
      v_gain := private.capture_xp(v_drop.type, v_offer.rarity);
      perform private.award(me, v_gain, 0, 'capture', v_drop.id);
      v_xp := v_xp + v_gain;
    end if;
  end if;

  if v_advance then
    insert into public.quest_progress as g (quest_id, user_id, stage)
    values (v_stage.quest_id, me, v_stage.position)
    on conflict (quest_id, user_id) do update set stage = excluded.stage, updated_at = now()
    returning g.* into v_progress;
    perform private.award(me, 25, 0, 'quest_stage', v_drop.id, v_stage.quest_id);
    v_xp := v_xp + 25;
    if v_stage.position = v_stage.stage_count then
      update public.quest_progress g set completed_at = now()
      where g.quest_id = v_stage.quest_id and g.user_id = me
      returning g.* into v_progress;
      perform private.award(me, 300, 100, 'quest_complete', v_drop.id, v_stage.quest_id);
      v_xp := v_xp + 300;
      v_points := v_points + 100;
    end if;
    v_quest_json := jsonb_build_object('id', v_stage.quest_id, 'stage', v_progress.stage,
                                       'stageCount', v_stage.stage_count, 'completed', v_progress.completed_at is not null);
  end if;

  for v_event in
    select e.*, (select count(*) from public.event_stops x where x.event_id = e.id) as total
    from public.events e where e.id = any (v_event_ids)
  loop
    insert into public.event_progress as g (event_id, user_id, found)
    values (v_event.id, me, array[v_drop.id])
    on conflict (event_id, user_id) do update set found = g.found || v_drop.id
    returning g.found into v_found;
    perform private.award(me, v_event.stop_xp, 0, 'event_stop', v_drop.id, null, v_event.id);
    v_xp := v_xp + v_event.stop_xp;

    if cardinality(v_found) >= v_event.total then
      update public.event_progress g set completed_at = now() where g.event_id = v_event.id and g.user_id = me;
      perform private.award(me, v_event.bonus_xp, v_event.bonus_points, 'event_complete', null, null, v_event.id);
      v_xp := v_xp + v_event.bonus_xp;
      v_points := v_points + v_event.bonus_points;
      -- The reward, while it lasts.
      if v_event.reward_drop_id is not null and private.change_stock(v_event.reward_drop_id, 1) then
        insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
        select me, d.id, d.owner_id, 'offer', o.rarity, o.tradeable, private.drop_snapshot(d), 'reward', me
        from public.drops d join public.offers o on o.drop_id = d.id
        where d.id = v_event.reward_drop_id
        returning * into v_reward;
        if v_reward.id is not null then
          v_rewards_json := v_rewards_json || public.item_to_json(v_reward);
        end if;
      end if;
    end if;
    v_events_json := v_events_json || jsonb_build_object(
      'id', v_event.id, 'found', cardinality(v_found), 'total', v_event.total,
      'completed', cardinality(v_found) >= v_event.total);
  end loop;

  update public.player_stats s set
    -- Test-mode captures don't move the last place, so turning test mode off
    -- measures from where the tester really was.
    last_lat = case when v_testing then s.last_lat else capture.lat end,
    last_lng = case when v_testing then s.last_lng else capture.lng end,
    last_capture_at = case when v_testing then s.last_capture_at else now() end,
    captures = s.captures + case when v_take then 1 else 0 end, updated_at = now()
  where s.user_id = me;

  return jsonb_build_object(
    'item', case when v_item.id is not null then public.item_to_json(v_item) end,
    'xp', v_xp,
    'points', v_points,
    'quest', v_quest_json,
    'events', v_events_json,
    'rewards', v_rewards_json,
    'player', public.player_json(me));
end;
$$;

-- Taking your own drop back (as in trails): friends-only drops too.
create or replace function public.take_back_drop(drop_id text, lat double precision, lng double precision, accuracy_m real default 10,
                                                 mock boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_drop public.drops;
  v_item public.inventory;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if take_back_drop.lat is null or take_back_drop.lng is null
     or take_back_drop.lat not between -85 and 85 or take_back_drop.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(take_back_drop.mock, false) and not private.testing(me) then
    raise exception 'mock_location' using errcode = 'P0001';
  end if;
  if coalesce(take_back_drop.accuracy_m, 1000) > 100 then
    raise exception 'location_unclear' using errcode = 'P0001';
  end if;

  select * into v_drop from public.drops d where d.id = take_back_drop.drop_id for update;
  if v_drop.id is null or v_drop.owner_id is distinct from me or not private.drop_live_for(v_drop, me) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;
  if v_drop.type = 'offer' then
    raise exception 'own_offer' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.quest_stages s join public.quests q on q.id = s.quest_id
             where s.drop_id = v_drop.id and q.status = 'active')
     or exists (select 1 from public.event_stops es join public.events e on e.id = es.event_id
                where es.drop_id = v_drop.id and private.event_live(e))
     or exists (select 1 from public.trail_stops t where t.drop_id = v_drop.id) then
    raise exception 'drop_in_use' using errcode = 'P0001';
  end if;
  if extensions.st_distance(v_drop.geom::extensions.geography, private.point(take_back_drop.lat, take_back_drop.lng))
     > 40 + least(greatest(coalesce(take_back_drop.accuracy_m, 0), 0), 30) then
    raise exception 'too_far' using errcode = 'P0001';
  end if;

  -- Into the bag first: a full bag stops it here, with the drop still on the map.
  insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
  values (me, v_drop.id, v_drop.owner_id, v_drop.type, null, true, private.drop_snapshot(v_drop), 'pick_up', me)
  returning * into v_item;
  update public.drops d set paused = true where d.id = v_drop.id;

  insert into public.player_stats (user_id) values (me) on conflict (user_id) do nothing;
  return jsonb_build_object('item', public.item_to_json(v_item), 'xp', 0, 'player', public.player_json(me));
end;
$$;

-- Leaving an item on the map (as in testers_and_mock_locations), for everyone or only your friends.
drop function public.drop_item(uuid, double precision, double precision, boolean);
create function public.drop_item(item_id uuid, lat double precision, lng double precision, mock boolean default false,
                                 for_friends boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_item public.inventory := private.my_item(drop_item.item_id);
begin
  if drop_item.lat is null or drop_item.lng is null
     or drop_item.lat not between -85 and 85 or drop_item.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(drop_item.mock, false) and not private.testing(me) then
    raise exception 'mock_location' using errcode = 'P0001';
  end if;
  if not v_item.tradeable then
    raise exception 'not_tradeable' using errcode = 'P0001';
  end if;
  if (select count(*) from public.loose_items l where l.dropped_by = me) >= 20 then
    raise exception 'limit_dropped' using errcode = 'P0001';
  end if;
  update public.inventory i set status = 'dropped', for_trade = false, updated_at = now()
  where i.id = v_item.id returning * into v_item;
  delete from public.redemptions r where r.item_id = v_item.id and r.confirmed_at is null;
  insert into public.loose_items (item_id, dropped_by, lat, lng, expires_at, for_friends)
  values (v_item.id, me, drop_item.lat, drop_item.lng, now() + interval '7 days', coalesce(drop_item.for_friends, false));
  return public.item_to_json(v_item);
end;
$$;

-- Picking an item up (as in testers_and_mock_locations): one left for friends, only by them.
create or replace function public.pick_up_item(item_id uuid, lat double precision, lng double precision, accuracy_m real default 10,
                                    mock boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_loose public.loose_items;
  v_item public.inventory;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if pick_up_item.lat is null or pick_up_item.lng is null then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  if coalesce(pick_up_item.mock, false) and not private.testing(me) then
    raise exception 'mock_location' using errcode = 'P0001';
  end if;
  if coalesce(pick_up_item.accuracy_m, 1000) > 100 then
    raise exception 'location_unclear' using errcode = 'P0001';
  end if;
  select * into v_loose from public.loose_items l where l.item_id = pick_up_item.item_id for update;
  if v_loose.item_id is null or v_loose.expires_at <= now()
     or (v_loose.for_friends and v_loose.dropped_by <> me and not private.are_friends(v_loose.dropped_by, me)) then
    raise exception 'not_available' using errcode = 'P0001';
  end if;
  if extensions.st_distance(v_loose.geom::extensions.geography, private.point(pick_up_item.lat, pick_up_item.lng))
     > 40 + least(greatest(coalesce(pick_up_item.accuracy_m, 0), 0), 30) then
    raise exception 'too_far' using errcode = 'P0001';
  end if;

  delete from public.loose_items l where l.item_id = v_loose.item_id;
  update public.inventory i set
    owner_id = me, status = 'held',
    source = case when v_loose.dropped_by = me then i.source else 'pick_up' end,
    updated_at = now()
  where i.id = v_loose.item_id and i.status = 'dropped'
  returning * into v_item;
  if v_item.id is null then
    raise exception 'not_available' using errcode = 'P0001';
  end if;

  insert into public.player_stats (user_id) values (me) on conflict (user_id) do nothing;
  if v_loose.dropped_by <> me then
    perform private.award(me, 5, 0, 'pick_up', v_item.drop_id);
  end if;
  return jsonb_build_object('item', public.item_to_json(v_item), 'xp', case when v_loose.dropped_by <> me then 5 else 0 end,
                            'player', public.player_json(me));
end;
$$;

-- Nearby (as in trails): friends-only drops and items for friends, `friend` on
-- what friends left, every stop of a tour from afar, and `social` (friend
-- requests waiting, notes unread).
create or replace function public.app_nearby(lat double precision, lng double precision, radius_m integer default 500)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_here extensions.geography;
  v_radius integer := least(greatest(coalesce(radius_m, 500), 50), (private.player_limits(me)).sight_m);
begin
  if app_nearby.lat is null or app_nearby.lng is null
     or app_nearby.lat not between -85 and 85 or app_nearby.lng not between -180 and 180 then
    raise exception 'bad_location' using errcode = 'P0001';
  end if;
  v_here := private.point(app_nearby.lat, app_nearby.lng);

  return jsonb_build_object(
    'radius', v_radius,
    'drops', coalesce((
      select jsonb_agg(x.j order by x.dist)
      from (
        select public.drop_to_json(d) || jsonb_build_object(
                 'distance', round(m.dist::numeric, 1),
                 'captured', me is not null and exists (
                   select 1 from public.inventory i where i.drop_id = d.id and i.captured_by = me and i.source = 'capture'
                     and i.status <> 'discarded'),
                 'mine', d.owner_id = me,
                 'friend', me is not null and d.owner_id <> me and private.are_friends(d.owner_id, me),
                 'quest', (select jsonb_build_object('id', q.id, 'name', q.name, 'position', s.position, 'stageCount', q.stage_count)
                           from public.quest_stages s join public.quests q on q.id = s.quest_id
                           where s.drop_id = d.id and q.status = 'active' limit 1),
                 'events', (select jsonb_agg(jsonb_build_object('id', e.id, 'title', e.title, 'position', es.position))
                            from public.event_stops es join public.events e on e.id = es.event_id
                            where es.drop_id = d.id and private.event_live(e))) as j,
               m.dist
        from public.drops d
        cross join lateral (select extensions.st_distance(d.geom::extensions.geography, v_here) as dist) m
        where extensions.st_dwithin(d.geom::extensions.geography, v_here, v_radius)
          and private.drop_live_for(d, me)
          and private.drop_shown(d.id, me)
        order by m.dist
        limit 200) x), '[]'::jsonb),
    'far', coalesce((
      select jsonb_agg(x.j order by x.dist)
      from (
        select public.drop_to_json(d) || jsonb_build_object(
                 'distance', round(m.dist::numeric, 1), 'captured', false, 'mine', false, 'far', true) as j,
               m.dist
        from public.drops d
        cross join lateral (select extensions.st_distance(d.geom::extensions.geography, v_here) as dist) m
        left join public.trail_stops t on t.drop_id = d.id
        left join public.trails tr on tr.id = t.trail_id
        where d.id in (select s.drop_id from public.trail_stops s
                       union all
                       select k.drop_id from public.collectibles k where k.on_map)
          and extensions.st_dwithin(d.geom::extensions.geography, v_here, 50000)
          and m.dist > v_radius
          and public.drop_on_map(d)
          and (me is null or d.owner_id <> me)
          and not (me is not null and exists (
                     select 1 from public.inventory i where i.drop_id = d.id and i.captured_by = me and i.source = 'capture'))
          and case
                when t.drop_id is null then m.dist <= 10000
                when t.position = 1 or tr.kind = 'tour' then m.dist <= 10000
                else me is not null and private.trail_reached(t.trail_id, me) = t.position - 1
              end
        order by m.dist
        limit 100) x), '[]'::jsonb),
    'items', coalesce((
      select jsonb_agg(x.j order by x.dist)
      from (
        select jsonb_build_object(
                 'id', i.id, 'kind', i.kind, 'rarity', i.rarity, 'title', i.snapshot ->> 'title', 'drop', i.snapshot,
                 'placement', jsonb_build_object('lat', l.lat, 'lng', l.lng),
                 'distance', round(m.dist::numeric, 1), 'droppedAt', l.dropped_at, 'mine', l.dropped_by = me,
                 'forFriends', l.for_friends,
                 'friend', me is not null and l.dropped_by <> me and private.are_friends(l.dropped_by, me)) as j,
               m.dist
        from public.loose_items l
        join public.inventory i on i.id = l.item_id
        cross join lateral (select extensions.st_distance(l.geom::extensions.geography, v_here) as dist) m
        where extensions.st_dwithin(l.geom::extensions.geography, v_here, v_radius)
          and l.expires_at > now() and i.status = 'dropped'
          and (not l.for_friends or l.dropped_by = me or private.are_friends(l.dropped_by, me))
        order by m.dist
        limit 100) x), '[]'::jsonb),
    'quests', coalesce((
      select jsonb_agg(public.quest_to_json(q) || jsonb_build_object(
               'progress', (select jsonb_build_object('stage', g.stage, 'completedAt', g.completed_at)
                            from public.quest_progress g where g.quest_id = q.id and g.user_id = me)))
      from public.quests q
      where q.status = 'active'
        and exists (select 1 from public.quest_stages s join public.drops d on d.id = s.drop_id
                    where s.quest_id = q.id and s.position = 1
                      and extensions.st_dwithin(d.geom::extensions.geography, v_here, v_radius))), '[]'::jsonb),
    'events', coalesce((
      select jsonb_agg(public.event_to_json(e, me))
      from public.events e
      where private.event_live(e)
        and exists (select 1 from public.event_stops s join public.drops d on d.id = s.drop_id
                    where s.event_id = e.id
                      and extensions.st_dwithin(d.geom::extensions.geography, v_here, v_radius))), '[]'::jsonb),
    'social', case when me is not null then jsonb_build_object(
      'requests', (select count(*) from public.friend_requests r where r.to_id = me),
      'unread', (select count(*) from public.notes n
                 where n.to_id = me and n.read_at is null and not n.hidden
                   and private.are_friends(n.from_id, me))) end,
    'player', case when me is not null then public.player_json(me) end);
end;
$$;

-- Drops (as in trails): a trail stop says whether it's a trail or a tour.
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
                      'rarity', k.rarity, 'copies', k.copies, 'onMap', k.on_map,
                      'remaining', greatest(k.copies - coalesce((select dc.copies from private.drop_copies dc where dc.drop_id = d.id), 0), 0))
                    from public.collectibles k join public.collections c on c.id = k.collection_id
                    where k.drop_id = d.id and d.type = 'object'),
    'trail', (select jsonb_build_object(
                'trailId', t.id, 'trail', t.title, 'kind', t.kind, 'position', s.position,
                'count', (select count(*) from public.trail_stops x where x.trail_id = t.id))
              from public.trail_stops s join public.trails t on t.id = s.trail_id
              where s.drop_id = d.id),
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

-- Trails on the website (as in trails), with their kind.
create or replace function private.trail_json(t public.trails)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', t.id,
    'title', t.title,
    'kind', t.kind,
    'description', t.description,
    'awardTitle', t.award_title,
    'createdAt', t.created_at,
    'finished', (select count(*) from public.trail_awards a where a.trail_id = t.id),
    'started', (select count(distinct i.captured_by)
                from public.trail_stops s join public.inventory i on i.drop_id = s.drop_id and i.source = 'capture'
                where s.trail_id = t.id and s.position = 1),
    'stops', coalesce((
      select jsonb_agg(jsonb_build_object(
               'dropId', d.id, 'title', d.title, 'type', d.type, 'position', s.position, 'objectId', d.object_id,
               'review', d.review, 'paused', d.paused, 'onMap', public.drop_on_map(d), 'lat', d.lat, 'lng', d.lng)
             order by s.position)
      from public.trail_stops s join public.drops d on d.id = s.drop_id
      where s.trail_id = t.id), '[]'::jsonb));
$$;

create or replace function public.save_trail(payload jsonb)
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
  v_award text := btrim(coalesce(payload ->> 'awardTitle', ''));
  v_kind text := coalesce(payload ->> 'kind', 'trail');
  v_staff boolean;
  v_row public.trails;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  select coalesce(p.is_staff, false) into v_staff from public.profiles p where p.id = me;
  if not v_staff and public.account_standing(me) = 'suspended' then
    raise exception 'account_suspended' using errcode = 'P0001';
  end if;
  if v_title = '' or char_length(v_title) > 60 then
    raise exception 'trail_title' using errcode = 'P0001';
  end if;
  if char_length(v_description) > 400 then
    raise exception 'trail_description' using errcode = 'P0001';
  end if;
  if v_kind not in ('trail', 'tour') then
    raise exception 'bad_kind' using errcode = 'P0001';
  end if;
  if v_award = '' then
    v_award := left(v_title, 51) || ' complete';
  end if;
  if char_length(v_award) > 60 then
    raise exception 'award_title' using errcode = 'P0001';
  end if;

  if v_id is null then
    if not v_staff and (select count(*) from public.trails t where t.owner_id = me) >= (public.plan_of(me)).trails then
      raise exception 'limit_trails' using errcode = 'P0001';
    end if;
    insert into public.trails (owner_id, title, description, award_title, kind)
    values (me, v_title, v_description, v_award, v_kind)
    returning * into v_row;
  else
    update public.trails t
    set title = v_title, description = v_description, award_title = v_award, kind = v_kind, updated_at = now()
    where t.id = v_id and t.owner_id = me
    returning * into v_row;
    if v_row.id is null then
      raise exception 'trail_not_found' using errcode = 'P0001';
    end if;
  end if;
  return private.trail_json(v_row);
end;
$$;

-- A drop by its id (as in people_review_and_strikes): a friends-only one only for
-- its maker and the maker's friends.
create or replace function public.public_drop(drop_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select public.drop_to_json(d)
  from public.drops d
  where d.id = drop_id and d.review = 'approved' and not d.paused
    and not exists (select 1 from public.profiles p where p.id = d.owner_id and p.strikes >= 3)
    and (d.audience <> 'friends' or d.owner_id = (select auth.uid()) or private.are_friends(d.owner_id, (select auth.uid())));
$$;

revoke execute on function public.drop_item(uuid, double precision, double precision, boolean, boolean) from public, anon;
revoke execute on function public.my_friends() from public, anon;
revoke execute on function public.request_friend(text) from public, anon;
revoke execute on function public.answer_friend(uuid, boolean) from public, anon;
revoke execute on function public.remove_friend(uuid) from public, anon;
revoke execute on function public.block_player(uuid) from public, anon;
revoke execute on function public.unblock_player(uuid) from public, anon;
revoke execute on function public.send_note(uuid, text, uuid) from public, anon;
revoke execute on function public.my_notes(uuid) from public, anon;
revoke execute on function public.report_note(uuid, text) from public, anon;
grant execute on function public.drop_item(uuid, double precision, double precision, boolean, boolean) to authenticated;
grant execute on function public.my_friends() to authenticated;
grant execute on function public.request_friend(text) to authenticated;
grant execute on function public.answer_friend(uuid, boolean) to authenticated;
grant execute on function public.remove_friend(uuid) to authenticated;
grant execute on function public.block_player(uuid) to authenticated;
grant execute on function public.unblock_player(uuid) to authenticated;
grant execute on function public.send_note(uuid, text, uuid) to authenticated;
grant execute on function public.my_notes(uuid) to authenticated;
grant execute on function public.report_note(uuid, text) to authenticated;
