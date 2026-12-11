-- Student requests are separate from lessons until an explicit teacher decision.
create table public.teacher_booking_settings (
  teacher_id uuid primary key references public.teachers(id) on delete cascade,
  enabled boolean not null default false,
  allow_booking boolean not null default true,
  allow_rescheduling boolean not null default true,
  allow_cancellation boolean not null default true,
  booking_notice_hours integer not null default 24 check (booking_notice_hours between 0 and 720),
  rescheduling_notice_hours integer not null default 24 check (rescheduling_notice_hours between 0 and 720),
  cancellation_notice_hours integer not null default 24 check (cancellation_notice_hours between 0 and 720),
  updated_at timestamptz not null default now()
);
alter table public.student_portal_access
  add column self_booking boolean not null default false;

create table public.lesson_booking_requests (
  id uuid primary key default gen_random_uuid(),
  teacher_id uuid not null references public.teachers(id),
  student_id uuid not null references public.students(id),
  lesson_id uuid references public.lessons(id),
  request_type text not null check (request_type in ('booking','rescheduling','cancellation')),
  status text not null default 'pending' check (status in ('pending','approved','rejected','withdrawn','impossible')),
  requested_date date,
  requested_minute integer check (requested_minute between 0 and 1439),
  duration_minutes integer check (duration_minutes in (30,45,60)),
  price numeric(12,2) check (price >= 0),
  message text not null default '' check (length(message) <= 2000),
  submitted_at timestamptz not null default now(),
  decided_at timestamptz,
  student_seen_at timestamptz,
  check ((request_type = 'booking' and lesson_id is null and requested_date is not null and requested_minute is not null)
    or (request_type = 'rescheduling' and lesson_id is not null and requested_date is not null and requested_minute is not null)
    or (request_type = 'cancellation' and lesson_id is not null and requested_date is null and requested_minute is null))
);
create index lesson_booking_requests_teacher on public.lesson_booking_requests(teacher_id,status,submitted_at);
create index lesson_booking_requests_student on public.lesson_booking_requests(student_id,submitted_at desc);
create unique index lesson_booking_requests_one_change on public.lesson_booking_requests(lesson_id)
  where status = 'pending' and lesson_id is not null;
alter table public.teacher_booking_settings enable row level security;
alter table public.lesson_booking_requests enable row level security;
-- No direct table grants: all reads and writes use checked projections and RPCs.
revoke all on public.teacher_booking_settings, public.lesson_booking_requests from public, anon, authenticated;

create function public.maestro_booking_student(p_teacher uuid, p_student uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.student_portal_access a
    join public.teacher_students ts using (teacher_id, student_id)
    where a.teacher_id = p_teacher and a.student_id = p_student
      and a.user_id = auth.uid() and a.enabled and a.self_booking and ts.active)
    and exists(select 1 from public.teacher_booking_settings b
      where b.teacher_id = p_teacher and b.enabled);
$$;
revoke all on function public.maestro_booking_student(uuid,uuid) from public;

create function public.maestro_booking_start(p_teacher uuid, p_day date, p_minute integer)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select (p_day::timestamp + make_interval(mins => p_minute)) at time zone t.timezone
  from public.teachers t where t.id = p_teacher;
$$;
revoke all on function public.maestro_booking_start(uuid,date,integer) from public;

-- Student standing schedules may extend beyond the materialized lesson rows.
create function public.maestro_booking_recurring_busy(p_teacher uuid,p_day date,p_start integer,p_end integer)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.teacher_students ts
    join public.students s on s.id=ts.student_id
    join public.teachers t on t.id=ts.teacher_id
    where ts.teacher_id=p_teacher and ts.active and s.course_day=upper(trim(to_char(p_day,'DAY')))
      and s.course_hour is not null
      and extract(hour from s.course_hour)::integer*60+extract(minute from s.course_hour)::integer < p_end
      and extract(hour from s.course_hour)::integer*60+extract(minute from s.course_hour)::integer+
        coalesce((select l.duration_minutes from public.lessons l where l.teacher_id=p_teacher
          and l.student_id=s.id and l.duration_minutes is not null
          order by l.lesson_date desc nulls last limit 1),t.default_lesson_duration)>p_start);
