-- Correct the applied booking RPC to unpack the slots array from the response.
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
