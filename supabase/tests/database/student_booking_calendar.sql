begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(35);

-- Fixtures (rolled back). Teacher Ada (2..01) has students Aria (3..11, user
-- 1..11, self-booking) and 3..12, which is given user 1..12 here so a second
-- student can book. Day D is a Sunday nine weeks ahead with a dedicated
-- opening 07:00–12:00 (teacher time), independent of local data.
select set_config('cal.day', (date_trunc('week', current_date + 63)::date + 6)::text, true);
select set_config('cal.invoices', (select count(*) from public.invoices
  where teacher_id = '20000000-0000-0000-0000-000000000001')::text, true);
select set_config('cal.payments', (select coalesce(sum(amount), 0) from public.payments
  where teacher_id = '20000000-0000-0000-0000-000000000001')::text, true);
insert into public.student_portal_access(teacher_id, student_id, user_id, enabled, self_booking)
values ('20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000011',
        '10000000-0000-0000-0000-000000000011', true, true),
       ('20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000012',
        '10000000-0000-0000-0000-000000000012', true, true)
on conflict (teacher_id, student_id) do update
  set user_id = excluded.user_id, enabled = true, self_booking = true;
insert into public.teacher_booking_settings(teacher_id, enabled, allow_booking, booking_notice_hours)
values ('20000000-0000-0000-0000-000000000001', true, true, 24)
on conflict (teacher_id) do update set enabled = true, allow_booking = true, booking_notice_hours = 24;
insert into public.teacher_availability_exceptions(teacher_id, on_date, start_minute, end_minute, kind)
values ('20000000-0000-0000-0000-000000000001', current_setting('cal.day')::date, 420, 720, 'available');
-- Another student's private lesson 07:00–08:00 and a private block 09:30–10:00
-- (time blocks store teacher wall time as UTC, as the app writes them).
insert into public.lessons(student_id, project_id, teacher_id, title, day, lesson_date, hour,
  duration_minutes, price, status, assignment)
values ('30000000-0000-0000-0000-000000000012', '40000000-0000-0000-0000-000000000012',
  '20000000-0000-0000-0000-000000000001', 'SecretLessonTitle', 'SUNDAY',
  current_setting('cal.day')::date, '07:00', 60, 99, 'NOTHING', 'SecretHomework');
insert into public.teacher_time_blocks(teacher_id, title, category, start_at, end_at, notes)
values ('20000000-0000-0000-0000-000000000001', 'SecretDentist', 'personal',
  (current_setting('cal.day')::date + time '09:30') at time zone 'UTC',
  (current_setting('cal.day')::date + time '10:00') at time zone 'UTC', 'SecretNote');

create function pg_temp.state_at(p_calendar jsonb, p_minute integer) returns text
language sql as $$
  select b->>'state' from jsonb_array_elements(p_calendar->'blocks') b
  where (b->>'start')::integer <= p_minute and (b->>'end')::integer > p_minute limit 1
$$;
grant execute on function pg_temp.state_at(jsonb, integer) to authenticated;

select ok(not has_function_privilege('anon',
  'public.maestro_student_booking_calendar(uuid,uuid,date,integer)', 'execute'),
  'anonymous users cannot read booking calendars');
select ok(not has_function_privilege('authenticated',
  'public.maestro_booking_cell_open(uuid,date,integer)', 'execute'),
  'internal helpers are not callable by clients');
select ok(not has_function_privilege('authenticated',
  'public.maestro_post_booking_message(uuid,uuid,text)', 'execute'),
  'clients cannot post booking messages directly');

set local role authenticated;
select set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000011', true);
create temp table cal on commit drop as
  select public.maestro_student_booking_calendar('20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000011', current_setting('cal.day')::date, 1) as data;

select is((select count(*)::integer from cal, jsonb_array_elements(data->'blocks') b
  where (select array_agg(k order by k) from jsonb_object_keys(b) k) <> '{date,end,start,state}'),
  0, 'calendar blocks contain only date, start, end and state');
