begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

-- All fixtures and moves roll back together. Use distant future dates so
-- tests remain independent of the seeded October 2026 lessons.
insert into public.teacher_availability_exceptions
  (teacher_id,on_date,start_minute,end_minute,kind)
select t.id,d.day,480,1200,'available'
from public.teachers t cross join (values
  ('2030-01-07'::date),('2030-01-08'::date),
  ('2030-01-14'::date),('2030-01-15'::date)) d(day)
where t.user_id='10000000-0000-0000-0000-000000000001';
insert into public.teacher_availability_exceptions
  (teacher_id,on_date,start_minute,end_minute,kind)
select id,'2030-01-09',0,1440,'unavailable' from public.teachers
where user_id='10000000-0000-0000-0000-000000000001';

insert into public.lessons
  (app_id,teacher_id,student_id,project_id,title,day,lesson_date,hour,
    duration_minutes,price,status,series_id)
select 99000101,t.id,s.id,p.id,'Move A','MONDAY','2030-01-07','13:00',
  60,20,'NOTHING','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
from public.teachers t join public.students s on s.app_id=11
join public.projects p on p.student_id=s.id and p.app_id=101
where t.user_id='10000000-0000-0000-0000-000000000001';
insert into public.lessons
  (app_id,teacher_id,student_id,project_id,title,day,lesson_date,hour,
    duration_minutes,price,status,series_id)
select 99000102,t.id,s.id,p.id,'Move B','MONDAY','2030-01-14','13:00',
  60,20,'NOTHING','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
from public.teachers t join public.students s on s.app_id=11
join public.projects p on p.student_id=s.id and p.app_id=101
where t.user_id='10000000-0000-0000-0000-000000000001';
insert into public.lessons
  (app_id,teacher_id,student_id,project_id,title,day,lesson_date,hour,
    duration_minutes,price,status)
select 99000103,t.id,s.id,p.id,'Other lesson','TUESDAY','2030-01-08','14:00',
  60,20,'NOTHING'
from public.teachers t join public.students s on s.app_id=12
join public.projects p on p.student_id=s.id and p.app_id=102
where t.user_id='10000000-0000-0000-0000-000000000001';
insert into public.lessons
  (app_id,teacher_id,student_id,project_id,title,day,lesson_date,hour,
    duration_minutes,price,status)
select 99000104,t.id,s.id,p.id,'Completed','MONDAY','2030-01-07','17:00',
  60,20,'PRESENT'
from public.teachers t join public.students s on s.app_id=11
join public.projects p on p.student_id=s.id and p.app_id=101
where t.user_id='10000000-0000-0000-0000-000000000001';

select set_config('reschedule.id',
  (select id::text from public.lessons where app_id=99000101),true);
select set_config('reschedule.balance',
  (select public.maestro_teacher_student_balance(t.id,s.id)::text
    from public.teachers t cross join public.students s
    where t.user_id='10000000-0000-0000-0000-000000000001'
      and s.app_id=11),true);
select set_config('reschedule.payments',
  (select count(*)::text from public.payments),true);
select set_config('reschedule.notes',
  (select count(*)::text from public.lesson_notes),true);

set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);
select ok(not has_table_privilege('authenticated','public.lessons','UPDATE'),
  'students and parents have no direct lesson update grant');
select is(public.maestro_reschedule_lesson(99000101,'2030-01-07',840,false),1,
  'teacher moves one lesson on the same day');
select is((select hour from public.lessons where app_id=99000101),
  '14:00'::time,'same-day move persists the start time');
select is((select extract(epoch from end_at-start_at)::integer
  from public.lessons where app_id=99000101),3600,
  'lesson keeps its original duration and UTC instant span');
select is(public.maestro_reschedule_lesson(99000101,'2030-01-08',900,false),1,
  'teacher moves an existing lesson to another day');
select is((select lesson_date from public.lessons where app_id=99000101),
  '2030-01-08'::date,'cross-day move persists the new date');