$$;
revoke all on function public.maestro_booking_recurring_busy(uuid,date,integer,integer) from public;

-- The same weekly rules, exceptions, lesson occupancy and time blocks as Share Availability.
-- This function exposes only free times for an authorized student.
create function public.maestro_booking_slots(p_teacher uuid, p_student uuid, p_week_start date,
  p_lesson uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_teacher public.teachers%rowtype;
  v_hours integer;
  v_duration integer;
  v_price numeric(12,2);
  v_slots jsonb;
begin
  if not public.maestro_booking_student(p_teacher,p_student) then
    raise exception 'Booking access denied' using errcode = '42501';
  end if;
  if p_week_start is null or extract(isodow from p_week_start) <> 1
     or p_week_start < current_date - 7 or p_week_start > current_date + 180 then
    raise exception 'Invalid booking week' using errcode = '22023';
  end if;
  select * into v_teacher from public.teachers where id = p_teacher;
  if p_lesson is null then
    v_duration := v_teacher.default_lesson_duration;
    select coalesce((select l.price from public.lessons l where l.teacher_id=p_teacher
      and l.student_id=p_student and l.status<>'CANCELED'
      order by l.lesson_date desc nulls last,l.created_at desc limit 1),
      s.course_price,v_teacher.default_lesson_price) into v_price
      from public.students s where s.id=p_student;
  else
    select coalesce(l.duration_minutes,v_teacher.default_lesson_duration),l.price
      into v_duration,v_price from public.lessons l
      where l.id=p_lesson and l.teacher_id=p_teacher and l.student_id=p_student
        and l.status='NOTHING';
    if v_duration is null then raise exception 'Lesson is not eligible' using errcode='22023'; end if;
  end if;
  if v_duration not in (30,45,60) then raise exception 'Unsupported lesson duration' using errcode='22023'; end if;
  select booking_notice_hours into v_hours from public.teacher_booking_settings
    where teacher_id = p_teacher and enabled and
      ((p_lesson is null and allow_booking) or (p_lesson is not null and allow_rescheduling));
  if v_hours is null then return jsonb_build_object('slots','[]'::jsonb); end if;
  select coalesce(jsonb_agg(jsonb_build_object('date',d.day,'startMinute',m.minute,
    'durationMinutes',v_duration,'price',v_price,
    'currency',v_teacher.currency) order by d.day,m.minute),'[]'::jsonb)
    into v_slots
  from generate_series(p_week_start,p_week_start+6,interval '1 day') d(day)
  cross join lateral generate_series(0,1440-v_duration,15) m(minute)
  where true
    and public.maestro_booking_start(p_teacher,d.day::date,m.minute) >= now()+make_interval(hours=>v_hours)
    and public.maestro_valid_wall_slot(d.day::date,m.minute,m.minute+v_duration,v_teacher.timezone)
    and not exists(select 1 from generate_series(m.minute,m.minute+v_duration-15,15) part(minute)
      where not (exists(select 1 from public.teacher_availability_exceptions e
          where e.teacher_id=p_teacher and e.kind='available' and e.on_date=d.day::date
            and e.start_minute<=part.minute and e.end_minute>=part.minute+15)
        or (exists(select 1 from public.teacher_availability_rules r
          where r.teacher_id=p_teacher and r.kind='available' and r.weekday=extract(isodow from d.day)
            and r.effective_from<=d.day::date and (r.effective_until is null or r.effective_until>=d.day::date)
            and r.start_minute<=part.minute and r.end_minute>=part.minute+15)
          and not exists(select 1 from public.teacher_availability_rules r
            where r.teacher_id=p_teacher and r.kind='unavailable' and r.weekday=extract(isodow from d.day)
              and r.effective_from<=d.day::date and (r.effective_until is null or r.effective_until>=d.day::date)
              and r.start_minute<part.minute+15 and r.end_minute>part.minute)))
        or exists(select 1 from public.teacher_availability_exceptions e
          where e.teacher_id=p_teacher and e.kind='unavailable' and e.on_date=d.day::date
            and e.start_minute<part.minute+15 and e.end_minute>part.minute))
    and not public.maestro_time_block_busy(p_teacher,d.day::date,m.minute,m.minute+v_duration)
    and not public.maestro_booking_recurring_busy(p_teacher,d.day::date,m.minute,m.minute+v_duration)
    and not exists(select 1 from public.lessons l where l.teacher_id=p_teacher and l.lesson_date=d.day::date
      and l.hour is not null and l.status<>'CANCELED'
      and extract(hour from l.hour)::integer*60+extract(minute from l.hour)::integer < m.minute+v_duration
      and extract(hour from l.hour)::integer*60+extract(minute from l.hour)::integer+
        coalesce(l.duration_minutes,v_teacher.default_lesson_duration)>m.minute)
    and not exists(select 1 from public.lesson_booking_requests r where r.teacher_id=p_teacher
      and r.status='pending' and r.request_type in ('booking','rescheduling')
      and r.requested_date=d.day::date
      and public.maestro_booking_start(p_teacher,r.requested_date,r.requested_minute)>now()
      and r.requested_minute<m.minute+v_duration
      and r.requested_minute+r.duration_minutes>m.minute);
  return jsonb_build_object('slots',v_slots,'timezone',v_teacher.timezone);
end;
$$;
revoke all on function public.maestro_booking_slots(uuid,uuid,date,uuid) from public;
grant execute on function public.maestro_booking_slots(uuid,uuid,date,uuid) to authenticated;

create function public.maestro_booking_cleanup(p_teacher uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.lesson_booking_requests r set status='impossible',decided_at=now()
  where r.teacher_id=p_teacher and r.status='pending' and
    (not exists(select 1 from public.teacher_students ts where ts.teacher_id=r.teacher_id
      and ts.student_id=r.student_id and ts.active)
    or case when r.request_type='booking' then
      public.maestro_booking_start(r.teacher_id,r.requested_date,r.requested_minute)<=now()
    else (exists(select 1 from public.lessons l where l.id=r.lesson_id and
      (l.status='CANCELED' or l.lesson_date is null or l.hour is null or
       public.maestro_booking_start(l.teacher_id,l.lesson_date,
         extract(hour from l.hour)::integer*60+extract(minute from l.hour)::integer)<=now()))
      or (r.request_type='rescheduling' and
        public.maestro_booking_start(r.teacher_id,r.requested_date,r.requested_minute)<=now()))
    end);
end;
$$;
revoke all on function public.maestro_booking_cleanup(uuid) from public;

create function public.maestro_submit_booking_request(p_teacher uuid,p_student uuid,
  p_type text,p_lesson uuid default null,p_day date default null,p_minute integer default null,p_message text default '')
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.teacher_booking_settings%rowtype;
  v_lesson public.lessons%rowtype;
  v_teacher public.teachers%rowtype;
  v_slot jsonb;
  v_id uuid;
  v_duration integer;
  v_price numeric(12,2);
  v_notice integer;
begin
  if not public.maestro_booking_student(p_teacher,p_student) then
    raise exception 'Booking access denied' using errcode='42501'; end if;
  if p_type not in ('booking','rescheduling','cancellation') or length(coalesce(p_message,''))>2000 then
    raise exception 'Invalid request' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_teacher::text,0));
  perform public.maestro_booking_cleanup(p_teacher);
  select * into v_settings from public.teacher_booking_settings where teacher_id=p_teacher;
  select * into v_teacher from public.teachers where id=p_teacher;
  if (p_type='booking' and not v_settings.allow_booking)
    or (p_type='rescheduling' and not v_settings.allow_rescheduling)
    or (p_type='cancellation' and not v_settings.allow_cancellation) then
    raise exception 'This request type is disabled' using errcode='42501'; end if;
  if p_type<>'booking' then
    select * into v_lesson from public.lessons where id=p_lesson and teacher_id=p_teacher
      and student_id=p_student and status='NOTHING' for update;
    if v_lesson.id is null or v_lesson.lesson_date is null or v_lesson.hour is null then
      raise exception 'Lesson is not eligible' using errcode='22023'; end if;
    v_notice := case when p_type='rescheduling' then v_settings.rescheduling_notice_hours
      else v_settings.cancellation_notice_hours end;
    if public.maestro_booking_start(p_teacher,v_lesson.lesson_date,
      extract(hour from v_lesson.hour)::integer*60+extract(minute from v_lesson.hour)::integer)
      < now()+make_interval(hours=>v_notice) then
      raise exception 'Original lesson is inside the request deadline' using errcode='22023'; end if;
  elsif p_lesson is not null then
    raise exception 'Invalid lesson' using errcode='22023';
  end if;
  if p_type in ('booking','rescheduling') then
    if p_minute is null or p_minute%15<>0 or p_day is null then
      raise exception 'Select an available slot' using errcode='22023'; end if;
    select slot.value into v_slot from jsonb_array_elements((
      public.maestro_booking_slots(p_teacher,p_student,
        p_day-(extract(isodow from p_day)::integer-1),p_lesson))->'slots') slot(value)
      where (slot.value->>'date')::date=p_day and (slot.value->>'startMinute')::integer=p_minute;
    if v_slot is null then raise exception 'Slot is unavailable or inside the booking deadline' using errcode='23P01'; end if;
    v_duration := (v_slot->>'durationMinutes')::integer;
    v_price := (v_slot->>'price')::numeric;
    if p_type='rescheduling' and v_lesson.lesson_date=p_day and
      extract(hour from v_lesson.hour)::integer*60+extract(minute from v_lesson.hour)::integer=p_minute then
      raise exception 'Choose a different time' using errcode='22023'; end if;
  else
    if p_day is not null or p_minute is not null then raise exception 'Invalid cancellation' using errcode='22023'; end if;
    v_duration := coalesce(v_lesson.duration_minutes,v_teacher.default_lesson_duration);
    v_price := v_lesson.price;
  end if;
  insert into public.lesson_booking_requests(teacher_id,student_id,lesson_id,request_type,
    requested_date,requested_minute,duration_minutes,price,message)
    values(p_teacher,p_student,p_lesson,p_type,p_day,p_minute,v_duration,v_price,coalesce(p_message,''))
    returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.maestro_submit_booking_request(uuid,uuid,text,uuid,date,integer,text) from public;