select is((select pg_temp.state_at(data, 420) from cal), 'busy', 'another student''s lesson is busy');
select is((select pg_temp.state_at(data, 585) from cal), 'busy', 'a private block is busy');
select is((select pg_temp.state_at(data, 480) from cal), 'available', 'free working time is available');
select is((select pg_temp.state_at(data, 400) from cal), 'unavailable', 'outside working hours is unavailable');
select ok((select position('Secret' in data::text) = 0 and position('30000000-0000-0000-0000-000000000012' in data::text) = 0
  and position('maestro.example' in data::text) = 0 from cal),
  'no titles, homework, notes, block reasons, ids or emails of others');
select ok((select data->'slots' @> jsonb_build_array(jsonb_build_object('date', current_setting('cal.day'),
  'startMinute', 480, 'endMinute', 540)) from cal), 'bookable slot uses the teacher lesson duration');
select ok((select not (data->'slots' @> '[{"startMinute": 540}]') from cal),
  'a slot running into a busy block is not offered');
select throws_ok(format('select public.maestro_student_booking_calendar(%L,%L,%L,43)',
  '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000011',
  current_setting('cal.day')), '22023', 'Invalid calendar range', 'range is bounded');
select throws_ok(format('select public.maestro_student_booking_calendar(%L,%L,%L,7)',
  '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000012',
  current_setting('cal.day')), '42501', 'Booking access denied', 'a student cannot read as another student');
select throws_ok(format('select public.maestro_student_booking_calendar(%L,%L,%L,7)',
  '20000000-0000-0000-0000-000000000002', '30000000-0000-0000-0000-000000000011',
  current_setting('cal.day')), '42501', 'Booking access denied', 'an unrelated teacher''s schedule is denied');
select set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', true);
select throws_ok(format('select public.maestro_student_booking_calendar(%L,%L,%L,7)',
  '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000011',
  current_setting('cal.day')), '42501', 'Booking access denied', 'another teacher cannot read it');

-- Request with message; retries with the same key are idempotent.
select set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000011', true);
create temp table req on commit drop as
  select public.maestro_request_lesson_booking('20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000011', current_setting('cal.day')::date, 480,
    'Extra lesson please', '91000000-0000-0000-0000-000000000001') as r;
select is((select r->>'status' from req), 'pending', 'request is pending, not a lesson');
select is(public.maestro_request_lesson_booking('20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000011', current_setting('cal.day')::date, 480,
    'Extra lesson please', '91000000-0000-0000-0000-000000000001')->>'requestId',
  (select r->>'requestId' from req), 'a retry returns the same request');
select throws_ok(format('select public.maestro_request_lesson_booking(%L,%L,%L,495,%L,%L)',
  '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000011',
  current_setting('cal.day'), '', '91000000-0000-0000-0000-000000000001'),
  '22023', 'Request key was already used', 'a reused key cannot change the slot');
select throws_ok(format('select public.maestro_request_lesson_booking(%L,%L,%L,480,%L,%L)',
  '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000011',
  current_setting('cal.day'), '', '91000000-0000-0000-0000-000000000002'),
  '23P01', 'Slot is unavailable or inside the booking deadline', 'a pending request reserves its time');
select is((select pg_temp.state_at(public.maestro_student_booking_calendar(
    '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000011',
    current_setting('cal.day')::date, 1), 480)), 'pending', 'own request is shown as pending');
select throws_ok(format('select public.maestro_send_message(%L, gen_random_uuid(), ''booking'', ''x'', %L)',
  public.maestro_open_conversation('20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000011'),
  (select r->>'requestId' from req)), '22023', 'Invalid message', 'clients cannot forge booking messages');

-- Another self-booking student sees that request only as busy.
select set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000012', true);
select is((select pg_temp.state_at(public.maestro_student_booking_calendar(
    '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000012',
    current_setting('cal.day')::date, 1), 480)), 'busy', 'other students see a pending request as busy');
select ok(position('Extra lesson' in public.maestro_student_booking_calendar(
    '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000012',
    current_setting('cal.day')::date, 1)::text) = 0, 'other students never see request messages');

