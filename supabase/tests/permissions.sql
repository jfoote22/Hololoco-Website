-- Permission tests for people and drops.
--
-- Run the whole file as one query, as the Supabase SQL editor and the
-- connector's execute_sql do. It runs as a single transaction, so if anything
-- fails nothing is kept. At the end it deletes its test accounts (and with
-- them their drops) and its scratch schema, then lists every test; all should
-- say passed = true.
--
-- Test accounts use example.invalid addresses and spots in the Atlantic.
-- Each "reset role" also clears the signed-in user, so the statements after it
-- run the way the SQL editor does: as the database owner, with no user.

-- Results go in a scratch schema that the clean-up at the end removes.
create schema perm_test;
create table perm_test.results (n serial, test text, passed boolean, detail text);
grant usage on schema perm_test to anon, authenticated;
grant insert, select on perm_test.results to anon, authenticated;
grant usage on sequence perm_test.results_n_seq to anon, authenticated;

-- Four test accounts: a, b and d have finished profiles, c hasn't, s is staff.
insert into auth.users (id, aud, role, email) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'a@example.invalid'),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'b@example.invalid'),
  ('cccccccc-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'c@example.invalid'),
  ('dddddddd-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'd@example.invalid'),
  ('eeeeeeee-0000-4000-8000-000000000005', 'authenticated', 'authenticated', 's@example.invalid');

insert into perm_test.results (test, passed, detail)
select 'a profile is created with each account', count(*) = 5, count(*)::text
from public.profiles where id in (
  'aaaaaaaa-0000-4000-8000-000000000001', 'bbbbbbbb-0000-4000-8000-000000000002',
  'cccccccc-0000-4000-8000-000000000003', 'dddddddd-0000-4000-8000-000000000004',
  'eeeeeeee-0000-4000-8000-000000000005');

update public.profiles set display_name = 'Tester', adult_confirmed_at = now()
where id in ('aaaaaaaa-0000-4000-8000-000000000001', 'bbbbbbbb-0000-4000-8000-000000000002',
             'dddddddd-0000-4000-8000-000000000004', 'eeeeeeee-0000-4000-8000-000000000005');
update public.profiles set is_staff = true where id = 'eeeeeeee-0000-4000-8000-000000000005';

-- A drop as the app sends it. Each test changes what it needs.
select set_config('t.drop', '{
  "type": "object", "title": "Test drop", "description": "", "objectId": "gift",
  "placement": {"lat": 45.0, "lng": -30.0, "height": 2, "size": 4, "turn": 0},
  "timeZone": "UTC", "timing": {"kind": "always"}, "audience": "everyone"
}', false);

-- ===== Visitors ===========================================================
set role anon;

do $$ begin
  begin
    perform 1 from public.drops limit 1;
    insert into perm_test.results (test, passed, detail) values ('visitors cannot read the drops table', false, 'select worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('visitors cannot read the drops table', true, sqlerrm);
  end;

  begin
    perform 1 from public.profiles limit 1;
    insert into perm_test.results (test, passed, detail) values ('visitors cannot read profiles', false, 'select worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('visitors cannot read profiles', true, sqlerrm);
  end;

  begin
    perform public.save_drop(current_setting('t.drop')::jsonb);
    insert into perm_test.results (test, passed, detail) values ('visitors cannot save a drop', false, 'save worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('visitors cannot save a drop', true, sqlerrm);
  end;

  begin
    perform public.public_drops_in_bounds(-30.01, 44.99, -29.99, 45.01);
    perform public.search_public_drops('test');
    insert into perm_test.results (test, passed, detail) values ('visitors can read the public map and search', true, null);
  exception when others then
    insert into perm_test.results (test, passed, detail) values ('visitors can read the public map and search', false, sqlerrm);
  end;
end $$;

reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Person A: a new account ===========================================
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000001","role":"authenticated"}', false);

do $$
declare v_id text; v_review text;
begin
  v_id := public.save_drop(current_setting('t.drop')::jsonb);
  perform set_config('t.a1', v_id, false);
  select review into v_review from public.drops where id = v_id;
  insert into perm_test.results (test, passed, detail) values ('a new account''s drops go live at once', v_review = 'approved', v_review);

  begin
    update public.drops set review = 'approved' where id = v_id;
    insert into perm_test.results (test, passed, detail) values ('owners cannot approve their own drop', false, 'update worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('owners cannot approve their own drop', true, sqlerrm);
  end;

  begin
    update public.profiles set is_staff = true where id = 'aaaaaaaa-0000-4000-8000-000000000001';
    insert into perm_test.results (test, passed, detail) values ('people cannot make themselves staff', false, 'update worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('people cannot make themselves staff', true, sqlerrm);
  end;

  begin
    perform public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{placement,size}', '31'));
    insert into perm_test.results (test, passed, detail) values ('size is capped at 30 m', false, 'save worked');
  exception when check_violation then
    insert into perm_test.results (test, passed, detail) values ('size is capped at 30 m', true, sqlerrm);
  end;

  begin
    perform public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{placement,height}', '101'));
    insert into perm_test.results (test, passed, detail) values ('height is capped at 100 m', false, 'save worked');
  exception when check_violation then
    insert into perm_test.results (test, passed, detail) values ('height is capped at 100 m', true, sqlerrm);
  end;

  begin
    perform public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{title}', to_jsonb(repeat('x', 71))));
    insert into perm_test.results (test, passed, detail) values ('titles are capped at 70 characters', false, 'save worked');
  exception when check_violation then
    insert into perm_test.results (test, passed, detail) values ('titles are capped at 70 characters', true, sqlerrm);
  end;

  begin
    perform public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{timing}', '{"kind":"weekly","blocks":[]}'));
    insert into perm_test.results (test, passed, detail) values ('weekly hours cannot be empty', false, 'save worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('weekly hours cannot be empty', sqlerrm = 'schedule_empty', sqlerrm);
  end;

  begin
    perform public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{timing}',
      '{"kind":"weekly","blocks":[{"days":[1],"start":"18:00","end":"09:00"}]}'));
    insert into perm_test.results (test, passed, detail) values ('weekly hours end after they start', false, 'save worked');
  exception when check_violation then
    insert into perm_test.results (test, passed, detail) values ('weekly hours end after they start', true, sqlerrm);
  end;

  begin
    perform public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{objectId}', '"not-in-library"'));
    insert into perm_test.results (test, passed, detail) values ('drops must use a ready-made object', false, 'save worked');
  exception when foreign_key_violation then
    insert into perm_test.results (test, passed, detail) values ('drops must use a ready-made object', true, sqlerrm);
  end;
end $$;

reset role;
select set_config('request.jwt.claims', '', false);

set role anon;
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('approved drops are public', public.public_drop(current_setting('t.a1')) is not null, null);
  insert into perm_test.results (test, passed, detail)
  values ('approved drops are on the map',
          exists (select 1 from public.public_drops_in_bounds(-30.01, 44.99, -29.99, 45.01) j
                  where j ->> 'id' = current_setting('t.a1')), null);
  insert into perm_test.results (test, passed, detail)
  values ('search finds approved drops by title',
          exists (select 1 from public.search_public_drops('test drop', 20) j
                  where j ->> 'id' = current_setting('t.a1')), null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000001","role":"authenticated"}', false);

do $$
declare v_id text; v_review text; v_check text;
begin
  v_id := public.save_drop(current_setting('t.drop')::jsonb);
  select review, check_state into v_review, v_check from public.drops where id = v_id;
  insert into perm_test.results (test, passed, detail)
  values ('with the automatic check off, nothing waits for it', v_review = 'approved' and v_check is null,
          v_review || ', ' || coalesce(v_check, 'no check'));

  update public.drops set paused = true where id = v_id;
  perform set_config('t.a_paused', v_id, false);

  v_id := public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{audience}', '"link"'));
  perform set_config('t.a_link', v_id, false);

  v_id := public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{timing}',
    '{"kind":"weekly","blocks":[{"days":[0,1,2,3,4,5,6],"start":"00:00","end":"23:59"}]}'));
  perform set_config('t.a_open', v_id, false);

  v_id := public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{timing}',
    '{"kind":"once","start":"2000-01-01T08:00","end":"2000-01-01T20:00"}'));
  perform set_config('t.a_over', v_id, false);

  begin
    perform public.save_drop(current_setting('t.drop')::jsonb);
    insert into perm_test.results (test, passed, detail) values ('five new drops a day at most', false, 'sixth save worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('five new drops a day at most', sqlerrm = 'limit_daily', sqlerrm);
  end;

  insert into perm_test.results (test, passed, detail)
  select 'people see all of their own drops', count(*) = 5, count(*)::text from public.my_drops();
end $$;

reset role;
select set_config('request.jwt.claims', '', false);

set role anon;
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('paused drops are not public', public.public_drop(current_setting('t.a_paused')) is null, null);
  insert into perm_test.results (test, passed, detail)
  values ('link-only drops open from their link', public.public_drop(current_setting('t.a_link')) is not null, null);
  insert into perm_test.results (test, passed, detail)
  values ('link-only drops stay off the map',
          not exists (select 1 from public.public_drops_in_bounds(-30.01, 44.99, -29.99, 45.01) j
                      where j ->> 'id' = current_setting('t.a_link')), null);
  insert into perm_test.results (test, passed, detail)
  values ('drops within their weekly hours are on the map',
          exists (select 1 from public.public_drops_in_bounds(-30.01, 44.99, -29.99, 45.01) j
                  where j ->> 'id' = current_setting('t.a_open')), null);
  insert into perm_test.results (test, passed, detail)
  values ('drops past their one time are off the map',
          not exists (select 1 from public.public_drops_in_bounds(-30.01, 44.99, -29.99, 45.01) j
                      where j ->> 'id' = current_setting('t.a_over')), null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Person B: someone else =============================================
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-4000-8000-000000000002","role":"authenticated"}', false);

do $$
declare v_count int;
begin
  select count(*) into v_count from public.drops where id = current_setting('t.a1');
  insert into perm_test.results (test, passed, detail) values ('people cannot read others'' drops directly', v_count = 0, v_count::text);

  update public.drops set title = 'Taken over' where id = current_setting('t.a1');
  get diagnostics v_count = row_count;
  insert into perm_test.results (test, passed, detail) values ('people cannot change others'' drops', v_count = 0, v_count::text);

  delete from public.drops where id = current_setting('t.a1');
  get diagnostics v_count = row_count;
  insert into perm_test.results (test, passed, detail) values ('people cannot delete others'' drops', v_count = 0, v_count::text);

  begin
    perform public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{id}', to_jsonb(current_setting('t.a1'))));
    insert into perm_test.results (test, passed, detail) values ('people cannot save over others'' drops', false, 'save worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('people cannot save over others'' drops', sqlerrm = 'not_found', sqlerrm);
  end;

  begin
    insert into public.schedule_blocks (drop_id, days, start_time, end_time)
    values (current_setting('t.a1'), '{1}', '09:00', '10:00');
    insert into perm_test.results (test, passed, detail) values ('people cannot add hours to others'' drops', false, 'insert worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('people cannot add hours to others'' drops', true, sqlerrm);
  end;

  insert into perm_test.results (test, passed, detail)
  select 'people see only their own drops', count(*) = 0, count(*)::text from public.my_drops();
end $$;

reset role;
select set_config('request.jwt.claims', '', false);

-- B already has ten drops from earlier days.
insert into public.drops (owner_id, type, title, object_id, lat, lng, time_zone, review, created_at)
select 'bbbbbbbb-0000-4000-8000-000000000002', 'object', 'Old drop ' || i, 'star', 45.2, -30.2, 'UTC', 'approved',
       now() - interval '3 days'
from generate_series(1, 10) i;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-4000-8000-000000000002","role":"authenticated"}', false);
do $$ begin
  begin
    perform public.save_drop(current_setting('t.drop')::jsonb);
    insert into perm_test.results (test, passed, detail) values ('ten drops at a time at most', false, 'save worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('ten drops at a time at most', sqlerrm = 'limit_total', sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Person C: hasn't given a name or confirmed their age ===============
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"cccccccc-0000-4000-8000-000000000003","role":"authenticated"}', false);
do $$ begin
  begin
    perform public.save_drop(current_setting('t.drop')::jsonb);
    insert into perm_test.results (test, passed, detail) values ('publishing needs a name and an age check', false, 'save worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('publishing needs a name and an age check', sqlerrm = 'profile_incomplete', sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Crowding: a spot that already has 20 public drops ==================
-- D has a strike from earlier, so D's drops wait for a person.
update public.profiles set strikes = 1 where id = 'dddddddd-0000-4000-8000-000000000004';

insert into public.drops (owner_id, type, title, object_id, lat, lng, time_zone, review)
select 'eeeeeeee-0000-4000-8000-000000000005', 'object', 'Crowd ' || i, 'heart',
       46.0 + i * 0.00001, -30.0, 'UTC', 'approved'
from generate_series(1, 20) i;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"dddddddd-0000-4000-8000-000000000004","role":"authenticated"}', false);
do $$ begin
  begin
    perform public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '46.0003'));
    insert into perm_test.results (test, passed, detail) values ('20 public drops within 100 m at most', false, 'save worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('20 public drops within 100 m at most', sqlerrm = 'limit_crowded', sqlerrm);
  end;

  begin
    perform set_config('t.d1', public.save_drop(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '46.0003'),
                                       '{audience}', '"link"')), false);
    insert into perm_test.results (test, passed, detail) values ('link-only drops don''t count toward crowding', true, null);
  exception when others then
    insert into perm_test.results (test, passed, detail) values ('link-only drops don''t count toward crowding', false, sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Staff are exempt from limits =======================================
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$
declare v_id text; v_review text; v_check text;
begin
  v_id := public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '46.0003'));
  select review, check_state into v_review, v_check from public.drops where id = v_id;
  insert into perm_test.results (test, passed, detail)
  values ('staff drops skip limits, review and the check', v_review = 'approved' and v_check is null, v_review);
exception when others then
  insert into perm_test.results (test, passed, detail) values ('staff drops skip limits and review', false, sqlerrm);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== The review queue ===================================================
-- D's link-only drop (t.d1) waits for a person because of D's strike.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"dddddddd-0000-4000-8000-000000000004","role":"authenticated"}', false);
do $$ begin
  begin
    perform public.review_queue();
    insert into perm_test.results (test, passed, detail) values ('only staff can see the review queue', false, 'queue returned');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('only staff can see the review queue', sqlerrm = 'not_staff', sqlerrm);
  end;

  begin
    perform public.review_drop(current_setting('t.d1'), 'approve');
    insert into perm_test.results (test, passed, detail) values ('only staff can approve', false, 'approve worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('only staff can approve', sqlerrm = 'not_staff', sqlerrm);
  end;

  begin
    perform 1 from public.moderation_events limit 1;
    insert into perm_test.results (test, passed, detail) values ('people cannot read the moderation log', false, 'select worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('people cannot read the moderation log', true, sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role anon;
do $$ begin
  begin
    perform public.review_queue();
    insert into perm_test.results (test, passed, detail) values ('visitors cannot call the review functions', false, 'queue returned');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('visitors cannot call the review functions', true, sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  insert into perm_test.results (test, passed, detail)
  select 'staff see drops waiting for review, with the owner''s strikes',
         exists (select 1 from public.review_queue() j
                 where j ->> 'id' = current_setting('t.d1') and (j ->> 'ownerStrikes')::int = 1
                   and j ->> 'ownerStanding' = 'review'), null;

  begin
    perform public.review_drop(current_setting('t.d1'), 'reject');
    insert into perm_test.results (test, passed, detail) values ('a rejection needs a reason', false, 'reject worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('a rejection needs a reason', sqlerrm = 'reason_needed', sqlerrm);
  end;

  v_json := public.review_drop(current_setting('t.d1'), 'reject', 'It''s spam.');
  insert into perm_test.results (test, passed, detail)
  values ('staff can reject with a reason', v_json ->> 'review' = 'rejected' and v_json ->> 'reviewReason' = 'It''s spam.', v_json ->> 'review');

  begin
    delete from public.moderation_events;
    insert into perm_test.results (test, passed, detail) values ('nobody can delete the moderation log', false, 'delete worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('nobody can delete the moderation log', true, sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"dddddddd-0000-4000-8000-000000000004","role":"authenticated"}', false);
do $$
declare v_review text;
begin
  insert into perm_test.results (test, passed, detail)
  select 'owners see why a drop was rejected', j ->> 'reviewReason' = 'It''s spam.', j ->> 'reviewReason'
  from public.my_drops() j where j ->> 'id' = current_setting('t.d1');

  perform public.save_drop(jsonb_set(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '46.0003'),
                                     '{audience}', '"link"'), '{id}', to_jsonb(current_setting('t.d1'))));
  select review into v_review from public.drops where id = current_setting('t.d1');
  insert into perm_test.results (test, passed, detail)
  values ('editing a rejected drop sends it back for review', v_review = 'pending', v_review);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.review_drop(current_setting('t.d1'), 'approve');
  insert into perm_test.results (test, passed, detail)
  values ('staff can approve', v_json ->> 'review' = 'approved' and v_json ->> 'reviewReason' is null, v_json ->> 'review');

  insert into perm_test.results (test, passed, detail)
  select 'every decision is logged', count(*) = 2, count(*)::text
  from public.review_history(100) j where j ->> 'dropId' = current_setting('t.d1');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
values ('not approving a drop is a strike',
        (select strikes from public.profiles where id = 'dddddddd-0000-4000-8000-000000000004') = 2,
        (select strikes::text from public.profiles where id = 'dddddddd-0000-4000-8000-000000000004'));

-- ===== Reports ============================================================
-- Visitors report from a connection; set_config stands in for the address.

set role anon;
do $$ begin
  begin
    perform 1 from public.reports limit 1;
    insert into perm_test.results (test, passed, detail) values ('visitors cannot read reports', false, 'select worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('visitors cannot read reports', true, sqlerrm);
  end;

  begin
    perform public.file_report(current_setting('t.a1'), 'other');
    insert into perm_test.results (test, passed, detail) values ('"something else" needs details', false, 'filed');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('"something else" needs details', sqlerrm = 'details_needed', sqlerrm);
  end;

  begin
    perform public.file_report(current_setting('t.a1'), 'copyright', 'My photo');
    insert into perm_test.results (test, passed, detail) values ('copyright reports need a contact', false, 'filed');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('copyright reports need a contact', sqlerrm = 'contact_needed', sqlerrm);
  end;

  begin
    perform public.file_report(current_setting('t.a_paused'), 'spam');
    insert into perm_test.results (test, passed, detail) values ('only visible drops can be reported', false, 'filed');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('only visible drops can be reported', sqlerrm = 'not_found', sqlerrm);
  end;
end $$;

select set_config('request.headers', '{"x-forwarded-for":"10.0.0.1"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.file_report(current_setting('t.a1'), 'spam');
  insert into perm_test.results (test, passed, detail)
  values ('visitors can report a drop', (v_json ->> 'filed')::boolean and not (v_json ->> 'hidden')::boolean, v_json::text);
  perform public.file_report(current_setting('t.a1'), 'spam');
end $$;
select set_config('request.headers', '{"x-forwarded-for":"10.0.0.2"}', false);
select public.file_report(current_setting('t.a1'), 'spam');
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'a repeat report from the same person is ignored', count(*) = 2, count(*)::text
from public.reports where drop_id = current_setting('t.a1');
insert into perm_test.results (test, passed, detail)
select 'two reports don''t hide a drop', review = 'approved', review
from public.drops where id = current_setting('t.a1');
insert into perm_test.results (test, passed, detail)
select 'the reporter''s address isn''t stored', not exists (select 1 from public.reports where reporter_key like '%10.0.0%'), null;

set role anon;
select set_config('request.headers', '{"x-forwarded-for":"10.0.0.3"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.file_report(current_setting('t.a1'), 'offensive');
  insert into perm_test.results (test, passed, detail)
  values ('reports from three people hide a drop', (v_json ->> 'hidden')::boolean
          and public.public_drop(current_setting('t.a1')) is null, v_json::text);
end $$;
select set_config('request.headers', '{"x-forwarded-for":"10.0.0.4"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.file_report(current_setting('t.a_open'), 'unsafe', 'Blocks the fire exit.');
  insert into perm_test.results (test, passed, detail)
  values ('a serious report hides a drop at once', (v_json ->> 'hidden')::boolean
          and public.public_drop(current_setting('t.a_open')) is null, v_json::text);
end $$;

-- Removal requests not about one drop.
do $$ begin
  begin
    perform public.file_report(null, 'property', 'The note at 12 Main St is on my house.');
    insert into perm_test.results (test, passed, detail) values ('removal requests need a contact', false, 'filed');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('removal requests need a contact', sqlerrm = 'contact_needed', sqlerrm);
  end;
  perform public.file_report(null, 'property', 'The note at 12 Main St is on my house.', 'owner@example.invalid');
  insert into perm_test.results (test, passed, detail) values ('anyone can ask for a removal without an account', true, null);
exception when others then
  insert into perm_test.results (test, passed, detail) values ('anyone can ask for a removal without an account', false, sqlerrm);
end $$;

select set_config('request.headers', '{"x-forwarded-for":"10.0.0.9"}', false);
do $$ begin
  for i in 1..10 loop
    perform public.file_report(null, 'property', 'Request ' || i, 'owner@example.invalid');
  end loop;
  begin
    perform public.file_report(null, 'property', 'Request 11', 'owner@example.invalid');
    insert into perm_test.results (test, passed, detail) values ('ten reports a day per person at most', false, 'eleventh filed');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('ten reports a day per person at most', sqlerrm = 'limit_reports', sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
select set_config('request.headers', '', false);

insert into perm_test.results (test, passed, detail)
select 'hiding a drop is logged', count(*) = 2, count(*)::text
from public.moderation_events where action = 'hide' and drop_id in (current_setting('t.a1'), current_setting('t.a_open'));

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000001","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  select 'owners see their drop is hidden for a report', (j ->> 'hiddenForReport')::boolean, j ->> 'hiddenForReport'
  from public.my_drops() j where j ->> 'id' = current_setting('t.a1');

  insert into perm_test.results (test, passed, detail)
  values ('owners see a complaint put their account under review',
          public.my_standing() ->> 'standing' = 'review', public.my_standing()::text);

  update public.drops set title = 'Changed after a complaint' where id = current_setting('t.a_over');
  insert into perm_test.results (test, passed, detail)
  values ('after a complaint, a person checks the account''s changes',
          (select review from public.drops where id = current_setting('t.a_over')) = 'pending', null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"dddddddd-0000-4000-8000-000000000004","role":"authenticated"}', false);
do $$ begin
  begin
    perform public.review_reports();
    insert into perm_test.results (test, passed, detail) values ('only staff can read reports', false, 'reports returned');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('only staff can read reports', sqlerrm = 'not_staff', sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- A complaint about one of B's drops, which staff will keep.
select set_config('t.b_old', (select id from public.drops where owner_id = 'bbbbbbbb-0000-4000-8000-000000000002' order by id limit 1), false);
set role anon;
select set_config('request.headers', '{"x-forwarded-for":"10.0.0.5"}', false);
select public.file_report(current_setting('t.b_old'), 'spam');
reset role;
select set_config('request.jwt.claims', '', false);
select set_config('request.headers', '', false);
insert into perm_test.results (test, passed, detail)
values ('a complaint puts the account under review', public.account_standing('bbbbbbbb-0000-4000-8000-000000000002') = 'review',
        public.account_standing('bbbbbbbb-0000-4000-8000-000000000002'));

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$
declare v_request bigint;
begin
  insert into perm_test.results (test, passed, detail)
  select 'staff see reported drops with their reports',
         exists (select 1 from public.review_reports() j
                 where j -> 'drop' ->> 'id' = current_setting('t.a1') and jsonb_array_length(j -> 'reports') = 3), null;
  insert into perm_test.results (test, passed, detail)
  select 'reported drops wait in reports, not the queue',
         not exists (select 1 from public.review_queue() j where j ->> 'id' = current_setting('t.a1')), null;

  perform public.review_drop(current_setting('t.a1'), 'approve');
  perform public.review_drop(current_setting('t.a_open'), 'reject', 'It blocks a fire exit.');
  perform public.review_drop(current_setting('t.b_old'), 'approve');

  select (j -> 'reports' -> 0 ->> 'id')::bigint into v_request
  from public.review_reports() j
  where j ->> 'kind' = 'request' and j -> 'reports' -> 0 ->> 'details' = 'The note at 12 Main St is on my house.'
  limit 1;
  perform public.close_report(v_request, 'resolved', 'Removed it.');
  insert into perm_test.results (test, passed, detail)
  select 'staff can close a removal request',
         not exists (select 1 from public.review_reports() j where (j -> 'reports' -> 0 ->> 'id')::bigint = v_request), null;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'keeping a drop dismisses its reports and shows it again',
       (select count(*) from public.reports where drop_id = current_setting('t.a1') and status = 'dismissed') = 3
       and (select review from public.drops where id = current_setting('t.a1')) = 'approved', null;
insert into perm_test.results (test, passed, detail)
select 'taking a drop down resolves its reports',
       (select count(*) from public.reports where drop_id = current_setting('t.a_open') and status = 'resolved') = 1
       and (select review from public.drops where id = current_setting('t.a_open')) = 'rejected', null;
insert into perm_test.results (test, passed, detail)
values ('taking a drop down is a strike, and the account stays under review',
        (select strikes from public.profiles where id = 'aaaaaaaa-0000-4000-8000-000000000001') = 1 and public.account_standing('aaaaaaaa-0000-4000-8000-000000000001') = 'review',
        public.account_standing('aaaaaaaa-0000-4000-8000-000000000001'));
insert into perm_test.results (test, passed, detail)
values ('keeping a reported drop returns its account to good standing', public.account_standing('bbbbbbbb-0000-4000-8000-000000000002') = 'good',
        public.account_standing('bbbbbbbb-0000-4000-8000-000000000002'));

-- ===== Uploads ============================================================
-- F already has an approved drop, so ready-made objects would go live at once.
-- Upload rows are made here as the database owner, since the files themselves
-- can only be uploaded through Supabase Storage.

insert into auth.users (id, aud, role, email) values
  ('ffffffff-0000-4000-8000-000000000006', 'authenticated', 'authenticated', 'f@example.invalid');
update public.profiles set display_name = 'Tester', adult_confirmed_at = now(), plan = 'plus'
where id = 'ffffffff-0000-4000-8000-000000000006';
insert into public.drops (owner_id, type, title, object_id, lat, lng, time_zone, review)
values ('ffffffff-0000-4000-8000-000000000006', 'object', 'Earlier drop', 'gift', 47.0, -30.0, 'UTC', 'approved');

insert into public.assets (id, owner_id, kind, source_format, triangles, model_path, thumbnail_path)
values
  ('0f0f0f0f-0000-4000-8000-0000000000f1', 'ffffffff-0000-4000-8000-000000000006', 'model', 'fbx', 20000,
   'ffffffff-0000-4000-8000-000000000006/0f0f0f0f-0000-4000-8000-0000000000f1/model.glb',
   'ffffffff-0000-4000-8000-000000000006/0f0f0f0f-0000-4000-8000-0000000000f1/thumbnail.png'),
  ('0d0d0d0d-0000-4000-8000-0000000000d1', 'dddddddd-0000-4000-8000-000000000004', 'model', 'glb', 500,
   'dddddddd-0000-4000-8000-000000000004/0d0d0d0d-0000-4000-8000-0000000000d1/model.glb',
   'dddddddd-0000-4000-8000-000000000004/0d0d0d0d-0000-4000-8000-0000000000d1/thumbnail.png');

do $$ begin
  begin
    insert into public.assets (id, owner_id, kind, source_format, model_path, thumbnail_path)
    values ('0e0e0e0e-0000-4000-8000-0000000000e1', 'ffffffff-0000-4000-8000-000000000006', 'model', 'glb',
            'dddddddd-0000-4000-8000-000000000004/x/model.glb', 'dddddddd-0000-4000-8000-000000000004/x/thumbnail.png');
    insert into perm_test.results (test, passed, detail) values ('uploads stay in their owner''s folder', false, 'insert worked');
  exception when check_violation then
    insert into perm_test.results (test, passed, detail) values ('uploads stay in their owner''s folder', true, sqlerrm);
  end;
  begin
    insert into public.assets (id, owner_id, kind, source_format, triangles, model_path, thumbnail_path)
    values ('0e0e0e0e-0000-4000-8000-0000000000e2', 'ffffffff-0000-4000-8000-000000000006', 'model', 'glb', 20001,
            'ffffffff-0000-4000-8000-000000000006/0e0e0e0e-0000-4000-8000-0000000000e2/model.glb',
            'ffffffff-0000-4000-8000-000000000006/0e0e0e0e-0000-4000-8000-0000000000e2/thumbnail.png');
    insert into perm_test.results (test, passed, detail) values ('models have at most 20,000 triangles', false, 'insert worked');
  exception when check_violation then
    insert into perm_test.results (test, passed, detail) values ('models have at most 20,000 triangles', true, sqlerrm);
  end;
end $$;

set role anon;
do $$ begin
  begin
    perform 1 from public.assets limit 1;
    insert into perm_test.results (test, passed, detail) values ('visitors cannot read uploads', false, 'select worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('visitors cannot read uploads', true, sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"ffffffff-0000-4000-8000-000000000006","role":"authenticated"}', false);
do $$
declare v_id text; v_review text; v_json jsonb;
begin
  begin
    insert into public.assets (id, kind, source_format, model_path, thumbnail_path)
    values ('0e0e0e0e-0000-4000-8000-0000000000e2', 'model', 'glb',
            'ffffffff-0000-4000-8000-000000000006/0e0e0e0e-0000-4000-8000-0000000000e2/model.glb',
            'ffffffff-0000-4000-8000-000000000006/0e0e0e0e-0000-4000-8000-0000000000e2/thumbnail.png');
    insert into perm_test.results (test, passed, detail) values ('an upload needs its files uploaded first', false, 'insert worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('an upload needs its files uploaded first', sqlerrm = 'upload_missing', sqlerrm);
  end;

  begin
    update public.assets set status = 'approved' where id = '0f0f0f0f-0000-4000-8000-0000000000f1';
    insert into perm_test.results (test, passed, detail) values ('people cannot approve their own upload', false, 'update worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('people cannot approve their own upload', true, sqlerrm);
  end;

  v_id := public.save_drop(jsonb_set(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '47.001'),
                                     '{objectId}', 'null'), '{assetId}', '"0f0f0f0f-0000-4000-8000-0000000000f1"'));
  perform set_config('t.f1', v_id, false);
  select review into v_review from public.drops where id = v_id;
  insert into perm_test.results (test, passed, detail)
  values ('a drop with an upload always waits for review', v_review = 'pending', v_review);

  begin
    perform public.save_drop(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb, '{objectId}', 'null'),
                                       '{assetId}', '"0d0d0d0d-0000-4000-8000-0000000000d1"'));
    insert into perm_test.results (test, passed, detail) values ('people cannot use someone else''s upload', false, 'save worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('people cannot use someone else''s upload', sqlerrm = 'asset_not_found', sqlerrm);
  end;

  begin
    perform public.publish_asset('0f0f0f0f-0000-4000-8000-0000000000f1');
    insert into perm_test.results (test, passed, detail) values ('only staff can publish an upload', false, 'published');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('only staff can publish an upload', sqlerrm = 'not_staff', sqlerrm);
  end;

  select j into v_json from public.my_drops() j where j ->> 'id' = current_setting('t.f1');
  insert into perm_test.results (test, passed, detail)
  values ('owners get their upload''s private files',
          v_json -> 'assetFiles' ->> 'model' like 'ffffffff-0000-4000-8000-000000000006/%' and v_json -> 'asset' ->> 'model' is null,
          v_json -> 'assetFiles' ->> 'model');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  select 'staff see uploads in the queue with their files',
         exists (select 1 from public.review_queue() j
                 where j ->> 'id' = current_setting('t.f1') and j -> 'assetFiles' ->> 'model' is not null), null;

  begin
    perform public.review_drop(current_setting('t.f1'), 'approve');
    insert into perm_test.results (test, passed, detail) values ('an upload is published before its drop is approved', false, 'approved');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('an upload is published before its drop is approved', sqlerrm = 'asset_not_published', sqlerrm);
  end;

  begin
    perform public.publish_asset('0f0f0f0f-0000-4000-8000-0000000000f1');
    insert into perm_test.results (test, passed, detail) values ('publishing needs the files copied to the public bucket', false, 'published');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('publishing needs the files copied to the public bucket', sqlerrm = 'not_copied', sqlerrm);
  end;

  perform public.review_drop(current_setting('t.f1'), 'reject', 'It''s spam.');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- Checked as the database owner, since staff can't read upload rows directly.
insert into perm_test.results (test, passed, detail)
values ('not approving a drop turns down its upload',
        coalesce((select status = 'rejected' and public_model_path is null
                  from public.assets where id = '0f0f0f0f-0000-4000-8000-0000000000f1'), false),
        (select status::text from public.assets where id = '0f0f0f0f-0000-4000-8000-0000000000f1'));

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"ffffffff-0000-4000-8000-000000000006","role":"authenticated"}', false);
do $$ begin
  begin
    perform public.save_drop(jsonb_set(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '47.002'),
                                       '{objectId}', 'null'), '{assetId}', '"0f0f0f0f-0000-4000-8000-0000000000f1"'));
    insert into perm_test.results (test, passed, detail) values ('a turned-down upload cannot be used again', false, 'save worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('a turned-down upload cannot be used again', sqlerrm = 'asset_rejected', sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$ begin
  perform public.review_drop(current_setting('t.f1'), 'reopen');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
values ('putting a drop back in the queue reopens its upload',
        coalesce((select status = 'pending' from public.assets where id = '0f0f0f0f-0000-4000-8000-0000000000f1'), false),
        (select status::text from public.assets where id = '0f0f0f0f-0000-4000-8000-0000000000f1'));

-- An approved, published upload as visitors see it.
update public.assets set status = 'approved',
  public_model_path = '0d0d0d0d-0000-4000-8000-0000000000d1/model.glb',
  public_thumbnail_path = '0d0d0d0d-0000-4000-8000-0000000000d1/thumbnail.png'
where id = '0d0d0d0d-0000-4000-8000-0000000000d1';
insert into public.drops (id, owner_id, type, title, asset_id, lat, lng, time_zone, review)
values ('uptest01', 'dddddddd-0000-4000-8000-000000000004', 'object', 'Uploaded model',
        '0d0d0d0d-0000-4000-8000-0000000000d1', 47.1, -30.0, 'UTC', 'approved');

set role anon;
do $$
declare v_json jsonb;
begin
  v_json := public.public_drop('uptest01');
  insert into perm_test.results (test, passed, detail)
  values ('visitors get only the public copy of an upload',
          v_json -> 'asset' ->> 'model' = '0d0d0d0d-0000-4000-8000-0000000000d1/model.glb'
          and v_json -> 'assetFiles' is null
          and position('dddddddd-0000-4000-8000-000000000004' in v_json::text) = 0,
          v_json -> 'asset' ->> 'model');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Offers =============================================================
-- G is a business with no drops yet.

insert into auth.users (id, aud, role, email) values
  ('abababab-0000-4000-8000-000000000007', 'authenticated', 'authenticated', 'g@example.invalid');
update public.profiles set display_name = 'Test Bakery', adult_confirmed_at = now(), plan = 'business'
where id = 'abababab-0000-4000-8000-000000000007';
select set_config('t.offer', jsonb_set(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb,
  '{type}', '"offer"'), '{placement,lat}', '48.0'),
  '{offer}', '{"savings": "Buy one, get one free", "terms": "Pastries only.", "quantity": 50, "perPerson": 1,
               "rarity": "rare", "inQuests": true}')::text, false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"abababab-0000-4000-8000-000000000007","role":"authenticated"}', false);
do $$
declare v_id text; v_json jsonb;
begin
  begin
    perform public.save_drop(current_setting('t.offer')::jsonb - 'offer');
    insert into perm_test.results (test, passed, detail) values ('an offer has to say what people get', false, 'save worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('an offer has to say what people get', sqlerrm = 'offer_incomplete', sqlerrm);
  end;

  v_id := public.save_drop(current_setting('t.offer')::jsonb);
  perform set_config('t.g1', v_id, false);
  select j into v_json from public.my_drops() j where j ->> 'id' = v_id;
  insert into perm_test.results (test, passed, detail)
  values ('offers go live with their rarity and quests choice',
          v_json -> 'offer' ->> 'savings' = 'Buy one, get one free' and v_json -> 'offer' ->> 'rarity' = 'rare'
          and (v_json -> 'offer' ->> 'inQuests')::boolean and (v_json -> 'offer' ->> 'remaining')::int = 50
          and v_json ->> 'review' = 'approved' and v_json -> 'check' = 'null'::jsonb, v_json::text);

  begin
    update public.drops set check_state = 'done' where id = v_id;
    insert into perm_test.results (test, passed, detail) values ('owners cannot change a check', false, 'update worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('owners cannot change a check', true, sqlerrm);
  end;

  begin
    update public.offers set claimed = 49 where drop_id = v_id;
    insert into perm_test.results (test, passed, detail) values ('owners cannot set how many were claimed', false, 'update worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('owners cannot set how many were claimed', true, sqlerrm);
  end;

  begin
    update public.profiles set strikes = 0 where id = 'abababab-0000-4000-8000-000000000007';
    insert into perm_test.results (test, passed, detail) values ('people cannot clear their own strikes', false, 'update worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('people cannot clear their own strikes', true, sqlerrm);
  end;

  begin
    perform 1 from public.drop_checks limit 1;
    insert into perm_test.results (test, passed, detail) values ('people cannot read the checks', false, 'select worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('people cannot read the checks', true, sqlerrm);
  end;

  begin
    perform private.finish_check(1, '{"decision": "approve"}');
    insert into perm_test.results (test, passed, detail) values ('people cannot record a check', false, 'call worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('people cannot record a check', true, sqlerrm);
  end;

  update public.offers set in_quests = false, quantity = 40, rarity = 'uncommon' where drop_id = v_id;
  insert into perm_test.results (test, passed, detail)
  values ('in good standing, changing an offer stays live',
          (select review from public.drops where id = v_id) = 'approved', null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- B can't read or change G's offer.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-4000-8000-000000000002","role":"authenticated"}', false);
do $$
declare v_count int;
begin
  update public.offers set savings = 'Everything free' where drop_id = current_setting('t.g1');
  get diagnostics v_count = row_count;
  insert into perm_test.results (test, passed, detail)
  values ('people cannot read or change others'' offers',
          v_count = 0 and (select count(*) from public.offers where drop_id = current_setting('t.g1')) = 0, v_count::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role anon;
do $$
declare v_json jsonb;
begin
  v_json := public.public_drop(current_setting('t.g1'));
  insert into perm_test.results (test, passed, detail)
  values ('visitors see an offer''s public fields',
          v_json -> 'offer' ->> 'rarity' = 'uncommon' and (v_json -> 'offer' ->> 'remaining')::int = 40
          and v_json -> 'offer' -> 'claimed' is null and v_json -> 'check' is null, (v_json -> 'offer')::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== The automatic check, switched on for these tests ===================
-- G has a strike, so G's changes wait for a person, and the check looks first.

select private.set_automatic_check(true);
update public.profiles set strikes = 1 where id = 'abababab-0000-4000-8000-000000000007';
insert into perm_test.results (test, passed, detail)
values ('switching the check on schedules its retry job',
        exists (select 1 from cron.job where jobname = 'retry-drop-checks'), null);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"abababab-0000-4000-8000-000000000007","role":"authenticated"}', false);
do $$ begin
  update public.offers set savings = 'Buy one pastry, get one free' where drop_id = current_setting('t.g1');
  insert into perm_test.results (test, passed, detail)
  values ('with the check on, what would wait for a person goes to it first',
          (select review = 'pending' and check_state = 'queued' from public.drops where id = current_setting('t.g1')), null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

do $$
declare v_ctx jsonb; v_outcome text;
begin
  v_ctx := private.claim_check(current_setting('t.g1'));
  insert into perm_test.results (test, passed, detail)
  values ('the check sees the offer and its owner''s record',
          v_ctx -> 'drop' -> 'offer' ->> 'savings' = 'Buy one pastry, get one free'
          and (v_ctx -> 'owner' ->> 'approvedDrops')::int = 0, left(v_ctx::text, 200));
  insert into perm_test.results (test, passed, detail)
  values ('only one call can claim a check', private.claim_check(current_setting('t.g1')) is null, null);
  v_outcome := private.finish_check((v_ctx ->> 'runId')::bigint, '{"decision": "approve", "suggestedRarity": "common",
    "rarityReason": "A free pastry is worth a few dollars.", "placementTip": "Put it by the door.",
    "reason": "Fine.", "concerns": [], "ownerNote": "Looks good."}');
  insert into perm_test.results (test, passed, detail)
  values ('the check approves an offer',
          v_outcome = 'approve' and (select review from public.drops where id = current_setting('t.g1')) = 'approved', v_outcome);
  insert into perm_test.results (test, passed, detail)
  values ('automatic approvals are logged',
          exists (select 1 from public.moderation_events
                  where drop_id = current_setting('t.g1') and action = 'approve' and automatic and actor_id is null), null);
end $$;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"abababab-0000-4000-8000-000000000007","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  select j into v_json from public.my_drops() j where j ->> 'id' = current_setting('t.g1');
  insert into perm_test.results (test, passed, detail)
  values ('owners see the check''s suggestions, not its notes for staff',
          v_json -> 'check' ->> 'suggestedRarity' = 'common' and v_json -> 'check' ->> 'placementTip' = 'Put it by the door.'
          and v_json -> 'check' -> 'reason' is null and v_json -> 'check' -> 'concerns' is null, (v_json -> 'check')::text);

  update public.offers set rarity = 'rare' where drop_id = current_setting('t.g1');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- A person turns it down while the check is running; the check's late answer changes nothing.
select set_config('t.g1_run', (private.claim_check(current_setting('t.g1')) ->> 'runId'), false);
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$ begin
  perform public.review_drop(current_setting('t.g1'), 'reject', 'It''s spam.');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
select set_config('t.g1_late', private.finish_check(current_setting('t.g1_run')::bigint, '{"decision": "approve"}'), false);
insert into perm_test.results (test, passed, detail)
values ('a late check can''t undo a person''s decision',
        current_setting('t.g1_late') = 'ignored'
        and (select review from public.drops where id = current_setting('t.g1')) = 'rejected', current_setting('t.g1_late'));

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"abababab-0000-4000-8000-000000000007","role":"authenticated"}', false);
do $$ begin
  perform public.save_drop(jsonb_set(jsonb_set(current_setting('t.offer')::jsonb, '{id}', to_jsonb(current_setting('t.g1'))),
                                     '{title}', '"Fixed offer"'));
  perform set_config('t.g2', public.save_drop(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb,
    '{type}', '"message"'), '{placement,lat}', '48.001')), false);
  perform set_config('t.g3', public.save_drop(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb,
    '{type}', '"message"'), '{placement,lat}', '48.002')), false);
  perform set_config('t.g4', public.save_drop(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb,
    '{type}', '"message"'), '{placement,lat}', '48.003')), false);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

do $$
declare v_ctx jsonb; v_outcome text;
begin
  v_ctx := private.claim_check(current_setting('t.g1'));
  v_outcome := private.finish_check((v_ctx ->> 'runId')::bigint, '{"decision": "approve"}');
  insert into perm_test.results (test, passed, detail)
  values ('the check can''t approve what a person turned down',
          (v_ctx ->> 'turnedDownByAPersonBefore')::boolean and v_outcome = 'hold'
          and (select review from public.drops where id = current_setting('t.g1')) = 'pending', v_outcome);

  v_ctx := private.claim_check(current_setting('t.g2'));
  perform private.fail_check((v_ctx ->> 'runId')::bigint, 'Test failure');
  insert into perm_test.results (test, passed, detail)
  values ('a failed check is tried again', (select check_state from public.drops where id = current_setting('t.g2')) = 'retry', null);

  perform set_config('hololoco.system', 'on', true);
  update public.drops set check_at = now() - interval '2 minutes' where id = current_setting('t.g2');
  perform set_config('hololoco.system', '', true);
  perform private.retry_checks();
  insert into perm_test.results (test, passed, detail)
  values ('the retry job queues it again', (select check_state from public.drops where id = current_setting('t.g2')) = 'queued', null);

  v_ctx := private.claim_check(current_setting('t.g2'));
  perform private.fail_check((v_ctx ->> 'runId')::bigint, 'not_configured', true);

  -- Nothing ever claims G's fourth drop, as if the Edge Function couldn't be reached.
  for i in 1..4 loop
    perform set_config('hololoco.system', 'on', true);
    update public.drops set check_at = now() - interval '3 minutes' where id = current_setting('t.g4');
    perform set_config('hololoco.system', '', true);
    perform private.retry_checks();
  end loop;
  insert into perm_test.results (test, passed, detail)
  values ('a check nobody answers ends with a person',
          (select check_state from public.drops where id = current_setting('t.g4')) = 'failed',
          (select check_state from public.drops where id = current_setting('t.g4')));

  insert into public.drop_checks (drop_id, owner_id, status)
  select 'x', 'abababab-0000-4000-8000-000000000007', 'done' from generate_series(1, 40);
  v_ctx := private.claim_check(current_setting('t.g3'));
  insert into perm_test.results (test, passed, detail)
  values ('forty checks a day per account at most',
          v_ctx is null and (select check_state from public.drops where id = current_setting('t.g3')) = 'failed', null);
end $$;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  select 'a check that can''t run hands the drop to a person',
         exists (select 1 from public.review_queue() j
                 where j ->> 'id' = current_setting('t.g2') and j -> 'check' ->> 'error' = 'not_configured'), null;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

select private.set_automatic_check(false);
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"abababab-0000-4000-8000-000000000007","role":"authenticated"}', false);
do $$
declare v_id text;
begin
  v_id := public.save_drop(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb,
    '{type}', '"message"'), '{placement,lat}', '48.004'));
  perform set_config('t.g5', v_id, false);
  insert into perm_test.results (test, passed, detail)
  values ('with the check off, it waits for a person instead',
          (select review = 'pending' and check_state is null from public.drops where id = v_id), null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
insert into perm_test.results (test, passed, detail)
values ('switching the check off stops its retry job',
        not exists (select 1 from cron.job where jobname = 'retry-drop-checks'), null);

-- ===== Three strikes ======================================================
-- H has a live drop and two strikes from earlier.

insert into auth.users (id, aud, role, email) values
  ('cdcdcdcd-0000-4000-8000-000000000008', 'authenticated', 'authenticated', 'h@example.invalid');
update public.profiles set display_name = 'Test Shop', adult_confirmed_at = now() where id = 'cdcdcdcd-0000-4000-8000-000000000008';

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"cdcdcdcd-0000-4000-8000-000000000008","role":"authenticated"}', false);
do $$ begin
  perform set_config('t.h1', public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '49.0')), false);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
update public.profiles set strikes = 2 where id = 'cdcdcdcd-0000-4000-8000-000000000008';

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"cdcdcdcd-0000-4000-8000-000000000008","role":"authenticated"}', false);
do $$
declare v_id text;
begin
  v_id := public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '49.001'));
  perform set_config('t.h2', v_id, false);
  insert into perm_test.results (test, passed, detail)
  values ('an account with a strike waits for a person', (select review from public.drops where id = v_id) = 'pending', null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role anon;
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('drops waiting for a person are not public', public.public_drop(current_setting('t.h2')) is null, null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$ begin
  perform public.review_drop(current_setting('t.h2'), 'reject', 'It''s spam.');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
values ('three strikes suspend the account', public.account_standing('cdcdcdcd-0000-4000-8000-000000000008') = 'suspended', public.account_standing('cdcdcdcd-0000-4000-8000-000000000008'));

set role anon;
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('a suspended account''s drops leave the map',
          public.public_drop(current_setting('t.h1')) is null
          and not exists (select 1 from public.public_drops_in_bounds(-30.01, 48.99, -29.99, 49.01) j
                          where j ->> 'id' = current_setting('t.h1')), null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"cdcdcdcd-0000-4000-8000-000000000008","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('owners see their account is suspended', public.my_standing() ->> 'standing' = 'suspended', public.my_standing()::text);
  begin
    perform public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '49.002'));
    insert into perm_test.results (test, passed, detail) values ('suspended accounts cannot add drops', false, 'save worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('suspended accounts cannot add drops', sqlerrm = 'account_suspended', sqlerrm);
  end;
  begin
    update public.drops set paused = true where id = current_setting('t.h1');
    insert into perm_test.results (test, passed, detail) values ('suspended accounts cannot change drops', false, 'update worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('suspended accounts cannot change drops', sqlerrm = 'account_suspended', sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$ begin
  perform public.review_drop(current_setting('t.h2'), 'reopen');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
values ('undoing a decision takes its strike back',
        (select strikes from public.profiles where id = 'cdcdcdcd-0000-4000-8000-000000000008') = 2 and public.account_standing('cdcdcdcd-0000-4000-8000-000000000008') = 'review'
        and public.public_drop(current_setting('t.h1')) is not null, null);

-- ===== Quests =============================================================
-- Five businesses with groups of opted-in offers, each group a degree of
-- latitude from the next. Offers are made here as the database owner.

insert into auth.users (id, aud, role, email) values
  ('a1a1a1a1-0000-4000-8000-000000000011', 'authenticated', 'authenticated', 'q1@example.invalid'),
  ('a2a2a2a2-0000-4000-8000-000000000012', 'authenticated', 'authenticated', 'q2@example.invalid'),
  ('a3a3a3a3-0000-4000-8000-000000000013', 'authenticated', 'authenticated', 'q3@example.invalid'),
  ('a4a4a4a4-0000-4000-8000-000000000014', 'authenticated', 'authenticated', 'q4@example.invalid'),
  ('a5a5a5a5-0000-4000-8000-000000000015', 'authenticated', 'authenticated', 'q5@example.invalid');
update public.profiles set display_name = 'Quest Shop ' || right(id::text, 1), adult_confirmed_at = now()
where id in ('a1a1a1a1-0000-4000-8000-000000000011', 'a2a2a2a2-0000-4000-8000-000000000012',
             'a3a3a3a3-0000-4000-8000-000000000013', 'a4a4a4a4-0000-4000-8000-000000000014',
             'a5a5a5a5-0000-4000-8000-000000000015');

create function perm_test.offer(p_owner uuid, p_lat double precision, p_rarity text)
returns text
language plpgsql
as $$
declare v_id text;
begin
  insert into public.drops (owner_id, type, title, object_id, lat, lng, time_zone, review)
  values (p_owner, 'offer', 'Quest test', 'gift', p_lat, -30.0, 'UTC', 'approved')
  returning id into v_id;
  insert into public.offers (drop_id, savings, quantity, rarity, in_quests)
  values (v_id, 'A test deal', 10, p_rarity, true);
  return v_id;
end;
$$;

-- A: four stages within a short walk, and a common offer far away.
select set_config('t.qa1', perm_test.offer('a1a1a1a1-0000-4000-8000-000000000011', 50.000, 'common'), false);
select set_config('t.qa2', perm_test.offer('a2a2a2a2-0000-4000-8000-000000000012', 50.003, 'uncommon'), false);
select set_config('t.qa3', perm_test.offer('a3a3a3a3-0000-4000-8000-000000000013', 50.006, 'uncommon'), false);
select set_config('t.qa4', perm_test.offer('a4a4a4a4-0000-4000-8000-000000000014', 50.009, 'rare'), false);
select set_config('t.qa5', perm_test.offer('a5a5a5a5-0000-4000-8000-000000000015', 51.000, 'common'), false);
-- B: the common and uncommon offers are never open at the same time.
select set_config('t.qb1', perm_test.offer('a1a1a1a1-0000-4000-8000-000000000011', 52.000, 'common'), false);
select set_config('t.qb2', perm_test.offer('a2a2a2a2-0000-4000-8000-000000000012', 52.003, 'uncommon'), false);
select set_config('t.qb3', perm_test.offer('a3a3a3a3-0000-4000-8000-000000000013', 52.006, 'rare'), false);
update public.drops set timing = 'weekly' where id in (current_setting('t.qb1'), current_setting('t.qb2'));
insert into public.schedule_blocks (drop_id, days, start_time, end_time) values
  (current_setting('t.qb1'), '{1}', '09:00', '12:00'),
  (current_setting('t.qb2'), '{1}', '13:00', '17:00');
-- C: one uncommon offer, so three stages.
select set_config('t.qc1', perm_test.offer('a1a1a1a1-0000-4000-8000-000000000011', 54.000, 'common'), false);
select set_config('t.qc2', perm_test.offer('a2a2a2a2-0000-4000-8000-000000000012', 54.003, 'uncommon'), false);
select set_config('t.qc3', perm_test.offer('a3a3a3a3-0000-4000-8000-000000000013', 54.006, 'rare'), false);
-- D: about 3 km between stages, as in the countryside.
select set_config('t.qd1', perm_test.offer('a1a1a1a1-0000-4000-8000-000000000011', 56.00, 'common'), false);
select set_config('t.qd2', perm_test.offer('a2a2a2a2-0000-4000-8000-000000000012', 56.03, 'uncommon'), false);
select set_config('t.qd3', perm_test.offer('a3a3a3a3-0000-4000-8000-000000000013', 56.06, 'rare'), false);
-- E: the common and uncommon offers are from the same business.
select set_config('t.qe1', perm_test.offer('a1a1a1a1-0000-4000-8000-000000000011', 58.000, 'common'), false);
select set_config('t.qe2', perm_test.offer('a1a1a1a1-0000-4000-8000-000000000011', 58.003, 'uncommon'), false);
select set_config('t.qe3', perm_test.offer('a2a2a2a2-0000-4000-8000-000000000012', 58.006, 'rare'), false);

select private.refresh_quests();

-- The active quest an offer is in, or null.
create function perm_test.quest_of(p_drop text)
returns text
language sql
as $$
  select q.id from public.quest_stages s join public.quests q on q.id = s.quest_id
  where s.drop_id = p_drop and q.status = 'active' limit 1;
$$;

select set_config('t.qa_quest', coalesce(perm_test.quest_of(current_setting('t.qa1')), ''), false);
select set_config('t.qc_quest', coalesce(perm_test.quest_of(current_setting('t.qc1')), ''), false);
select set_config('t.qd_quest', coalesce(perm_test.quest_of(current_setting('t.qd1')), ''), false);

insert into perm_test.results (test, passed, detail)
select 'the builder links common, uncommon and rare offers in that order',
       coalesce((select array_agg(s.drop_id || ':' || s.rarity order by s.position)
                 from public.quest_stages s where s.quest_id = current_setting('t.qa_quest')), '{}')
         = array[current_setting('t.qa1') || ':common', current_setting('t.qa2') || ':uncommon',
                 current_setting('t.qa3') || ':uncommon', current_setting('t.qa4') || ':rare']
       and (select stage_count = 4 and max_leg_m = 1600 from public.quests where id = current_setting('t.qa_quest')),
       current_setting('t.qa_quest');
insert into perm_test.results (test, passed, detail)
select 'a quest can have three stages',
       coalesce((select array_agg(s.drop_id order by s.position)
                 from public.quest_stages s where s.quest_id = current_setting('t.qc_quest')), '{}')
         = array[current_setting('t.qc1'), current_setting('t.qc2'), current_setting('t.qc3')], null;
insert into perm_test.results (test, passed, detail)
select 'stages stretch farther apart where businesses are spread out',
       coalesce((select max_leg_m = 5000 and stage_count = 3 from public.quests where id = current_setting('t.qd_quest')), false),
       current_setting('t.qd_quest');
insert into perm_test.results (test, passed, detail)
select 'offers too far away aren''t linked', perm_test.quest_of(current_setting('t.qa5')) is null, null;
insert into perm_test.results (test, passed, detail)
select 'stages have to be open at the same time',
       perm_test.quest_of(current_setting('t.qb1')) is null and perm_test.quest_of(current_setting('t.qb2')) is null
       and perm_test.quest_of(current_setting('t.qb3')) is null, null;
insert into perm_test.results (test, passed, detail)
select 'each stage is a different business',
       perm_test.quest_of(current_setting('t.qe1')) is null and perm_test.quest_of(current_setting('t.qe3')) is null, null;
insert into perm_test.results (test, passed, detail)
select 'an offer is in one quest at a time', (private.refresh_quests() ->> 'built')::int = 0
       and perm_test.quest_of(current_setting('t.qa1')) = current_setting('t.qa_quest'), null;

set role anon;
do $$
declare v_json jsonb;
begin
  select j into v_json from public.public_quests_in_bounds(-30.01, 49.99, -29.99, 50.01) j
  where j ->> 'id' = current_setting('t.qa_quest');
  insert into perm_test.results (test, passed, detail)
  values ('visitors can read quests and their stages',
          jsonb_array_length(v_json -> 'stages') = 4
          and v_json -> 'stages' -> 0 -> 'drop' -> 'offer' ->> 'rarity' = 'common'
          and v_json ->> 'openHours' = repeat('1', 168)
          and public.public_quest(current_setting('t.qa_quest')) is not null, left(v_json::text, 200));

  begin
    perform 1 from public.quests limit 1;
    insert into perm_test.results (test, passed, detail) values ('visitors cannot read the quests table', false, 'select worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('visitors cannot read the quests table', true, sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"a2a2a2a2-0000-4000-8000-000000000012","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  select 'businesses see their offer''s quest',
         (j -> 'quest' ->> 'position')::int = 2 and (j -> 'quest' ->> 'stageCount')::int = 4
         and j -> 'quest' ->> 'id' = current_setting('t.qa_quest'), (j -> 'quest')::text
  from public.my_drops() j where j ->> 'id' = current_setting('t.qa2');

  begin
    insert into public.quest_stages (quest_id, position, drop_id, rarity)
    values (current_setting('t.qa_quest'), 4, current_setting('t.qa2'), 'rare');
    insert into perm_test.results (test, passed, detail) values ('businesses cannot change quests', false, 'insert worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('businesses cannot change quests', true, sqlerrm);
  end;

  begin
    perform public.rebuild_quests();
    insert into perm_test.results (test, passed, detail) values ('only staff can build quests', false, 'rebuild worked');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('only staff can build quests', sqlerrm = 'not_staff', sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  select 'staff see every quest',
         exists (select 1 from public.staff_quests() j where j ->> 'id' = current_setting('t.qa_quest')), null;
  -- Taking a stage down hides it from the quest at once, before the next refresh.
  perform public.review_drop(current_setting('t.qc2'), 'reject', 'It''s spam.');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role anon;
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('a stage taken down leaves the public quest at once',
          public.public_quest(current_setting('t.qc_quest')) -> 'stages' -> 1 -> 'drop' = 'null'::jsonb, null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- The rare stage of A is paused, and D's rare offer sells out.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"a4a4a4a4-0000-4000-8000-000000000014","role":"authenticated"}', false);
do $$ begin
  update public.drops set paused = true where id = current_setting('t.qa4');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
update public.offers set claimed = 10 where drop_id = current_setting('t.qd3');
select private.refresh_quests();

insert into perm_test.results (test, passed, detail)
select 'a paused stage retires its quest',
       status = 'retired' and retired_reason = 'Stage 4 is paused.', status || ': ' || coalesce(retired_reason, '')
from public.quests where id = current_setting('t.qa_quest');
insert into perm_test.results (test, passed, detail)
select 'a sold-out stage retires its quest',
       status = 'retired' and retired_reason = 'Stage 3 is sold out.', status || ': ' || coalesce(retired_reason, '')
from public.quests where id = current_setting('t.qd_quest');

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"a4a4a4a4-0000-4000-8000-000000000014","role":"authenticated"}', false);
do $$ begin
  update public.drops set paused = false where id = current_setting('t.qa4');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
select private.refresh_quests();

insert into perm_test.results (test, passed, detail)
select 'a retired quest''s offers can join a new one',
       perm_test.quest_of(current_setting('t.qa1')) is not null
       and perm_test.quest_of(current_setting('t.qa1')) <> current_setting('t.qa_quest')
       and perm_test.quest_of(current_setting('t.qa4')) = perm_test.quest_of(current_setting('t.qa1')), null;

-- Test quests go before their businesses do.
delete from public.quests q
where exists (select 1 from public.quest_stages s join public.drops d on d.id = s.drop_id
              where s.quest_id = q.id
                and d.owner_id in ('a1a1a1a1-0000-4000-8000-000000000011', 'a2a2a2a2-0000-4000-8000-000000000012',
                                   'a3a3a3a3-0000-4000-8000-000000000013', 'a4a4a4a4-0000-4000-8000-000000000014',
                                   'a5a5a5a5-0000-4000-8000-000000000015'));

-- ===== The automatic photo check ==========================================
-- J posts photos; K has a strike. Upload rows are made as the database owner,
-- as above, and "copying the files" is a row in storage.objects.

insert into auth.users (id, aud, role, email) values
  ('b1b1b1b1-0000-4000-8000-000000000021', 'authenticated', 'authenticated', 'j@example.invalid'),
  ('b2b2b2b2-0000-4000-8000-000000000022', 'authenticated', 'authenticated', 'k@example.invalid');
update public.profiles set display_name = 'Photo Tester', adult_confirmed_at = now()
where id in ('b1b1b1b1-0000-4000-8000-000000000021', 'b2b2b2b2-0000-4000-8000-000000000022');
update public.profiles set strikes = 1 where id = 'b2b2b2b2-0000-4000-8000-000000000022';

insert into public.assets (id, owner_id, kind, source_format, model_path, thumbnail_path, photo_path)
select v.id::uuid, v.owner::uuid, v.kind, case v.kind when 'photo' then 'jpeg' else 'glb' end,
       v.owner || '/' || v.id || '/model.glb', v.owner || '/' || v.id || '/thumbnail.png',
       case v.kind when 'photo' then v.owner || '/' || v.id || '/photo.jpg' end
from (values
  ('c1c1c1c1-0000-4000-8000-0000000000c1', 'b1b1b1b1-0000-4000-8000-000000000021', 'photo'),
  ('c2c2c2c2-0000-4000-8000-0000000000c2', 'b1b1b1b1-0000-4000-8000-000000000021', 'photo'),
  ('c3c3c3c3-0000-4000-8000-0000000000c3', 'b1b1b1b1-0000-4000-8000-000000000021', 'photo'),
  ('c4c4c4c4-0000-4000-8000-0000000000c4', 'b2b2b2b2-0000-4000-8000-000000000022', 'photo'),
  ('c5c5c5c5-0000-4000-8000-0000000000c5', 'b1b1b1b1-0000-4000-8000-000000000021', 'model'),
  ('c6c6c6c6-0000-4000-8000-0000000000c6', 'b1b1b1b1-0000-4000-8000-000000000021', 'photo')
) v(id, owner, kind);

insert into perm_test.results (test, passed, detail)
select 'every new photo waits for the automatic check, and models don''t',
       (select scan_state = 'queued' from public.assets where id = 'c1c1c1c1-0000-4000-8000-0000000000c1')
       and (select scan_state is null from public.assets where id = 'c5c5c5c5-0000-4000-8000-0000000000c5'), null;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"b1b1b1b1-0000-4000-8000-000000000021","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  begin
    update public.assets set scan_state = 'done', status = 'approved' where id = 'c1c1c1c1-0000-4000-8000-0000000000c1';
    insert into perm_test.results (test, passed, detail) values ('people cannot mark their own photo as checked', false, 'update worked');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('people cannot mark their own photo as checked', true, sqlerrm);
  end;

  perform set_config('t.j1', public.save_drop(jsonb_set(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb,
    '{placement,lat}', '60.0'), '{objectId}', 'null'), '{assetId}', '"c1c1c1c1-0000-4000-8000-0000000000c1"')), false);
  perform set_config('t.j2', public.save_drop(jsonb_set(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb,
    '{placement,lat}', '60.001'), '{objectId}', 'null'), '{assetId}', '"c2c2c2c2-0000-4000-8000-0000000000c2"')), false);
  perform set_config('t.j3', public.save_drop(jsonb_set(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb,
    '{placement,lat}', '60.002'), '{objectId}', 'null'), '{assetId}', '"c3c3c3c3-0000-4000-8000-0000000000c3"')), false);

  select j into v_json from public.my_drops() j where j ->> 'id' = current_setting('t.j1');
  insert into perm_test.results (test, passed, detail)
  values ('a drop with a photo waits for its check, and its owner can see that',
          v_json ->> 'review' = 'pending' and v_json ->> 'photoCheck' = 'queued', v_json ->> 'photoCheck');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"b2b2b2b2-0000-4000-8000-000000000022","role":"authenticated"}', false);