grant execute on function public.maestro_submit_booking_request(uuid,uuid,text,uuid,date,integer,text) to authenticated;

-- A teacher-created lesson also respects pending reservations. The shared
-- advisory lock serializes teacher lesson writes and student submissions.
create function public.maestro_guard_booking_reservation()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_start integer; v_duration integer;
begin
  if new.teacher_id is null or new.lesson_date is null or new.hour is null or new.status='CANCELED' then return new; end if;
  perform pg_advisory_xact_lock(hashtextextended(new.teacher_id::text,0));
  v_start := extract(hour from new.hour)::integer*60+extract(minute from new.hour)::integer;
  select default_lesson_duration into v_duration from public.teachers where id=new.teacher_id;
  v_duration := coalesce(new.duration_minutes,v_duration);
  if exists(select 1 from public.lesson_booking_requests r where r.teacher_id=new.teacher_id
    and r.status='pending' and r.request_type in ('booking','rescheduling')
    and r.requested_date=new.lesson_date
    and public.maestro_booking_start(r.teacher_id,r.requested_date,r.requested_minute)>now()
    and r.requested_minute<v_start+v_duration and r.requested_minute+r.duration_minutes>v_start)
  then raise exception 'Time is reserved by a pending student request' using errcode='23P01'; end if;
  return new;
