begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(38);

select ok((select relrowsecurity from pg_class where oid='public.lesson_booking_requests'::regclass),
  'requests use RLS');
select ok(not has_table_privilege('authenticated','public.lesson_booking_requests','INSERT'),
  'direct request inserts are denied');
select ok(not has_table_privilege('authenticated','public.teacher_booking_settings','SELECT'),
  'students receive booking flags through the checked projection, not direct settings reads');
select ok(not has_table_privilege('authenticated','public.lessons','UPDATE'),
  'student cannot update confirmed lessons directly');
select is((select count(*)::integer from public.student_portal_access where self_booking),0,
  'existing students are not automatically permitted');

select set_config('booking.day',
  date_trunc('week',current_date+interval '56 days')::date::text,true);
insert into public.student_portal_access(teacher_id,student_id,user_id,enabled)
values ('20000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000011',
  '10000000-0000-0000-0000-000000000011',true)
on conflict(teacher_id,student_id) do update set user_id=excluded.user_id,enabled=true,self_booking=false;
insert into public.teacher_availability_rules(teacher_id,weekday,start_minute,end_minute,kind,effective_from)
values ('20000000-0000-0000-0000-000000000001',1,540,720,'available',current_date);
-- A date-specific opening keeps this fixture independent of standing weekly
-- closures already configured in a data-bearing local stack.
insert into public.teacher_availability_exceptions
  (teacher_id,on_date,start_minute,end_minute,kind)
values ('20000000-0000-0000-0000-000000000001',
  current_setting('booking.day')::date,540,720,'available');
select set_config('booking.before_lessons',(select count(*) from public.lessons
  where teacher_id='20000000-0000-0000-0000-000000000001')::text,true);
select set_config('booking.before_invoices',(select count(*) from public.invoices
  where teacher_id='20000000-0000-0000-0000-000000000001')::text,true);

set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
select is((public.maestro_teacher_booking_settings()->>'booking_notice_hours')::integer,24,
  'new teacher settings default to 24 hours');
select public.maestro_set_teacher_booking_settings('{"enabled":true,"bookingNoticeHours":48,"reschedulingNoticeHours":24,"cancellationNoticeHours":24}'::jsonb);
select public.maestro_set_student_access(11,'{"selfBooking":true}'::jsonb);
select is((public.maestro_teacher_booking_settings()->>'booking_notice_hours')::integer,48,
  'teacher can configure booking notice');

select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000011',true);
select ok(exists(select 1 from jsonb_array_elements(public.maestro_booking_slots(
  '20000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000011',current_setting('booking.day')::date)->'slots') slot
  where slot->>'startMinute'='540'), 'authorized student sees a free slot');
select set_config('booking.view_notes',(select view_notes::text from public.student_portal_access
  where teacher_id='20000000-0000-0000-0000-000000000001'
    and student_id='30000000-0000-0000-0000-000000000011'),true);
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
select public.maestro_set_teacher_booking_settings('{"enabled":false}'::jsonb);
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000011',true);
select is((select (portal->'booking'->>'enabled')::boolean from
  jsonb_array_elements(public.maestro_student_portal_data()) portal
  where portal->>'studentId'='30000000-0000-0000-0000-000000000011'),false,
  'global revocation reaches the student projection');
select throws_ok(
  'select public.maestro_submit_booking_request(''20000000-0000-0000-0000-000000000001'',''30000000-0000-0000-0000-000000000011'',''booking'',null,current_setting(''booking.day'')::date,540,'''')',
  '42501','Booking access denied','global revocation blocks direct submission');
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
select public.maestro_set_teacher_booking_settings('{"enabled":true}'::jsonb);
select public.maestro_set_student_access(11,'{"selfBooking":false}'::jsonb);
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000011',true);
select is((select (portal->'booking'->>'enabled')::boolean from
  jsonb_array_elements(public.maestro_student_portal_data()) portal
  where portal->>'studentId'='30000000-0000-0000-0000-000000000011'),false,
  'individual revocation reaches the student projection');
select throws_ok(
  'select public.maestro_submit_booking_request(''20000000-0000-0000-0000-000000000001'',''30000000-0000-0000-0000-000000000011'',''booking'',null,current_setting(''booking.day'')::date,540,'''')',
  '42501','Booking access denied','individual revocation blocks direct submission');