do $$ begin
  perform set_config('t.j4', public.save_drop(jsonb_set(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb,
    '{placement,lat}', '60.003'), '{objectId}', 'null'), '{assetId}', '"c4c4c4c4-0000-4000-8000-0000000000c4"')), false);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

do $$
declare v_ctx jsonb; v_outcome text;
begin
  v_ctx := private.claim_photo_scan('c1c1c1c1-0000-4000-8000-0000000000c1');
  insert into perm_test.results (test, passed, detail)
  values ('only one call can claim a photo check',
          v_ctx ->> 'photo' = 'b1b1b1b1-0000-4000-8000-000000000021/c1c1c1c1-0000-4000-8000-0000000000c1/photo.jpg'
          and private.claim_photo_scan('c1c1c1c1-0000-4000-8000-0000000000c1') is null, v_ctx::text);

  -- Clean, but its files were never copied to the public bucket.
  v_outcome := private.finish_photo_scan('c1c1c1c1-0000-4000-8000-0000000000c1', '{"flags": []}', true);
  insert into perm_test.results (test, passed, detail)
  values ('a photo is only published once its files are copied',
          v_outcome = 'failed' and (select status = 'pending' from public.assets where id = 'c1c1c1c1-0000-4000-8000-0000000000c1'),
          v_outcome);

  -- Clean, with its files copied.
  perform private.claim_photo_scan('c2c2c2c2-0000-4000-8000-0000000000c2');
  insert into storage.objects (bucket_id, name) values
    ('drop-assets', 'c2c2c2c2-0000-4000-8000-0000000000c2/model.glb'),
    ('drop-assets', 'c2c2c2c2-0000-4000-8000-0000000000c2/thumbnail.png'),
    ('drop-assets', 'c2c2c2c2-0000-4000-8000-0000000000c2/photo.jpg');
  v_outcome := private.finish_photo_scan('c2c2c2c2-0000-4000-8000-0000000000c2', '{"flags": []}', true);
  insert into perm_test.results (test, passed, detail)
  values ('a clean photo goes live by itself',
          v_outcome = 'published'
          and (select review from public.drops where id = current_setting('t.j2')) = 'approved'
          and (select status = 'approved' and public_photo_path = 'c2c2c2c2-0000-4000-8000-0000000000c2/photo.jpg'
               from public.assets where id = 'c2c2c2c2-0000-4000-8000-0000000000c2'), v_outcome);
  insert into perm_test.results (test, passed, detail)
  values ('automatic photo approvals are logged',
          exists (select 1 from public.moderation_events
                  where drop_id = current_setting('t.j2') and action = 'approve' and automatic
                    and reason = 'Automatic photo check'), null);

  -- Flagged.
  perform private.claim_photo_scan('c3c3c3c3-0000-4000-8000-0000000000c3');
  v_outcome := private.finish_photo_scan('c3c3c3c3-0000-4000-8000-0000000000c3', '{"flags": ["Adult content: likely"]}', false);
  insert into perm_test.results (test, passed, detail)
  values ('a flagged photo isn''t published',
          v_outcome = 'held' and (select status = 'pending' and public_photo_path is null
                                  from public.assets where id = 'c3c3c3c3-0000-4000-8000-0000000000c3')
          and (select review from public.drops where id = current_setting('t.j3')) = 'pending', v_outcome);

  -- Clean, from an account with a strike.
  perform private.claim_photo_scan('c4c4c4c4-0000-4000-8000-0000000000c4');
  insert into storage.objects (bucket_id, name) values
    ('drop-assets', 'c4c4c4c4-0000-4000-8000-0000000000c4/model.glb'),
    ('drop-assets', 'c4c4c4c4-0000-4000-8000-0000000000c4/thumbnail.png'),
    ('drop-assets', 'c4c4c4c4-0000-4000-8000-0000000000c4/photo.jpg');
  v_outcome := private.finish_photo_scan('c4c4c4c4-0000-4000-8000-0000000000c4', '{"flags": []}', true);
  insert into perm_test.results (test, passed, detail)
  values ('a clean photo from an account under review still waits for a person',
          v_outcome = 'published' and (select review from public.drops where id = current_setting('t.j4')) = 'pending', v_outcome);

  -- The check can't run.
  perform private.claim_photo_scan('c6c6c6c6-0000-4000-8000-0000000000c6');
  perform private.fail_photo_scan('c6c6c6c6-0000-4000-8000-0000000000c6', 'not_configured');
  insert into perm_test.results (test, passed, detail)
  values ('a photo check that can''t run is marked for a person',
          (select scan_state = 'failed' and scan ->> 'error' = 'not_configured'
           from public.assets where id = 'c6c6c6c6-0000-4000-8000-0000000000c6'), null);
