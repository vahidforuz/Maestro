-- Permission writes and student submissions use the same teacher transaction
-- lock. A submission rechecks access after acquiring it, so a committed
-- revocation wins over requests that were waiting for the lock.
alter function public.maestro_booking_student(uuid,uuid) volatile;
alter function public.maestro_booking_slots(uuid,uuid,date,uuid) volatile;

create function public.maestro_lock_booking_permission_change()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and (
    to_jsonb(old)->>'enabled' is distinct from to_jsonb(new)->>'enabled'
    or to_jsonb(old)->>'self_booking' is distinct from to_jsonb(new)->>'self_booking'
    or to_jsonb(old)->>'allow_booking' is distinct from to_jsonb(new)->>'allow_booking'
    or to_jsonb(old)->>'allow_rescheduling' is distinct from to_jsonb(new)->>'allow_rescheduling'
    or to_jsonb(old)->>'allow_cancellation' is distinct from to_jsonb(new)->>'allow_cancellation'
    or to_jsonb(old)->>'booking_notice_hours' is distinct from to_jsonb(new)->>'booking_notice_hours'
    or to_jsonb(old)->>'rescheduling_notice_hours' is distinct from to_jsonb(new)->>'rescheduling_notice_hours'
    or to_jsonb(old)->>'cancellation_notice_hours' is distinct from to_jsonb(new)->>'cancellation_notice_hours'
  ) then
    perform pg_advisory_xact_lock(hashtextextended(new.teacher_id::text,0));
  end if;
  return new;
end;
$$;
revoke all on function public.maestro_lock_booking_permission_change() from public;

create trigger maestro_teacher_booking_permission_lock before update
  on public.teacher_booking_settings for each row
  execute function public.maestro_lock_booking_permission_change();
create trigger maestro_student_booking_permission_lock before update
  on public.student_portal_access for each row
  execute function public.maestro_lock_booking_permission_change();

-- Student submissions take the same lock as permission writes. The function
-- below is carried forward from the booking migration with an access check
-- immediately after lock acquisition.
create or replace function public.maestro_submit_booking_request(p_teacher uuid,p_student uuid,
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
  if not public.maestro_booking_student(p_teacher,p_student) then
    raise exception 'Booking access denied' using errcode='42501'; end if;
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
