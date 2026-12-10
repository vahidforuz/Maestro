-- Existing weekly student schedules predate lesson series IDs. Resolve their
-- materialized future lessons atomically when a teacher selects "this and future".
create function public.maestro_reschedule_standing_lesson(
  p_lesson_app_id bigint, p_new_date date, p_new_minute integer,
  p_future boolean default false
) returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_teacher uuid := public.maestro_current_teacher_id();
  v_lesson public.lessons%rowtype;
  v_student public.students%rowtype;
  v_series uuid;
begin
  if v_teacher is null then
    raise exception 'Teacher authentication required' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_teacher::text,0));
  select * into v_lesson from public.lessons
    where app_id=p_lesson_app_id and teacher_id=v_teacher for update;
  if v_lesson.id is null then
    raise exception 'Lesson not found or not owned' using errcode='42501';
  end if;
  if p_future and v_lesson.series_id is null then
    select * into v_student from public.students where id=v_lesson.student_id;
    if v_lesson.lesson_date is null or v_lesson.hour is null
        or v_student.course_day is distinct from
          upper(trim(to_char(v_lesson.lesson_date,'DAY')))
        or v_student.course_hour is distinct from v_lesson.hour then
      raise exception 'Lesson is not part of a recurring series' using errcode='22023';
    end if;
    v_series := gen_random_uuid();
    update public.lessons l set series_id=v_series
      where l.teacher_id=v_teacher and l.student_id=v_lesson.student_id
        and l.project_id=v_lesson.project_id and l.series_id is null
        and l.lesson_date>=v_lesson.lesson_date
        and extract(isodow from l.lesson_date)=
          extract(isodow from v_lesson.lesson_date)
        and l.hour=v_lesson.hour;
  end if;
  return public.maestro_reschedule_lesson(
    p_lesson_app_id,p_new_date,p_new_minute,p_future);
end;
$$;
revoke all on function public.maestro_reschedule_standing_lesson(
  bigint,date,integer,boolean) from public,anon,authenticated;
grant execute on function public.maestro_reschedule_standing_lesson(
  bigint,date,integer,boolean) to authenticated;