end $$;

set role anon;
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('visitors see a photo that passed the check',
          public.public_drop(current_setting('t.j2')) -> 'asset' ->> 'photo' = 'c2c2c2c2-0000-4000-8000-0000000000c2/photo.jpg', null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  select 'staff see flagged photos in the queue, with what was flagged',
         exists (select 1 from public.review_queue() j
                 where j ->> 'id' = current_setting('t.j3')
                   and j -> 'photoCheck' -> 'result' -> 'flags' ->> 0 = 'Adult content: likely')
         and exists (select 1 from public.review_queue() j
                     where j ->> 'id' = current_setting('t.j1') and j -> 'photoCheck' ->> 'state' = 'failed'), null;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- Supabase refuses direct deletes from storage unless this is on.
select set_config('storage.allow_delete_query', 'true', false);
delete from storage.objects
where bucket_id = 'drop-assets'
  and name in ('c2c2c2c2-0000-4000-8000-0000000000c2/model.glb', 'c2c2c2c2-0000-4000-8000-0000000000c2/thumbnail.png',
               'c2c2c2c2-0000-4000-8000-0000000000c2/photo.jpg', 'c4c4c4c4-0000-4000-8000-0000000000c4/model.glb',
               'c4c4c4c4-0000-4000-8000-0000000000c4/thumbnail.png', 'c4c4c4c4-0000-4000-8000-0000000000c4/photo.jpg');

-- ===== Plans ==============================================================
-- P1 starts on Free and becomes a business. P2 and P3 are players. P4 runs
-- events; P5 is a third business for quests.

insert into auth.users (id, aud, role, email) values
  ('f1f1f1f1-0000-4000-8000-000000000031', 'authenticated', 'authenticated', 'p1@example.invalid'),
  ('f2f2f2f2-0000-4000-8000-000000000032', 'authenticated', 'authenticated', 'p2@example.invalid'),
  ('f3f3f3f3-0000-4000-8000-000000000033', 'authenticated', 'authenticated', 'p3@example.invalid'),
  ('f4f4f4f4-0000-4000-8000-000000000034', 'authenticated', 'authenticated', 'p4@example.invalid'),
  ('f5f5f5f5-0000-4000-8000-000000000035', 'authenticated', 'authenticated', 'p5@example.invalid');
update public.profiles set display_name = 'Play Tester ' || right(id::text, 1), adult_confirmed_at = now()
where id in ('f1f1f1f1-0000-4000-8000-000000000031', 'f2f2f2f2-0000-4000-8000-000000000032',
             'f3f3f3f3-0000-4000-8000-000000000033', 'f4f4f4f4-0000-4000-8000-000000000034',
             'f5f5f5f5-0000-4000-8000-000000000035');

-- Runs a statement that should fail, and records whether it failed with this error (a LIKE pattern).
create function perm_test.expect(p_test text, p_sql text, p_error text)
returns void
language plpgsql
as $$
begin
  begin
    execute p_sql;
    insert into perm_test.results (test, passed, detail) values (p_test, false, 'it worked');
  exception when others then
    insert into perm_test.results (test, passed, detail) values (p_test, sqlerrm like p_error, sqlerrm);
  end;
end;
$$;
grant execute on function perm_test.expect(text, text, text) to anon, authenticated;

insert into perm_test.results (test, passed, detail)
select 'new accounts start on the Free plan', plan = 'free', plan
from public.profiles where id = 'f1f1f1f1-0000-4000-8000-000000000031';

insert into storage.objects (bucket_id, name) values
  ('uploads', 'f1f1f1f1-0000-4000-8000-000000000031/0a0a0a0a-0000-4000-8000-0000000000a1/model.glb'),
  ('uploads', 'f1f1f1f1-0000-4000-8000-000000000031/0a0a0a0a-0000-4000-8000-0000000000a1/thumbnail.png');

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f1f1f1f1-0000-4000-8000-000000000031","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('the Free plan can''t add offers',
    format('select public.save_drop(%L::jsonb)', jsonb_set(current_setting('t.offer')::jsonb, '{placement,lat}', '61.5')),
    'plan_offers');
  perform perm_test.expect('the Free plan can''t upload 3D models',
    $q$insert into public.assets (id, kind, source_format, model_path, thumbnail_path)
       values ('0a0a0a0a-0000-4000-8000-0000000000a1', 'model', 'glb',
               'f1f1f1f1-0000-4000-8000-000000000031/0a0a0a0a-0000-4000-8000-0000000000a1/model.glb',
               'f1f1f1f1-0000-4000-8000-000000000031/0a0a0a0a-0000-4000-8000-0000000000a1/thumbnail.png')$q$,
    'plan_models');
  perform perm_test.expect('people can''t change their own plan',
    $q$update public.profiles set plan = 'events' where id = 'f1f1f1f1-0000-4000-8000-000000000031'$q$,
    'permission denied%');

  v_json := public.my_plan();
  insert into perm_test.results (test, passed, detail)
  values ('people see their plan, what they use, and every plan',
          v_json ->> 'plan' = 'free' and jsonb_array_length(v_json -> 'plans') = 4 and (v_json ->> 'drops')::int = 0
          and (v_json -> 'plans' -> 0 ->> 'maxDrops')::int = 10, v_json::text);

  perform perm_test.expect('Free isn''t something to ask for', $q$select public.request_plan('free', 'x')$q$, 'bad_plan');
  perform perm_test.expect('a request says what it''s for', $q$select public.request_plan('business', '  ')$q$, 'note_needed');
  perform public.request_plan('plus', 'Testing');
  perform public.request_plan('business', 'Test Cafe, 1 Main St');
  insert into perm_test.results (test, passed, detail)
  values ('asking again replaces the open request',
          public.my_plan() -> 'request' ->> 'plan' = 'business' and public.my_plan() -> 'request' ->> 'status' = 'open',
          (public.my_plan() -> 'request')::text);

  perform perm_test.expect('people can''t see others'' plan requests', 'select public.plan_requests_queue()', 'not_staff');
  perform perm_test.expect('people can''t grant plans', 'select public.decide_plan_request(1, true)', 'not_staff');
  perform perm_test.expect('people can''t set plans',
    $q$select public.set_plan('f1f1f1f1-0000-4000-8000-000000000031', 'events')$q$, 'not_staff');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$
declare v_request jsonb;
begin
  select j into v_request from public.plan_requests_queue() j
  where j -> 'user' ->> 'id' = 'f1f1f1f1-0000-4000-8000-000000000031';
  insert into perm_test.results (test, passed, detail)
  values ('staff see plan requests with who''s asking',
          v_request ->> 'plan' = 'business' and v_request -> 'user' ->> 'email' = 'p1@example.invalid', v_request::text);
  perform public.decide_plan_request((v_request ->> 'id')::bigint, true, 'Welcome');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f1f1f1f1-0000-4000-8000-000000000031","role":"authenticated"}', false);
do $$
declare v_id text; v_json jsonb;
begin
  insert into perm_test.results (test, passed, detail)
  values ('a granted request changes the plan',
          public.my_plan() ->> 'plan' = 'business' and public.my_plan() -> 'request' ->> 'status' = 'granted',
          public.my_plan()::text);

  v_id := public.save_drop(jsonb_set(jsonb_set(current_setting('t.offer')::jsonb, '{placement,lat}', '61.5'), '{offer}',
    '{"savings": "A free cookie", "terms": "", "quantity": 5, "perPerson": 1, "rarity": "common", "inQuests": false,
      "kind": "giveaway", "category": "sweets", "tradeable": false}'));
  perform set_config('t.p1offer', v_id, false);
  select j into v_json from public.my_drops() j where j ->> 'id' = v_id;
  insert into perm_test.results (test, passed, detail)
  values ('offers save their kind, category, and whether they can be traded',
          v_json -> 'offer' ->> 'kind' = 'giveaway' and v_json -> 'offer' ->> 'category' = 'sweets'
          and not (v_json -> 'offer' ->> 'tradeable')::boolean, (v_json -> 'offer')::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

update public.profiles set plan_until = now() - interval '1 day' where id = 'f1f1f1f1-0000-4000-8000-000000000031';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f1f1f1f1-0000-4000-8000-000000000031","role":"authenticated"}', false);
do $$ begin
  perform perm_test.expect('a plan that has ended counts as Free',
    format('select public.save_drop(%L::jsonb)', jsonb_set(current_setting('t.offer')::jsonb, '{placement,lat}', '61.6')),
    'plan_offers');
  begin
    perform public.save_drop(jsonb_set(jsonb_set(jsonb_set(current_setting('t.offer')::jsonb, '{placement,lat}', '61.5'),
      '{id}', to_jsonb(current_setting('t.p1offer'))), '{title}', '"Renamed"'));
    insert into perm_test.results (test, passed, detail) values ('existing offers stay editable after a plan ends', true, null);
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('existing offers stay editable after a plan ends', false, sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
update public.profiles set plan_until = null where id = 'f1f1f1f1-0000-4000-8000-000000000031';

-- B is on Free with ten drops already (above).
update public.profiles set plan = 'plus' where id = 'bbbbbbbb-0000-4000-8000-000000000002';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-4000-8000-000000000002","role":"authenticated"}', false);
do $$ begin
  begin
    perform public.save_drop(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '45.3'));
    insert into perm_test.results (test, passed, detail) values ('Plus allows more drops than Free', true, null);
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('Plus allows more drops than Free', false, sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Playing ============================================================
-- P1's drops, a few metres apart: an offer with two in stock, an untradeable
-- offer, two objects, and an object far away.

create function perm_test.place(p_owner uuid, p_type text, p_lat double precision, p_quantity integer default 10,
                                p_rarity text default 'common', p_tradeable boolean default true,
                                p_in_quests boolean default false)
returns text
language plpgsql
as $$
declare v_id text;
begin
  insert into public.drops (owner_id, type, title, object_id, lat, lng, time_zone, review)
  values (p_owner, p_type, 'Play test ' || p_type, 'gift', p_lat, -30.0, 'UTC', 'approved')
  returning id into v_id;
  if p_type = 'offer' then
    insert into public.offers (drop_id, savings, quantity, per_person, rarity, tradeable, in_quests)
    values (v_id, 'A test deal', p_quantity, 1, p_rarity, p_tradeable, p_in_quests);
  end if;
  return v_id;
end;
$$;

select set_config('t.o1', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'offer', 61.0, 2), false);
select set_config('t.o2', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'offer', 61.0002, 10, 'common', false), false);
select set_config('t.ob1', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 61.0004), false);
select set_config('t.ob2', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 61.0006), false);
select set_config('t.far', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 62.0), false);