end;
$$;
create trigger maestro_lesson_booking_reservation before insert or update of
  lesson_date,hour,duration_minutes,teacher_id,status on public.lessons
  for each row execute function public.maestro_guard_booking_reservation();
revoke all on function public.maestro_guard_booking_reservation() from public;

create function public.maestro_booking_requests(p_teacher uuid,p_student uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_rows jsonb;
begin
  if p_teacher is null or (p_teacher is distinct from public.maestro_current_teacher_id() and
    (p_student is null or not exists(select 1 from public.student_portal_access a
      join public.teacher_students ts using(teacher_id,student_id)
      where a.teacher_id=p_teacher and a.student_id=p_student and a.user_id=auth.uid()
        and a.enabled and ts.active))) then
    raise exception 'Request access denied' using errcode='42501'; end if;
  perform public.maestro_booking_cleanup(p_teacher);
  select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'teacherId',r.teacher_id,
    'studentId',r.student_id,'studentName',s.name,'type',r.request_type,'status',r.status,
    'lessonId',r.lesson_id,'originalDate',l.lesson_date,'originalHour',l.hour,
    'requestedDate',r.requested_date,'requestedMinute',r.requested_minute,
    'durationMinutes',r.duration_minutes,'price',r.price,'currency',t.currency,
    'message',r.message,'submittedAt',r.submitted_at,'decidedAt',r.decided_at)
    order by r.submitted_at desc),'[]'::jsonb) into v_rows
  from public.lesson_booking_requests r join public.students s on s.id=r.student_id
    join public.teachers t on t.id=r.teacher_id
    left join public.lessons l on l.id=r.lesson_id
  where r.teacher_id=p_teacher and (p_student is null or r.student_id=p_student);
  return v_rows;
