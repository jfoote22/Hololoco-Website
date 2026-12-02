-- Events as a list (asked for 2026-11-30). Events leave the bag and AR: from
-- anywhere, a player adds an event to their list ("added") or marks it
-- ("interested"), and finds it again on the app's Events screen, with its when and
-- where, its page and its tickets.
--
--  * Events the player captured before (the bag's events shelf) move to their list
--    as added, and leave the bag.
--  * Capturing an event (a found event's drop) now answers event_add_instead.
--  * A list holds up to 200 events.

create table public.event_marks (
  user_id uuid not null references public.profiles (id) on delete cascade,
  drop_id text not null references public.drops (id) on delete cascade,
  status text not null check (status in ('added', 'interested')),
  created_at timestamptz not null default now(),
  primary key (user_id, drop_id)
);
create index event_marks_drop_idx on public.event_marks (drop_id);

alter table public.event_marks enable row level security;
revoke all on table public.event_marks from anon, authenticated;

-- Events found before: onto the list, and out of the bag.
insert into public.event_marks (user_id, drop_id, status, created_at)
select distinct on (i.owner_id, i.drop_id) i.owner_id, i.drop_id, 'added', i.created_at
from public.inventory i
join public.drops d on d.id = i.drop_id and d.found_event_id is not null
where i.status = 'held'
order by i.owner_id, i.drop_id, i.created_at
on conflict do nothing;

update public.inventory i set status = 'discarded', for_trade = false, updated_at = now()
where i.status = 'held'
  and exists (select 1 from public.drops d where d.id = i.drop_id and d.found_event_id is not null);

-- Events aren't captured anymore: they're added to a list.
create function public.inventory_no_events()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.source = 'capture' and new.drop_id is not null
     and exists (select 1 from public.drops d where d.id = new.drop_id and d.found_event_id is not null) then
    raise exception 'event_add_instead' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

revoke execute on function public.inventory_no_events() from public, anon, authenticated;

create trigger inventory_no_events
  before insert on public.inventory
  for each row execute function public.inventory_no_events();

-- Adds an event to the player's list (added or interested), or takes it off (status null).
create function public.mark_event(drop_id text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  v_drop public.drops;
begin
  if me is null then
    raise exception 'sign_in_needed' using errcode = 'P0001';
  end if;
  if mark_event.status is not null and mark_event.status not in ('added', 'interested') then
    raise exception 'bad_status' using errcode = 'P0001';
  end if;
  if mark_event.status is null then
    delete from public.event_marks m where m.user_id = me and m.drop_id = mark_event.drop_id;
    return jsonb_build_object('dropId', mark_event.drop_id, 'status', null);
  end if;

  select * into v_drop from public.drops d where d.id = mark_event.drop_id;
  if v_drop.id is null or v_drop.found_event_id is null or not public.drop_on_map(v_drop) then
    raise exception 'not_an_event' using errcode = 'P0001';
  end if;
  if not exists (select 1 from public.event_marks m where m.user_id = me and m.drop_id = v_drop.id)
     and (select count(*) from public.event_marks m where m.user_id = me) >= 200 then
    raise exception 'limit_events' using errcode = 'P0001';
  end if;
  insert into public.event_marks (user_id, drop_id, status) values (me, v_drop.id, mark_event.status)
  on conflict on constraint event_marks_pkey do update set status = excluded.status, created_at = now();
  return jsonb_build_object('dropId', v_drop.id, 'status', mark_event.status);
end;
$$;

-- The player's list: each event's drop, with `mark` (added or interested),
-- `markedAt`, `over` (it has ended) and `live` (still on the map), soonest first.
create function public.my_event_list()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(public.drop_to_json(d) || jsonb_build_object(
           'mark', m.status, 'markedAt', m.created_at, 'over', e.ends_at < now(), 'live', public.drop_on_map(d))
         order by e.starts_at), '[]'::jsonb)
  from public.event_marks m
  join public.drops d on d.id = m.drop_id
  join public.found_events e on e.id = d.found_event_id
  where m.user_id = (select auth.uid());
$$;

revoke execute on function public.mark_event(text, text) from public, anon;
revoke execute on function public.my_event_list() from public, anon;
grant execute on function public.mark_event(text, text) to authenticated;
grant execute on function public.my_event_list() to authenticated;