set role anon;
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('visitors can''t capture',
    format('select public.capture(%L, 61.0, -30.0, 5)', current_setting('t.o1')), 'permission denied%');
  perform perm_test.expect('visitors can''t read the inventory', 'select 1 from public.inventory limit 1', 'permission denied%');
  v_json := public.app_nearby(61.0, -30.0, 200);
  insert into perm_test.results (test, passed, detail)
  values ('anyone can see what''s nearby, nearest first',
          jsonb_array_length(v_json -> 'drops') = 4 and v_json -> 'drops' -> 0 ->> 'id' = current_setting('t.o1')
          and v_json -> 'drops' -> 3 ->> 'id' = current_setting('t.ob2') and jsonb_typeof(v_json -> 'player') = 'null',
          v_json::text);
  perform perm_test.expect('nearby needs a real place', 'select public.app_nearby(95, 0)', 'bad_location');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('capturing needs a good location fix',
    format('select public.capture(%L, 61.0, -30.0, 500)', current_setting('t.o1')), 'location_unclear');
  perform perm_test.expect('capturing needs you to be there',
    format('select public.capture(%L, 61.01, -30.0, 5)', current_setting('t.o1')), 'too_far');

  v_json := public.capture(current_setting('t.o1'), 61.0, -30.0, 5);
  perform set_config('t.i1', v_json -> 'item' ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('capturing an offer puts it in the inventory and earns XP',
          v_json -> 'item' ->> 'status' = 'held' and (v_json ->> 'xp')::int = 20 and (v_json -> 'player' ->> 'xp')::int = 20
          and exists (select 1 from public.my_inventory() j where j ->> 'id' = current_setting('t.i1')), v_json::text);
  perform perm_test.expect('each person captures an offer up to its per-person limit',
    format('select public.capture(%L, 61.0, -30.0, 5)', current_setting('t.o1')), 'already_captured');

  v_json := public.capture(current_setting('t.ob1'), 61.0004, -30.0, 5);
  perform set_config('t.i2', v_json -> 'item' ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('an object earns less XP than an offer', (v_json ->> 'xp')::int = 10, v_json ->> 'xp');
  perform perm_test.expect('captures can''t be more than 250 km/h apart',
    format('select public.capture(%L, 62.0, -30.0, 5)', current_setting('t.far')), 'moving_too_fast');

  v_json := public.capture(current_setting('t.o2'), 61.0002, -30.0, 5);
  perform set_config('t.i3', v_json -> 'item' ->> 'id', false);

  perform perm_test.expect('handles are 3 to 20 letters, digits or _', $q$select public.set_handle('no')$q$, 'bad_handle');
  perform public.set_handle('Player_One');
  insert into perm_test.results (test, passed, detail)
  values ('people choose a handle, kept in lowercase',
          public.my_player() ->> 'handle' = 'player_one' and (public.my_player() ->> 'xp')::int = 50
          and (public.my_player() ->> 'level')::int = 1, public.my_player()::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f3f3f3f3-0000-4000-8000-000000000033","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('handles are unique', $q$select public.set_handle('player_one')$q$, 'handle_taken');
  perform public.set_handle('player_two');
  v_json := public.capture(current_setting('t.o1'), 61.0, -30.0, 5);
  perform set_config('t.i4', v_json -> 'item' ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('players see only their own inventory',
          not exists (select 1 from public.my_inventory() j
                      where j ->> 'id' in (current_setting('t.i1'), current_setting('t.i2'), current_setting('t.i3'))), null);
  perform public.set_for_trade(current_setting('t.i4')::uuid, true);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f4f4f4f4-0000-4000-8000-000000000034","role":"authenticated"}', false);
do $$ begin
  perform perm_test.expect('nobody can capture an offer that''s run out',
    format('select public.capture(%L, 61.0, -30.0, 5)', current_setting('t.o1')), 'sold_out');
end $$;
reset role;
select set_config('request.jwt.claims', '{"sub":"f1f1f1f1-0000-4000-8000-000000000031","role":"authenticated"}', false);
set role authenticated;
do $$ begin
  perform perm_test.expect('businesses can''t capture their own drops',
    format('select public.capture(%L, 61.0002, -30.0, 5)', current_setting('t.o2')), 'own_drop');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- Redeeming.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_a jsonb; v_b jsonb;
begin
  v_a := public.start_redemption(current_setting('t.i1')::uuid);
  v_b := public.start_redemption(current_setting('t.i1')::uuid);
  perform set_config('t.code', v_a ->> 'code', false);
  insert into perm_test.results (test, passed, detail)
  values ('redeeming shows a 6-digit code, the same one until it''s used',
          v_a ->> 'code' ~ '^[0-9]{6}$' and v_a ->> 'code' = v_b ->> 'code', v_a::text);
  perform perm_test.expect('only offers are redeemed',
    format('select public.start_redemption(%L)', current_setting('t.i2')), 'not_an_offer');
  perform perm_test.expect('players can''t confirm their own code',
    format('select public.confirm_redemption(%L)', current_setting('t.code')), 'code_not_found');
end $$;
reset role;
select set_config('request.jwt.claims', '{"sub":"f4f4f4f4-0000-4000-8000-000000000034","role":"authenticated"}', false);
set role authenticated;
do $$ begin
  perform perm_test.expect('a code only works at its own business',
    format('select public.confirm_redemption(%L)', current_setting('t.code')), 'code_not_found');
end $$;
reset role;
select set_config('request.jwt.claims', '{"sub":"f1f1f1f1-0000-4000-8000-000000000031","role":"authenticated"}', false);
set role authenticated;
do $$
declare v_json jsonb;
begin
  v_json := public.confirm_redemption(substr(current_setting('t.code'), 1, 3) || ' ' || substr(current_setting('t.code'), 4));
  insert into perm_test.results (test, passed, detail)
  values ('the business types in the code, and that redeems the offer',
          v_json ->> 'player' = 'player_one'
          and (select (j -> 'stats' ->> 'redeemed')::int from public.my_drops() j where j ->> 'id' = current_setting('t.o1')) = 1
          and (select (j -> 'stats' ->> 'captures')::int from public.my_drops() j where j ->> 'id' = current_setting('t.o1')) = 2,
          v_json::text);
  perform perm_test.expect('a code works once',
    format('select public.confirm_redemption(%L)', current_setting('t.code')), 'code_not_found');
  insert into perm_test.results (test, passed, detail)
  values ('businesses see their redemptions',
          exists (select 1 from public.recent_redemptions() j where j ->> 'player' = 'player_one'), null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- Trading.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_shelf jsonb; v_trade jsonb;
begin
  insert into perm_test.results (test, passed, detail)
  values ('a redeemed offer stays in the inventory as redeemed',
          (select j ->> 'status' from public.my_inventory() j where j ->> 'id' = current_setting('t.i1')) = 'redeemed', null);

  v_shelf := public.player_shelf('Player_Two');
  insert into perm_test.results (test, passed, detail)
  values ('players see only what others put up for trade',
          jsonb_array_length(v_shelf -> 'items') = 1 and v_shelf -> 'items' -> 0 ->> 'id' = current_setting('t.i4')
          and v_shelf -> 'captures' is null, v_shelf::text);
  perform perm_test.expect('an offer its business made untradeable can''t go up for trade',
    format('select public.set_for_trade(%L, true)', current_setting('t.i3')), 'not_tradeable');
  perform perm_test.expect('an untradeable offer can''t be left on the map',
    format('select public.drop_item(%L, 61.0, -30.0)', current_setting('t.i3')), 'not_tradeable');
  perform perm_test.expect('an untradeable offer can''t be offered in a trade',
    format('select public.propose_trade(%L, array[%L]::uuid[], array[%L]::uuid[])',
           'player_two', current_setting('t.i3'), current_setting('t.i4')), 'item_not_available');
  perform perm_test.expect('nobody trades with themselves',
    format('select public.propose_trade(%L, array[%L]::uuid[])', 'player_one', current_setting('t.i2')), 'trade_with_self');

  v_trade := public.propose_trade('player_two', array[current_setting('t.i2')]::uuid[], array[current_setting('t.i4')]::uuid[]);
  perform set_config('t.trade', v_trade ->> 'id', false);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f3f3f3f3-0000-4000-8000-000000000033","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  insert into perm_test.results (test, passed, detail)
  values ('people see trades offered to them',
          exists (select 1 from public.my_trades() j
                  where j ->> 'id' = current_setting('t.trade') and not (j ->> 'fromMe')::boolean
                    and j -> 'other' ->> 'handle' = 'player_one'), null);
  v_json := public.answer_trade(current_setting('t.trade')::uuid, true);
  insert into perm_test.results (test, passed, detail)
  values ('accepting a trade swaps the items',
          v_json ->> 'status' = 'accepted'
          and exists (select 1 from public.my_inventory() j where j ->> 'id' = current_setting('t.i2') and j ->> 'source' = 'trade')
          and not exists (select 1 from public.my_inventory() j where j ->> 'id' = current_setting('t.i4')), v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_trade jsonb;
begin
  insert into perm_test.results (test, passed, detail)
  values ('a traded offer can be redeemed by its new owner',
          public.start_redemption(current_setting('t.i4')::uuid) ->> 'code' ~ '^[0-9]{6}$', null);

  v_trade := public.propose_trade('player_two', array[current_setting('t.i4')]::uuid[]);
  perform set_config('t.trade2', v_trade ->> 'id', false);
  perform public.discard_item(current_setting('t.i4')::uuid);
  insert into perm_test.results (test, passed, detail)
  values ('a discarded offer goes back in stock',
          (public.public_drop(current_setting('t.o1')) -> 'offer' ->> 'remaining')::int = 1,
          public.public_drop(current_setting('t.o1')) -> 'offer' ->> 'remaining');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f3f3f3f3-0000-4000-8000-000000000033","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('a trade fails if an item in it was used since',
          public.answer_trade(current_setting('t.trade2')::uuid, true) ->> 'status' = 'failed', null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- Leaving items on the map.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.capture(current_setting('t.ob2'), 61.0006, -30.0, 5);
  perform set_config('t.i5', v_json -> 'item' ->> 'id', false);
  perform public.drop_item(current_setting('t.i5')::uuid, 61.0006, -30.0);
  insert into perm_test.results (test, passed, detail)
  values ('an item left on the map shows as left',
          (select j ->> 'status' from public.my_inventory() j where j ->> 'id' = current_setting('t.i5')) = 'dropped', null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f3f3f3f3-0000-4000-8000-000000000033","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  insert into perm_test.results (test, passed, detail)
  values ('players see items left on the map nearby',
          exists (select 1 from jsonb_array_elements(public.app_nearby(61.0006, -30.0, 100) -> 'items') x
                  where x ->> 'id' = current_setting('t.i5')), null);
  perform perm_test.expect('picking up needs you to be there',
    format('select public.pick_up_item(%L, 61.01, -30.0, 5)', current_setting('t.i5')), 'too_far');
  v_json := public.pick_up_item(current_setting('t.i5')::uuid, 61.0006, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('anyone nearby can pick it up, for 5 XP',
          (v_json ->> 'xp')::int = 5 and v_json -> 'item' ->> 'status' = 'held', v_json::text);
  perform public.drop_item(current_setting('t.i5')::uuid, 61.0006, -30.0);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

update public.loose_items set expires_at = now() - interval '1 minute' where item_id = current_setting('t.i5')::uuid;
select private.play_upkeep();
insert into perm_test.results (test, passed, detail)
select 'an item nobody picks up goes back to whoever left it',
       owner_id = 'f3f3f3f3-0000-4000-8000-000000000033' and status = 'held', status
from public.inventory where id = current_setting('t.i5')::uuid;

-- Picking things up again: your own drop back off the map, and what you threw away.
select set_config('t.mine', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 61.001), false);
select set_config('t.again', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 61.0008), false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f1f1f1f1-0000-4000-8000-000000000031","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('picking your own drop back up needs you to be there',
    format('select public.take_back_drop(%L, 61.01, -30.0, 5)', current_setting('t.mine')), 'too_far');
  perform perm_test.expect('your own offers stay on the map',
    format('select public.take_back_drop(%L, 61.0002, -30.0, 5)', current_setting('t.o2')), 'own_offer');
  v_json := public.take_back_drop(current_setting('t.mine'), 61.001, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('your own drop can be picked back up: into your bag and off the map, for no XP',
          v_json -> 'item' ->> 'status' = 'held' and v_json -> 'item' ->> 'kind' = 'object' and (v_json ->> 'xp')::int = 0
          and exists (select 1 from public.my_inventory() j where j ->> 'id' = v_json -> 'item' ->> 'id')
          and public.public_drop(current_setting('t.mine')) is null
          and exists (select 1 from public.my_drops() j where j ->> 'id' = current_setting('t.mine') and (j ->> 'paused')::boolean),
          v_json::text);
  perform perm_test.expect('a drop picked back up is gone from the map',
    format('select public.take_back_drop(%L, 61.001, -30.0, 5)', current_setting('t.mine')), 'not_available');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role anon;
do $$ begin
  perform perm_test.expect('visitors can''t pick drops back up',
    format('select public.take_back_drop(%L, 61.0004, -30.0, 5)', current_setting('t.ob1')), 'permission denied%');
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_first jsonb; v_again jsonb;
begin
  perform perm_test.expect('only the one who made a drop can pick it back up',
    format('select public.take_back_drop(%L, 61.0004, -30.0, 5)', current_setting('t.ob1')), 'not_available');
  v_first := public.capture(current_setting('t.again'), 61.0008, -30.0, 5);
  perform public.discard_item((v_first -> 'item' ->> 'id')::uuid);
  insert into perm_test.results (test, passed, detail)
  values ('something thrown away shows as not captured nearby',
          (select (x ->> 'captured')::boolean from jsonb_array_elements(public.app_nearby(61.0008, -30.0, 100) -> 'drops') x
           where x ->> 'id' = current_setting('t.again')) = false, null);
  v_again := public.capture(current_setting('t.again'), 61.0008, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('something thrown away can be captured again, with XP only the first time',
          (v_first ->> 'xp')::int = 10 and (v_again ->> 'xp')::int = 0 and v_again -> 'item' ->> 'status' = 'held'
          and (select (x ->> 'captured')::boolean from jsonb_array_elements(public.app_nearby(61.0008, -30.0, 100) -> 'drops') x
               where x ->> 'id' = current_setting('t.again')), v_again::text);
  perform perm_test.expect('while you have it, it can''t be captured again',
    format('select public.capture(%L, 61.0008, -30.0, 5)', current_setting('t.again')), 'already_captured');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- Mock locations and test mode. T is a tester; P2 isn't.
insert into auth.users (id, aud, role, email) values
  ('f6f6f6f6-0000-4000-8000-000000000036', 'authenticated', 'authenticated', 'p6@example.invalid');
update public.profiles set display_name = 'Play Tester 6', adult_confirmed_at = now()
where id = 'f6f6f6f6-0000-4000-8000-000000000036';
select set_config('t.m0', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 61.0010), false);
select set_config('t.m1', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 61.0012), false);
select set_config('t.m2', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 61.0014), false);
select set_config('t.m3', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 61.0016), false);
select set_config('t.jump1', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 62.5), false);
select set_config('t.jump2', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 62.6), false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('players can''t capture with a mock location',
    format('select public.capture(%L, 61.0010, -30.0, 5, true)', current_setting('t.m0')), 'mock_location');
  v_json := public.capture(current_setting('t.m0'), 61.0010, -30.0, 5, false);
  perform perm_test.expect('players can''t leave things with a mock location',
    format('select public.drop_item(%L, 61.0010, -30.0, true)', v_json -> 'item' ->> 'id'), 'mock_location');
  perform perm_test.expect('only testers can turn on test mode', 'select public.set_test_mode(true)', 'not_tester');
  insert into perm_test.results (test, passed, detail)
  values ('my_player says you aren''t a tester',
          (public.my_player() ->> 'tester')::boolean = false and (public.my_player() ->> 'testMode')::boolean = false
          and public.my_player() ->> 'handle' = 'player_one', public.my_player()::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role anon;
do $$ begin
  perform perm_test.expect('visitors can''t turn on test mode', 'select public.set_test_mode(true)', 'permission denied%');
end $$;
reset role;

insert into private.testers (user_id) values ('f6f6f6f6-0000-4000-8000-000000000036');

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  insert into perm_test.results (test, passed, detail)
  values ('a tester starts with test mode off',
          (public.my_player() ->> 'tester')::boolean and not (public.my_player() ->> 'testMode')::boolean, public.my_player()::text);
  perform perm_test.expect('with test mode off, a tester can''t use a mock location either',
    format('select public.capture(%L, 61.0012, -30.0, 5, true)', current_setting('t.m1')), 'mock_location');

  v_json := public.set_test_mode(true);
  perform public.capture(current_setting('t.m1'), 61.0012, -30.0, 5, true);
  perform public.capture(current_setting('t.jump1'), 62.5, -30.0, 5, true);
  insert into perm_test.results (test, passed, detail)
  values ('in test mode, a tester can use a mock location and jump from place to place',
          (v_json ->> 'testMode')::boolean
          and (select count(*) from public.my_inventory() j
               where j ->> 'dropId' in (current_setting('t.m1'), current_setting('t.jump1'))) = 2, v_json::text);

  v_json := public.set_test_mode(false);
  perform public.capture(current_setting('t.m2'), 61.0014, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('test-mode captures leave the last place alone, so turning it off doesn''t trip the speed check',
          not (v_json ->> 'testMode')::boolean
          and exists (select 1 from public.my_inventory() j where j ->> 'dropId' = current_setting('t.m2')), v_json::text);
  perform perm_test.expect('with test mode off, a tester gets the speed check like everyone',
    format('select public.capture(%L, 62.6, -30.0, 5)', current_setting('t.jump2')), 'moving_too_fast');
  perform perm_test.expect('with test mode off, a tester can''t pick things up with a mock location',
    format('select public.pick_up_item(%L, 61.0016, -30.0, 5, true)', gen_random_uuid()), 'mock_location');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'the last place is where the tester really was',
       round(last_lat::numeric, 4) = 61.0014, last_lat::text
from public.player_stats where user_id = 'f6f6f6f6-0000-4000-8000-000000000036';

-- Numbered copies: T captures first, P3 second, and the drop stays on the map.
select set_config('t.c1', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 61.0018), false);
update public.player_stats set last_capture_at = null
where user_id in ('f6f6f6f6-0000-4000-8000-000000000036', 'f3f3f3f3-0000-4000-8000-000000000033');

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
select set_config('t.c1_first', public.capture(current_setting('t.c1'), 61.0018, -30.0, 5)::text, false);
select set_config('request.jwt.claims', '{"sub":"f3f3f3f3-0000-4000-8000-000000000033","role":"authenticated"}', false);
select set_config('t.c1_second', public.capture(current_setting('t.c1'), 61.0018, -30.0, 5)::text, false);
-- P3's bag is counted later on, so P3 throws this one away again (its number stays used).
select public.discard_item((current_setting('t.c1_second')::jsonb -> 'item' ->> 'id')::uuid);
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'every capture is a numbered copy: the first gets #1, the next #2, and the drop stays',
       (a -> 'item' ->> 'copy')::int = 1 and (b -> 'item' ->> 'copy')::int = 2 and (b -> 'item' ->> 'copies')::int = 2
       and a -> 'item' ->> 'shelf' = 'objects' and public.public_drop(current_setting('t.c1')) is not null,
       (a -> 'item')::text || ' / ' || (b -> 'item')::text
from (select current_setting('t.c1_first')::jsonb a, current_setting('t.c1_second')::jsonb b) x;

insert into perm_test.results (test, passed, detail)
select 'a copy keeps its number, and copies says how many there are now',
       (public.item_to_json(i) ->> 'copy')::int = 1 and (public.item_to_json(i) ->> 'copies')::int = 2, public.item_to_json(i)::text
from public.inventory i where i.id = (current_setting('t.c1_first')::jsonb -> 'item' ->> 'id')::uuid;

-- Shelves: T's bag is full of offers (one goes in first, by the database owner), and T
-- has room for one event. Rows go straight in, as the database owner on T's behalf, so
-- the space check runs as for T.
insert into public.inventory (owner_id, kind, snapshot, source, captured_by) values
  ('f6f6f6f6-0000-4000-8000-000000000036', 'offer', '{"title": "A coupon"}', 'capture', 'f6f6f6f6-0000-4000-8000-000000000036');
update public.player_stats set bag_slots = private.bag_used('f6f6f6f6-0000-4000-8000-000000000036'), event_slots = 1
where user_id = 'f6f6f6f6-0000-4000-8000-000000000036';
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
insert into public.inventory (owner_id, kind, snapshot, source, captured_by) values
  ('f6f6f6f6-0000-4000-8000-000000000036', 'message', '{"title": "A note", "found": null}', 'capture', 'f6f6f6f6-0000-4000-8000-000000000036'),
  ('f6f6f6f6-0000-4000-8000-000000000036', 'message', '{"title": "A show", "found": {"title": "A show"}}', 'capture', 'f6f6f6f6-0000-4000-8000-000000000036'),
  ('f6f6f6f6-0000-4000-8000-000000000036', 'object', '{"title": "A thing"}', 'capture', 'f6f6f6f6-0000-4000-8000-000000000036');
do $$ begin
  perform perm_test.expect('events have their own spaces',
    $q$insert into public.inventory (owner_id, kind, snapshot, source, captured_by) values ('f6f6f6f6-0000-4000-8000-000000000036', 'message',
       '{"title": "Another show", "found": {"title": "Another show"}}', 'capture', 'f6f6f6f6-0000-4000-8000-000000000036')$q$, 'events_full');
  perform perm_test.expect('only offers use the bag''s spaces',
    $q$insert into public.inventory (owner_id, kind, snapshot, source, captured_by) values ('f6f6f6f6-0000-4000-8000-000000000036', 'offer',
       '{"title": "Another coupon"}', 'capture', 'f6f6f6f6-0000-4000-8000-000000000036')$q$, 'bag_full');
end $$;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'messages and objects take no space, with a full bag; each item says its shelf',
       count(*) filter (where public.item_to_json(i) ->> 'shelf' = 'messages') = 1
       and count(*) filter (where public.item_to_json(i) ->> 'shelf' = 'events') = 1
       and count(*) filter (where public.item_to_json(i) ->> 'shelf' = 'objects') >= 2,
       string_agg(public.item_to_json(i) ->> 'shelf', ', ')
from public.inventory i where i.owner_id = 'f6f6f6f6-0000-4000-8000-000000000036' and i.status = 'held';

insert into perm_test.results (test, passed, detail)
select 'the player says how many events they hold, of how many',
       (j ->> 'eventsHeld')::int = 1 and (j ->> 'eventSlots')::int = 1 and (j ->> 'bagUsed')::int = (j ->> 'bagSlots')::int, j::text
from (select public.player_json('f6f6f6f6-0000-4000-8000-000000000036') j) x;

-- ===== Collections ========================================================
-- T (on Free) makes a collection of two items, two copies each. P3 collects both
-- and finishes it; P2 takes the last copy of the first, which leaves the map.
select set_config('t.k1', perm_test.place('f6f6f6f6-0000-4000-8000-000000000036', 'object', 61.0020), false);
select set_config('t.k2', perm_test.place('f6f6f6f6-0000-4000-8000-000000000036', 'object', 61.0022), false);
select set_config('t.k3', perm_test.place('f6f6f6f6-0000-4000-8000-000000000036', 'object', 61.0024), false);
update public.player_stats set last_capture_at = null
where user_id in ('f2f2f2f2-0000-4000-8000-000000000032', 'f3f3f3f3-0000-4000-8000-000000000033',
                  'f5f5f5f5-0000-4000-8000-000000000035');

set role anon;
do $$ begin
  perform perm_test.expect('visitors have no collections', 'select public.my_collections()', 'permission denied%');
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
do $$
declare v_json jsonb; v_id text;
begin
  v_json := public.save_collection('{"title": "Test critters", "style": "series"}');
  v_id := v_json ->> 'id';
  perform set_config('t.col', v_id, false);
  insert into perm_test.results (test, passed, detail)
  values ('a collection gets an award named after it', v_json ->> 'awardTitle' = 'Test critters complete' and v_json ->> 'style' = 'series',
          v_json::text);
  perform perm_test.expect('the Free plan has room for one collection',
    $q$select public.save_collection('{"title": "Another"}')$q$, 'limit_collections');
  perform perm_test.expect('the Free plan allows up to 10 copies of an item',
    format('select public.set_collectible(%L, %L, %L, 11)', current_setting('t.k1'), v_id, 'rare'), 'limit_copies');
  perform perm_test.expect('collectibles have five rarities',
    format('select public.set_collectible(%L, %L, %L, 2)', current_setting('t.k1'), v_id, 'mythic'), 'bad_rarity');
  perform public.set_collectible(current_setting('t.k1'), v_id, 'rare', 2);
  perform public.set_collectible(current_setting('t.k3'), v_id, 'common', 2);
  perform public.set_collectible(current_setting('t.k2'), v_id, 'legendary', 2);
  perform public.unset_collectible(current_setting('t.k3'));
  v_json := public.my_collections() -> 'collections' -> 0;
  insert into perm_test.results (test, passed, detail)
  values ('items are numbered in their collection, and taking one out closes the gap',
          jsonb_array_length(v_json -> 'items') = 2 and (v_json -> 'items' -> 1 ->> 'position')::int = 2
          and v_json -> 'items' -> 1 ->> 'dropId' = current_setting('t.k2')
          and (public.my_collections() -> 'limits' ->> 'copies')::int = 10, v_json::text);
  v_json := public.public_drop(current_setting('t.k2')) -> 'collectible';
  insert into perm_test.results (test, passed, detail)
  values ('a collectible drop says its collection, number, rarity and edition',
          v_json ->> 'rarity' = 'legendary' and (v_json ->> 'position')::int = 2 and (v_json ->> 'count')::int = 2
          and (v_json ->> 'copies')::int = 2 and (v_json ->> 'remaining')::int = 2 and v_json ->> 'collection' = 'Test critters',
          v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f3f3f3f3-0000-4000-8000-000000000033","role":"authenticated"}', false);
do $$
declare v_first jsonb; v_xp integer; v_award jsonb;
begin
  v_xp := (public.my_player() ->> 'xp')::int;
  v_first := public.capture(current_setting('t.k1'), 61.0020, -30.0, 5);
  perform public.capture(current_setting('t.k2'), 61.0022, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('a copy of a collectible has its rarity and goes on the Collectibles shelf',
          v_first -> 'item' ->> 'shelf' = 'collectibles' and v_first -> 'item' ->> 'rarity' = 'rare'
          and (v_first -> 'item' ->> 'copy')::int = 1, v_first -> 'item' ->> 'shelf');
  select j into v_award from public.my_inventory() j where j -> 'drop' -> 'award' ->> 'collectionId' = current_setting('t.col');
  insert into perm_test.results (test, passed, detail)
  values ('holding one of each finishes the collection: a numbered award, not for trading, and 100 XP',
          (v_award ->> 'copy')::int = 1 and not (v_award ->> 'tradeable')::boolean and v_award ->> 'shelf' = 'collectibles'
          and v_award ->> 'title' = 'Test critters complete' and (public.my_player() ->> 'xp')::int = v_xp + 120,
          coalesce(v_award::text, 'no award') || ' / xp ' || ((public.my_player() ->> 'xp')::int - v_xp));
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.capture(current_setting('t.k1'), 61.0020, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('the last copy takes the drop off the map',
          (v_json -> 'item' ->> 'copy')::int = 2 and public.public_drop(current_setting('t.k1')) is null, v_json -> 'item' ->> 'copy');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- Even back on the map, it has no copies left.
update public.drops set paused = false where id = current_setting('t.k1');
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f5f5f5f5-0000-4000-8000-000000000035","role":"authenticated"}', false);
do $$ begin
  perform perm_test.expect('an edition never goes past its cap',
    format('select public.capture(%L, 61.0020, -30.0, 5)', current_setting('t.k1')), 'all_collected');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('once copies are out, an item''s rarity stays',
    format('select public.set_collectible(%L, %L, %L, 2)', current_setting('t.k2'), current_setting('t.col'), 'common'), 'collectible_in_use');
  perform perm_test.expect('once copies are out, an edition can''t grow',
    format('select public.set_collectible(%L, %L, %L, 3)', current_setting('t.k2'), current_setting('t.col'), 'legendary'), 'edition_closed');
  perform perm_test.expect('a collection people have collected from can''t be deleted',
    format('select public.delete_collection(%L)', current_setting('t.col')), 'collection_in_use');
  v_json := public.my_collections() -> 'collections' -> 0;
  insert into perm_test.results (test, passed, detail)
  values ('its maker sees how many copies are out, and how many have finished it',
          (v_json -> 'items' -> 0 ->> 'collected')::int = 2 and (v_json -> 'items' -> 1 ->> 'collected')::int = 1
          and (v_json ->> 'finished')::int = 1, v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Trails =============================================================
-- T (on Free) makes a trail of three messages, and puts k2 on the map from afar.
-- P5 sees the trail's start from afar; each next stop shows only once the one
-- before is captured, and the last finishes it.
select set_config('t.r1', perm_test.place('f6f6f6f6-0000-4000-8000-000000000036', 'message', 61.0030), false);
select set_config('t.r2', perm_test.place('f6f6f6f6-0000-4000-8000-000000000036', 'message', 61.0032), false);
select set_config('t.r3', perm_test.place('f6f6f6f6-0000-4000-8000-000000000036', 'message', 61.0034), false);
update public.player_stats set last_capture_at = null where user_id = 'f5f5f5f5-0000-4000-8000-000000000035';

set role anon;
do $$ begin
  perform perm_test.expect('visitors have no trails of their own', 'select public.my_trails()', 'permission denied%');
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
do $$
declare v_json jsonb; v_id text; v_ids text[];
begin
  v_json := public.save_trail('{"title": "Test murals"}');
  v_id := v_json ->> 'id';
  perform set_config('t.trail', v_id, false);
  perform perm_test.expect('the Free plan has room for one trail',
    $q$select public.save_trail('{"title": "Another"}')$q$, 'limit_trails');
  perform perm_test.expect('a trail''s stops are its maker''s own drops',
    format('select public.set_trail_stops(%L, array[%L])', v_id, current_setting('t.ob1')), 'not_found');
  perform public.set_trail_stops(v_id, array[current_setting('t.r1'), current_setting('t.r3')]);
  perform public.add_trail_stop(v_id, current_setting('t.r2'));
  perform public.add_trail_stop(v_id, current_setting('t.r2'));
  v_json := public.set_trail_stops(v_id, array[current_setting('t.r1'), current_setting('t.r2'), current_setting('t.r3')]);
  insert into perm_test.results (test, passed, detail)
  values ('a trail''s stops go in order, each once, and its award is named after it',
          jsonb_array_length(v_json -> 'stops') = 3 and v_json -> 'stops' -> 1 ->> 'dropId' = current_setting('t.r2')
          and (v_json -> 'stops' -> 2 ->> 'position')::int = 3 and v_json ->> 'awardTitle' = 'Test murals complete'
          and (public.my_trails() -> 'limits' ->> 'stops')::int = 10, v_json::text);
  perform perm_test.expect('a trail''s maker can''t take its stops back off the map',
    format('select public.take_back_drop(%L, 61.0030, -30.0, 5)', current_setting('t.r1')), 'drop_in_use');
  -- Copies of k2 are out, and it can still go on the map from afar.
  perform public.set_collectible(current_setting('t.k2'), current_setting('t.col'), 'legendary', 2, true);
  select array_agg(j ->> 'id') into v_ids from public.public_drops_in_bounds(-30.1, 61.001, -29.9, 61.004) j;
  insert into perm_test.results (test, passed, detail)
  values ('the public map shows a trail''s first stop and collectibles on the map from afar, not what''s hidden',
          current_setting('t.r1') = any (v_ids) and current_setting('t.k2') = any (v_ids)
          and not current_setting('t.r2') = any (v_ids) and not current_setting('t.r3') = any (v_ids)
          and not current_setting('t.k1') = any (v_ids), array_to_string(v_ids, ','));
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f5f5f5f5-0000-4000-8000-000000000035","role":"authenticated"}', false);
do $$
declare v_near jsonb; v_trails jsonb; v_xp integer; v_award jsonb;
begin
  -- From about 1 km away.
  v_near := public.app_nearby(61.0130, -30.0, 1500);
  insert into perm_test.results (test, passed, detail)
  values ('a trail''s first stop and collectibles on the map from afar show beyond sight; the rest don''t',
          exists (select 1 from jsonb_array_elements(v_near -> 'far') x where x ->> 'id' = current_setting('t.r1'))
          and exists (select 1 from jsonb_array_elements(v_near -> 'far') x where x ->> 'id' = current_setting('t.k2'))
          and not exists (select 1 from jsonb_array_elements(v_near -> 'far') x
                          where x ->> 'id' in (current_setting('t.r2'), current_setting('t.r3'), current_setting('t.k1'))),
          v_near -> 'far');
  -- Up close.
  v_near := public.app_nearby(61.0032, -30.0, 1500);
  insert into perm_test.results (test, passed, detail)
  values ('a trail''s later stops stay hidden up close',
          exists (select 1 from jsonb_array_elements(v_near -> 'drops') x where x ->> 'id' = current_setting('t.r1'))
          and not exists (select 1 from jsonb_array_elements(v_near -> 'drops') x
                          where x ->> 'id' in (current_setting('t.r2'), current_setting('t.r3'))),
          v_near -> 'drops');
  perform perm_test.expect('a trail''s stop can''t be captured before the one before it',
    format('select public.capture(%L, 61.0032, -30.0, 5)', current_setting('t.r2')), 'not_available');

  v_xp := (public.my_player() ->> 'xp')::int;
  perform public.capture(current_setting('t.r1'), 61.0030, -30.0, 5);
  v_near := public.app_nearby(61.0130, -30.0, 1500);
  v_trails := public.app_trails(61.0030, -30.0);
  insert into perm_test.results (test, passed, detail)
  values ('capturing a stop shows the next one, from afar too, and the trail says what''s next',
          exists (select 1 from jsonb_array_elements(v_near -> 'far') x where x ->> 'id' = current_setting('t.r2'))
          and not exists (select 1 from jsonb_array_elements(v_near -> 'far') x
                          where x ->> 'id' in (current_setting('t.r1'), current_setting('t.r3')))
          and (v_trails -> 0 ->> 'reached')::int = 1 and v_trails -> 0 -> 'next' ->> 'id' = current_setting('t.r2')
          and v_trails -> 0 -> 'stops' -> 1 ->> 'title' is not null and v_trails -> 0 -> 'stops' -> 2 ->> 'title' is null,
          v_trails::text);

  perform public.capture(current_setting('t.r2'), 61.0032, -30.0, 5);
  perform public.capture(current_setting('t.r3'), 61.0034, -30.0, 5);
  select j into v_award from public.my_inventory() j where j -> 'drop' -> 'award' ->> 'trailId' = current_setting('t.trail');
  v_trails := public.app_trails(61.0034, -30.0);
  insert into perm_test.results (test, passed, detail)
  values ('the last stop finishes the trail: a numbered award, not for trading, and 100 XP',
          (v_award ->> 'copy')::int = 1 and not (v_award ->> 'tradeable')::boolean and v_award ->> 'shelf' = 'collectibles'
          and v_award -> 'drop' -> 'award' ->> 'kind' = 'trail'
          and v_award ->> 'title' = 'Test murals complete' and (public.my_player() ->> 'xp')::int = v_xp + 115
          and (v_trails -> 0 ->> 'reached')::int = 3 and (v_trails -> 0 -> 'award' ->> 'number')::int = 1
          and v_trails -> 0 -> 'next' = 'null'::jsonb,
          coalesce(v_award::text, 'no award') || ' / xp ' || ((public.my_player() ->> 'xp')::int - v_xp));
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.my_trails() -> 'trails' -> 0;
  insert into perm_test.results (test, passed, detail)
  values ('a trail''s maker sees how many people started and finished it',
          (v_json ->> 'started')::int = 1 and (v_json ->> 'finished')::int = 1, v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

delete from public.drops where id = current_setting('t.r2');
insert into perm_test.results (test, passed, detail)
select 'deleting a stop''s drop moves the stops after it up',
       array_agg(s.position order by s.position) = array[1, 2]::smallint[]
       and (array_agg(s.drop_id order by s.position))[2] = current_setting('t.r3'),
       array_agg(s.position order by s.position)::text
from public.trail_stops s where s.trail_id = current_setting('t.trail');

-- ===== Friends and tours ==================================================
-- P5 asks T to be friends by T's trading name, and T accepts. T leaves a
-- friends-only message: P5 sees and captures it, P3 (not a friend) can't. P5 sends
-- T a note with a gift, which T leaves on the map for friends only. T blocks P3.
-- Then T makes a tour, and P5 captures its stops out of order to finish it.
update public.profiles set handle = 'tester_t' where id = 'f6f6f6f6-0000-4000-8000-000000000036';
update public.profiles set handle = 'player_five' where id = 'f5f5f5f5-0000-4000-8000-000000000035';
select set_config('t.fd', perm_test.place('f6f6f6f6-0000-4000-8000-000000000036', 'message', 61.0040), false);
update public.drops set audience = 'friends' where id = current_setting('t.fd');
select set_config('t.u1', perm_test.place('f6f6f6f6-0000-4000-8000-000000000036', 'message', 61.0050), false);
select set_config('t.u2', perm_test.place('f6f6f6f6-0000-4000-8000-000000000036', 'message', 61.0052), false);
select set_config('t.gift', (select i.id::text from public.inventory i
                             where i.owner_id = 'f5f5f5f5-0000-4000-8000-000000000035' and i.drop_id = current_setting('t.r1')), false);
update public.player_stats set last_capture_at = null
where user_id in ('f3f3f3f3-0000-4000-8000-000000000033', 'f5f5f5f5-0000-4000-8000-000000000035');

set role anon;
do $$ begin
  perform perm_test.expect('visitors have no friends list', 'select public.my_friends()', 'permission denied%');
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f5f5f5f5-0000-4000-8000-000000000035","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('a friend request needs a trading name that exists',
    $q$select public.request_friend('nobody_here')$q$, 'player_not_found');
  perform perm_test.expect('you can''t befriend yourself', $q$select public.request_friend('player_five')$q$, 'own_handle');
  v_json := public.request_friend('  Tester_T ');
  insert into perm_test.results (test, passed, detail)
  values ('friend requests go by trading name',
          v_json -> 'outgoing' -> 0 ->> 'handle' = 'tester_t' and jsonb_array_length(v_json -> 'friends') = 0, v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f3f3f3f3-0000-4000-8000-000000000033","role":"authenticated"}', false);
do $$ begin
  perform perm_test.expect('only friends can send notes',
    $q$select public.send_note('f6f6f6f6-0000-4000-8000-000000000036', 'hi')$q$, 'not_friends');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.my_friends();
  insert into perm_test.results (test, passed, detail)
  values ('a friend request waits for an answer', v_json -> 'incoming' -> 0 ->> 'handle' = 'player_five', v_json::text);
  v_json := public.answer_friend('f5f5f5f5-0000-4000-8000-000000000035', true);
  insert into perm_test.results (test, passed, detail)
  values ('accepting a request makes them friends',
          v_json -> 'friends' -> 0 ->> 'handle' = 'player_five' and jsonb_array_length(v_json -> 'incoming') = 0,
          v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f5f5f5f5-0000-4000-8000-000000000035","role":"authenticated"}', false);
do $$
declare v_near jsonb; v_note jsonb;
begin
  v_near := public.app_nearby(61.0040, -30.0, 1500);
  insert into perm_test.results (test, passed, detail)
  values ('friends see a friends-only drop, marked as a friend''s',
          exists (select 1 from jsonb_array_elements(v_near -> 'drops') x
                  where x ->> 'id' = current_setting('t.fd') and (x ->> 'friend')::boolean), v_near -> 'drops');
  perform public.capture(current_setting('t.fd'), 61.0040, -30.0, 5);
  perform perm_test.expect('notes can''t carry links',
    $q$select public.send_note('f6f6f6f6-0000-4000-8000-000000000036', 'Look at www.example.com')$q$, 'note_links');
  v_note := public.send_note('f6f6f6f6-0000-4000-8000-000000000036', 'Found your message! Here''s one for you.',
                             current_setting('t.gift')::uuid);
  insert into perm_test.results (test, passed, detail)
  values ('a note can carry a gift from the bag',
          v_note -> 'item' ->> 'id' = current_setting('t.gift') and (v_note ->> 'mine')::boolean
          and not exists (select 1 from public.my_inventory() j where j ->> 'id' = current_setting('t.gift')),
          v_note::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
do $$
declare v_json jsonb; v_unread integer;
begin
  v_unread := (public.my_friends() -> 'friends' -> 0 ->> 'unread')::int;
  v_json := public.my_notes('f5f5f5f5-0000-4000-8000-000000000035');
  insert into perm_test.results (test, passed, detail)
  values ('a friend''s note arrives unread, with the gift in the bag, and reading it marks it read',
          v_unread = 1 and jsonb_array_length(v_json -> 'notes') = 1 and not (v_json -> 'notes' -> 0 ->> 'mine')::boolean
          and (public.my_friends() -> 'friends' -> 0 ->> 'unread')::int = 0
          and exists (select 1 from public.my_inventory() j where j ->> 'id' = current_setting('t.gift')),
          v_json::text);
  perform public.drop_item(current_setting('t.gift')::uuid, 61.0045, -30.0, false, true);
  v_json := public.block_player('f3f3f3f3-0000-4000-8000-000000000033');
  insert into perm_test.results (test, passed, detail)
  values ('blocking someone lists them as blocked', v_json -> 'blocked' -> 0 ->> 'id' = 'f3f3f3f3-0000-4000-8000-000000000033',
          v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f3f3f3f3-0000-4000-8000-000000000033","role":"authenticated"}', false);
do $$
declare v_near jsonb;
begin
  v_near := public.app_nearby(61.0042, -30.0, 1500);
  insert into perm_test.results (test, passed, detail)
  values ('others see neither friends-only drops nor items left for friends',
          not exists (select 1 from jsonb_array_elements(v_near -> 'drops') x where x ->> 'id' = current_setting('t.fd'))
          and not exists (select 1 from jsonb_array_elements(v_near -> 'items') x where x ->> 'id' = current_setting('t.gift')),
          v_near::text);
  perform perm_test.expect('others can''t capture a friends-only drop',
    format('select public.capture(%L, 61.0040, -30.0, 5)', current_setting('t.fd')), 'not_available');
  perform perm_test.expect('others can''t pick up an item left for friends',
    format('select public.pick_up_item(%L::uuid, 61.0045, -30.0, 5)', current_setting('t.gift')), 'not_available');
  perform perm_test.expect('someone who blocked you can''t be found', $q$select public.request_friend('tester_t')$q$,
    'player_not_found');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'the website''s map leaves out friends-only drops', not current_setting('t.fd') = any (array_agg(j ->> 'id')),
       array_agg(j ->> 'id')::text
from public.public_drops_in_bounds(-30.1, 61.003, -29.9, 61.006) j;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
do $$
declare v_id text;
begin
  perform public.delete_trail(current_setting('t.trail'));
  v_id := public.save_trail('{"title": "Test tour", "kind": "tour"}') ->> 'id';
  perform set_config('t.tour', v_id, false);
  perform public.set_trail_stops(v_id, array[current_setting('t.u1'), current_setting('t.u2')]);
  insert into perm_test.results (test, passed, detail)
  values ('a community set from someone other than staff waits for review',
          (select t ->> 'review' = 'pending' from jsonb_array_elements(public.my_trails() -> 'trails') t where t ->> 'id' = v_id),
          (public.my_trails() -> 'trails')::text);
  perform perm_test.expect('only staff review community sets', format('select public.review_trail(%L, true)', v_id), 'not_staff');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

update public.player_stats set last_capture_at = null where user_id = 'f5f5f5f5-0000-4000-8000-000000000035';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f5f5f5f5-0000-4000-8000-000000000035","role":"authenticated"}', false);
do $$
declare v_near jsonb;
begin
  v_near := public.app_nearby(61.0150, -30.0, 1500);
  insert into perm_test.results (test, passed, detail)
  values ('a community set waiting for review isn''t listed or shown from afar',
          not exists (select 1 from jsonb_array_elements(public.app_trails(61.0050, -30.0)) t where t ->> 'id' = current_setting('t.tour'))
          and not exists (select 1 from jsonb_array_elements(v_near -> 'far') x
                          where x ->> 'id' in (current_setting('t.u1'), current_setting('t.u2'))),
          v_near -> 'far');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  insert into perm_test.results (test, passed, detail)
  values ('staff see the community sets waiting for review',
          exists (select 1 from jsonb_array_elements(public.staff_trail_reviews()) t
                  where t ->> 'id' = current_setting('t.tour') and t -> 'maker' ->> 'name' = 'tester_t'),
          public.staff_trail_reviews()::text);
  perform public.review_trail(current_setting('t.tour'), true);
  v_json := public.save_trail('{"title": "Staff set", "kind": "tour"}');
  insert into perm_test.results (test, passed, detail)
  values ('community sets from staff need no review', v_json ->> 'review' = 'approved', v_json::text);
  perform public.delete_trail(v_json ->> 'id');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f5f5f5f5-0000-4000-8000-000000000035","role":"authenticated"}', false);
do $$
declare v_near jsonb; v_near2 jsonb; v_trails jsonb; v_xp integer;
begin
  v_near := public.app_nearby(61.0150, -30.0, 1500);
  insert into perm_test.results (test, passed, detail)
  values ('every stop of a tour shows on the map from afar',
          exists (select 1 from jsonb_array_elements(v_near -> 'far') x where x ->> 'id' = current_setting('t.u1'))
          and exists (select 1 from jsonb_array_elements(v_near -> 'far') x where x ->> 'id' = current_setting('t.u2'))
          and exists (select 1 from jsonb_array_elements(v_near -> 'far') x
                      where x ->> 'id' = current_setting('t.u2') and x -> 'trail' ->> 'kind' = 'tour'),
          v_near -> 'far');
  v_xp := (public.my_player() ->> 'xp')::int;
  perform public.capture(current_setting('t.u2'), 61.0052, -30.0, 5);
  v_trails := public.app_trails(61.0052, -30.0);
  insert into perm_test.results (test, passed, detail)
  values ('a tour''s stops count in any order, and its next stop is the nearest left',
          (select (t ->> 'reached')::int = 1 and t -> 'next' ->> 'id' = current_setting('t.u1')
                  and (t -> 'stops' -> 1 ->> 'done')::boolean and not (t -> 'stops' -> 0 ->> 'done')::boolean
           from jsonb_array_elements(v_trails) t where t ->> 'id' = current_setting('t.tour')),
          v_trails::text);
  perform public.capture(current_setting('t.u1'), 61.0050, -30.0, 5);
  v_trails := public.app_trails(61.0050, -30.0);
  insert into perm_test.results (test, passed, detail)
  values ('capturing every stop of a tour finishes it, with its award and 100 XP',
          (select (t -> 'award' ->> 'number')::int = 1 from jsonb_array_elements(v_trails) t where t ->> 'id' = current_setting('t.tour'))
          and exists (select 1 from public.my_inventory() j
                      where j -> 'drop' -> 'award' ->> 'trailId' = current_setting('t.tour') and j -> 'drop' -> 'award' ->> 'kind' = 'tour')
          and (public.my_player() ->> 'xp')::int = v_xp + 110,
          v_trails::text || ' / xp ' || ((public.my_player() ->> 'xp')::int - v_xp));
  perform perm_test.expect('a finished hunt or set can''t be left',
    format($q$select public.leave_quest('trail', %L)$q$, current_setting('t.tour')), 'quest_finished');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f6f6f6f6-0000-4000-8000-000000000036","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.save_trail(jsonb_build_object('id', current_setting('t.tour'), 'title', 'Test tour, renamed', 'kind', 'tour'));
  insert into perm_test.results (test, passed, detail)
  values ('changing an approved community set sends it back for review', v_json ->> 'review' = 'pending', v_json::text);
  perform perm_test.expect('you can''t leave your own hunt or set',
    format($q$select public.leave_quest('trail', %L)$q$, current_setting('t.tour')), 'trail_not_found');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
values ('levels need 100 XP, then 300, then 600',
        public.level_for(0) = 1 and public.level_for(99) = 1 and public.level_for(100) = 2 and public.level_for(299) = 2
        and public.level_for(300) = 3 and public.level_for(600) = 4 and public.xp_for_level(3) = 300, null);

insert into perm_test.results (test, passed, detail)
select 'rarer offers show up less often',
       count(*) filter (where private.rarity_roll('d' || i, 'common', null)) = 1000
       and count(*) filter (where private.rarity_roll('d' || i, 'uncommon', null)) between 520 and 680
       and count(*) filter (where private.rarity_roll('d' || i, 'rare', null)) between 220 and 380,
       count(*) filter (where private.rarity_roll('d' || i, 'uncommon', null)) || ' uncommon, '
       || count(*) filter (where private.rarity_roll('d' || i, 'rare', null)) || ' rare of 1000'
from generate_series(1, 1000) i;

-- ===== Playing a quest, and themes ========================================

select set_config('t.s1', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'offer', 63.0, 10, 'common', true, true), false);
select set_config('t.s2', perm_test.place('f4f4f4f4-0000-4000-8000-000000000034', 'offer', 63.0003, 10, 'uncommon', true, true), false);
select set_config('t.s3', perm_test.place('f5f5f5f5-0000-4000-8000-000000000035', 'offer', 63.0006, 10, 'rare', true, true), false);
select set_config('t.c1', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'offer', 64.0, 10, 'common', true, true), false);
select set_config('t.c2', perm_test.place('f4f4f4f4-0000-4000-8000-000000000034', 'offer', 64.0003, 10, 'uncommon', true, true), false);
select set_config('t.c3', perm_test.place('f5f5f5f5-0000-4000-8000-000000000035', 'offer', 64.0006, 10, 'rare', true, true), false);
update public.offers set category = 'coffee'
where drop_id in (current_setting('t.c1'), current_setting('t.c2'), current_setting('t.c3'));
select private.refresh_quests();
select set_config('t.quest', perm_test.quest_of(current_setting('t.s1')), false);
select set_config('t.cquest', perm_test.quest_of(current_setting('t.c1')), false);

insert into perm_test.results (test, passed, detail)
select 'a quest of one kind of business gets its theme',
       q.theme = 'coffee' and q.name like 'Coffee crawl: %' and q.stage_count = 3
       and public.quest_to_json(q) ->> 'themeName' = 'Coffee crawl', q.name
from public.quests q where q.id = current_setting('t.cquest');
insert into perm_test.results (test, passed, detail)
select 'other quests are mixed', q.theme is null and q.stage_count = 3, q.name
from public.quests q where q.id = current_setting('t.quest');

update public.player_stats set last_capture_at = null;
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_json jsonb; v_near jsonb;
begin
  perform perm_test.expect('later quest stages are locked until the one before is done',
    format('select public.capture(%L, 63.0003, -30.0, 5)', current_setting('t.s2')), 'quest_locked');
  v_near := public.app_nearby(63.0003, -30.0, 100);
  insert into perm_test.results (test, passed, detail)
  values ('locked quest stages don''t show up',
          not exists (select 1 from jsonb_array_elements(v_near -> 'drops') x
                      where x ->> 'id' in (current_setting('t.s2'), current_setting('t.s3')))
          and exists (select 1 from jsonb_array_elements(v_near -> 'drops') x where x ->> 'id' = current_setting('t.s1')),
          v_near::text);

  v_json := public.capture(current_setting('t.s1'), 63.0, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('capturing the first stage starts the quest',
          (v_json -> 'quest' ->> 'stage')::int = 1 and (v_json ->> 'xp')::int = 45, v_json::text);
  perform public.capture(current_setting('t.s2'), 63.0003, -30.0, 5);
  v_json := public.capture(current_setting('t.s3'), 63.0006, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('finishing a quest earns a bonus and points',
          (v_json -> 'quest' ->> 'completed')::boolean and (v_json ->> 'xp')::int = 475 and (v_json ->> 'points')::int = 100,
          v_json::text);
  insert into perm_test.results (test, passed, detail)
  values ('players see the quests they''ve played',
          exists (select 1 from public.my_quests() j
                  where j ->> 'id' = current_setting('t.quest') and j -> 'progress' ->> 'completedAt' is not null), null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

update public.offers set category = 'food' where drop_id = current_setting('t.c2');
select private.refresh_quests();
insert into perm_test.results (test, passed, detail)
select 'a themed quest retires when an offer changes its kind of business',
       status = 'retired' and retired_reason = 'Stage 2 is a different kind of business now.', retired_reason
from public.quests where id = current_setting('t.cquest');

-- ===== Events =============================================================

update public.profiles set plan = 'events' where id = 'f4f4f4f4-0000-4000-8000-000000000034';
select set_config('t.e1', perm_test.place('f4f4f4f4-0000-4000-8000-000000000034', 'object', 65.0), false);
select set_config('t.e2', perm_test.place('f4f4f4f4-0000-4000-8000-000000000034', 'object', 65.0003), false);
select set_config('t.er', perm_test.place('f4f4f4f4-0000-4000-8000-000000000034', 'offer', 65.0006, 5), false);
select set_config('t.event_payload', jsonb_build_object(
  'title', 'Test trail', 'description', 'Two stops.', 'format', 'trail',
  'startsAt', now() - interval '1 hour', 'endsAt', now() + interval '1 day',
  'stopXp', 30, 'bonusXp', 200, 'bonusPoints', 40, 'rewardDropId', current_setting('t.er'),
  'stops', jsonb_build_array(current_setting('t.e1'), current_setting('t.e2')))::text, false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f1f1f1f1-0000-4000-8000-000000000031","role":"authenticated"}', false);
do $$ begin
  perform perm_test.expect('events need the Events plan',
    format('select public.save_event(%L::jsonb)', jsonb_set(current_setting('t.event_payload')::jsonb, '{stops}',
           jsonb_build_array(current_setting('t.o1'), current_setting('t.o2')))), 'plan_events');
end $$;
reset role;
select set_config('request.jwt.claims', '{"sub":"f4f4f4f4-0000-4000-8000-000000000034","role":"authenticated"}', false);
set role authenticated;
do $$
declare v_id text;
begin
  perform perm_test.expect('an event''s stops are the business''s own drops',
    format('select public.save_event(%L::jsonb)', jsonb_set(current_setting('t.event_payload')::jsonb, '{stops}',
           jsonb_build_array(current_setting('t.e1'), current_setting('t.o1')))), 'event_stops');
  v_id := public.save_event(current_setting('t.event_payload')::jsonb);
  perform set_config('t.event', v_id, false);
  insert into perm_test.results (test, passed, detail)
  values ('businesses on the Events plan make events from their drops',
          exists (select 1 from public.my_events() j where j ->> 'id' = v_id and jsonb_array_length(j -> 'stops') = 2), null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

update public.player_stats set last_capture_at = null;
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.capture(current_setting('t.e2'), 65.0003, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('a trail''s stops count only in order',
          jsonb_array_length(v_json -> 'events') = 0 and jsonb_typeof(v_json -> 'item') = 'object', v_json::text);
  perform public.capture(current_setting('t.e1'), 65.0, -30.0, 5);
  v_json := public.capture(current_setting('t.e2'), 65.0003, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('finishing an event earns its bonus, points and reward',
          (v_json -> 'events' -> 0 ->> 'completed')::boolean and (v_json ->> 'xp')::int = 230
          and (v_json ->> 'points')::int = 40 and jsonb_array_length(v_json -> 'rewards') = 1
          and jsonb_typeof(v_json -> 'item') = 'null', v_json::text);
  insert into perm_test.results (test, passed, detail)
  values ('the app sees events nearby, with the player''s progress',
          exists (select 1 from jsonb_array_elements(public.app_nearby(65.0, -30.0, 200) -> 'events') x
                  where x ->> 'id' = current_setting('t.event') and x -> 'progress' ->> 'completedAt' is not null), null);
end $$;
reset role;
select set_config('request.jwt.claims', '{"sub":"f4f4f4f4-0000-4000-8000-000000000034","role":"authenticated"}', false);
set role authenticated;
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('businesses see how many players finished their events',
          (select (j ->> 'finished')::int from public.my_events() j where j ->> 'id' = current_setting('t.event')) = 1, null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('anyone can open an event', public.public_event(current_setting('t.event')) ->> 'title' = 'Test trail', null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Sight and bag space ================================================
-- P3's bag is full of offers (one goes in first, by the database owner): one more offer
-- won't fit, though an object still does. With 50 m of sight, only the drops within
-- 50 m show up.

insert into public.inventory (owner_id, kind, snapshot, source, captured_by) values
  ('f3f3f3f3-0000-4000-8000-000000000033', 'offer', '{"title": "A coupon"}', 'capture', 'f3f3f3f3-0000-4000-8000-000000000033');
update public.player_stats set bag_slots = private.bag_used('f3f3f3f3-0000-4000-8000-000000000033'), sight_m = 50, last_capture_at = null
where user_id = 'f3f3f3f3-0000-4000-8000-000000000033';
select set_config('t.bo', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'offer', 61.0003), false);
select set_config('t.bob', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'object', 61.0003), false);
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f3f3f3f3-0000-4000-8000-000000000033","role":"authenticated"}', false);
do $$
declare
  v_near jsonb;
  v_object jsonb;
begin
  perform perm_test.expect('a bag full of offers takes no more offers',
    format('select public.capture(%L, 61.0003, -30.0, 5)', current_setting('t.bo')), 'bag_full');
  v_near := public.app_nearby(61.0, -30.0, 1500);
  insert into perm_test.results (test, passed, detail)
  values ('players see drops only as far as their sight',
          (v_near ->> 'radius')::int = 50
          and not exists (select 1 from jsonb_array_elements(v_near -> 'drops') x where x ->> 'id' = current_setting('t.ob2'))
          and exists (select 1 from jsonb_array_elements(v_near -> 'drops') x where x ->> 'id' = current_setting('t.ob1'))
          and (public.my_player() ->> 'bagUsed')::int = (public.my_player() ->> 'bagSlots')::int,
          v_near ->> 'radius');
  v_object := public.capture(current_setting('t.bob'), 61.0003, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('an object still fits in a bag full of offers: objects take none of its spaces',
          v_object -> 'item' ->> 'shelf' = 'objects'
          and (public.my_player() ->> 'bagUsed')::int = (public.my_player() ->> 'bagSlots')::int,
          v_object::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Offers that lose value =============================================

select set_config('t.v1', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'offer', 66.0, 5), false);
update public.offers set value_cents = 1000, decay_percent = 10, decay_days = 1, created_at = now() - interval '3 days 1 hour'
where drop_id = current_setting('t.v1');
insert into perm_test.results (test, passed, detail)
select 'an offer loses its share of its original value every period, by the database''s clock',
       (public.drop_to_json(d) -> 'offer' ->> 'valueNowCents')::int = 700, public.drop_to_json(d) -> 'offer' ->> 'valueNowCents'
from public.drops d where d.id = current_setting('t.v1');
insert into perm_test.results (test, passed, detail)
values ('an offer with no value or no decay keeps what it had',
        public.offer_value_now(null, 10, 1, now() - interval '9 days') is null
        and public.offer_value_now(500, 0, 1, now() - interval '9 days') = 500
        and public.offer_value_now(500, 50, 1, now() - interval '400 days') = 0, null);
insert into perm_test.results (test, passed, detail)
values ('$20 losing 25% a day is $10 after 2 days and $0 after 4',
        public.offer_value_now(2000, 25, 1, now() - interval '2 days 1 hour') = 1000
        and public.offer_value_now(2000, 25, 1, now() - interval '4 days 1 hour') = 0
        and public.offer_value_now(2000, 25, 1, now() - interval '9 days') = 0, null);

-- Test quests go before their businesses do.
delete from public.quests q
where exists (select 1 from public.quest_stages s join public.drops d on d.id = s.drop_id
              where s.quest_id = q.id
                and d.owner_id in ('f1f1f1f1-0000-4000-8000-000000000031', 'f4f4f4f4-0000-4000-8000-000000000034',
                                   'f5f5f5f5-0000-4000-8000-000000000035'));
-- Supabase refuses direct deletes from storage unless this is on.
select set_config('storage.allow_delete_query', 'true', false);
delete from storage.objects
where bucket_id = 'uploads' and name like 'f1f1f1f1-0000-4000-8000-000000000031/%';

select set_config('storage.allow_delete_query', 'false', false);

-- ===== The event finder ===================================================
-- These switch the finder's mode, so the mode it had goes back at the end. The runs
-- they start are deleted before the file ends, so the Edge Function never sees them.
select set_config('t.found_mode', private.finder_mode(), false);
select set_config('t.found_max_run', coalesce((select max(id) from public.found_runs), 0)::text, false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000001","role":"authenticated"}', false);
do $$ begin
  begin
    perform public.run_finder('austin');
    insert into perm_test.results (test, passed, detail) values ('only staff can start a search', false, 'search started');
  exception when raise_exception then
    insert into perm_test.results (test, passed, detail) values ('only staff can start a search', sqlerrm = 'not_allowed', sqlerrm);
  end;
  begin
    perform private.set_finder_mode('live');
    insert into perm_test.results (test, passed, detail) values ('people cannot switch the finder', false, 'switched');
  exception when insufficient_privilege then
    insert into perm_test.results (test, passed, detail) values ('people cannot switch the finder', true, sqlerrm);
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

select private.set_finder_mode('off');
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$ begin
  perform public.run_finder('austin');
  insert into perm_test.results (test, passed, detail) values ('staff cannot search while the finder is off', false, 'search started');
exception when raise_exception then
  insert into perm_test.results (test, passed, detail) values ('staff cannot search while the finder is off', sqlerrm = 'finder_off', sqlerrm);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

select private.found_daily();
insert into perm_test.results (test, passed, detail)
select 'the morning job starts nothing while the finder is off', count(*) = 0, count(*)::text
from public.found_runs where id > current_setting('t.found_max_run')::bigint;

-- Test mode, with five found events waiting for staff.
select private.set_finder_mode('test');
select private.found_save_event(null, 'austin', jsonb_build_object(
  'title', 'Perm test ' || w, 'category', 'music', 'venue_key', 'perm-test-' || w,
  'starts', to_char((now() at time zone 'America/Chicago') + interval '3 days', 'YYYY-MM-DD"T"HH24:MI'),
  'lat', 30.2672 + n * 0.01, 'lng', -97.7431))
from unnest(array['alpha', 'bravo', 'charlie', 'delta', 'echo']) with ordinality as t(w, n);
select private.found_daily();
insert into perm_test.results (test, passed, detail)
select 'in test mode the morning job waits while 5 found events are waiting',
       count(*) = 0 and (select count(*) from public.found_events e
                         where e.title like 'Perm test %' and e.status = 'pending') = 5,
       count(*)::text
from public.found_runs where id > current_setting('t.found_max_run')::bigint;
-- ===== Events as a list ===================================================
-- A found event's drop: P2 marks it, then adds it, from anywhere; it can't be
-- captured; taking it off the list empties it again.
select set_config('t.evdrop', (select id from public.drops where false), false);
insert into public.drops (owner_id, type, title, object_id, lat, lng, time_zone, review, found_event_id)
select 'eeeeeeee-0000-4000-8000-000000000005', 'message', 'Perm test show', 'note', 63.5, -30.0, 'UTC', 'approved', e.id
from public.found_events e where e.title = 'Perm test alpha';
select set_config('t.evdrop', (select d.id from public.drops d where d.title = 'Perm test show'), false);
update public.player_stats set last_capture_at = null where user_id = 'f2f2f2f2-0000-4000-8000-000000000032';

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_first jsonb; v_list jsonb;
begin
  perform public.mark_event(current_setting('t.evdrop'), 'interested');
  v_first := public.my_event_list();
  perform public.mark_event(current_setting('t.evdrop'), 'added');
  v_list := public.my_event_list();
  insert into perm_test.results (test, passed, detail)
  values ('people mark an event interesting, or add it to their list, from anywhere',
          v_first -> 0 ->> 'mark' = 'interested' and jsonb_array_length(v_list) = 1 and v_list -> 0 ->> 'mark' = 'added'
          and v_list -> 0 ->> 'id' = current_setting('t.evdrop') and v_list -> 0 -> 'found' is not null,
          v_list::text);
  perform perm_test.expect('events can''t be captured, only added to the list',
    format('select public.capture(%L, 63.5, -30.0, 5)', current_setting('t.evdrop')), 'event_add_instead');
  perform perm_test.expect('only events go on the events list',
    format('select public.mark_event(%L, %L)', current_setting('t.ob1'), 'added'), 'not_an_event');
  perform public.mark_event(current_setting('t.evdrop'), null);
  insert into perm_test.results (test, passed, detail)
  values ('an event can come off the list', jsonb_array_length(public.my_event_list()) = 0, public.my_event_list()::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
delete from public.drops where id = current_setting('t.evdrop');

delete from public.found_events where title like 'Perm test %' and search_id is null;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$ begin
  perform set_config('t.found_run', public.run_finder('austin') ->> 'runId', false);
exception when raise_exception then
  perform set_config('t.found_run', sqlerrm, false);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
insert into perm_test.results (test, passed, detail)
select 'a staff search in test mode is a test run, and switches the finder''s tick on',
       coalesce((select r.mode = 'test' and r.all_topics from public.found_runs r
                 where r.id::text = current_setting('t.found_run')), false)
       and coalesce((select j.active from cron.job j where j.jobname = 'found-tick'), false),
       current_setting('t.found_run');

delete from public.found_runs where id > current_setting('t.found_max_run')::bigint;
select private.found_tick();
insert into perm_test.results (test, passed, detail)
select 'the tick switches itself off once no search is open', not j.active, j.active::text
from cron.job j where j.jobname = 'found-tick';

select private.set_finder_mode(current_setting('t.found_mode'));

-- ===== Quests players make ================================================
-- P2 builds a quest from three businesses' opted-in coupons, ending in a rare one,
-- and shares it; P4 (a friend) sees it once shared, and finishes it.
select set_config('t.pq1', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'offer', 66.0000, 10, 'common', true, true), false);
select set_config('t.pq2', perm_test.place('eeeeeeee-0000-4000-8000-000000000005', 'offer', 66.0002, 10, 'uncommon', true, true), false);
select set_config('t.pq3', perm_test.place('f5f5f5f5-0000-4000-8000-000000000035', 'offer', 66.0004, 10, 'rare', true, true), false);
select set_config('t.pqx', perm_test.place('f1f1f1f1-0000-4000-8000-000000000031', 'offer', 66.0006, 10, 'rare', true, true), false);
select set_config('t.pqn', perm_test.place('f5f5f5f5-0000-4000-8000-000000000035', 'offer', 66.0008, 10, 'rare', true, false), false);
select private.befriend('f2f2f2f2-0000-4000-8000-000000000032', 'f4f4f4f4-0000-4000-8000-000000000034');
update public.player_stats set last_capture_at = null where user_id = 'f4f4f4f4-0000-4000-8000-000000000034';

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$
declare v_options jsonb; v_json jsonb;
begin
  v_options := public.quest_options(66.0, -30.0);
  insert into perm_test.results (test, passed, detail)
  values ('quests are built from coupons their businesses opted in',
          exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'id' = current_setting('t.pq1'))
          and exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'id' = current_setting('t.pq3'))
          and not exists (select 1 from jsonb_array_elements(v_options) x where x ->> 'id' = current_setting('t.pqn')),
          v_options::text);
  perform perm_test.expect('a quest has 3 to 6 stops',
    format($q$select public.save_player_quest('{"title": "Night", "stops": [%s, %s]}')$q$,
           to_json(current_setting('t.pq1')), to_json(current_setting('t.pq2'))), 'quest_stop_count');
  perform perm_test.expect('each stop of a quest is a different business',
    format($q$select public.save_player_quest('{"title": "Night", "stops": [%s, %s, %s]}')$q$,
           to_json(current_setting('t.pq1')), to_json(current_setting('t.pq2')), to_json(current_setting('t.pqx'))), 'quest_same_business');
  perform perm_test.expect('a quest ends in a rare prize',
    format($q$select public.save_player_quest('{"title": "Night", "stops": [%s, %s, %s]}')$q$,
           to_json(current_setting('t.pq3')), to_json(current_setting('t.pq2')), to_json(current_setting('t.pq1'))), 'quest_last_not_rare');
  perform perm_test.expect('a quest''s stops are coupons opted into quests',
    format($q$select public.save_player_quest('{"title": "Night", "stops": [%s, %s, %s]}')$q$,
           to_json(current_setting('t.pq1')), to_json(current_setting('t.pq2')), to_json(current_setting('t.pqn'))), 'quest_stop_not_open');
  v_json := public.save_player_quest(jsonb_build_object('title', 'Test night out', 'shared', false,
              'stops', jsonb_build_array(current_setting('t.pq1'), current_setting('t.pq2'), current_setting('t.pq3'))));
  perform set_config('t.pquest', v_json ->> 'id', false);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f4f4f4f4-0000-4000-8000-000000000034","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('friends don''t see a quest until it''s shared',
          not exists (select 1 from jsonb_array_elements(public.my_player_quests(66.0, -30.0)) x where x ->> 'id' = current_setting('t.pquest')),
          null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f2f2f2f2-0000-4000-8000-000000000032","role":"authenticated"}', false);
do $$ begin
  perform public.share_player_quest(current_setting('t.pquest'), true);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f4f4f4f4-0000-4000-8000-000000000034","role":"authenticated"}', false);
do $$
declare v_quest jsonb;
begin
  select x into v_quest from jsonb_array_elements(public.my_player_quests(66.0, -30.0)) x where x ->> 'id' = current_setting('t.pquest');
  insert into perm_test.results (test, passed, detail)
  values ('friends see a shared quest, with its stops and the next one',
          v_quest is not null and not (v_quest ->> 'mine')::boolean and (v_quest ->> 'count')::int = 3
          and v_quest -> 'next' ->> 'id' = current_setting('t.pq1'), coalesce(v_quest::text, 'not seen'));
  perform public.capture(current_setting('t.pq1'), 66.0000, -30.0, 5);
  perform public.capture(current_setting('t.pq2'), 66.0002, -30.0, 5);
  perform public.capture(current_setting('t.pq3'), 66.0004, -30.0, 5);
  select x into v_quest from jsonb_array_elements(public.my_player_quests(66.0, -30.0)) x where x ->> 'id' = current_setting('t.pquest');
  insert into perm_test.results (test, passed, detail)
  values ('capturing every stop in order finishes the quest',
          (v_quest ->> 'finished')::boolean and (v_quest ->> 'reached')::int = 3,
          v_quest::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'finishing a quest earns 150 XP', count(*) = 1, count(*)::text
from public.xp_log l where l.user_id = 'f4f4f4f4-0000-4000-8000-000000000034' and l.reason = 'quest_complete' and l.xp = 150;

-- ===== Your own stop, and leaving =========================================
-- P5 is also a friend of P2, and plays P2's shared quest, whose prize is P5's own
-- rare coupon. P5 leaves it partway and comes back, then finishes it there.
select private.befriend('f2f2f2f2-0000-4000-8000-000000000032', 'f5f5f5f5-0000-4000-8000-000000000035');
update public.player_stats set last_capture_at = null where user_id = 'f5f5f5f5-0000-4000-8000-000000000035';
select set_config('t.pq3_claimed', (select claimed::text from public.offers where drop_id = current_setting('t.pq3')), false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"f5f5f5f5-0000-4000-8000-000000000035","role":"authenticated"}', false);
do $$
declare v_quest jsonb; v_left boolean; v_xp integer; v_result jsonb;
begin
  perform perm_test.expect('your own drop is still yours when it isn''t a stop in someone else''s quest',
    format('select public.capture(%L, 66.0008, -30.0, 5)', current_setting('t.pqn')), 'own_drop');
  perform public.capture(current_setting('t.pq1'), 66.0000, -30.0, 5);
  perform public.capture(current_setting('t.pq2'), 66.0002, -30.0, 5);
  perform public.leave_quest('player_quest', current_setting('t.pquest'));
  select (x ->> 'left')::boolean into v_left from jsonb_array_elements(public.my_player_quests(66.0, -30.0)) x
  where x ->> 'id' = current_setting('t.pquest');
  perform public.leave_quest('player_quest', current_setting('t.pquest'), false);
  select x into v_quest from jsonb_array_elements(public.my_player_quests(66.0, -30.0)) x where x ->> 'id' = current_setting('t.pquest');
  insert into perm_test.results (test, passed, detail)
  values ('leaving a quest marks it left, and coming back keeps what was collected',
          v_left and not (v_quest ->> 'left')::boolean and (v_quest ->> 'reached')::int = 2
          and (v_quest -> 'next' ->> 'ownStop')::boolean and (v_quest -> 'stops' -> 2 ->> 'yours')::boolean,
          coalesce(v_quest::text, 'not seen'));
  perform perm_test.expect('leaving needs a kind it knows',
    format($q$select public.leave_quest('tour', %L)$q$, current_setting('t.pquest')), 'bad_kind');

  v_xp := (public.my_player() ->> 'xp')::int;
  v_result := public.capture(current_setting('t.pq3'), 66.0004, -30.0, 5);
  select x into v_quest from jsonb_array_elements(public.my_player_quests(66.0, -30.0)) x where x ->> 'id' = current_setting('t.pquest');
  insert into perm_test.results (test, passed, detail)
  values ('your own stop in a friend''s quest counts: no XP for it, and it finishes the quest',
          (v_result ->> 'own')::boolean and (v_result ->> 'xp')::int = 0 and (v_quest ->> 'finished')::boolean
          and (public.my_player() ->> 'xp')::int = v_xp + 150,
          v_result::text || ' / xp ' || ((public.my_player() ->> 'xp')::int - v_xp));
  perform perm_test.expect('your own coupon can''t be redeemed',
    format('select public.start_redemption(%L::uuid)', v_result -> 'item' ->> 'id'), 'own_offer');
  perform perm_test.expect('a finished quest can''t be left',
    format($q$select public.leave_quest('player_quest', %L)$q$, current_setting('t.pquest')), 'quest_finished');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'your own copy uses none of the stock and can''t be traded',
       o.claimed::text = current_setting('t.pq3_claimed') and not i.tradeable,
       o.claimed || ' claimed, tradeable ' || i.tradeable
from public.offers o join public.inventory i on i.drop_id = o.drop_id
where o.drop_id = current_setting('t.pq3') and i.captured_by = 'f5f5f5f5-0000-4000-8000-000000000035';

-- ===== Counters, ladders and pass-ons ======================================
-- A café on the Business plan with a counter card and a four-step ladder; a first-timer
-- who brings a friend; and someone who's been before.
insert into auth.users (id, aud, role, email) values
  ('c1c1c1c1-0000-4000-8000-000000000041', 'authenticated', 'authenticated', 'cafe@example.invalid'),
  ('c2c2c2c2-0000-4000-8000-000000000042', 'authenticated', 'authenticated', 'first@example.invalid'),
  ('c3c3c3c3-0000-4000-8000-000000000043', 'authenticated', 'authenticated', 'friend@example.invalid'),
  ('c4c4c4c4-0000-4000-8000-000000000044', 'authenticated', 'authenticated', 'before@example.invalid');
update public.profiles set display_name = 'Ladder Cafe', adult_confirmed_at = now(), plan = 'business'
where id = 'c1c1c1c1-0000-4000-8000-000000000041';
update public.profiles set display_name = 'Tester', adult_confirmed_at = now()
where id in ('c2c2c2c2-0000-4000-8000-000000000042', 'c3c3c3c3-0000-4000-8000-000000000043',
             'c4c4c4c4-0000-4000-8000-000000000044');
update public.profiles set handle = 'ladder_one' where id = 'c2c2c2c2-0000-4000-8000-000000000042';
update public.profiles set handle = 'ladder_two' where id = 'c3c3c3c3-0000-4000-8000-000000000043';
update public.profiles set handle = 'ladder_three' where id = 'c4c4c4c4-0000-4000-8000-000000000044';
select set_config('t.lo', perm_test.place('c1c1c1c1-0000-4000-8000-000000000041', 'offer', 63.0, 10), false);
-- Someone else's counter, for scanning the wrong card.
insert into public.counters (id, business_id, name, lat, lng)
values ('wrongctr', 'f1f1f1f1-0000-4000-8000-000000000031', 'Elsewhere', 63.0, -30.0);

do $$ begin
  perform perm_test.expect('nobody can make a legendary offer yet',
    $q$select perm_test.offer('c1c1c1c1-0000-4000-8000-000000000041', 63.1, 'legendary')$q$, 'class_not_open');
end $$;

set role anon;
do $$
declare v_json jsonb := public.offer_classes();
begin
  insert into perm_test.results (test, passed, detail)
  values ('there are five offer classes; legendary is closed',
          jsonb_array_length(v_json) = 5 and v_json -> 3 ->> 'id' = 'epic' and (v_json -> 3 ->> 'open')::boolean
          and not (v_json -> 4 ->> 'open')::boolean and (v_json -> 2 ->> 'open')::boolean, v_json::text);
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c2c2c2c2-0000-4000-8000-000000000042","role":"authenticated"}', false);
do $$ begin
  perform perm_test.expect('counter cards need a plan with offers',
    $q$select public.save_counter(null, 'Front', 63.0, -30.0)$q$, 'plan_needed');
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c1c1c1c1-0000-4000-8000-000000000041","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.save_counter(null, '  Front counter ', 63.0, -30.0);
  perform set_config('t.ctr', v_json ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('a business makes a counter card with a short code',
          v_json ->> 'id' ~ '^[a-z2-9]{8}$' and v_json ->> 'name' = 'Front counter'
          and (select count(*) from public.my_counters()) = 1, v_json::text);
  perform perm_test.expect('a counter card needs a name', $q$select public.save_counter(null, ' ', 63.0, -30.0)$q$, 'bad_name');
  perform perm_test.expect('a ladder needs the welcome deal and at least one level',
    $q$select public.save_ladder('{"active": true, "steps": [{"step": 1, "title": "a", "savings": "b"}]}')$q$, 'ladder_steps');
  v_json := public.save_ladder('{"active": true, "validDays": 30, "waitHours": 20, "passOns": 1, "steps": [
    {"step": 1, "title": "First visit", "savings": "Free cookie"},
    {"step": 2, "title": "Second visit", "savings": "Free coffee"},
    {"step": 3, "title": "Third visit", "savings": "Half-price lunch"},
    {"step": 4, "title": "Fourth visit", "savings": "Free lunch"}]}');
  insert into perm_test.results (test, passed, detail)
  values ('a business saves its four-step ladder',
          (v_json ->> 'active')::boolean and jsonb_array_length(v_json -> 'steps') = 4
          and v_json -> 'steps' -> 1 ->> 'savings' = 'Free coffee', v_json::text);
end $$;
reset role;

set role anon;
do $$
declare v_json jsonb;
begin
  v_json := public.counter_page('https://www.hololoco.com/c/' || upper(current_setting('t.ctr')) || '?from=card');
  insert into perm_test.results (test, passed, detail)
  values ('anyone who scans a counter card sees the business and its first-visit deal',
          v_json ->> 'business' = 'Ladder Cafe' and v_json -> 'firstVisit' ->> 'savings' = 'Free cookie'
          and jsonb_array_length(v_json -> 'offers') = 1, v_json::text);
  insert into perm_test.results (test, passed, detail)
  values ('scans count once a visitor a day, installs once a phone',
          public.count_counter_visit(current_setting('t.ctr'), 'scan', 'visitor-0001')
          and not public.count_counter_visit(current_setting('t.ctr'), 'scan', 'visitor-0001')
          and public.count_counter_visit(current_setting('t.ctr'), 'install', 'visitor-0001')
          and not public.count_counter_visit(current_setting('t.ctr'), 'install', 'visitor-0001'), null);
  perform perm_test.expect('visits are scans or installs',
    format('select public.count_counter_visit(%L, %L, %L)', current_setting('t.ctr'), 'like', 'visitor-0001'), 'bad_visit');
end $$;
reset role;

-- The first-timer finds the offer on the map and redeems it at the counter.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c2c2c2c2-0000-4000-8000-000000000042","role":"authenticated"}', false);
do $$
declare v_json jsonb; v_item text;
begin
  v_item := public.capture(current_setting('t.lo'), 63.0, -30.0, 5) -> 'item' ->> 'id';
  perform set_config('t.l1', v_item, false);
  insert into perm_test.results (test, passed, detail)
  values ('a coupon knows where its business''s counters are',
          (select jsonb_array_length(j -> 'counters') from public.my_inventory() j where j ->> 'id' = v_item) = 1, null);
  perform perm_test.expect('an unknown counter code doesn''t redeem',
    format('select public.redeem_at_counter(%L, %L, 63.0, -30.0, 5)', v_item, 'zzzzzzzz'), 'counter_unknown');
  perform perm_test.expect('another business''s counter doesn''t redeem it',
    format('select public.redeem_at_counter(%L, %L, 63.0, -30.0, 5)', v_item, 'wrongctr'), 'wrong_counter');
  perform perm_test.expect('scanning needs you at the counter',
    format('select public.redeem_at_counter(%L, %L, 63.01, -30.0, 5)', v_item, current_setting('t.ctr')), 'too_far_from_counter');
  perform perm_test.expect('scanning refuses a mock location',
    format('select public.redeem_at_counter(%L, %L, 63.0, -30.0, 5, true)', v_item, current_setting('t.ctr')), 'mock_location');
  v_json := public.redeem_at_counter(v_item::uuid, current_setting('t.ctr'), 63.0003, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('scanning the counter redeems it: visit 1, the ladder''s second coupon and a pass-on',
          (v_json ->> 'visit')::int = 1 and v_json -> 'next' -> 'ladder' ->> 'step' = '2'
          and v_json -> 'next' -> 'drop' -> 'offer' ->> 'savings' = 'Free coffee'
          and jsonb_array_length(v_json -> 'passOns') = 1 and v_json -> 'passOns' -> 0 ->> 'passOn' = 'give'
          and v_json ->> 'check' ~ '^[0-9]{3}$' and v_json ->> 'counter' = 'Front counter', v_json::text);
  perform set_config('t.l2', v_json -> 'next' ->> 'id', false);
  perform set_config('t.lp', v_json -> 'passOns' -> 0 ->> 'id', false);
  perform perm_test.expect('one coupon a visit: the next waits till another day',
    format('select public.start_redemption(%L)', current_setting('t.l2')), 'too_soon');
  insert into perm_test.results (test, passed, detail)
  select 'a coupon held back by the wait says so in the Saved list, and when it''s ready',
         j ->> 'notNow' = 'too_soon'
         and (j ->> 'readyAt')::timestamptz between now() + interval '19 hours' and now() + interval '21 hours', j::text
  from jsonb_array_elements(public.lyte_saved()) j where j ->> 'id' = current_setting('t.l2');
  perform perm_test.expect('a pass-on is for a friend, not the one who earned it',
    format('select public.start_redemption(%L)', current_setting('t.lp')), 'pass_on_for_friend');
  perform perm_test.expect('pass-ons go to friends only',
    format('select public.send_note(%L, %L, %L)', 'c3c3c3c3-0000-4000-8000-000000000043', '', current_setting('t.lp')), 'not_friends');
  perform perm_test.expect('a pass-on can''t be left on the map',
    format('select public.drop_item(%L, 63.0, -30.0)', current_setting('t.lp')), 'not_tradeable');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- A test business's wait in minutes, set by hand, takes the place of its wait in hours.
do $$
declare v_item public.inventory; v_last timestamptz;
begin
  select * into v_item from public.inventory i where i.id = current_setting('t.l2')::uuid;
  select g.last_at into v_last from public.regulars g where g.business_id = v_item.business_id and g.player_id = v_item.owner_id;
  update public.ladders l set wait_minutes = 1 where l.business_id = v_item.business_id;
  insert into perm_test.results (test, passed, detail)
  values ('a 1-minute test wait still holds the next coupon straight after a visit',
          private.redeem_problem(v_item) = 'too_soon', private.redeem_problem(v_item));
  update public.regulars g set last_at = now() - interval '2 minutes'
  where g.business_id = v_item.business_id and g.player_id = v_item.owner_id;
  insert into perm_test.results (test, passed, detail)
  values ('a 1-minute test wait lets the next coupon through a minute later',
          private.redeem_problem(v_item) is null, private.redeem_problem(v_item));
  update public.ladders l set wait_minutes = null where l.business_id = v_item.business_id;
  insert into perm_test.results (test, passed, detail)
  values ('without a test wait, the wait in hours applies again',
          private.redeem_problem(v_item) = 'too_soon', private.redeem_problem(v_item));
  update public.regulars g set last_at = v_last
  where g.business_id = v_item.business_id and g.player_id = v_item.owner_id;
end $$;

select private.befriend('c2c2c2c2-0000-4000-8000-000000000042', 'c3c3c3c3-0000-4000-8000-000000000043');
select private.befriend('c2c2c2c2-0000-4000-8000-000000000042', 'c4c4c4c4-0000-4000-8000-000000000044');
select private.befriend('c3c3c3c3-0000-4000-8000-000000000043', 'c4c4c4c4-0000-4000-8000-000000000044');
insert into public.regulars (business_id, player_id, visits)
values ('c1c1c1c1-0000-4000-8000-000000000041', 'c4c4c4c4-0000-4000-8000-000000000044', 1);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c2c2c2c2-0000-4000-8000-000000000042","role":"authenticated"}', false);
do $$ begin
  perform perm_test.expect('a pass-on is only for someone who''s never been',
    format('select public.send_note(%L, %L, %L)', 'c4c4c4c4-0000-4000-8000-000000000044', '', current_setting('t.lp')), 'already_a_customer');
  perform public.send_note('c3c3c3c3-0000-4000-8000-000000000043', 'Try this place', current_setting('t.lp')::uuid);
end $$;
reset role;

insert into perm_test.results (test, passed, detail)
select 'giving a pass-on records who brought whom', count(*) = 1, count(*)::text
from public.referrals f
where f.business_id = 'c1c1c1c1-0000-4000-8000-000000000041' and f.from_id = 'c2c2c2c2-0000-4000-8000-000000000042'
  and f.to_id = 'c3c3c3c3-0000-4000-8000-000000000043' and f.redeemed_at is null;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c3c3c3c3-0000-4000-8000-000000000043","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('a pass-on passes on only once',
    format('select public.send_note(%L, %L, %L)', 'c4c4c4c4-0000-4000-8000-000000000044', '', current_setting('t.lp')), 'not_tradeable');
  v_json := public.redeem_at_counter(current_setting('t.lp')::uuid, current_setting('t.ctr'), 63.0, -30.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('the friend redeems the pass-on: their first visit, and the chain goes on',
          (v_json ->> 'visit')::int = 1 and v_json ->> 'referredBy' = 'ladder_one'
          and v_json -> 'next' -> 'ladder' ->> 'step' = '2' and jsonb_array_length(v_json -> 'passOns') = 1, v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- A day later, the first-timer comes back and shows the 6-digit code instead.
update public.regulars set last_at = now() - interval '21 hours'
where business_id = 'c1c1c1c1-0000-4000-8000-000000000041' and player_id = 'c2c2c2c2-0000-4000-8000-000000000042';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c2c2c2c2-0000-4000-8000-000000000042","role":"authenticated"}', false);
do $$ begin
  perform set_config('t.lcode', public.start_redemption(current_setting('t.l2')::uuid) ->> 'code', false);
end $$;
reset role;
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c1c1c1c1-0000-4000-8000-000000000041","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.confirm_redemption(current_setting('t.lcode'));
  insert into perm_test.results (test, passed, detail)
  values ('the code still works as a backup, and counts the visit', (v_json ->> 'visit')::int = 2, v_json::text);
  v_json := public.business_week();
  insert into perm_test.results (test, passed, detail)
  values ('the weekly count: new customers, return visits, friends brought, scans and the chain',
          (v_json ->> 'newCustomers')::int = 2 and (v_json ->> 'visit2')::int = 1 and (v_json ->> 'referred')::int = 1
          and (v_json ->> 'passOnsGiven')::int = 1 and (v_json ->> 'passOnsRedeemed')::int = 1
          and (v_json ->> 'scanned')::int = 2 and (v_json ->> 'scans')::int = 1
          and v_json -> 'chains' = '[["ladder_one", "ladder_two"]]'::jsonb
          and jsonb_array_length(v_json -> 'history') = 8, v_json::text);
  insert into perm_test.results (test, passed, detail)
  values ('staff see scans with a check number to match',
          exists (select 1 from public.recent_redemptions() j
                  where j ->> 'method' = 'scan' and j ->> 'check' ~ '^[0-9]{3}$' and (j ->> 'passOn')::boolean), null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'a return visit and a friend''s first visit are logged for billing',
       count(*) filter (where kind = 'return') = 1 and count(*) filter (where kind = 'referred_first') = 1,
       string_agg(kind, ', ')
from public.billing_events where business_id = 'c1c1c1c1-0000-4000-8000-000000000041';

insert into perm_test.results (test, passed, detail)
select 'the second visit gives the third coupon', count(*) = 1, count(*)::text
from public.inventory i
where i.owner_id = 'c2c2c2c2-0000-4000-8000-000000000042' and i.source = 'ladder' and i.status = 'held'
  and i.snapshot -> 'ladder' ->> 'step' = '3';

-- Coupons run out.
update public.inventory i set snapshot = jsonb_set(i.snapshot, '{validUntil}', to_jsonb(now() - interval '1 day'))
where i.owner_id = 'c2c2c2c2-0000-4000-8000-000000000042' and i.source = 'ladder' and i.status = 'held';
update public.regulars set last_at = now() - interval '2 days'
where business_id = 'c1c1c1c1-0000-4000-8000-000000000041' and player_id = 'c2c2c2c2-0000-4000-8000-000000000042';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c2c2c2c2-0000-4000-8000-000000000042","role":"authenticated"}', false);
do $$ begin
  perform perm_test.expect('a ladder coupon runs out',
    format('select public.start_redemption(%L)',
           (select j ->> 'id' from public.my_inventory() j where j -> 'ladder' ->> 'step' = '3' and j ->> 'status' = 'held')),
    'coupon_expired');
end $$;
reset role;

-- A retired card stops working.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c1c1c1c1-0000-4000-8000-000000000041","role":"authenticated"}', false);
do $$ begin
  perform public.retire_counter(current_setting('t.ctr'));
  insert into perm_test.results (test, passed, detail)
  values ('a retired counter card stops working', public.counter_page(current_setting('t.ctr')) is null
          and (select count(*) from public.my_counters()) = 0, null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Privacy, deleting an account, nearby deals and billing ==============
set role anon;
do $$
declare v_count integer;
begin
  select count(*) into v_count from public.deals_near(63.0, -30.0) j where j ->> 'id' = current_setting('t.lo');
  insert into perm_test.results (test, passed, detail)
  values ('anyone can ask for new deals near a rough spot', v_count = 1, v_count::text);
  perform perm_test.expect('nearby deals need a real place', 'select public.deals_near(95, 0)', 'bad_location');
  perform perm_test.expect('visitors can''t see billing', 'select public.my_billing()', 'permission denied%');
end $$;
reset role;

-- Founding spots open on a date; for the test, open them now and put the date back after.
select set_config('t.opens', (select value from private.settings where name = 'founding_opens'), false);
update private.settings set value = (now() - interval '1 day')::text where name = 'founding_opens';

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c2c2c2c2-0000-4000-8000-000000000042","role":"authenticated"}', false);
do $$
declare v_before jsonb; v_after jsonb;
begin
  perform public.accept_privacy(1);
  insert into perm_test.results (test, passed, detail)
  values ('people agree to the privacy notice, and it''s remembered',
          (select privacy_version from public.profiles where id = auth.uid()) = 1, null);
  v_before := public.my_billing();
  v_after := public.claim_founding_spot();
  insert into perm_test.results (test, passed, detail)
  values ('a business takes a founding spot: free until the spots end, one fewer left',
          not (v_before ->> 'open')::boolean and (v_after ->> 'founding')::boolean
          and (v_after ->> 'foundingSpotsLeft')::int = (v_before ->> 'foundingSpotsLeft')::int - 1
          and (v_after ->> 'freeUntil')::timestamptz = (v_after ->> 'foundingUntil')::timestamptz
          and (select plan from public.profiles where id = auth.uid()) = 'business', v_after::text);
  perform perm_test.expect('the weekly emails are only for the database''s own job',
    'select public.weekly_reports()', 'permission denied%');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
update private.settings set value = current_setting('t.opens') where name = 'founding_opens';

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c1c1c1c1-0000-4000-8000-000000000041","role":"authenticated"}', false);
do $$
declare v_json jsonb := public.my_billing();
begin
  insert into perm_test.results (test, passed, detail)
  values ('a business sees its billing: closed for now, and the return visits counted',
          not (v_json ->> 'open')::boolean and (v_json ->> 'returns')::int = 1
          and (v_json ->> 'monthlyCents')::int = 2000 and (v_json ->> 'returnCents')::int = 200, v_json::text);
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"c4c4c4c4-0000-4000-8000-000000000044","role":"authenticated"}', false);
do $$ begin
  perform public.delete_my_account();
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
insert into perm_test.results (test, passed, detail)
select 'people can delete their own account, and everything of theirs goes with it',
       not exists (select 1 from auth.users where id = 'c4c4c4c4-0000-4000-8000-000000000044')
       and not exists (select 1 from public.profiles where id = 'c4c4c4c4-0000-4000-8000-000000000044')
       and not exists (select 1 from public.friends where friend_id = 'c4c4c4c4-0000-4000-8000-000000000044')
       and not exists (select 1 from public.regulars where player_id = 'c4c4c4c4-0000-4000-8000-000000000044'), null;

-- ===== Business setup ======================================================
-- A games café that signs up, saves its answers, then finishes the setup once it has the
-- Business plan; a first-timer who brings friends; and someone who's been before.
insert into auth.users (id, aud, role, email) values
  ('e1e1e1e1-0000-4000-8000-000000000051', 'authenticated', 'authenticated', 'setup@example.invalid'),
  ('e2e2e2e2-0000-4000-8000-000000000052', 'authenticated', 'authenticated', 'setupfirst@example.invalid'),
  ('e3e3e3e3-0000-4000-8000-000000000053', 'authenticated', 'authenticated', 'setupfriend@example.invalid'),
  ('e4e4e4e4-0000-4000-8000-000000000054', 'authenticated', 'authenticated', 'setupbefore@example.invalid');
update public.profiles set display_name = 'Tester', adult_confirmed_at = now()
where id in ('e2e2e2e2-0000-4000-8000-000000000052', 'e3e3e3e3-0000-4000-8000-000000000053',
             'e4e4e4e4-0000-4000-8000-000000000054');
select set_config('t.setup', '{"name": " Setup Games ", "adult": true, "type": "games", "priceLevel": "mid",
  "address": "1 Test Street", "lat": 64.0, "lng": -20.0, "about": "", "timeZone": "America/Chicago",
  "deal": {"title": "Free entry to your first game night", "terms": "First visit only. One per person.", "spread": 2},
  "ladder": {"on": true, "steps": ["Free snack with any game", "15% off any purchase", "A free game rental"], "passOns": 2}}', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e1e1e1e1-0000-4000-8000-000000000051","role":"authenticated"}', false);
do $$ begin
  perform public.save_business_draft('{"step": 2, "type": "games"}');
  insert into perm_test.results (test, passed, detail)
  values ('a business''s setup answers are kept while it''s in progress',
          public.my_business() -> 'draft' ->> 'step' = '2' and not (public.my_business() ->> 'setupDone')::boolean, null);
  perform perm_test.expect('finishing the setup needs a plan with offers',
    format('select public.finish_business_setup(%L)', current_setting('t.setup')), 'plan_needed');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
update public.profiles set plan = 'business' where id = 'e1e1e1e1-0000-4000-8000-000000000051';

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e1e1e1e1-0000-4000-8000-000000000051","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('the setup needs the 18-or-older confirmation',
    format('select public.finish_business_setup(%L)', jsonb_set(current_setting('t.setup')::jsonb, '{adult}', 'false')),
    'adult_needed');
  v_json := public.finish_business_setup(current_setting('t.setup')::jsonb);
  perform set_config('t.sw', v_json -> 'drops' -> 0 ->> 'id', false);
  perform set_config('t.sw2', v_json -> 'drops' -> 1 ->> 'id', false);
  perform set_config('t.sctr', v_json -> 'counter' ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('the setup puts the welcome deal on the map: every pin at the door, for the business to move',
          jsonb_array_length(v_json -> 'drops') = 3
          and (select bool_and(d.lat = 64.0 and d.lng = -20.0) from public.drops d where d.owner_id = auth.uid()), v_json::text);
  insert into perm_test.results (test, passed, detail)
  values ('welcome deals never lose value and can''t be traded',
          (select count(*) = 3 and bool_and(o.welcome and o.decay_percent = 0 and not o.tradeable and o.category = 'fun')
           from public.offers o join public.drops d on d.id = o.drop_id where d.owner_id = auth.uid()), null);
  insert into perm_test.results (test, passed, detail)
  values ('the setup saves the ladder (visit 1 is the welcome deal), the pass-ons and a counter card, and names the business',
          (public.my_ladder() ->> 'active')::boolean and (public.my_ladder() ->> 'passOns')::int = 2
          and public.my_ladder() -> 'steps' -> 0 ->> 'savings' = 'Free entry to your first game night'
          and public.my_ladder() -> 'steps' -> 3 ->> 'savings' = 'A free game rental'
          and current_setting('t.sctr') ~ '^[a-z2-9]{8}$'
          and (select display_name = 'Setup Games' and kind = 'business' and adult_confirmed_at is not null
               from public.profiles where id = auth.uid())
          and (public.my_business() ->> 'setupDone')::boolean and public.my_business() -> 'draft' = 'null'::jsonb
          and (public.my_business() ->> 'welcomeOffers')::int = 3, public.my_business()::text);
  perform perm_test.expect('the setup runs once',
    format('select public.finish_business_setup(%L)', current_setting('t.setup')), 'setup_done');
  perform perm_test.expect('a welcome deal can''t be set to lose value',
    format('update public.offers set value_cents = 1000, decay_percent = 20 where drop_id = %L', current_setting('t.sw')),
    '%offers_welcome_keeps_value%');
end $$;
reset role;

-- A business that places its extra welcome pins on the setup's map: they go where it put
-- them, and one further than a 10-minute walk from the door is refused.
insert into auth.users (id, aud, role, email) values
  ('e5e5e5e5-0000-4000-8000-000000000055', 'authenticated', 'authenticated', 'setupspots@example.invalid');
update public.profiles set plan = 'business' where id = 'e5e5e5e5-0000-4000-8000-000000000055';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e5e5e5e5-0000-4000-8000-000000000055","role":"authenticated"}', false);
do $$
declare
  v_base jsonb := jsonb_set(jsonb_set(current_setting('t.setup')::jsonb, '{name}', '"Spot Games"'), '{lat}', '64.1');
  v_json jsonb;
begin
  perform perm_test.expect('an extra welcome pin can''t be further than a 10-minute walk from the door',
    format('select public.finish_business_setup(%L)',
           jsonb_set(v_base, '{deal,spots}', '[{"lat": 64.1036, "lng": -20.0}, {"lat": 64.12, "lng": -20.0}]')),
    'spot_too_far');
  perform perm_test.expect('the setup needs a spot for each extra pin',
    format('select public.finish_business_setup(%L)', jsonb_set(v_base, '{deal,spots}', '[{"lat": 64.1036, "lng": -20.0}]')),
    'bad_spread');
  v_json := public.finish_business_setup(
    jsonb_set(v_base, '{deal,spots}', '[{"lat": 64.1036, "lng": -20.0}, {"lat": 64.1, "lng": -20.01}]'));
  insert into perm_test.results (test, passed, detail)
  values ('the setup puts the first welcome pin at the door and each extra one where the business placed it',
          jsonb_array_length(v_json -> 'drops') = 3
          and (v_json -> 'drops' -> 0 ->> 'lat')::float8 = 64.1 and (v_json -> 'drops' -> 0 ->> 'lng')::float8 = -20.0
          and (v_json -> 'drops' -> 1 ->> 'lat')::float8 = 64.1036 and (v_json -> 'drops' -> 1 ->> 'lng')::float8 = -20.0
          and (v_json -> 'drops' -> 2 ->> 'lat')::float8 = 64.1 and (v_json -> 'drops' -> 2 ->> 'lng')::float8 = -20.01
          and (select count(*) = 3 from public.offers o join public.drops d on d.id = o.drop_id
               where d.owner_id = auth.uid() and o.welcome), v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- The setup's pin map asks which spots are crowded as pins are placed.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e5e5e5e5-0000-4000-8000-000000000055","role":"authenticated"}', false);
insert into perm_test.results (test, passed, detail)
select 'the pin map says which spots already have 20 public pins within 100 m',
       public.crowded_spots('[{"lat": 46.0001, "lng": -30.0}, {"lat": 46.0, "lng": -30.004}, null]')
         = '[true, false, false]'::jsonb,
       public.crowded_spots('[{"lat": 46.0001, "lng": -30.0}, {"lat": 46.0, "lng": -30.004}, null]')::text;
reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
do $$ begin
  perform perm_test.expect('signed-out visitors can''t ask which spots are crowded',
    'select public.crowded_spots(''[]'')', 'permission denied%');
end $$;
reset role;

-- An offer as save_drop takes it, for putting saved offers on the map.
select set_config('t.odrop', '{"type": "offer", "title": "Two-for-one game rentals", "description": "", "objectId": "popcorn", "assetId": null, "placement": {"lat": 0, "lng": 0, "height": 0, "size": 4, "turn": 0}, "timeZone": "America/Chicago", "timing": {"kind": "always"}, "audience": "everyone", "offer": {"savings": "Two-for-one game rentals", "terms": "", "quantity": 50, "perPerson": 1, "rarity": "common", "inQuests": false, "kind": "deal", "category": "fun", "tradeable": true, "valueCents": null, "decayPercent": 0, "decayDays": 7}}', false);

-- An extra pin placed on a crowded spot (the 20 drops at 46.0, -30.0 from the crowding
-- tests) is refused, naming the pin, and nothing goes on the map.
insert into auth.users (id, aud, role, email) values
  ('e6e6e6e6-0000-4000-8000-000000000056', 'authenticated', 'authenticated', 'setupcrowd@example.invalid');
update public.profiles set plan = 'business', display_name = 'Crowd Games', adult_confirmed_at = now()
where id = 'e6e6e6e6-0000-4000-8000-000000000056';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e6e6e6e6-0000-4000-8000-000000000056","role":"authenticated"}', false);
do $$
declare
  v_payload jsonb := jsonb_set(jsonb_set(jsonb_set(current_setting('t.setup')::jsonb, '{name}', '"Crowd Games"'),
                                         '{lat}', '46.0'), '{lng}', '-30.004');
  v_detail text;
begin
  v_payload := jsonb_set(v_payload, '{deal,spots}', '[{"lat": 46.0, "lng": -30.002}, {"lat": 46.0001, "lng": -30.0}]');
  begin
    perform public.finish_business_setup(v_payload);
    insert into perm_test.results (test, passed, detail)
    values ('an extra welcome pin on a crowded spot is refused, naming the pin', false, 'it worked');
  exception when raise_exception then
    get stacked diagnostics v_detail = pg_exception_detail;
    insert into perm_test.results (test, passed, detail)
    values ('an extra welcome pin on a crowded spot is refused, naming the pin',
            sqlerrm = 'spot_crowded' and v_detail = '2'
            and not exists (select 1 from public.drops d where d.owner_id = auth.uid())
            and (public.my_business() ->> 'setupDone') is distinct from 'true', sqlerrm || ' ' || coalesce(v_detail, ''));
  end;
  -- Putting an offer on the map names a crowded spot too.
  perform perm_test.expect('an offer''s spot on a crowded spot is named',
    format('select public.save_offer_pins(%L, %L)', current_setting('t.odrop'),
           '[{"lat": 46.0, "lng": -30.004}, {"lat": 46.0001, "lng": -30.0}]'), 'spot_crowded');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Saved offers ========================================================
-- The games café keeps offers in its bank and puts one on the map at two spots: the two
-- pins count as one offer for each person.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e1e1e1e1-0000-4000-8000-000000000051","role":"authenticated"}', false);
do $$
declare v_saved jsonb; v_pins jsonb;
begin
  v_saved := public.save_offer('{"savings": " Two-for-one game rentals ", "terms": "Weekdays only.", "valueCents": 1200,
                                 "decayPercent": 10, "perPerson": 1, "tradeable": false, "objectId": "popcorn"}');
  perform set_config('t.so', v_saved ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('a business keeps the offers it makes in its bank',
          jsonb_array_length(public.my_saved_offers()) = 1
          and public.my_saved_offers() -> 0 ->> 'savings' = 'Two-for-one game rentals'
          and (public.my_saved_offers() -> 0 ->> 'decayPercent')::int = 10
          and (public.my_saved_offers() -> 0 ->> 'tradeable')::boolean = false, public.my_saved_offers()::text);
  v_saved := public.save_offer(jsonb_build_object('id', current_setting('t.so'), 'savings', 'Two-for-one game rentals',
                                                  'terms', 'Weekdays only.', 'decayPercent', 10));
  insert into perm_test.results (test, passed, detail)
  values ('a saved offer without a value keeps its value', (v_saved ->> 'decayPercent')::int = 0
          and v_saved ->> 'valueCents' is null and v_saved ->> 'id' = current_setting('t.so'), v_saved::text);
  perform perm_test.expect('a saved offer says what people get',
    'select public.save_offer(''{"savings": "  "}'')', 'offer_incomplete');
  v_pins := public.save_offer_pins(current_setting('t.odrop')::jsonb,
    '[{"lat": 64.2, "lng": -20.0, "quantity": 30}, {"lat": 64.20054, "lng": -20.0, "quantity": 20}]', current_setting('t.so')::uuid);
  perform set_config('t.op1', v_pins -> 0 ->> 'id', false);
  perform set_config('t.op2', v_pins -> 1 ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('an offer goes on the map at each spot in one go, as one offer with its own stock at each',
          jsonb_array_length(v_pins) = 2
          and (select count(distinct o.pin_group) = 1 and bool_and(o.pin_group is not null)
                      and bool_and(o.saved_offer_id = current_setting('t.so')::uuid)
               from public.offers o where o.drop_id in (current_setting('t.op1'), current_setting('t.op2')))
          and (select o.quantity from public.offers o where o.drop_id = current_setting('t.op1')) = 30
          and (select o.quantity from public.offers o where o.drop_id = current_setting('t.op2')) = 20
          and (public.my_saved_offers() -> 0 ->> 'pins')::int = 2, v_pins::text);
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e2e2e2e2-0000-4000-8000-000000000052","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('a business''s saved offers are its own', jsonb_array_length(public.my_saved_offers()) = 0
          and not exists (select 1 from public.saved_offers), null);
  perform perm_test.expect('nobody else can put a business''s saved offer on the map',
    format('select public.save_offer_pins(%L, %L, %L)', current_setting('t.odrop'), '[{"lat": 64.3, "lng": -20.0}]',
           current_setting('t.so')), 'not_found');
  perform perm_test.expect('saving offers comes with the Business plan',
    'select public.save_offer(''{"savings": "A free drink"}'')', 'plan_needed');
end $$;
reset role;

-- Someone new near the two pins.
insert into auth.users (id, aud, role, email) values
  ('e7e7e7e7-0000-4000-8000-000000000057', 'authenticated', 'authenticated', 'offerpins@example.invalid');
update public.profiles set display_name = 'Tester', adult_confirmed_at = now()
where id = 'e7e7e7e7-0000-4000-8000-000000000057';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e7e7e7e7-0000-4000-8000-000000000057","role":"authenticated"}', false);
do $$
declare v_first jsonb;
begin
  v_first := public.capture(current_setting('t.op1'), 64.2, -20.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('claiming an offer at one of its pins earns XP', (v_first ->> 'xp')::int > 0, v_first::text);
  perform perm_test.expect('an offer''s other pins count as the same offer',
    format('select public.capture(%L, 64.2, -20.0, 30)', current_setting('t.op2')), 'already_captured');
  insert into perm_test.results (test, passed, detail)
  values ('an offer''s other pins leave the map for someone who has claimed it',
          exists (select 1 from jsonb_array_elements(public.app_nearby(64.2, -20.0, 300) -> 'drops') x
                  where x ->> 'id' = current_setting('t.op1'))
          and not exists (select 1 from jsonb_array_elements(public.app_nearby(64.2, -20.0, 300) -> 'drops') x
                          where x ->> 'id' = current_setting('t.op2')), null);
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e1e1e1e1-0000-4000-8000-000000000051","role":"authenticated"}', false);
do $$ begin
  perform public.delete_saved_offer(current_setting('t.so')::uuid);
  insert into perm_test.results (test, passed, detail)
  values ('taking an offer out of the bank leaves its pins on the map',
          jsonb_array_length(public.my_saved_offers()) = 0
          and exists (select 1 from public.drops d where d.id = current_setting('t.op1'))
          and (select o.saved_offer_id from public.offers o where o.drop_id = current_setting('t.op1')) is null, null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Offer classes by kind of deal =========================================
-- The kind of deal sets the class; an offer that comes again and again (epic) renews.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e1e1e1e1-0000-4000-8000-000000000051","role":"authenticated"}', false);
do $$
declare v_free jsonb; v_epic jsonb; v_pins jsonb;
begin
  perform perm_test.expect('an offer that comes again and again says for how long',
    'select public.save_offer(''{"savings": "Free coffee for a month", "dealKind": "repeat"}'')', 'repeat_needs_limit');
  v_free := public.save_offer('{"savings": "A free game rental", "dealKind": "free"}');
  v_epic := public.save_offer('{"savings": "Free coffee for a month", "dealKind": "repeat", "repeatUses": 30, "tradeable": true}');
  insert into perm_test.results (test, passed, detail)
  values ('the kind of deal sets the class: something free is rare, again and again is epic and can''t be traded',
          v_free ->> 'rarity' = 'rare' and v_epic ->> 'rarity' = 'epic' and (v_epic ->> 'tradeable')::boolean = false
          and (v_epic ->> 'repeatUses')::int = 30, v_free::text || v_epic::text);
  v_pins := public.save_offer_pins(current_setting('t.odrop')::jsonb, '[{"lat": 64.0, "lng": -20.05}]', (v_free ->> 'id')::uuid);
  insert into perm_test.results (test, passed, detail)
  values ('an offer on the map gets its class from its kind of deal, whatever the page sent',
          (select o.rarity = 'rare' and o.deal_kind = 'free' from public.offers o where o.drop_id = v_pins -> 0 ->> 'id'), v_pins::text);
  perform perm_test.expect('an offer''s pins stay within 25 km of the door',
    format('select public.save_offer_pins(%L, %L, %L)', current_setting('t.odrop'), '[{"lat": 64.3, "lng": -20.0}]', v_free ->> 'id'),
    'spot_too_far');
  v_pins := public.save_offer_pins(current_setting('t.odrop')::jsonb, '[{"lat": 64.0003, "lng": -20.0}]', (v_epic ->> 'id')::uuid);
  perform set_config('t.epic', v_pins -> 0 ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('epic offers are open and legendary ones still closed',
          (select o.rarity = 'epic' and not o.tradeable and o.repeat_uses = 30 from public.offers o where o.drop_id = current_setting('t.epic')), v_pins::text);
end $$;
reset role;
update perm_test.results set passed = passed and private.offer_class_open('epic') and not private.offer_class_open('legendary')
where test = 'epic offers are open and legendary ones still closed';

insert into auth.users (id, aud, role, email) values
  ('e8e8e8e8-0000-4000-8000-000000000058', 'authenticated', 'authenticated', 'epic@example.invalid');
update public.profiles set display_name = 'Tester', adult_confirmed_at = now()
where id = 'e8e8e8e8-0000-4000-8000-000000000058';
-- Epic offers show to few people on a given day (the rarity roll), so the coupon is handed
-- over here as if collected.
with i as (
  insert into public.inventory (owner_id, drop_id, business_id, kind, rarity, tradeable, snapshot, source, captured_by)
  select 'e8e8e8e8-0000-4000-8000-000000000058', d.id, d.owner_id, 'offer', 'epic', false, private.drop_snapshot(d), 'capture',
         'e8e8e8e8-0000-4000-8000-000000000058'
  from public.drops d where d.id = current_setting('t.epic')
  returning id)
select set_config('t.epicitem', (select id::text from i), false);
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e8e8e8e8-0000-4000-8000-000000000058","role":"authenticated"}', false);
do $$
declare v_item text; v_json jsonb; v_renewed text;
begin
  v_item := current_setting('t.epicitem');
  v_json := public.redeem_at_counter(v_item::uuid, current_setting('t.sctr'), 64.0, -20.0, 5);
  v_renewed := v_json -> 'renewed' ->> 'id';
  insert into perm_test.results (test, passed, detail)
  values ('an epic coupon comes back after it''s redeemed, for its holder only',
          v_renewed is not null
          and v_json -> 'renewed' ->> 'status' = 'held', v_json::text);
  perform perm_test.expect('a renewed epic coupon is for the next day',
    format('select public.start_redemption(%L::uuid)', v_renewed), 'too_soon');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
update perm_test.results set passed = passed and exists (
  select 1 from public.inventory i
  where i.owner_id = 'e8e8e8e8-0000-4000-8000-000000000058' and i.source = 'renew' and i.status = 'held' and not i.tradeable
    and (i.snapshot -> 'renew' ->> 'use')::int = 2 and (i.snapshot -> 'renew' ->> 'of')::int = 30)
where test = 'an epic coupon comes back after it''s redeemed, for its holder only';

-- ===== Pop-ups, coupon life, closing times, whole offers on and off ==========
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e1e1e1e1-0000-4000-8000-000000000051","role":"authenticated"}', false);
do $$
declare v_saved jsonb; v_pins jsonb; v_set text; v_rand text; v_now text := to_char(now() at time zone 'America/Chicago', 'HH24:MI');
  v_day int := extract(dow from now() at time zone 'America/Chicago');
begin
  perform perm_test.expect('losing value can end a coupon only when it has a value that drops',
    'select public.save_offer(''{"savings": "A free snack", "dealKind": "free", "expiresWithValue": true}'')', 'expiry_needs_decay');
  v_saved := public.save_offer('{"savings": "$4 off any game", "dealKind": "discount", "validDays": 14}');
  insert into perm_test.results (test, passed, detail)
  values ('a saved offer says how long a collected coupon is good for (30 days unless set)',
          (v_saved ->> 'validDays')::int = 14
          and (public.save_offer('{"savings": "$1 off"}') ->> 'validDays')::int = 30, v_saved::text);
  -- A pop-up at a set time that's open right now, and one at random times with hours that never open.
  v_pins := public.save_offer_pins(jsonb_set(current_setting('t.odrop')::jsonb, '{timing}',
              jsonb_build_object('kind', 'popup', 'minutes', 20, 'times', jsonb_build_array(to_char((now() at time zone 'America/Chicago') - interval '5 minutes', 'HH24:MI')),
                                 'blocks', jsonb_build_array(jsonb_build_object('days', jsonb_build_array(v_day), 'start', '00:00', 'end', '23:59')))),
              '[{"lat": 64.0, "lng": -20.06}]', (v_saved ->> 'id')::uuid);
  v_set := v_pins -> 0 ->> 'id';
  perform set_config('t.popset', v_set, false);
  v_pins := public.save_offer_pins(jsonb_set(current_setting('t.odrop')::jsonb, '{timing}',
              jsonb_build_object('kind', 'popup', 'minutes', 10, 'count', 3,
                                 'blocks', jsonb_build_array(jsonb_build_object('days', jsonb_build_array((v_day + 3) % 7), 'start', '11:00', 'end', '19:00')))),
              '[{"lat": 64.0, "lng": -20.07}]', (v_saved ->> 'id')::uuid);
  v_rand := v_pins -> 0 ->> 'id';
  perform set_config('t.poprand', v_rand, false);
  perform set_config('t.popsaved', v_saved ->> 'id', false);
  perform perm_test.expect('a pop-up says how many times and for how long',
    format('select public.save_offer_pins(%L, %L)', jsonb_set(current_setting('t.odrop')::jsonb, '{timing}',
           '{"kind": "popup", "minutes": 2, "count": 1, "blocks": [{"days": [1], "start": "09:00", "end": "17:00"}]}'),
           '[{"lat": 64.0, "lng": -20.08}]'), 'popup_incomplete');
  declare v_off int; v_off_pins int; v_on int; v_on_pins int;
  begin
    v_off := public.set_offer_paused((v_saved ->> 'id')::uuid, true);
    v_off_pins := (select (j ->> 'pausedPins')::int from jsonb_array_elements(public.my_saved_offers()) j where j ->> 'id' = v_saved ->> 'id');
    v_on := public.set_offer_paused((v_saved ->> 'id')::uuid, false);
    v_on_pins := (select (j ->> 'pausedPins')::int from jsonb_array_elements(public.my_saved_offers()) j where j ->> 'id' = v_saved ->> 'id');
    insert into perm_test.results (test, passed, detail)
    values ('a whole offer goes off and on at once', v_off = 2 and v_off_pins = 2 and v_on = 2 and v_on_pins = 0,
            format('off %s (%s paused), on %s (%s paused)', v_off, v_off_pins, v_on, v_on_pins));
  end;
end $$;
reset role;
insert into perm_test.results (test, passed, detail)
select 'a pop-up is on the map only in its window, and says when it closes',
       (select (j ->> 'openNow')::boolean and (j ->> 'closesAt')::timestamptz between now() + interval '14 minutes' and now() + interval '16 minutes'
               and j -> 'timing' ->> 'kind' = 'popup' and (j -> 'timing' ->> 'minutes')::int = 20
        from public.drops d, public.drop_to_json(d) j where d.id = current_setting('t.popset'))
       and (select not (j ->> 'openNow')::boolean and j ->> 'closesAt' is null and (j -> 'timing' ->> 'count')::int = 3
            from public.drops d, public.drop_to_json(d) j where d.id = current_setting('t.poprand')),
       (select public.drop_to_json(d)::text from public.drops d where d.id = current_setting('t.popset'));
-- A coupon collected from it is good for the offer's 14 days.
insert into perm_test.results (test, passed, detail)
select 'a collected coupon is good for the offer''s days',
       (private.drop_snapshot(d) ->> 'validUntil')::timestamptz between now() + interval '13 days 23 hours' and now() + interval '14 days 1 hour',
       private.drop_snapshot(d)::text
from public.drops d where d.id = current_setting('t.popset');
select set_config('hololoco.system', 'on', false);
update public.offers set value_cents = 1000, decay_percent = 20, decay_days = 7, expires_with_value = true
where drop_id = current_setting('t.popset');
select set_config('hololoco.system', '', false);
insert into perm_test.results (test, passed, detail)
select 'a coupon can run out with its value: 20% a week reaches $0 in 5 weeks',
       private.coupon_valid_until(o) = o.created_at + interval '35 days', private.coupon_valid_until(o)::text
from public.offers o where o.drop_id = current_setting('t.popset');

-- Someone picks up the welcome deal, then turns out to have been before: it's not for them,
-- and the business's other welcome pins leave their map.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e4e4e4e4-0000-4000-8000-000000000054","role":"authenticated"}', false);
do $$ begin
  perform set_config('t.s4item', public.capture(current_setting('t.sw'), 64.0, -20.0, 5) -> 'item' ->> 'id', false);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
insert into public.regulars (business_id, player_id, visits)
values ('e1e1e1e1-0000-4000-8000-000000000051', 'e4e4e4e4-0000-4000-8000-000000000054', 1);
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e4e4e4e4-0000-4000-8000-000000000054","role":"authenticated"}', false);
do $$ begin
  perform perm_test.expect('a welcome deal is for a first visit only',
    format('select public.start_redemption(%L)', current_setting('t.s4item')), 'not_first_visit');
  insert into perm_test.results (test, passed, detail)
  values ('a business''s welcome pins leave the map and its deal alerts for someone who has had its welcome deal or has been there',
          not exists (select 1 from jsonb_array_elements(public.app_nearby(64.0, -20.0, 100) -> 'drops') x
                      where x ->> 'id' in (current_setting('t.sw'), current_setting('t.sw2')))
          and not exists (select 1 from public.deals_near(64.0, -20.0) j
                          where j ->> 'id' in (current_setting('t.sw'), current_setting('t.sw2'))), null);
  perform perm_test.expect('nobody picks up a second welcome deal from the same business',
    format('select public.capture(%L, 64.0, -20.0, 5)', current_setting('t.sw2')), 'welcome_taken');
end $$;
reset role;

-- A first-timer redeems it, gets two pass-ons, and gives one to a friend who throws it away.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e2e2e2e2-0000-4000-8000-000000000052","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.redeem_at_counter((public.capture(current_setting('t.sw'), 64.0, -20.0, 5) -> 'item' ->> 'id')::uuid,
                                     current_setting('t.sctr'), 64.0, -20.0, 5);
  perform set_config('t.sp1', v_json -> 'passOns' -> 0 ->> 'id', false);
  perform set_config('t.sp2', v_json -> 'passOns' -> 1 ->> 'id', false);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
select private.befriend('e2e2e2e2-0000-4000-8000-000000000052', 'e3e3e3e3-0000-4000-8000-000000000053');

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e2e2e2e2-0000-4000-8000-000000000052","role":"authenticated"}', false);
do $$ begin
  perform public.send_note('e3e3e3e3-0000-4000-8000-000000000053', '', current_setting('t.sp1')::uuid);
end $$;
reset role;

-- The friend's pass-on is their first-visit coupon, so the welcome pins aren't for them.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e3e3e3e3-0000-4000-8000-000000000053","role":"authenticated"}', false);
do $$ begin
  insert into perm_test.results (test, passed, detail)
  values ('a friend holding a pass-on doesn''t see the business''s welcome pins',
          not exists (select 1 from jsonb_array_elements(public.app_nearby(64.0, -20.0, 100) -> 'drops') x
                      where x ->> 'id' in (current_setting('t.sw'), current_setting('t.sw2'))), null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
delete from public.inventory where id = current_setting('t.sp1')::uuid;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e2e2e2e2-0000-4000-8000-000000000052","role":"authenticated"}', false);
do $$ begin
  perform perm_test.expect('each friend gets one pass-on, ever, even after throwing theirs away',
    format('select public.send_note(%L, %L, %L)', 'e3e3e3e3-0000-4000-8000-000000000053', '', current_setting('t.sp2')),
    'already_has_pass_on');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- With the pass-on gone, the friend is a first-timer again: they see the welcome pins, and
-- after throwing the welcome deal away they can pick one up again, with no more XP.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e3e3e3e3-0000-4000-8000-000000000053","role":"authenticated"}', false);
do $$
declare v_first jsonb; v_second jsonb; v_seen boolean; v_alert boolean; v_back boolean;
begin
  v_seen := exists (select 1 from jsonb_array_elements(public.app_nearby(64.0, -20.0, 100) -> 'drops') x
                    where x ->> 'id' = current_setting('t.sw'));
  v_alert := exists (select 1 from public.deals_near(64.0, -20.0) j where j ->> 'id' = current_setting('t.sw'));
  v_first := public.capture(current_setting('t.sw'), 64.0, -20.0, 5);
  perform public.discard_item((v_first -> 'item' ->> 'id')::uuid);
  v_back := exists (select 1 from jsonb_array_elements(public.app_nearby(64.0, -20.0, 100) -> 'drops') x
                    where x ->> 'id' = current_setting('t.sw2'));
  v_second := public.capture(current_setting('t.sw2'), 64.0, -20.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('a first-timer who throws the welcome deal away can pick one up again, with no more XP',
          v_seen and v_alert and (v_first ->> 'xp')::int > 0 and v_back
          and v_second -> 'item' ->> 'id' is not null and (v_second ->> 'xp')::int = 0,
          jsonb_build_object('seen', v_seen, 'alert', v_alert, 'first', v_first ->> 'xp', 'back', v_back,
                             'second', v_second ->> 'xp')::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- The ladder's length and its last level: six steps, then back to three, with a last level
-- worth $10 that loses 20% a week and repeats for regulars.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e1e1e1e1-0000-4000-8000-000000000051","role":"authenticated"}', false);
do $$
declare v_long jsonb; v_short jsonb;
begin
  v_long := public.save_ladder('{"active": true, "passOns": 2, "steps": [
    {"step": 1, "title": "First visit", "savings": "Free entry"}, {"step": 2, "title": "Visit 2", "savings": "Free snack"},
    {"step": 3, "title": "Visit 3", "savings": "Free drink"}, {"step": 4, "title": "Visit 4", "savings": "Free rental"},
    {"step": 5, "title": "Visit 5", "savings": "Free hour"}, {"step": 6, "title": "Visit 6", "savings": "Free tournament"}]}');
  perform perm_test.expect('only a last level with a value can lose value',
    $q$select public.save_ladder('{"active": true, "lastDecayPercent": 20, "steps": [
      {"step": 1, "title": "First visit", "savings": "Free entry"}, {"step": 2, "title": "Visit 2", "savings": "Free snack"}]}')$q$,
    'decay_needs_value');
  v_short := public.save_ladder('{"active": true, "passOns": 2, "repeatLast": true, "lastDecayPercent": 20, "lastDecayDays": 7,
    "steps": [{"step": 1, "title": "First visit", "savings": "Free entry"}, {"step": 2, "title": "Visit 2", "savings": "Free snack"},
              {"step": 3, "title": "Visit 3", "savings": "$10 off any game", "valueCents": 1000}]}');
  insert into perm_test.results (test, passed, detail)
  values ('a ladder can be longer or shorter, and levels taken off the end go',
          jsonb_array_length(v_long -> 'steps') = 6 and jsonb_array_length(v_short -> 'steps') = 3
          and (v_short ->> 'repeatLast')::boolean and (v_short ->> 'lastDecayPercent')::int = 20
          and jsonb_array_length(public.my_ladder() -> 'steps') = 3, v_short::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- The first-timer comes back (a day later each time) and climbs to the last level.
update public.regulars set last_at = now() - interval '21 hours'
where business_id = 'e1e1e1e1-0000-4000-8000-000000000051' and player_id = 'e2e2e2e2-0000-4000-8000-000000000052';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e2e2e2e2-0000-4000-8000-000000000052","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.redeem_at_counter(
    (select (j ->> 'id')::uuid from public.my_inventory() j where j -> 'ladder' ->> 'step' = '2' and j ->> 'status' = 'held' limit 1),
    current_setting('t.sctr'), 64.0, -20.0, 5);
  perform set_config('t.slast', v_json -> 'next' ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('the last level says how long the ladder is, repeats, and loses value when the business chose that',
          (v_json ->> 'visit')::int = 2 and v_json -> 'next' -> 'ladder' ->> 'step' = '3'
          and v_json -> 'next' -> 'ladder' ->> 'of' = '3' and (v_json -> 'next' -> 'ladder' ->> 'repeats')::boolean
          and (v_json -> 'next' -> 'drop' -> 'offer' ->> 'decayPercent')::int = 20
          and (v_json -> 'next' ->> 'valueNowCents')::int = 1000, v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
update public.regulars set last_at = now() - interval '21 hours'
where business_id = 'e1e1e1e1-0000-4000-8000-000000000051' and player_id = 'e2e2e2e2-0000-4000-8000-000000000052';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e2e2e2e2-0000-4000-8000-000000000052","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.redeem_at_counter(current_setting('t.slast')::uuid, current_setting('t.sctr'), 64.0, -20.0, 5);
  insert into perm_test.results (test, passed, detail)
  values ('a regular who redeems the last level gets it again',
          (v_json ->> 'visit')::int = 3 and v_json -> 'next' -> 'ladder' ->> 'step' = '3', v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Explore and scans ===================================================
-- An explorer 15 km from Setup Games' offers out in the city: a plain deal, a secret rare
-- one and one that opens in two hours, all around 64.1, -20.1.
insert into auth.users (id, aud, role, email) values
  ('e9e9e9e9-0000-4000-8000-000000000059', 'authenticated', 'authenticated', 'explorer@example.invalid');
update public.profiles set display_name = 'Tester', adult_confirmed_at = now()
where id = 'e9e9e9e9-0000-4000-8000-000000000059';

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e1e1e1e1-0000-4000-8000-000000000051","role":"authenticated"}', false);
do $$
declare v_free jsonb; v_pins jsonb;
begin
  v_pins := public.save_offer_pins(current_setting('t.odrop')::jsonb, '[{"lat": 64.1, "lng": -20.1}]');
  perform set_config('t.xdeal', v_pins -> 0 ->> 'id', false);
  v_free := public.save_offer('{"savings": "A free board game night", "dealKind": "free"}');
  v_pins := public.save_offer_pins(jsonb_set(current_setting('t.odrop')::jsonb, '{offer,secret}', 'true'),
                                   '[{"lat": 64.1003, "lng": -20.1}]', (v_free ->> 'id')::uuid);
  perform set_config('t.xsecret', v_pins -> 0 ->> 'id', false);
  v_pins := public.save_offer_pins(jsonb_set(current_setting('t.odrop')::jsonb, '{offer,secret}', 'true'),
                                   '[{"lat": 64.1, "lng": -20.1006}]');
  perform set_config('t.xnotsecret', v_pins -> 0 ->> 'id', false);
  v_pins := public.save_offer_pins(jsonb_set(current_setting('t.odrop')::jsonb, '{timing}', jsonb_build_object(
              'kind', 'once',
              'start', to_char((now() + interval '2 hours') at time zone 'America/Chicago', 'YYYY-MM-DD"T"HH24:MI'),
              'end', to_char((now() + interval '5 hours') at time zone 'America/Chicago', 'YYYY-MM-DD"T"HH24:MI'))),
            '[{"lat": 64.1006, "lng": -20.1}]');
  perform set_config('t.xsoon', v_pins -> 0 ->> 'id', false);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'only a rare or epic offer can be secret', bool_and(o.secret = (o.drop_id = current_setting('t.xsecret'))),
       string_agg(o.drop_id || ':' || o.secret || ':' || o.rarity, ', ')
from public.offers o where o.drop_id in (current_setting('t.xsecret'), current_setting('t.xnotsecret'), current_setting('t.xdeal'));

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e9e9e9e9-0000-4000-8000-000000000059","role":"authenticated"}', false);
do $$
declare v_json jsonb; v_again jsonb; v_daily jsonb;
begin
  v_json := public.app_explore('America/Chicago');
  v_again := public.app_explore('America/Chicago');
  v_daily := v_json -> 'scans' -> 0;
  perform set_config('t.xdaily', v_daily ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('the free daily scan comes once a day: a common 500 m Deal scan that runs out at midnight and can''t be given',
          jsonb_array_length(v_json -> 'scans') = 1 and jsonb_array_length(v_again -> 'scans') = 1
          and v_daily ->> 'kind' = 'scan' and v_daily ->> 'rarity' = 'common' and v_daily ->> 'source' = 'daily'
          and v_daily -> 'scan' ->> 'kind' = 'deal' and (v_daily -> 'scan' ->> 'sizeM')::int = 500
          and not (v_daily ->> 'tradeable')::boolean and v_daily ->> 'expiresAt' is not null
          and v_daily ->> 'shelf' = 'scans' and (v_json -> 'player' ->> 'bagUsed')::int = 1, v_json::text);
  perform perm_test.expect('the free daily scan can''t be left on the map for someone else',
    format('select public.drop_item(%L::uuid, 64.0, -20.3)', v_daily ->> 'id'), 'not_tradeable');
  v_json := public.app_nearby(64.0, -20.3, 300);
  insert into perm_test.results (test, passed, detail)
  values ('without a scan, deals across the city aren''t sent',
          jsonb_array_length(v_json -> 'scanned') = 0 and jsonb_array_length(v_json -> 'upcoming') = 0
          and jsonb_array_length(v_json -> 'scans') = 0, (v_json -> 'scanned')::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- Scans the explorer earned.
select set_config('t.xs_deal', (private.grant_scan('e9e9e9e9-0000-4000-8000-000000000059', 'deal', 4000, 15, 'level')).id::text, false);
select set_config('t.xs_fore', (private.grant_scan('e9e9e9e9-0000-4000-8000-000000000059', 'fore', 1500, 15, 'quest')).id::text, false);
select set_config('t.xs_secret', (private.grant_scan('e9e9e9e9-0000-4000-8000-000000000059', 'secret', 500, 15, 'streak')).id::text, false);
select set_config('t.xs_far', (private.grant_scan('e9e9e9e9-0000-4000-8000-000000000059', 'deal', 500, 5, 'visit')).id::text, false);
insert into perm_test.results (test, passed, detail)
select 'a scan''s class follows its size and length, and it takes a bag space',
       (select string_agg(i.rarity, ',' order by i.created_at) from public.inventory i
        where i.id in (current_setting('t.xs_deal')::uuid, current_setting('t.xs_fore')::uuid,
                       current_setting('t.xs_secret')::uuid, current_setting('t.xs_far')::uuid)) = 'rare,uncommon,rare,common'
       and private.bag_used('e9e9e9e9-0000-4000-8000-000000000059') = 5
       and private.scan_rarity('deep', 500, 5) = 'epic' and not private.scan_ok('secret', 1500, 15),
       private.bag_used('e9e9e9e9-0000-4000-8000-000000000059')::text;

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e9e9e9e9-0000-4000-8000-000000000059","role":"authenticated"}', false);
do $$
declare v_json jsonb; v_near jsonb;
begin
  perform perm_test.expect('Secret sight only works around you',
    format('select public.use_scan(%L::uuid, 64.0, -20.3, 64.1, -20.1)', current_setting('t.xs_secret')), 'around_you_only');
  perform perm_test.expect('a scan reaches across the city, not across the country',
    format('select public.use_scan(%L::uuid, 64.0, -20.3, 65.0, -20.3)', current_setting('t.xs_far')), 'scan_too_far');
  perform perm_test.expect('only a scan can be used as one',
    format('select public.use_scan(%L::uuid, 64.0, -20.3)', current_setting('t.epicitem')), 'item_not_found');

  v_json := public.use_scan(current_setting('t.xs_deal')::uuid, 64.0, -20.3, 64.1, -20.1);
  v_near := public.app_nearby(64.0, -20.3, 300);
  insert into perm_test.results (test, passed, detail)
  values ('a Deal scan over there shows the deals in its ring, but not a secret one',
          not (v_json ->> 'aroundYou')::boolean and (v_json ->> 'radiusM')::int = 4000 and (v_json ->> 'deals')::int >= 1
          and exists (select 1 from jsonb_array_elements(v_near -> 'scanned') x where x ->> 'id' = current_setting('t.xdeal'))
          and not exists (select 1 from jsonb_array_elements(v_near -> 'scanned') x where x ->> 'id' = current_setting('t.xsecret'))
          and jsonb_array_length(v_near -> 'scans') = 1
          and (v_near -> 'player' ->> 'bagUsed')::int = 4, v_json::text || (v_near -> 'scanned')::text);

  v_json := public.use_scan(current_setting('t.xs_fore')::uuid, 64.0, -20.3, 64.1, -20.1);
  v_near := public.app_nearby(64.0, -20.3, 300);
  insert into perm_test.results (test, passed, detail)
  values ('a Foresight scan shows a deal that opens in the next 24 hours, and when',
          exists (select 1 from jsonb_array_elements(v_near -> 'upcoming') x
                  where x ->> 'id' = current_setting('t.xsoon') and (x ->> 'opensAt')::timestamptz > now())
          and (v_json ->> 'upcoming')::int >= 1, (v_near -> 'upcoming')::text);

  v_near := public.app_nearby(64.1, -20.0959, 300);
  insert into perm_test.results (test, passed, detail)
  values ('a secret offer in sight but not in reach stays hidden',
          not exists (select 1 from jsonb_array_elements(v_near -> 'drops') x where x ->> 'id' = current_setting('t.xsecret')),
          (v_near -> 'drops')::text);
  v_near := public.app_nearby(64.1, -20.1, 300);
  insert into perm_test.results (test, passed, detail)
  values ('a secret offer shows to someone standing at it, scan or not',
          exists (select 1 from jsonb_array_elements(v_near -> 'drops') x
                  where x ->> 'id' = current_setting('t.xsecret') and (x -> 'offer' ->> 'secret')::boolean),
          (v_near -> 'drops')::text);
  v_json := public.use_scan(current_setting('t.xs_secret')::uuid, 64.1, -20.0959);
  v_near := public.app_nearby(64.1, -20.0959, 300);
  insert into perm_test.results (test, passed, detail)
  values ('Secret sight around you shows a secret offer within 500 m',
          (v_json ->> 'aroundYou')::boolean and (v_json ->> 'secrets')::int = 1
          and exists (select 1 from jsonb_array_elements(v_near -> 'drops') x where x ->> 'id' = current_setting('t.xsecret')),
          v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

update perm_test.results set passed = passed and (select i.status from public.inventory i where i.id = current_setting('t.xs_deal')::uuid) = 'used'
where test = 'a Deal scan over there shows the deals in its ring, but not a secret one';

insert into perm_test.results (test, passed, detail)
select 'a secret offer stays off the public map, search, links and deal alerts',
       not exists (select 1 from public.public_drops_in_bounds(-20.2, 64.0, -20.0, 64.2) j where j ->> 'id' = current_setting('t.xsecret'))
       and exists (select 1 from public.public_drops_in_bounds(-20.2, 64.0, -20.0, 64.2) j where j ->> 'id' = current_setting('t.xdeal'))
       and public.public_drop(current_setting('t.xsecret')) is null
       and not exists (select 1 from public.deals_near(64.1, -20.1) j where j ->> 'id' = current_setting('t.xsecret')),
       null;

select set_config('request.jwt.claims', '{"sub":"e9e9e9e9-0000-4000-8000-000000000059","role":"authenticated"}', false);
select perm_test.expect('a player''s quest can''t include someone''s secret offer',
  format('insert into public.player_quest_stops (quest_id, position, drop_id) values (%L, 6, %L)',
         current_setting('t.pquest'), current_setting('t.xsecret')), 'secret_stop');
select set_config('request.jwt.claims', '', false);

-- Watch eyes, the streak, level-ups and scans waiting for room.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e9e9e9e9-0000-4000-8000-000000000059","role":"authenticated"}', false);
do $$
declare v_eye jsonb;
begin
  v_eye := public.place_eye(64.105, -20.1);
  perform set_config('t.xeye', v_eye ->> 'id', false);
  perform public.place_eye(64.0, -20.31);
  perform public.place_eye(64.0, -20.32);
  insert into perm_test.results (test, passed, detail)
  values ('a new eye starts closed', not (v_eye ->> 'open')::boolean, v_eye::text);
  perform perm_test.expect('three eyes at a time', 'select public.place_eye(64.0, -20.33)', 'limit_eyes');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e1e1e1e1-0000-4000-8000-000000000051","role":"authenticated"}', false);
select set_config('t.xnew', (public.save_offer_pins(current_setting('t.odrop')::jsonb, '[{"lat": 64.1051, "lng": -20.1}]')) -> 0 ->> 'id', false);
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e9e9e9e9-0000-4000-8000-000000000059","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.app_explore('America/Chicago');
  insert into perm_test.results (test, passed, detail)
  values ('an eye opens when a deal appears within 50 m of it, and only its owner sees it',
          exists (select 1 from jsonb_array_elements(v_json -> 'eyes') x
                  where x ->> 'id' = current_setting('t.xeye') and (x ->> 'open')::boolean)
          and (v_json ->> 'eyesLeft')::int = 0, (v_json -> 'eyes')::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

update public.player_stats set streak_day = (now() at time zone 'America/Chicago')::date - 1, streak_days = 2
where user_id = 'e9e9e9e9-0000-4000-8000-000000000059';
select private.bump_streak('e9e9e9e9-0000-4000-8000-000000000059');
select private.bump_streak('e9e9e9e9-0000-4000-8000-000000000059');
update public.player_stats set streak_day = (now() at time zone 'America/Chicago')::date - 2
where user_id = 'e9e9e9e9-0000-4000-8000-000000000059';
select private.bump_streak('e9e9e9e9-0000-4000-8000-000000000059');
insert into perm_test.results (test, passed, detail)
select 'a streak counts days in a row, once a day, forgives one missed day, and day 3 earns a scan',
       s.streak_days = 4 and s.streak_grace_at = (now() at time zone 'America/Chicago')::date
       and (select count(*) from private.scans_owed o where o.user_id = s.user_id and o.source = 'streak') = 1,
       s.streak_days::text
from public.player_stats s where s.user_id = 'e9e9e9e9-0000-4000-8000-000000000059';
update public.player_stats set streak_day = (now() at time zone 'America/Chicago')::date - 2
where user_id = 'e9e9e9e9-0000-4000-8000-000000000059';
select private.bump_streak('e9e9e9e9-0000-4000-8000-000000000059');
insert into perm_test.results (test, passed, detail)
select 'a second missed day in a week starts the streak again', s.streak_days = 1 and s.streak_best = 4, s.streak_days::text
from public.player_stats s where s.user_id = 'e9e9e9e9-0000-4000-8000-000000000059';

select private.award('e9e9e9e9-0000-4000-8000-000000000059', 100, 0, 'capture');
insert into perm_test.results (test, passed, detail)
select 'a level-up earns a scan, which waits until the player takes it',
       exists (select 1 from private.scans_owed o where o.user_id = 'e9e9e9e9-0000-4000-8000-000000000059'
               and o.source = 'level' and o.kind = 'deal' and o.size_m = 1500),
       null;

update public.player_stats set bag_slots = 3 where user_id = 'e9e9e9e9-0000-4000-8000-000000000059';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e9e9e9e9-0000-4000-8000-000000000059","role":"authenticated"}', false);
do $$
declare v_json jsonb; v_owed integer;
begin
  v_owed := jsonb_array_length(public.app_explore(null) -> 'owed');
  v_json := public.claim_scans();
  insert into perm_test.results (test, passed, detail)
  values ('waiting scans go into the bag while there''s room, and the rest keep waiting',
          v_owed = 2 and (v_json ->> 'bagFull')::boolean and jsonb_array_length(v_json -> 'owed') = 1
          and (v_json -> 'player' ->> 'bagUsed')::int = 3, v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- Tomorrow, with a full bag: the free scan waits; and yesterday's is gone.
update public.inventory set expires_at = now() - interval '1 minute' where id = current_setting('t.xdaily')::uuid;
update public.player_stats set daily_scan_day = daily_scan_day - 1, bag_slots = 2
where user_id = 'e9e9e9e9-0000-4000-8000-000000000059';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"e9e9e9e9-0000-4000-8000-000000000059","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.app_explore(null);
  insert into perm_test.results (test, passed, detail)
  values ('yesterday''s free scan is gone, and today''s waits while the bag is full',
          (v_json ->> 'dailyWaiting')::boolean
          and not exists (select 1 from jsonb_array_elements(v_json -> 'scans') x where x ->> 'id' = current_setting('t.xdaily'))
          and not exists (select 1 from public.my_inventory() j where j ->> 'id' = current_setting('t.xdaily')), v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
update public.player_stats set bag_slots = 10 where user_id = 'e9e9e9e9-0000-4000-8000-000000000059';

-- A scan pickup: staff make a drop give a scan; collecting it puts the scan in the bag.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-0000-4000-8000-000000000005","role":"authenticated"}', false);
do $$
declare v_id text;
begin
  v_id := public.save_drop(jsonb_set(jsonb_set(current_setting('t.drop')::jsonb, '{placement,lat}', '64.2'), '{placement,lng}', '-20.2'));
  perform set_config('t.xpick', v_id, false);
  perform public.set_scan_pickup(v_id, 'fore', 4000, 60);
end $$;
reset role;
select set_config('request.jwt.claims', '{"sub":"e9e9e9e9-0000-4000-8000-000000000059","role":"authenticated"}', false);
set role authenticated;
do $$
declare v_json jsonb;
begin
  perform perm_test.expect('only staff make scan pickups',
    format('select public.set_scan_pickup(%L, %L, 500, 5)', current_setting('t.xpick'), 'deal'), 'staff_only');
  v_json := public.capture(current_setting('t.xpick'), 64.2, -20.2, 5);
  insert into perm_test.results (test, passed, detail)
  values ('collecting a scan pickup puts its scan in the bag',
          v_json -> 'item' ->> 'kind' = 'scan' and v_json -> 'item' ->> 'rarity' = 'rare'
          and v_json -> 'item' -> 'scan' ->> 'kind' = 'fore' and (v_json -> 'item' ->> 'tradeable')::boolean, v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- A test whose check finds no row records nothing, so make sure none went missing.
-- Update this number when adding or removing a test.
insert into perm_test.results (test, passed, detail)
select 'every test recorded a result', count(*) = 462, count(*)::text || ' of 462'
from perm_test.results;

-- ===== Lyte: save, redeem, share, blasts ===================================
-- Lyte Cafe (Business plan) with a counter card, a three-step ladder and a thank-you
-- coupon; a player who saves from far away and shares; a friend who comes through the
-- link; and someone who keeps guessing.
insert into auth.users (id, aud, role, email) values
  ('1a1a1a1a-0000-4000-8000-000000000061', 'authenticated', 'authenticated', 'lytecafe@example.invalid'),
  ('2a2a2a2a-0000-4000-8000-000000000062', 'authenticated', 'authenticated', 'lyteplayer@example.invalid'),
  ('3a3a3a3a-0000-4000-8000-000000000063', 'authenticated', 'authenticated', 'lytefriend@example.invalid'),
  ('4a4a4a4a-0000-4000-8000-000000000064', 'authenticated', 'authenticated', 'lyteguess@example.invalid');
update public.profiles set display_name = 'Lyte Cafe', adult_confirmed_at = now(), plan = 'business'
where id = '1a1a1a1a-0000-4000-8000-000000000061';
update public.profiles set display_name = 'Tester', adult_confirmed_at = now()
where id in ('2a2a2a2a-0000-4000-8000-000000000062', '3a3a3a3a-0000-4000-8000-000000000063',
             '4a4a4a4a-0000-4000-8000-000000000064');
update public.profiles set handle = 'lyte_sharer' where id = '2a2a2a2a-0000-4000-8000-000000000062';
select set_config('t.ly1', perm_test.place('1a1a1a1a-0000-4000-8000-000000000061', 'offer', 66.0), false);
select set_config('t.ly2', perm_test.place('1a1a1a1a-0000-4000-8000-000000000061', 'offer', 66.0005), false);
update public.offers set welcome = true where drop_id = current_setting('t.ly1');

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"1a1a1a1a-0000-4000-8000-000000000061","role":"authenticated"}', false);
do $$
declare v_codes jsonb;
begin
  perform set_config('t.lyctr', public.save_counter(null, 'Till', 66.0, -30.0) ->> 'id', false);
  perform perm_test.expect('a thank-you coupon needs a ladder first',
    $q$select public.lyte_save_thanks('{"on": true, "savings": "A free cookie"}')$q$, 'ladder_needed');
  perform public.save_ladder('{"active": true, "validDays": 30, "waitHours": 0, "passOns": 0, "steps": [
    {"step": 1, "title": "First visit", "savings": "Free tea"},
    {"step": 2, "title": "Second visit", "savings": "Free cake"},
    {"step": 3, "title": "Third visit", "savings": "Free lunch"}]}');
  perform perm_test.expect('a thank-you coupon that''s on needs its savings',
    $q$select public.lyte_save_thanks('{"on": true}')$q$, 'thanks_savings');
  perform public.lyte_save_thanks('{"on": true, "title": "Thanks!", "savings": "A free cookie", "valueCents": 300}');
  insert into perm_test.results (test, passed, detail)
  values ('a business reads back its thank-you coupon',
          (public.lyte_thanks() ->> 'on')::boolean and public.lyte_thanks() ->> 'savings' = 'A free cookie'
          and (public.lyte_thanks() ->> 'valueCents')::int = 300, public.lyte_thanks()::text);
  v_codes := public.lyte_counter_codes();
  perform set_config('t.lycode', v_codes ->> current_setting('t.lyctr'), false);
  insert into perm_test.results (test, passed, detail)
  values ('every counter card has a 6-digit backup code, and only its business sees it',
          current_setting('t.lycode') ~ '^[0-9]{6}$' and jsonb_typeof(v_codes) = 'object'
          and (select count(*) from jsonb_object_keys(v_codes)) = 1, v_codes::text);
  perform perm_test.expect('blasts last 24, 48 or 72 hours',
    $q$select public.lyte_send_blast('{"savings": "Half off", "hours": 12}')$q$, 'blast_bad');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role anon;
do $$
declare v_json jsonb;
begin
  v_json := public.lyte_gift(66.0003, -30.0);
  insert into perm_test.results (test, passed, detail)
  values ('a new visitor''s gift pin is the nearest welcome deal', v_json ->> 'dropId' = current_setting('t.ly1'), v_json::text);
  insert into perm_test.results (test, passed, detail)
  values ('an unknown share link shows nothing', public.lyte_open_share('nosuchcd') is null, null);
  insert into perm_test.results (test, passed, detail)
  values ('the map shows every deal for miles around, not only within sight',
          (select count(*) from jsonb_array_elements(public.lyte_map(66.03, -30.0)) j
           where j ->> 'id' in (current_setting('t.ly1'), current_setting('t.ly2'))) = 2, null);
  perform perm_test.expect('saving needs an account', format('select public.lyte_save(%L)', current_setting('t.ly1')), 'permission denied%');
end $$;
reset role;

-- The player saves the welcome deal from far away, and shares it.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"2a2a2a2a-0000-4000-8000-000000000062","role":"authenticated"}', false);
do $$
declare v_json jsonb; v_again jsonb; v_list jsonb; v_share jsonb;
begin
  v_json := public.lyte_save(current_setting('t.ly1'));
  v_again := public.lyte_save(current_setting('t.ly1'));
  perform set_config('t.lyp1', v_json ->> 'id', false);
  v_list := public.lyte_saved();
  insert into perm_test.results (test, passed, detail)
  values ('saving a deal needs no walk and no bag space, and saving it again hands back the same one',
          v_json ->> 'source' = 'save' and v_again ->> 'id' = v_json ->> 'id' and jsonb_array_length(v_list) = 1
          and v_list -> 0 -> 'ladderNow' -> 'next' ->> 'savings' = 'Free tea'
          and (v_list -> 0 -> 'ladderNow' ->> 'visits')::int = 0, v_list::text);
  insert into perm_test.results (test, passed, detail)
  values ('once the welcome deal is saved, it isn''t a gift any more', public.lyte_gift(66.0003, -30.0) is null, null);
  v_share := public.lyte_share(current_setting('t.ly1'));
  perform set_config('t.lyshare', v_share ->> 'code', false);
  insert into perm_test.results (test, passed, detail)
  values ('sharing a deal makes one short link, the same each time',
          v_share ->> 'code' ~ '^[a-z2-9]{8}$' and public.lyte_share(current_setting('t.ly1')) ->> 'code' = v_share ->> 'code', v_share::text);
  perform perm_test.expect('share links can''t be read straight from the table',
    'select count(*) from public.share_links', 'permission denied%');
  -- Saved, then taken off the list: the stock comes back.
  v_json := public.lyte_save(current_setting('t.ly2'));
  perform public.lyte_unsave((v_json ->> 'id')::uuid);
  insert into perm_test.results (test, passed, detail)
  values ('taking a deal off the list takes it off', jsonb_array_length(public.lyte_saved()) = 1, null);
  perform perm_test.expect('only a business sends blasts',
    $q$select public.lyte_send_blast('{"savings": "Half off", "hours": 24}')$q$, 'plan_needed');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- The friend opens the link and redeems the deal straight from its pin at the till.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"3a3a3a3a-0000-4000-8000-000000000063","role":"authenticated"}', false);
do $$
declare v_open jsonb; v_far jsonb; v_json jsonb;
begin
  v_open := public.lyte_open_share(upper(current_setting('t.lyshare')));
  insert into perm_test.results (test, passed, detail)
  values ('a share link opens on its pin and says who sent it',
          v_open ->> 'dropId' = current_setting('t.ly1') and v_open ->> 'from' = 'lyte_sharer', v_open::text);
  v_far := public.lyte_redeem(drop_id => current_setting('t.ly1'), counter => current_setting('t.lyctr'),
                              lat => 66.01, lng => -30.0, accuracy_m => 5, share => current_setting('t.lyshare'));
  insert into perm_test.results (test, passed, detail)
  values ('redeeming from too far away is refused, and saves nothing',
          not (v_far ->> 'ok')::boolean and v_far ->> 'error' = 'too_far_from_counter'
          and jsonb_array_length(public.lyte_saved()) = 0, v_far::text);
  v_json := public.lyte_redeem(drop_id => current_setting('t.ly1'), counter => 'https://www.hololoco.com/c/' || current_setting('t.lyctr'),
                               lat => 66.0004, lng => -30.0, accuracy_m => 5, share => current_setting('t.lyshare'));
  insert into perm_test.results (test, passed, detail)
  values ('a friend redeems straight from the pin by scanning: a first visit, with the ladder''s next reward',
          (v_json ->> 'ok')::boolean and v_json ->> 'method' = 'scan' and (v_json ->> 'firstVisit')::boolean
          and v_json -> 'ladderNow' -> 'next' ->> 'savings' = 'Free cake' and (v_json -> 'ladderNow' ->> 'visits')::int = 1,
          v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

insert into perm_test.results (test, passed, detail)
select 'a redemption keeps its deal, method, first visit, the 150 m check and the share link',
       count(*) = 1 and bool_and(r.drop_id = current_setting('t.ly1') and r.method = 'scan' and r.first_visit
                                 and r.within_radius and r.share_code = current_setting('t.lyshare')), null
from public.redemptions r where r.player_id = '3a3a3a3a-0000-4000-8000-000000000063';
insert into perm_test.results (test, passed, detail)
select 'the sharer gets the business''s thank-you coupon once the friend has been',
       count(*) = 1 and bool_and(i.snapshot -> 'offer' ->> 'savings' = 'A free cookie' and i.status = 'held'), null
from public.inventory i where i.owner_id = '2a2a2a2a-0000-4000-8000-000000000062' and i.source = 'thanks';
insert into perm_test.results (test, passed, detail)
select 'a deal taken off the list goes back into its stock', o.claimed = 0, o.claimed::text
from public.offers o where o.drop_id = current_setting('t.ly2');
insert into perm_test.results (test, passed, detail)
select 'a share link counts the opens of everyone but its sender',
       (select s.opens from public.share_links s where s.code = current_setting('t.lyshare')) = 1, null;

-- The player redeems their saved deal by typing the card's backup code.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"2a2a2a2a-0000-4000-8000-000000000062","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.lyte_redeem(item_id => current_setting('t.lyp1')::uuid, counter => current_setting('t.lycode'),
                               lat => 66.0002, lng => -30.0, accuracy_m => 5);
  insert into perm_test.results (test, passed, detail)
  values ('a saved deal redeems with the card''s 6-digit backup code',
          (v_json ->> 'ok')::boolean and v_json ->> 'method' = 'code' and (v_json ->> 'visit')::int = 1, v_json::text);
  insert into perm_test.results (test, passed, detail)
  values ('a deal you''ve redeemed stays on your map under Mine, even a welcome deal',
          (select count(*) from jsonb_array_elements(public.lyte_kept()) j
           where j ->> 'id' = current_setting('t.ly1') and j ->> 'kept' = 'redeemed') = 1, public.lyte_kept()::text);
  insert into perm_test.results (test, passed, detail)
  values ('the Saved list says when a coupon can''t be used yet',
          (select count(*) from jsonb_array_elements(public.lyte_saved()) j
           where j ->> 'source' = 'ladder' and j ->> 'notNow' is null) = 1, public.lyte_saved()::text);
  perform perm_test.expect('the same welcome deal can''t be had twice',
    format('select public.lyte_save(%L)', current_setting('t.ly1')), 'welcome_taken');
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- Someone who keeps getting it wrong is slowed down.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"4a4a4a4a-0000-4000-8000-000000000064","role":"authenticated"}', false);
do $$
declare v_json jsonb;
begin
  v_json := public.lyte_redeem(drop_id => current_setting('t.ly2'), counter => 'wrongctr', lat => 63.0, lng => -30.0, accuracy_m => 5);
  insert into perm_test.results (test, passed, detail)
  values ('another business''s counter doesn''t redeem it', v_json ->> 'error' = 'wrong_counter', v_json::text);
  for k in 1 .. 4 loop
    v_json := public.lyte_redeem(drop_id => current_setting('t.ly2'), counter => '000000', lat => 66.0, lng => -30.0, accuracy_m => 5);
  end loop;
  v_json := public.lyte_redeem(drop_id => current_setting('t.ly2'), counter => current_setting('t.lyctr'),
                               lat => 66.0, lng => -30.0, accuracy_m => 5);
  insert into perm_test.results (test, passed, detail)
  values ('after five misses in two minutes, even a right try waits', v_json ->> 'error' = 'slow_down', v_json::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- The café sends a blast to the people who've been.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"1a1a1a1a-0000-4000-8000-000000000061","role":"authenticated"}', false);
do $$
declare v_json jsonb; v_stats jsonb;
begin
  v_json := public.lyte_send_blast('{"title": "Rainy day", "savings": "Half off soup", "valueCents": 800, "hours": 48, "audience": "redeemed"}');
  perform set_config('t.lyblast', v_json ->> 'id', false);
  insert into perm_test.results (test, passed, detail)
  values ('a blast goes to the people who have redeemed there', (v_json ->> 'sent')::int = 2, v_json::text);
  perform perm_test.expect('one blast every three days',
    $q$select public.lyte_send_blast('{"savings": "Free soup", "hours": 24}')$q$, 'blast_too_soon');
  v_stats := public.lyte_business_stats(30);
  insert into perm_test.results (test, passed, detail)
  values ('the business sees new and returning, scan and code, shares and blasts',
          (v_stats ->> 'total')::int = 2 and (v_stats ->> 'new')::int = 2 and (v_stats ->> 'returning')::int = 0
          and (v_stats ->> 'byScan')::int = 1 and (v_stats ->> 'byCode')::int = 1 and (v_stats ->> 'fromShares')::int = 1
          and (v_stats -> 'shares' ->> 'friendsCame')::int = 1 and (v_stats -> 'shares' ->> 'thanksGiven')::int = 1
          and (v_stats -> 'blasts' -> 0 ->> 'sent')::int = 2 and jsonb_array_length(v_stats -> 'timeline') = 1
          and v_stats ->> 'nextBlastAt' is not null, v_stats::text);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"3a3a3a3a-0000-4000-8000-000000000063","role":"authenticated"}', false);
do $$
declare v_blast jsonb;
begin
  select j into v_blast from jsonb_array_elements(public.lyte_saved()) j where j ->> 'source' = 'blast';
  insert into perm_test.results (test, passed, detail)
  values ('a blast arrives in the saved list with its end time, losing half its value each day',
          v_blast ->> 'blastEndsAt' is not null and v_blast -> 'drop' -> 'offer' ->> 'decayPercent' = '50'
          and (v_blast ->> 'valueNowCents')::int = 800
          and (v_blast ->> 'validUntil')::timestamptz between now() + interval '47 hours' and now() + interval '49 hours',
          v_blast::text);
  insert into perm_test.results (test, passed, detail)
  values ('a player sees no business''s numbers', (public.lyte_business_stats(30) ->> 'total')::int = 0, null);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);

delete from private.redeem_attempts where player_id in (
  '2a2a2a2a-0000-4000-8000-000000000062', '3a3a3a3a-0000-4000-8000-000000000063', '4a4a4a4a-0000-4000-8000-000000000064');

-- ===== Clean up, then show the results ====================================
drop table if exists pg_temp.perm_test_results;
create temp table perm_test_results as select * from perm_test.results;
delete from auth.users where id in (
  'aaaaaaaa-0000-4000-8000-000000000001', 'bbbbbbbb-0000-4000-8000-000000000002',
  'cccccccc-0000-4000-8000-000000000003', 'dddddddd-0000-4000-8000-000000000004',
  'eeeeeeee-0000-4000-8000-000000000005', 'ffffffff-0000-4000-8000-000000000006',
  'abababab-0000-4000-8000-000000000007', 'cdcdcdcd-0000-4000-8000-000000000008',
  'a1a1a1a1-0000-4000-8000-000000000011', 'a2a2a2a2-0000-4000-8000-000000000012',
  'a3a3a3a3-0000-4000-8000-000000000013', 'a4a4a4a4-0000-4000-8000-000000000014',
  'a5a5a5a5-0000-4000-8000-000000000015', 'b1b1b1b1-0000-4000-8000-000000000021',
  'b2b2b2b2-0000-4000-8000-000000000022', 'f1f1f1f1-0000-4000-8000-000000000031',
  'f2f2f2f2-0000-4000-8000-000000000032', 'f3f3f3f3-0000-4000-8000-000000000033',
  'f4f4f4f4-0000-4000-8000-000000000034', 'f5f5f5f5-0000-4000-8000-000000000035',
  'f6f6f6f6-0000-4000-8000-000000000036', 'c1c1c1c1-0000-4000-8000-000000000041',
  'c2c2c2c2-0000-4000-8000-000000000042', 'c3c3c3c3-0000-4000-8000-000000000043',
  'c4c4c4c4-0000-4000-8000-000000000044', 'e1e1e1e1-0000-4000-8000-000000000051',
  'e2e2e2e2-0000-4000-8000-000000000052', 'e3e3e3e3-0000-4000-8000-000000000053',
  'e4e4e4e4-0000-4000-8000-000000000054', 'e5e5e5e5-0000-4000-8000-000000000055',
  'e6e6e6e6-0000-4000-8000-000000000056', 'e7e7e7e7-0000-4000-8000-000000000057',
  'e8e8e8e8-0000-4000-8000-000000000058', 'e9e9e9e9-0000-4000-8000-000000000059',
  '1a1a1a1a-0000-4000-8000-000000000061', '2a2a2a2a-0000-4000-8000-000000000062',
  '3a3a3a3a-0000-4000-8000-000000000063', '4a4a4a4a-0000-4000-8000-000000000064');
delete from public.moderation_events
where drop_id in (current_setting('t.d1'), current_setting('t.a1'), current_setting('t.a_open'), current_setting('t.f1'),
                  current_setting('t.a_paused'), current_setting('t.a_link'), current_setting('t.a_over'),
                  current_setting('t.g1'), current_setting('t.g2'), current_setting('t.g3'), current_setting('t.g4'),
                  current_setting('t.g5'), current_setting('t.h1'), current_setting('t.h2'), current_setting('t.b_old'),
                  current_setting('t.qc2'), current_setting('t.j1'), current_setting('t.j2'), current_setting('t.j3'),
                  current_setting('t.j4'));
delete from public.reports
where drop_id in (current_setting('t.a1'), current_setting('t.a_open'), current_setting('t.b_old'))
   or (drop_id is null and contact = 'owner@example.invalid');
drop schema perm_test cascade;

select n, passed, test, detail from perm_test_results order by n;