select is((select view_notes::text from public.student_portal_access
  where teacher_id='20000000-0000-0000-0000-000000000001'
    and student_id='30000000-0000-0000-0000-000000000011'),
  current_setting('booking.view_notes'),'unrelated student access remains unchanged');
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
select public.maestro_set_student_access(11,'{"selfBooking":true}'::jsonb);
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000011',true);
select is((select (portal->'booking'->>'enabled')::boolean from
  jsonb_array_elements(public.maestro_student_portal_data()) portal
  where portal->>'studentId'='30000000-0000-0000-0000-000000000011'),true,
  'restored access reaches the student projection');
select throws_ok(
  'select public.maestro_booking_slots(''20000000-0000-0000-0000-000000000001'',''30000000-0000-0000-0000-000000000012'',current_setting(''booking.day'')::date)',
  '42501','Booking access denied','another student is not permitted');
select throws_ok(
  'select public.maestro_submit_booking_request(''20000000-0000-0000-0000-000000000001'',''30000000-0000-0000-0000-000000000011'',''booking'',null,current_date,540,'''')',
  '23P01','Slot is unavailable or inside the booking deadline',
  'server enforces the advance booking deadline');

select set_config('booking.request',public.maestro_submit_booking_request(
  '20000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000011','booking',null,
  current_setting('booking.day')::date,540,'Please confirm')::text,true);
select is((select r.value->>'status' from jsonb_array_elements(public.maestro_booking_requests(
  '20000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000011')) r(value)
  where (r.value->>'id')::uuid=current_setting('booking.request')::uuid), 'pending',
  'student request remains pending');
reset role;
select is((select count(*)::integer from public.lessons where teacher_id=
  '20000000-0000-0000-0000-000000000001'),
  current_setting('booking.before_lessons')::integer,'pending request creates no lesson');
select is((select count(*)::integer from public.invoices where teacher_id=
  '20000000-0000-0000-0000-000000000001'),
  current_setting('booking.before_invoices')::integer,'pending request creates no invoice');
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000011',true);
select ok(not exists(select 1 from jsonb_array_elements(public.maestro_booking_slots(
  '20000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000011',current_setting('booking.day')::date)->'slots') slot
  where slot->>'startMinute'='540'), 'pending request reserves its slot');
select throws_ok(
  'select public.maestro_submit_booking_request(''20000000-0000-0000-0000-000000000001'',''30000000-0000-0000-0000-000000000011'',''booking'',null,current_setting(''booking.day'')::date,540,'''')',
  '23P01','Slot is unavailable or inside the booking deadline',
  'another pending request cannot reserve the same slot');
select throws_ok(
  'select public.maestro_decide_booking_request(current_setting(''booking.request'')::uuid,true)',
  '42501','Request access denied','student cannot approve');

select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000012',true);
select throws_ok(
  'select public.maestro_booking_requests(''20000000-0000-0000-0000-000000000001'',null)',
  '42501','Request access denied','other student cannot list requests');
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000021',true);
select throws_ok(
  'select public.maestro_booking_requests(''20000000-0000-0000-0000-000000000001'',''30000000-0000-0000-0000-000000000011'')',
  '42501','Request access denied','parent cannot read student booking requests');
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',true);
select throws_ok(
  'select public.maestro_booking_requests(''20000000-0000-0000-0000-000000000001'',null)',
  '42501','Request access denied','other teacher cannot list requests');
