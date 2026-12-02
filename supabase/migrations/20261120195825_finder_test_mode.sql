-- The event finder gets a switch, with a test mode: the whole pipeline every morning,
-- small and cheap, while Hololoco isn't live.
--
-- private.finder_mode() is 'off', 'test' or 'live'. Change it in the SQL editor:
--   select private.set_finder_mode('test');
--   off   No searches. The daily job still marks ended events expired.
--   test  One run a morning that searches one topic (the one searched longest ago) for
--         up to ten events, with small requests (supabase/functions/find-events/size.ts).
--         The morning's run is skipped while 5 or more found events are waiting for
--         staff, so nothing is spent on events nobody has looked at.
--   live  The full search: every topic that's due, with no limit on events.
-- Each run keeps the mode it was queued in. This migration leaves the finder off; the
-- live project was switched to test by hand.
--
-- The tick that drives a run now runs only while one is open. found-tick is every five
-- minutes, but private.found_wake switches it on when a run is queued and off once
-- none is open: about six ticks a run, instead of a tick every few minutes all day.
-- Every pg_cron run writes a log row and so forces a 16 MB WAL segment (see
-- 20261118194741_daily_upkeep), so an idle timer is what costs the disk budget.
--
-- found-daily moves to 09:00 UTC, the minute build-quests and play-upkeep run in, so
-- the three share one WAL segment.

alter table public.found_runs add column mode text not null default 'live'
  check (mode in ('test', 'live'));

insert into private.settings (name, value) values ('found_mode', 'off') on conflict (name) do nothing;

create function private.finder_mode()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select s.value from private.settings s where s.name = 'found_mode'), 'off');
$$;

create function private.set_finder_mode(p_mode text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_mode is null or p_mode not in ('off', 'test', 'live') then
    raise exception 'bad_mode' using errcode = 'P0001';
  end if;
  insert into private.settings (name, value) values ('found_mode', p_mode)
  on conflict (name) do update set value = excluded.value;
  return p_mode;
end;
$$;

-- What found_tick did before it woke the Edge Function: events that ended unreviewed,
-- searches that never came back, and runs with nothing left to do.
create function private.found_tidy()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.found_events e set status = 'expired', updated_at = now()
  where e.status = 'pending' and e.ends_at <= now();

  -- A batch can take up to a day; after that, give up on it.
  update public.found_searches s set status = 'failed', error = coalesce(s.error, 'timed_out'), updated_at = now()
  where s.status in ('submitted', 'continue', 'placing') and s.updated_at < now() - interval '26 hours';
  update public.found_runs r set status = 'done', finished_at = now()
  where r.status = 'running'
    and not exists (select 1 from public.found_searches s
                    where s.run_id = r.id and s.status not in ('done', 'failed'));
end;
$$;

-- While a run is open: the tick on, and the Edge Function woken now. Otherwise the tick
-- off. The job is only touched when that changes.
create function private.found_wake()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_open boolean := exists (select 1 from public.found_runs r where r.status <> 'done');
  v_job bigint;
begin
  select j.jobid into v_job from cron.job j
  where j.jobname = 'found-tick' and j.active is distinct from v_open;
  if v_job is not null then
    perform cron.alter_job(job_id := v_job, active := v_open);
  end if;
  if v_open then
    perform private.send_finder();
  end if;
end;
$$;

create or replace function private.found_tick()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.found_tidy();
  perform private.found_wake();
end;
$$;

-- Each morning: a run in the finder's mode for each area that hasn't had one in the last
-- 20 hours, unless the finder is off or, in test mode, 5 or more are still waiting.
create or replace function private.found_daily()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_mode text := private.finder_mode();
begin
  perform private.found_tidy();
  if v_mode in ('test', 'live') then
    insert into public.found_runs (area_id, mode)
    select a.id, v_mode from public.found_areas a
    where a.active
      and not exists (select 1 from public.found_runs r
                      where r.area_id = a.id and r.created_at > now() - interval '20 hours')
      and (v_mode = 'live'
           or (select count(*) from public.found_events e
               where e.area_id = a.id and e.status = 'pending') < 5);
  end if;
  perform private.found_wake();
end;
$$;

-- Staff ask for a run now: refused while the finder is off; in test mode it's a test run.
create or replace function public.run_finder(area text default 'austin')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_run bigint;
  v_mode text := private.finder_mode();
begin
  if not public.is_staff() then
    raise exception 'not_allowed' using errcode = 'P0001';
  end if;
  if v_mode not in ('test', 'live') then
    raise exception 'finder_off' using errcode = 'P0001';
  end if;
  if not exists (select 1 from public.found_areas a where a.id = run_finder.area and a.active) then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.found_runs r where r.area_id = run_finder.area and r.status <> 'done') then
    raise exception 'already_running' using errcode = 'P0001';
  end if;
  insert into public.found_runs (area_id, all_topics, requested_by, mode)
  values (run_finder.area, true, auth.uid(), v_mode)
  returning id into v_run;
  perform private.found_wake();
  return jsonb_build_object('runId', v_run, 'mode', v_mode);
