-- Teacher calendar moves retain lesson identity and financial relationships.
-- A series_id is assigned only by an explicit recurrence workflow. Existing
-- unlinked lessons remain independent; never guess a series from matching times.
alter table public.lessons
  add column series_id uuid,
  add column start_at timestamptz,
  add column end_at timestamptz;
create index lessons_series_future on public.lessons (teacher_id, series_id, lesson_date)
  where series_id is not null;

-- Existing wall-clock columns remain the source of truth for all old clients.
-- Materialize instants in the teacher's IANA zone for calendar consumers.
create function public.maestro_sync_lesson_instants()
returns trigger language plpgsql set search_path = '' as $$
declare v_zone text; v_duration integer;
begin
  if new.teacher_id is null or new.lesson_date is null or new.hour is null then
    new.start_at := null;
    new.end_at := null;
    return new;
  end if;
  select timezone, default_lesson_duration into v_zone, v_duration
    from public.teachers where id = new.teacher_id;
  v_duration := coalesce(new.duration_minutes, v_duration);
  new.start_at := (new.lesson_date + new.hour) at time zone v_zone;
  new.end_at := new.start_at + make_interval(mins => v_duration);
  return new;
end;
$$;
revoke all on function public.maestro_sync_lesson_instants() from public;
create trigger maestro_sync_lesson_instants
  before insert or update of lesson_date, hour, duration_minutes, teacher_id
  on public.lessons for each row execute function public.maestro_sync_lesson_instants();

update public.lessons l set start_at = (l.lesson_date + l.hour) at time zone t.timezone,
  end_at = ((l.lesson_date + l.hour) at time zone t.timezone) +
    make_interval(mins => coalesce(l.duration_minutes, t.default_lesson_duration))
from public.teachers t where t.id = l.teacher_id
  and l.lesson_date is not null and l.hour is not null;