select throws_ok(
  'select public.maestro_decide_booking_request(current_setting(''booking.request'')::uuid,true)',
  '42501','Request access denied','other teacher cannot approve');
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
reset role;
select throws_ok(
  'insert into public.lessons(student_id,project_id,teacher_id,title,lesson_date,hour,duration_minutes,price) values (''30000000-0000-0000-0000-000000000011'',''40000000-0000-0000-0000-000000000011'',''20000000-0000-0000-0000-000000000001'',''Conflict'',current_setting(''booking.day'')::date,''09:00'',60,20)',
  '23P01','Time is reserved by a pending student request',
  'teacher-created lesson respects a pending reservation');
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
select public.maestro_decide_booking_request(current_setting('booking.request')::uuid,true);
reset role;
select is((select count(*)::integer from public.lessons where teacher_id=
  '20000000-0000-0000-0000-000000000001'),
  current_setting('booking.before_lessons')::integer+1,'approval creates one confirmed lesson');
select is((select status from public.lesson_booking_requests where id=
  current_setting('booking.request')::uuid),'approved','approval records decision');

set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000011',true);
select is((select (p.value->'booking'->>'decisionCount')::integer
  from jsonb_array_elements(public.maestro_student_portal_data()) p(value)
  where p.value->>'teacherId'='20000000-0000-0000-0000-000000000001'),1,
  'student sees an unread teacher decision');
select public.maestro_mark_booking_decisions_seen(
  '20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000011');
select is((select (p.value->'booking'->>'decisionCount')::integer
  from jsonb_array_elements(public.maestro_student_portal_data()) p(value)
  where p.value->>'teacherId'='20000000-0000-0000-0000-000000000001'),0,
  'student can acknowledge the decision');
reset role;

select set_config('booking.lesson',(select id::text from public.lessons
  where teacher_id='20000000-0000-0000-0000-000000000001'
    and lesson_date=current_setting('booking.day')::date and hour='09:00'
  limit 1),true);
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000011',true);
select set_config('booking.change_minute',(
  select slot.value->>'startMinute' from jsonb_array_elements(
    public.maestro_booking_slots(
      '20000000-0000-0000-0000-000000000001',
      '30000000-0000-0000-0000-000000000011',
      current_setting('booking.day')::date,
      current_setting('booking.lesson')::uuid)->'slots') slot(value)
  where (slot.value->>'date')::date=current_setting('booking.day')::date
    and (slot.value->>'startMinute')::integer>=600
  order by (slot.value->>'startMinute')::integer limit 1),true);
select ok(current_setting('booking.change_minute',true) is not null,
  'an alternate slot is available for rescheduling');
select set_config('booking.change',public.maestro_submit_booking_request(
  '20000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000011','rescheduling',
  current_setting('booking.lesson')::uuid,current_setting('booking.day')::date,
  current_setting('booking.change_minute')::integer,'Move please')::text,true);
reset role;
select is((select hour::text from public.lessons where id=current_setting('booking.lesson')::uuid),
  '09:00:00','original lesson remains at its time while change is pending');
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
select public.maestro_decide_booking_request(current_setting('booking.change')::uuid,false);
reset role;
select is((select status from public.lesson_booking_requests where id=current_setting('booking.change')::uuid),
  'rejected','teacher rejection is recorded');
select is((select hour::text from public.lessons where id=current_setting('booking.lesson')::uuid),
  '09:00:00','rejection preserves original lesson');
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000011',true);
select set_config('booking.cancel',public.maestro_submit_booking_request(
  '20000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000011','cancellation',
  current_setting('booking.lesson')::uuid,null,null,'Away')::text,true);
select public.maestro_withdraw_booking_request(current_setting('booking.cancel')::uuid);
reset role;
select is((select status from public.lesson_booking_requests where id=current_setting('booking.cancel')::uuid),
  'withdrawn','student withdrawal is recorded');
select is((select status from public.lessons where id=current_setting('booking.lesson')::uuid),
  'NOTHING','withdrawal preserves original lesson');
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000011',true);
select set_config('booking.cancel',public.maestro_submit_booking_request(
  '20000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000011','cancellation',
  current_setting('booking.lesson')::uuid,null,null,'Away')::text,true);
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
select public.maestro_decide_booking_request(current_setting('booking.cancel')::uuid,true);
reset role;
select is((select status from public.lessons where id=current_setting('booking.lesson')::uuid),
  'CANCELED','approved cancellation updates existing lesson');

select * from finish();
rollback;