-- Teacher rejects with a reason; a retried decision changes nothing.
select set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', true);
select is(public.maestro_resolve_booking_request((select (r->>'requestId')::uuid from req), false,
  'Recital that day')->>'status', 'rejected', 'teacher can reject');
select is(public.maestro_resolve_booking_request((select (r->>'requestId')::uuid from req), true,
  null)->>'duplicate', 'true', 'a repeated decision is reported, not applied');
reset role;
select is((select count(*)::integer from public.messages where kind = 'booking'
  and reference_id = (select (r->>'requestId')::uuid from req)), 2,
  'one request message and one decision message');
select ok((select body like '%Student message: Extra lesson please%' and body like '%Status: Pending%'
  from public.messages where id = (select (r->>'messageId')::uuid from req)),
  'request message includes the student message and status');
select ok(exists(select 1 from public.messages where kind = 'booking'
  and reference_id = (select (r->>'requestId')::uuid from req)
  and body like '%Reason: Recital that day%'), 'rejection message includes the reason');

-- A new request for the freed time is approved and becomes a confirmed lesson.
set local role authenticated;
select set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000011', true);
create temp table req2 on commit drop as
  select public.maestro_request_lesson_booking('20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000011', current_setting('cal.day')::date, 480,
    '', '91000000-0000-0000-0000-000000000003') as r;
select set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', true);
select is(public.maestro_resolve_booking_request((select (r->>'requestId')::uuid from req2), true,
  null)->>'status', 'approved', 'teacher can approve');
select set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000011', true);
select is((select pg_temp.state_at(public.maestro_student_booking_calendar(
    '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000011',
    current_setting('cal.day')::date, 1), 480)), 'confirmed', 'approved lesson is shown as confirmed');

-- An overlap discovered at approval time marks the request impossible and
-- creates no lesson (reservation guard bypassed only to build the conflict).
create temp table req3 on commit drop as
  select public.maestro_request_lesson_booking('20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000011', current_setting('cal.day')::date, 660,
    '', '91000000-0000-0000-0000-000000000004') as r;
reset role;
alter table public.lessons disable trigger maestro_lesson_booking_reservation;
insert into public.lessons(student_id, project_id, teacher_id, title, day, lesson_date, hour,
  duration_minutes, price, status)
values ('30000000-0000-0000-0000-000000000012', '40000000-0000-0000-0000-000000000012',
  '20000000-0000-0000-0000-000000000001', 'Conflict', 'SUNDAY',
  current_setting('cal.day')::date, '11:00', 60, 40, 'NOTHING');
alter table public.lessons enable trigger maestro_lesson_booking_reservation;
set local role authenticated;
select set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', true);
select is(public.maestro_resolve_booking_request((select (r->>'requestId')::uuid from req3), true,
  null)->>'status', 'impossible', 'approval of a time that is no longer free is refused');
reset role;
select is((select count(*)::integer from public.lessons where student_id = '30000000-0000-0000-0000-000000000011'
  and lesson_date = current_setting('cal.day')::date and status <> 'CANCELED'), 1,
  'exactly one lesson was created for the student that day');
select is((select count(*)::integer from public.lessons a join public.lessons b
  on a.teacher_id = b.teacher_id and a.id < b.id and a.lesson_date = b.lesson_date
  where a.teacher_id = '20000000-0000-0000-0000-000000000001' and a.lesson_date = current_setting('cal.day')::date
    and a.status <> 'CANCELED' and b.status <> 'CANCELED' and a.title <> 'Conflict' and b.title <> 'Conflict'
    and a.hour < b.hour + make_interval(mins => b.duration_minutes)
    and b.hour < a.hour + make_interval(mins => a.duration_minutes)), 0, 'no overlapping lessons');
select is((select count(*)::text from public.invoices where teacher_id = '20000000-0000-0000-0000-000000000001'),
  current_setting('cal.invoices'), 'booking creates no invoices by itself');
select is((select coalesce(sum(amount), 0)::text from public.payments where teacher_id = '20000000-0000-0000-0000-000000000001'),
  current_setting('cal.payments'), 'payments are unchanged');

select * from finish();
rollback;
