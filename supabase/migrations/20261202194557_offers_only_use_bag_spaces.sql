-- Only offers use the bag's spaces (asked for 2026-12-02), and awards say what was finished.
--
--  * The bag's spaces (bag_slots, 10 to start) are for offers: coupons worth real goods
--    and services. 3D objects now take none, like collection items, messages and awards.
--    Everything that counts spaces goes through private.space_of: the check when an item
--    comes into the bag, bagUsed, trades and gifts.
--  * An award for finishing a hunt or a community set says which it was (award.kind,
--    'trail' or 'tour'), so the app can show them apart. Awards already given get theirs
--    from their trail.

create or replace function private.space_of(p_kind text, p_snapshot jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select case private.shelf_of(p_kind, p_snapshot)
    when 'offers' then 'bag'
    when 'events' then 'events'
  end;
$$;
revoke execute on function private.space_of(text, jsonb) from public, anon, authenticated;

-- Finishing a hunt or set (as in own_stops_leaving_and_set_review), and its kind on the award.
create or replace function public.inventory_trail_award()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_trail public.trails;
  v_total integer;
  v_number integer;
  v_maker text;
  v_item public.inventory;
begin
  if new.drop_id is null or new.source <> 'capture' or new.captured_by is null then
    return new;
  end if;
  select tr.* into v_trail
  from public.trail_stops s join public.trails tr on tr.id = s.trail_id
  where s.drop_id = new.drop_id;
  if v_trail.id is null or v_trail.owner_id = new.captured_by or v_trail.review <> 'approved' then
    return new;
  end if;
  if exists (select 1 from public.trail_awards a where a.trail_id = v_trail.id and a.user_id = new.captured_by) then
    return new;
  end if;
  select count(*) into v_total from public.trail_stops s where s.trail_id = v_trail.id;
  if v_total = 0 or private.trail_reached(v_trail.id, new.captured_by) < v_total then
    return new;
  end if;

  -- Numbered in the order people finish.
  perform 1 from public.trails tr where tr.id = v_trail.id for update;
  select count(*) + 1 into v_number from public.trail_awards a where a.trail_id = v_trail.id;
  select coalesce(p.display_name, 'Someone') into v_maker from public.profiles p where p.id = v_trail.owner_id;
  insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by, copy_no)
  values (new.captured_by, null, v_trail.owner_id, 'object', null, false,
          jsonb_build_object(
            'type', 'object', 'title', v_trail.award_title,
            'description', 'For finishing ' || v_trail.title || '.',
            'objectId', 'star',
            'owner', jsonb_build_object('name', v_maker, 'kind', null, 'verified', false),
            'award', jsonb_build_object('trailId', v_trail.id, 'trail', v_trail.title, 'kind', v_trail.kind,
                                        'number', v_number, 'count', v_total)),
          'reward', new.captured_by, v_number)
  returning * into v_item;
  insert into public.trail_awards (trail_id, user_id, number, item_id)
  values (v_trail.id, new.captured_by, v_number, v_item.id);
  insert into public.player_stats (user_id) values (new.captured_by) on conflict (user_id) do nothing;
  perform private.award(new.captured_by, 100, 0, 'trail_complete', null);
  return new;
end;
$$;

-- The awards already given: their kind, from their trail.
update public.inventory i
set snapshot = jsonb_set(i.snapshot, '{award,kind}', to_jsonb(t.kind))
from public.trails t
where i.snapshot -> 'award' ->> 'trailId' = t.id::text
  and not (i.snapshot -> 'award' ? 'kind');