end;
$$;
revoke all on function public.maestro_booking_requests(uuid,uuid) from public;
grant execute on function public.maestro_booking_requests(uuid,uuid) to authenticated;

create function public.maestro_decide_booking_request(p_request uuid,p_approve boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare v_request public.lesson_booking_requests%rowtype; v_lesson public.lessons%rowtype;
  v_project uuid; v_teacher public.teachers%rowtype;
begin
  select * into v_request from public.lesson_booking_requests where id=p_request;
  if v_request.id is null or v_request.teacher_id is distinct from public.maestro_current_teacher_id() then
    raise exception 'Request access denied' using errcode='42501'; end if;
  if p_approve is null then raise exception 'Decision is required' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_request.teacher_id::text,0));
  perform public.maestro_booking_cleanup(v_request.teacher_id);
  select * into v_request from public.lesson_booking_requests where id=p_request for update;
  if v_request.status<>'pending' then raise exception 'Request is no longer pending' using errcode='22023'; end if;
  if not p_approve then
    update public.lesson_booking_requests set status='rejected',decided_at=now() where id=p_request;
    return;
  end if;
  select * into v_teacher from public.teachers where id=v_request.teacher_id;
  if v_request.request_type<>'booking' then
    select * into v_lesson from public.lessons where id=v_request.lesson_id
      and teacher_id=v_request.teacher_id and student_id=v_request.student_id for update;
    if v_lesson.id is null or v_lesson.status<>'NOTHING' or v_lesson.lesson_date is null
      or public.maestro_booking_start(v_lesson.teacher_id,v_lesson.lesson_date,
        extract(hour from v_lesson.hour)::integer*60+extract(minute from v_lesson.hour)::integer)<=now() then
      update public.lesson_booking_requests set status='impossible',decided_at=now() where id=p_request;
      return;
    end if;
  elsif public.maestro_booking_start(v_request.teacher_id,v_request.requested_date,v_request.requested_minute)<=now() then
    update public.lesson_booking_requests set status='impossible',decided_at=now() where id=p_request;
    return;
  end if;
  update public.lesson_booking_requests set status='approved',decided_at=now() where id=p_request;
  if v_request.request_type in ('booking','rescheduling') and (
    not public.maestro_valid_wall_slot(v_request.requested_date,v_request.requested_minute,
      v_request.requested_minute+v_request.duration_minutes,v_teacher.timezone)
    or public.maestro_booking_recurring_busy(v_request.teacher_id,v_request.requested_date,
      v_request.requested_minute,v_request.requested_minute+v_request.duration_minutes)
    or public.maestro_time_block_busy(v_request.teacher_id,v_request.requested_date,
      v_request.requested_minute,v_request.requested_minute+v_request.duration_minutes)
    or exists(select 1 from generate_series(v_request.requested_minute,
      v_request.requested_minute+v_request.duration_minutes-15,15) part(minute)
      where not (exists(select 1 from public.teacher_availability_exceptions e
          where e.teacher_id=v_request.teacher_id and e.kind='available'
            and e.on_date=v_request.requested_date and e.start_minute<=part.minute
            and e.end_minute>=part.minute+15)
        or (exists(select 1 from public.teacher_availability_rules r
          where r.teacher_id=v_request.teacher_id and r.kind='available'
            and r.weekday=extract(isodow from v_request.requested_date)
            and r.effective_from<=v_request.requested_date
            and (r.effective_until is null or r.effective_until>=v_request.requested_date)
            and r.start_minute<=part.minute and r.end_minute>=part.minute+15)
          and not exists(select 1 from public.teacher_availability_rules r
            where r.teacher_id=v_request.teacher_id and r.kind='unavailable'
              and r.weekday=extract(isodow from v_request.requested_date)
              and r.effective_from<=v_request.requested_date
              and (r.effective_until is null or r.effective_until>=v_request.requested_date)
              and r.start_minute<part.minute+15 and r.end_minute>part.minute)))
        or exists(select 1 from public.teacher_availability_exceptions e
          where e.teacher_id=v_request.teacher_id and e.kind='unavailable'
            and e.on_date=v_request.requested_date and e.start_minute<part.minute+15
            and e.end_minute>part.minute))
  ) then
    update public.lesson_booking_requests set status='impossible' where id=p_request;
    return;
  end if;
  if v_request.request_type='booking' then
    select p.id into v_project from public.projects p where p.student_id=v_request.student_id
      order by p.sort_order,p.created_at limit 1;
    if v_project is null then raise exception 'Student has no lesson project' using errcode='22023'; end if;
    insert into public.lessons(student_id,project_id,teacher_id,title,day,lesson_date,hour,
      duration_minutes,price,status)
    values(v_request.student_id,v_project,v_request.teacher_id,'Lesson',
      upper(trim(to_char(v_request.requested_date,'DAY'))),v_request.requested_date,
      make_time(v_request.requested_minute/60,v_request.requested_minute%60,0),
      v_request.duration_minutes,v_request.price,'NOTHING');
  elsif v_request.request_type='rescheduling' then
    update public.lessons set lesson_date=v_request.requested_date,
      day=upper(trim(to_char(v_request.requested_date,'DAY'))),
      hour=make_time(v_request.requested_minute/60,v_request.requested_minute%60,0),
      duration_minutes=v_request.duration_minutes,updated_at=now() where id=v_lesson.id;
  else
    update public.lessons set status='CANCELED',updated_at=now() where id=v_lesson.id;
  end if;
