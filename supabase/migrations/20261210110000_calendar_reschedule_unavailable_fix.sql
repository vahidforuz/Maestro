-- Reapply the corrected exception predicate to local stacks that ran the
-- first draft of 20261210100000 before the unavailable-slot test was added.
create or replace function public.maestro_reschedule_open_slot(
  p_teacher uuid, p_student uuid, p_day date, p_minute integer,
  p_duration integer, p_zone text
) returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  if p_day is null or p_minute is null or p_duration is null
      or p_minute < 0 or p_minute % 15 <> 0
      or p_duration <= 0 or p_minute + p_duration > 1440
      or not coalesce(public.maestro_valid_wall_slot(
        p_day,p_minute,p_minute+p_duration,p_zone),false)
      or public.maestro_time_block_busy(
        p_teacher,p_day,p_minute,p_minute+p_duration) then
    return false;
  end if;
  if exists (
    select 1 from generate_series(p_minute,p_minute+p_duration-1,15) part(minute)
    where not (
      exists (select 1 from public.teacher_availability_exceptions e
        where e.teacher_id=p_teacher and e.on_date=p_day and e.kind='available'
          and e.start_minute<=part.minute and e.end_minute>=least(part.minute+15,p_minute+p_duration))
      or (exists (select 1 from public.teacher_availability_rules r
        where r.teacher_id=p_teacher and r.weekday=extract(isodow from p_day)
          and r.kind='available' and r.effective_from<=p_day
          and (r.effective_until is null or r.effective_until>=p_day)
          and r.start_minute<=part.minute and r.end_minute>=least(part.minute+15,p_minute+p_duration))
        and not exists (select 1 from public.teacher_availability_rules r
          where r.teacher_id=p_teacher and r.weekday=extract(isodow from p_day)
            and r.kind='unavailable' and r.effective_from<=p_day
            and (r.effective_until is null or r.effective_until>=p_day)
            and r.start_minute<least(part.minute+15,p_minute+p_duration)
            and r.end_minute>part.minute)))
      or exists (select 1 from public.teacher_availability_exceptions e
        where e.teacher_id=p_teacher and e.on_date=p_day and e.kind='unavailable'
          and e.start_minute<least(part.minute+15,p_minute+p_duration)
          and e.end_minute>part.minute)
  ) then return false; end if;
  if exists (select 1 from public.teacher_students ts
    join public.students s on s.id=ts.student_id
    join public.teachers t on t.id=ts.teacher_id
    where ts.teacher_id=p_teacher and ts.active and ts.student_id<>p_student
      and s.course_day=upper(trim(to_char(p_day,'DAY')))
      and s.course_hour is not null
      and extract(hour from s.course_hour)::integer*60+
        extract(minute from s.course_hour)::integer < p_minute+p_duration
      and extract(hour from s.course_hour)::integer*60+
        extract(minute from s.course_hour)::integer+
        coalesce((select l.duration_minutes from public.lessons l
          where l.teacher_id=p_teacher and l.student_id=s.id
            and l.duration_minutes is not null
          order by l.lesson_date desc nulls last limit 1),
          t.default_lesson_duration)>p_minute) then
    return false;
  end if;
  return true;
end;
$$;