-- Shared by every candidate in a single or series move. The same weekly and
-- date-exception precedence as the public availability and booking slots.
create function public.maestro_reschedule_open_slot(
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
  -- Standing schedules for other students can occupy an unmaterialized week.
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
revoke all on function public.maestro_reschedule_open_slot(
  uuid,uuid,date,integer,integer,text) from public,anon,authenticated;

create function public.maestro_reschedule_lesson(
  p_lesson_app_id bigint, p_new_date date, p_new_minute integer,
  p_future boolean default false
) returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_teacher public.teachers%rowtype;
  v_selected public.lessons%rowtype;
  v_lesson public.lessons%rowtype;
  v_other public.lessons%rowtype;
  v_ids uuid[];
  v_day_shift integer;
  v_minute_shift integer;
  v_old_minute integer;
  v_target_minute integer;
  v_target_date date;
  v_duration integer;
  v_count integer := 0;
  v_student uuid;
  v_conversation uuid;
  v_parent record;
  v_message text;
  v_pending boolean := false;
begin
  select * into v_teacher from public.teachers
    where id=public.maestro_current_teacher_id() and status='ACTIVE';
  if v_teacher.id is null then
    raise exception 'Teacher authentication required' using errcode='42501';
  end if;
  if p_new_date is null or p_new_minute is null or p_new_minute % 15 <> 0
      or p_new_minute < 0 or p_new_minute >= 1440 or p_future is null then
    raise exception 'Choose a valid 15-minute slot' using errcode='22023';
  end if;
  -- Existing booking and lesson guards use this same teacher lock.
  perform pg_advisory_xact_lock(hashtextextended(v_teacher.id::text,0));
  select * into v_selected from public.lessons
    where app_id=p_lesson_app_id and teacher_id=v_teacher.id for update;
  if v_selected.id is null then
    raise exception 'Lesson not found or not owned' using errcode='42501';
  end if;
  if p_future and v_selected.series_id is null then
    raise exception 'Lesson is not part of a recurring series' using errcode='22023';
  end if;
  if v_selected.lesson_date is null or v_selected.hour is null then
    raise exception 'Lesson has no scheduled time' using errcode='22023';
  end if;
  v_old_minute := extract(hour from v_selected.hour)::integer*60+
    extract(minute from v_selected.hour)::integer;
  v_day_shift := p_new_date-v_selected.lesson_date;
  v_minute_shift := p_new_minute-v_old_minute;
  if v_day_shift=0 and v_minute_shift=0 then return 0; end if;
  select array_agg(l.id order by l.lesson_date,l.hour,l.id)
    into v_ids from public.lessons l
    where l.teacher_id=v_teacher.id and
      (l.id=v_selected.id or (p_future and l.series_id=v_selected.series_id
        and l.student_id=v_selected.student_id and l.project_id=v_selected.project_id
        and (l.lesson_date,l.hour,l.id)>
          (v_selected.lesson_date,v_selected.hour,v_selected.id)));
  if cardinality(v_ids)>500 then
    raise exception 'Move at most 500 recurring lessons' using errcode='22023';
  end if;
  -- Validate the complete set before the first write. Every exception aborts
  -- the transaction, including a newly conflicting concurrent booking.
  for v_lesson in select * from public.lessons where id=any(v_ids)
      order by lesson_date,hour,id for update loop
    if v_lesson.status<>'NOTHING' or v_lesson.lesson_date is null
        or v_lesson.hour is null or v_lesson.start_at<=now()
        or exists(select 1 from public.invoice_lesson_claims c
          where c.lesson_id=v_lesson.id) then
      raise exception 'Lesson is completed or financially finalized'
        using errcode='22023';
    end if;
    v_duration := coalesce(v_lesson.duration_minutes,v_teacher.default_lesson_duration);
    v_target_date := v_lesson.lesson_date+v_day_shift;
    v_target_minute := extract(hour from v_lesson.hour)::integer*60+
      extract(minute from v_lesson.hour)::integer+v_minute_shift;
    if not public.maestro_reschedule_open_slot(v_teacher.id,v_lesson.student_id,
        v_target_date,v_target_minute,v_duration,v_teacher.timezone)
        or (v_target_date::timestamp+make_interval(mins=>v_target_minute))
          at time zone v_teacher.timezone<=now() then
      raise exception 'Destination is unavailable or invalid' using errcode='22023';
    end if;
    if exists (select 1 from public.lessons other
      where other.teacher_id=v_teacher.id and other.lesson_date=v_target_date
        and other.id<>all(v_ids) and other.status<>'CANCELED'
        and other.hour is not null
        and extract(hour from other.hour)::integer*60+
          extract(minute from other.hour)::integer<v_target_minute+v_duration
        and extract(hour from other.hour)::integer*60+
          extract(minute from other.hour)::integer+
          coalesce(other.duration_minutes,v_teacher.default_lesson_duration)>v_target_minute) then
      raise exception 'Lesson overlaps another scheduled lesson' using errcode='23P01';
    end if;
    -- Booking requests are installed by the optional student booking feature.
    if to_regclass('public.lesson_booking_requests') is not null then
      execute $query$select exists(select 1 from public.lesson_booking_requests r
        where r.teacher_id=$1 and r.status='pending'
          and r.request_type in ('booking','rescheduling')
          and r.requested_date=$2
          and r.requested_minute<$3+$4
          and r.requested_minute+r.duration_minutes>$3)$query$
        into v_pending using v_teacher.id,v_target_date,v_target_minute,v_duration;
      if v_pending then
        raise exception 'Destination has a pending booking request' using errcode='23P01';
      end if;
    end if;
    v_count := v_count+1;
  end loop;
  -- Process in the shift direction so the existing per-row overlap trigger
  -- never sees a later series member at its old position.
  for v_lesson in select * from public.lessons where id=any(v_ids)
      order by case when v_day_shift>0 then lesson_date end desc,
        case when v_day_shift<=0 then lesson_date end asc,
        case when v_minute_shift>0 then hour end desc,
        case when v_minute_shift<=0 then hour end asc loop
    v_target_date := v_lesson.lesson_date+v_day_shift;
    v_target_minute := extract(hour from v_lesson.hour)::integer*60+
      extract(minute from v_lesson.hour)::integer+v_minute_shift;
    update public.lessons set lesson_date=v_target_date,
      hour=make_time(v_target_minute/60,v_target_minute%60,0),
      day=upper(trim(to_char(v_target_date,'DAY'))), updated_at=now()
      where id=v_lesson.id;
    update public.lesson_notes n set review_date=
      case when n.target_lesson_id=v_lesson.id then v_target_date
        else v_target_date+n.review_weeks*7 end, updated_at=now()
      where (n.target_lesson_id=v_lesson.id or n.lesson_id=v_lesson.id)
        and n.review_status='PENDING'
        and (n.target_lesson_id is not null or n.review_weeks is not null);
  end loop;
  -- A standing student schedule follows an explicitly linked future series.
  if p_future then
    update public.students s set course_day=upper(trim(to_char(p_new_date,'DAY'))),
      course_hour=make_time(p_new_minute/60,p_new_minute%60,0),updated_at=now()
      where s.id=v_selected.student_id
        and s.course_day=upper(trim(to_char(v_selected.lesson_date,'DAY')))
        and s.course_hour=v_selected.hour;
  end if;
  -- The existing messaging trigger fans each text message out to the current
  -- student or parent recipients through message_notification_outbox.
  v_message := case when p_future then 'Your lesson schedule has changed from '
    else 'Your lesson has moved from ' end ||
    to_char(v_selected.lesson_date,'YYYY-MM-DD')||' '||
    to_char(v_selected.hour,'HH24:MI')||' to '||
    to_char(p_new_date,'YYYY-MM-DD')||' '||
    to_char(make_time(p_new_minute/60,p_new_minute%60,0),'HH24:MI')||
    ' ('||v_teacher.timezone||').';
  if exists(select 1 from public.student_portal_access a
    where a.teacher_id=v_teacher.id and a.student_id=v_selected.student_id
      and a.enabled and a.user_id is not null) then
    v_conversation := public.maestro_open_conversation(v_teacher.id,v_selected.student_id);
    insert into public.messages(conversation_id,sender_id,client_id,kind,body)
      values(v_conversation,auth.uid(),gen_random_uuid(),'text',v_message);
  end if;
  for v_parent in select a.parent_user_id from public.parent_access a
    where a.teacher_id=v_teacher.id and a.student_id=v_selected.student_id
      and a.active loop
    v_conversation := public.maestro_open_parent_conversation(
      (select app_id from public.students where id=v_selected.student_id),
      array[v_parent.parent_user_id],false);
    insert into public.messages(conversation_id,sender_id,client_id,kind,body)
      values(v_conversation,auth.uid(),gen_random_uuid(),'text',v_message);
  end loop;
  return v_count;
end;
$$;
revoke all on function public.maestro_reschedule_lesson(bigint,date,integer,boolean)
  from public,anon,authenticated;
grant execute on function public.maestro_reschedule_lesson(bigint,date,integer,boolean)
  to authenticated;