end;
$$;
revoke all on function public.maestro_decide_booking_request(uuid,boolean) from public;
grant execute on function public.maestro_decide_booking_request(uuid,boolean) to authenticated;

create function public.maestro_withdraw_booking_request(p_request uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_request public.lesson_booking_requests%rowtype;
begin
  select * into v_request from public.lesson_booking_requests where id=p_request;
  if v_request.id is null or not exists(select 1 from public.student_portal_access a
    join public.teacher_students ts using(teacher_id,student_id)
    where a.teacher_id=v_request.teacher_id and a.student_id=v_request.student_id
      and a.user_id=auth.uid() and a.enabled and ts.active) then
    raise exception 'Request access denied' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_request.teacher_id::text,0));
  update public.lesson_booking_requests set status='withdrawn',decided_at=now()
    where id=p_request and status='pending';
  if not found then raise exception 'Request is no longer pending' using errcode='22023'; end if;
end;
$$;
revoke all on function public.maestro_withdraw_booking_request(uuid) from public;
grant execute on function public.maestro_withdraw_booking_request(uuid) to authenticated;

create function public.maestro_mark_booking_decisions_seen(p_teacher uuid,p_student uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not exists(select 1 from public.student_portal_access a
    join public.teacher_students ts using(teacher_id,student_id)
    where a.teacher_id=p_teacher and a.student_id=p_student and a.user_id=auth.uid()
      and a.enabled and ts.active) then
    raise exception 'Request access denied' using errcode='42501'; end if;
  update public.lesson_booking_requests set student_seen_at=now()
    where teacher_id=p_teacher and student_id=p_student and student_seen_at is null
      and status in ('approved','rejected','impossible');
end;
$$;
revoke all on function public.maestro_mark_booking_decisions_seen(uuid,uuid) from public;
grant execute on function public.maestro_mark_booking_decisions_seen(uuid,uuid) to authenticated;

create function public.maestro_teacher_booking_settings()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_teacher uuid := public.maestro_current_teacher_id(); v_settings public.teacher_booking_settings%rowtype;
begin
  if v_teacher is null then raise exception 'Teacher required' using errcode='42501'; end if;
  insert into public.teacher_booking_settings(teacher_id) values(v_teacher) on conflict do nothing;
  select * into v_settings from public.teacher_booking_settings where teacher_id=v_teacher;
  return to_jsonb(v_settings);
end;
$$;
revoke all on function public.maestro_teacher_booking_settings() from public;
grant execute on function public.maestro_teacher_booking_settings() to authenticated;

create function public.maestro_set_teacher_booking_settings(p_settings jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare v_teacher uuid := public.maestro_current_teacher_id();
begin
  if v_teacher is null then raise exception 'Teacher required' using errcode='42501'; end if;
  insert into public.teacher_booking_settings(teacher_id) values(v_teacher) on conflict do nothing;
  update public.teacher_booking_settings set
    enabled=coalesce((p_settings->>'enabled')::boolean,enabled),
    allow_booking=coalesce((p_settings->>'allowBooking')::boolean,allow_booking),
    allow_rescheduling=coalesce((p_settings->>'allowRescheduling')::boolean,allow_rescheduling),
    allow_cancellation=coalesce((p_settings->>'allowCancellation')::boolean,allow_cancellation),
    booking_notice_hours=coalesce((p_settings->>'bookingNoticeHours')::integer,booking_notice_hours),
    rescheduling_notice_hours=coalesce((p_settings->>'reschedulingNoticeHours')::integer,rescheduling_notice_hours),
    cancellation_notice_hours=coalesce((p_settings->>'cancellationNoticeHours')::integer,cancellation_notice_hours),
    updated_at=now() where teacher_id=v_teacher;
end;
$$;
revoke all on function public.maestro_set_teacher_booking_settings(jsonb) from public;
grant execute on function public.maestro_set_teacher_booking_settings(jsonb) to authenticated;

-- Keep the established student projection and add permission and deadline metadata.
alter function public.maestro_student_portal_data() rename to maestro_student_portal_data_before_booking;
revoke all on function public.maestro_student_portal_data_before_booking() from public,authenticated;
create function public.maestro_student_portal_data()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(portal || jsonb_build_object('booking',
    jsonb_build_object('enabled',coalesce(b.enabled,false) and a.self_booking,
      'allowBooking',coalesce(b.allow_booking,false),
      'allowRescheduling',coalesce(b.allow_rescheduling,false),
      'allowCancellation',coalesce(b.allow_cancellation,false),
      'bookingNoticeHours',coalesce(b.booking_notice_hours,24),
      'reschedulingNoticeHours',coalesce(b.rescheduling_notice_hours,24),
      'cancellationNoticeHours',coalesce(b.cancellation_notice_hours,24),
      'decisionCount',(select count(*) from public.lesson_booking_requests r
        where r.teacher_id=a.teacher_id and r.student_id=a.student_id
          and r.status in ('approved','rejected','impossible') and r.student_seen_at is null)),
    'lessonEligibility', case when a.view_courses then (select coalesce(jsonb_object_agg(l.id::text,
      jsonb_build_object('startAt',public.maestro_booking_start(l.teacher_id,l.lesson_date,
          extract(hour from l.hour)::integer*60+extract(minute from l.hour)::integer),
        'change',coalesce(b.enabled,false) and a.self_booking
        and coalesce(b.allow_rescheduling,false)
        and public.maestro_booking_start(l.teacher_id,l.lesson_date,
          extract(hour from l.hour)::integer*60+extract(minute from l.hour)::integer)
          >= now()+make_interval(hours=>coalesce(b.rescheduling_notice_hours,24)),
        'cancel',coalesce(b.enabled,false) and a.self_booking
        and coalesce(b.allow_cancellation,false)
        and public.maestro_booking_start(l.teacher_id,l.lesson_date,
          extract(hour from l.hour)::integer*60+extract(minute from l.hour)::integer)
          >= now()+make_interval(hours=>coalesce(b.cancellation_notice_hours,24)))),
      '{}'::jsonb) from public.lessons l where l.teacher_id=a.teacher_id
        and l.student_id=a.student_id and l.status='NOTHING'
        and l.lesson_date is not null and l.hour is not null)
      else '{}'::jsonb end
    )
    order by portal->>'teacherName'),'[]'::jsonb)
  from jsonb_array_elements(public.maestro_student_portal_data_before_booking()) rows(portal)
  join public.student_portal_access a on a.teacher_id=(portal->>'teacherId')::uuid
    and a.student_id=(portal->>'studentId')::uuid and a.user_id=auth.uid()
  left join public.teacher_booking_settings b on b.teacher_id=a.teacher_id;
$$;
revoke all on function public.maestro_student_portal_data() from public;
grant execute on function public.maestro_student_portal_data() to authenticated;

-- Existing per-student access RPC already owns permission writes; add the new flag.
create or replace function public.maestro_set_student_access(p_student_app_id bigint,p_settings jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare v_teacher uuid := public.maestro_current_teacher_id(); v_student uuid;
begin
  select id into v_student from public.students where app_id=p_student_app_id;
  if v_teacher is null or v_student is null or not public.is_teacher_for(v_student) then
    raise exception 'Student access denied' using errcode='42501'; end if;
  insert into public.student_portal_access(teacher_id,student_id) values(v_teacher,v_student) on conflict do nothing;
  update public.student_portal_access set
    enabled=coalesce((p_settings->>'enabled')::boolean,enabled),
    view_courses=coalesce((p_settings->>'viewCourses')::boolean,view_courses),
    view_notes=coalesce((p_settings->>'viewNotes')::boolean,view_notes),
    view_reviews=coalesce((p_settings->>'viewReviews')::boolean,view_reviews),
    view_pieces=coalesce((p_settings->>'viewPieces')::boolean,view_pieces),
    view_payments=coalesce((p_settings->>'viewPayments')::boolean,view_payments),
    view_balance=coalesce((p_settings->>'viewBalance')::boolean,view_balance),
    request_changes=coalesce((p_settings->>'requestChanges')::boolean,request_changes),
    self_booking=coalesce((p_settings->>'selfBooking')::boolean,self_booking),updated_at=now()
    where teacher_id=v_teacher and student_id=v_student;
  if p_settings->>'enabled'='false' then
    update public.student_invitations set revoked_at=now() where teacher_id=v_teacher
      and student_id=v_student and accepted_at is null and revoked_at is null;
  end if;
end;
$$;
