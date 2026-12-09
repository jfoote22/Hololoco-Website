-- A ladder's wait between redemptions in minutes, for test businesses only. The wait is
-- normally whole hours (wait_hours, 20 by default), which a field test can't sit through.
-- wait_minutes is set by hand in the database (no page or function writes it); when set it
-- takes the place of wait_hours, and of the 20-hour wait before a renewed epic coupon.

alter table public.ladders
  add column wait_minutes smallint check (wait_minutes between 0 and 1440);

create or replace function private.redeem_problem(p_item public.inventory)
returns text
language plpgsql stable security definer
set search_path = ''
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
  if p_item.drop_id is not null and coalesce(v_regular.visits, 0) > 0
     and exists (select 1 from public.offers o where o.drop_id = p_item.drop_id and o.welcome) then
    return 'not_first_visit';
  end if;
  -- A renewed epic coupon is for the next day, at the soonest.
  select * into v_ladder from public.ladders l where l.business_id = p_item.business_id and l.active;
  if p_item.source = 'renew' and p_item.created_at > now() - coalesce(make_interval(mins => v_ladder.wait_minutes), interval '20 hours') then
    return 'too_soon';
  end if;
  if v_ladder.business_id is not null
     and v_regular.last_at > now() - coalesce(make_interval(mins => v_ladder.wait_minutes), make_interval(hours => v_ladder.wait_hours)) then
    return 'too_soon';
  end if;
  if (select count(*) from public.redemptions r
      where r.player_id = p_item.owner_id and r.confirmed_at > now() - interval '1 day') >= 20 then
    return 'limit_redemptions';
  end if;
  return null;
end;
$$;