end;
$$;

-- As before, plus the finder's mode and the mode of its last run.
create or replace function public.found_queue(p_status text default 'pending')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_staff() then
    raise exception 'not_allowed' using errcode = 'P0001';
  end if;
  if p_status not in ('pending', 'approved', 'rejected', 'expired') then
    raise exception 'bad_status' using errcode = 'P0001';
  end if;

  return jsonb_build_object(
    'items', coalesce((
      select jsonb_agg(public.found_event_to_json(e)
                       order by case when p_status = 'pending' then e.starts_at end,
                                e.reviewed_at desc nulls last, e.starts_at)
      from (select * from public.found_events e
            where e.status = p_status
            order by case when p_status = 'pending' then e.starts_at end,
                     e.reviewed_at desc nulls last, e.starts_at
            limit 500) e), '[]'::jsonb),
    'counts', (select jsonb_build_object(
                 'pending', count(*) filter (where e.status = 'pending'),
                 'approved', count(*) filter (where e.status = 'approved' and e.ends_at > now()),
                 'rejected', count(*) filter (where e.status = 'rejected'),
                 'expired', count(*) filter (where e.status = 'expired'))
               from public.found_events e),
    'finder', jsonb_build_object(
      'mode', private.finder_mode(),
      'running', exists (select 1 from public.found_runs r where r.status <> 'done'),
      'lastRun', (select jsonb_build_object(
                    'id', r.id, 'mode', r.mode, 'status', r.status, 'createdAt', r.created_at,
                    'finishedAt', r.finished_at,
                    'searches', coalesce((select jsonb_agg(jsonb_build_object(
                                  'topic', s.topic, 'status', s.status, 'added', s.added,
                                  'duplicates', s.duplicates, 'skipped', s.skipped,
                                  'costCents', s.cost_cents, 'error', s.error) order by s.id)
                                from public.found_searches s where s.run_id = r.id), '[]'::jsonb))
                  from public.found_runs r order by r.id desc limit 1),
      'costCents30Days', (select coalesce(sum(s.cost_cents), 0) from public.found_searches s
                          where s.created_at > now() - interval '30 days')));
end;
$$;

revoke execute on function private.finder_mode() from public, anon, authenticated;
revoke execute on function private.set_finder_mode(text) from public, anon, authenticated;
revoke execute on function private.found_tidy() from public, anon, authenticated;
revoke execute on function private.found_wake() from public, anon, authenticated;
-- create or replace keeps the privileges these already had; said again so a replace can
-- never be what opens one up.
revoke execute on function private.found_tick() from public, anon, authenticated;
revoke execute on function private.found_daily() from public, anon, authenticated;
revoke execute on function public.run_finder(text) from public, anon;
revoke execute on function public.found_queue(text) from public, anon;

select cron.alter_job(job_id := (select jobid from cron.job where jobname = 'found-daily'),
                      schedule := '0 9 * * *', active := true);
select cron.alter_job(job_id := (select jobid from cron.job where jobname = 'found-tick'),
                      schedule := '*/5 * * * *');
-- On only if a run is open right now.
select private.found_wake();