select is((select id::text from public.lessons where app_id=99000101),
  current_setting('reschedule.id'),'lesson identity is preserved');
select throws_ok(
  $$select public.maestro_reschedule_lesson(99000101,'2030-01-08',870,false)$$,
  '23P01','Lesson overlaps another scheduled lesson',
  'overlapping destination is rejected');
select throws_ok(
  $$select public.maestro_reschedule_lesson(99000101,'2030-01-09',780,false)$$,
  '22023','Destination is unavailable or invalid',
  'date-specific unavailable time is rejected');
select throws_ok(
  $$select public.maestro_reschedule_lesson(99000101,'2030-01-08',901,false)$$,
  '22023','Choose a valid 15-minute slot',
  'destination must snap to a quarter hour');
select throws_ok(
  $$select public.maestro_reschedule_lesson(99000104,'2030-01-08',1080,false)$$,
  '22023','Lesson is completed or financially finalized',
  'completed lesson is protected');
select is(public.maestro_reschedule_lesson(99000101,'2030-01-08',960,true),2,
  'recurring choice validates and moves both future occurrences');
select is((select hour from public.lessons where app_id=99000102),
  '14:00'::time,'future occurrence follows the wall-clock time shift');
select is((select count(*)::integer from public.lessons
  where app_id in (99000101,99000102)),2,
  'recurring move creates no duplicate lessons');
reset role;
select is((select public.maestro_teacher_student_balance(t.id,s.id)::text
  from public.teachers t cross join public.students s
  where t.user_id='10000000-0000-0000-0000-000000000001'
    and s.app_id=11),current_setting('reschedule.balance'),
  'student balance is unchanged');
select is((select count(*)::text from public.payments),
  current_setting('reschedule.payments'),'no duplicate payments are created');
select is((select count(*)::text from public.lesson_notes),
  current_setting('reschedule.notes'),'lesson notes are retained');
select ok(exists(select 1 from public.messages m
  join public.message_notification_outbox outbox on outbox.message_id=m.id
  where m.body like 'Your lesson%' and
    outbox.recipient_user_id='10000000-0000-0000-0000-000000000011'),
  'existing message outbox notifies the affected student');
select ok(exists(select 1 from public.messages m
  join public.message_notification_outbox outbox on outbox.message_id=m.id
  where m.body like 'Your lesson%' and
    outbox.recipient_user_id='10000000-0000-0000-0000-000000000021'),
  'existing message outbox notifies an authorized parent');

-- A standing weekly schedule can be linked during its first future move.
insert into public.lessons
  (app_id,teacher_id,student_id,project_id,title,day,lesson_date,hour,
    duration_minutes,price,status)
select 99000106,t.id,s.id,p.id,'Standing A','MONDAY','2030-01-07','16:00',
  60,20,'NOTHING'
from public.teachers t join public.students s on s.app_id=11
join public.projects p on p.student_id=s.id and p.app_id=101
where t.user_id='10000000-0000-0000-0000-000000000001';
insert into public.lessons
  (app_id,teacher_id,student_id,project_id,title,day,lesson_date,hour,
    duration_minutes,price,status)
select 99000107,t.id,s.id,p.id,'Standing B','MONDAY','2030-01-14','16:00',
  60,20,'NOTHING'
from public.teachers t join public.students s on s.app_id=11
join public.projects p on p.student_id=s.id and p.app_id=101
where t.user_id='10000000-0000-0000-0000-000000000001';
set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);
select is(public.maestro_reschedule_standing_lesson(
  99000106,'2030-01-08',720,true),2,
  'standing schedule moves this and future materialized lessons');
reset role;
select ok((select a.series_id=b.series_id and a.series_id is not null
  from public.lessons a cross join public.lessons b
  where a.app_id=99000106 and b.app_id=99000107),
  'standing occurrences receive one stable series ID');
select is((select course_day from public.students where app_id=11),
  'TUESDAY','unmaterialized standing schedule follows the series move');

insert into public.lessons
  (app_id,teacher_id,student_id,project_id,title,day,lesson_date,hour,
    duration_minutes,price,status)
select 99000108,t.id,s.id,p.id,'Draft invoiced','MONDAY','2030-01-07','19:00',
  60,20,'NOTHING'
from public.teachers t join public.students s on s.app_id=11
join public.projects p on p.student_id=s.id and p.app_id=101
where t.user_id='10000000-0000-0000-0000-000000000001';
with draft as (
  insert into public.invoices(teacher_id,student_id,source,
    period_start,period_end,currency)
  select t.id,s.id,'manual','2030-01-01','2030-01-31','CAD'
    from public.teachers t cross join public.students s
    where t.user_id='10000000-0000-0000-0000-000000000001'
      and s.app_id=11 returning id
)
insert into public.invoice_items(invoice_id,lesson_id,kind,description,
  service_date,duration_minutes,unit_cents)
select draft.id,l.id,'lesson','Draft invoiced','2030-01-07',60,2000
from draft cross join public.lessons l where l.app_id=99000108;
set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);
select throws_ok(
  $$select public.maestro_reschedule_standing_lesson(99000108,'2030-01-08',1140,false)$$,
  '22023','Remove or void the invoice before moving this lesson',
  'a draft invoice cannot retain a stale service date after rescheduling');
reset role;

insert into public.teacher_availability_exceptions
  (teacher_id,on_date,start_minute,end_minute,kind)
select id,'2030-01-21',0,1440,'unavailable' from public.teachers
where user_id='10000000-0000-0000-0000-000000000001';
insert into public.lessons
  (app_id,teacher_id,student_id,project_id,title,day,lesson_date,hour,
    duration_minutes,price,status,series_id)
select 99000105,t.id,s.id,p.id,'Move C','MONDAY','2030-01-21','13:00',
  60,20,'NOTHING','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
from public.teachers t join public.students s on s.app_id=11
join public.projects p on p.student_id=s.id and p.app_id=101
where t.user_id='10000000-0000-0000-0000-000000000001';

set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);
select throws_ok(
  $$select public.maestro_reschedule_lesson(99000101,'2030-01-08',900,true)$$,
  '22023','Destination is unavailable or invalid',
  'one unavailable future occurrence rejects the entire recurring move');
select is((select hour from public.lessons where app_id=99000101),
  '16:00'::time,'selected occurrence remains unchanged after series rejection');
select is((select hour from public.lessons where app_id=99000102),
  '14:00'::time,'earlier future occurrence remains unchanged after rejection');
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000002',true);
select throws_ok(
  $$select public.maestro_reschedule_lesson(99000101,'2030-01-08',990,false)$$,
  '42501','Lesson not found or not owned',
  'another teacher cannot move the lesson');
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000011',true);
select throws_ok(
  $$select public.maestro_reschedule_lesson(99000101,'2030-01-08',990,false)$$,
  '42501','Teacher authentication required',
  'student cannot invoke teacher rescheduling');
select ok(exists(select 1 from jsonb_array_elements(
  public.maestro_student_portal_data()) portal,
  jsonb_array_elements(portal->'courses') course
  where course->>'appId'='99000101' and course->>'date'='2030-01-08'
    and course->>'hour' like '16:00%'),
  'student calendar projection reflects the new time');
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000021',true);
select throws_ok(
  $$select public.maestro_reschedule_lesson(99000101,'2030-01-08',990,false)$$,
  '42501','Teacher authentication required',
  'parent cannot invoke teacher rescheduling');
select ok(exists(select 1 from jsonb_array_elements(
  public.maestro_parent_portal_data()) portal,
  jsonb_array_elements(portal->'fees') fee
  where portal->>'studentName' is not null
    and fee->>'title'='Move A' and fee->>'date'='2030-01-08'),
  'authorized parent projection reflects the moved lesson');

select * from finish();
rollback;
