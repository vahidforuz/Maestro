-- Interactive student booking calendar.
--
-- Builds on the self-booking migrations without changing their rules:
-- * availability, notice and conflicts still come from maestro_booking_slots
--   and maestro_submit_booking_request / maestro_decide_booking_request;
-- * a pending request still reserves its time (unchanged policy);
-- * students still have no table access: the calendar is an anonymized RPC
--   projection, and messages are written only by these RPCs.

-- 1. Request metadata: idempotency key, linked conversation message and an
--    optional teacher reason when a request is declined.
alter table public.lesson_booking_requests
  add column client_key uuid,
  add column message_id uuid references public.messages(id) on delete set null,
  add column decision_reason text
    check (decision_reason is null or char_length(decision_reason) <= 1000);
create unique index lesson_booking_requests_client_key
  on public.lesson_booking_requests(student_id, client_key) where client_key is not null;

-- 2. A 'booking' message kind referencing the request. maestro_send_message
--    keeps rejecting it, so clients cannot forge booking messages.
alter table public.messages drop constraint messages_kind_check;
alter table public.messages add constraint messages_kind_check
  check (kind = any (array['text','audio','file','lesson','piece','booking']));
alter table public.messages drop constraint messages_check;
alter table public.messages add constraint messages_check check (
  (kind = 'text' and length(trim(body)) > 0 and reference_id is null)
  or (kind in ('audio','file') and reference_id is null)
  or (kind in ('lesson','piece') and reference_id is not null)
  or (kind = 'booking' and reference_id is not null and length(trim(body)) > 0));

-- 3. Whether a 15-minute cell lies inside the teacher's working schedule:
--    the same rule/exception expression maestro_booking_slots uses.
create function public.maestro_booking_cell_open(p_teacher uuid, p_day date, p_minute integer)
returns boolean language sql stable security definer set search_path = '' as $$
  select (exists(select 1 from public.teacher_availability_exceptions e
        where e.teacher_id=p_teacher and e.kind='available' and e.on_date=p_day
          and e.start_minute<=p_minute and e.end_minute>=p_minute+15)
      or (exists(select 1 from public.teacher_availability_rules r
          where r.teacher_id=p_teacher and r.kind='available' and r.weekday=extract(isodow from p_day)
            and r.effective_from<=p_day and (r.effective_until is null or r.effective_until>=p_day)
            and r.start_minute<=p_minute and r.end_minute>=p_minute+15)
        and not exists(select 1 from public.teacher_availability_rules r
          where r.teacher_id=p_teacher and r.kind='unavailable' and r.weekday=extract(isodow from p_day)
            and r.effective_from<=p_day and (r.effective_until is null or r.effective_until>=p_day)
            and r.start_minute<p_minute+15 and r.end_minute>p_minute)))
    and not exists(select 1 from public.teacher_availability_exceptions e
      where e.teacher_id=p_teacher and e.kind='unavailable' and e.on_date=p_day
        and e.start_minute<p_minute+15 and e.end_minute>p_minute);
$$;
revoke all on function public.maestro_booking_cell_open(uuid,date,integer) from public, anon, authenticated;

-- 4. Anonymized calendar for an authorized self-booking student.
--    Returns only states per time range: available / busy / unavailable /
--    pending (own request) / confirmed (own lesson). No names, ids, titles,
--    notes, prices of others or block reasons are returned.
create function public.maestro_student_booking_calendar(p_teacher uuid, p_student uuid,
  p_start date, p_days integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_teacher public.teachers%rowtype;
  v_settings public.teacher_booking_settings%rowtype;
  v_instrument text;
  v_week date;
  v_week_slots jsonb;
  v_slots jsonb := '[]'::jsonb;
  v_blocks jsonb;
  v_duration integer;
  v_price numeric(12,2);
  v_end date;
begin
  if not public.maestro_booking_student(p_teacher,p_student) then
    raise exception 'Booking access denied' using errcode = '42501';
  end if;
  if p_start is null or p_days is null or p_days < 1 or p_days > 42
     or p_start < current_date - 42 or p_start > current_date + 190 then
    raise exception 'Invalid calendar range' using errcode = '22023';
  end if;
  v_end := p_start + p_days - 1;
  select * into v_teacher from public.teachers where id = p_teacher;
  select * into v_settings from public.teacher_booking_settings where teacher_id = p_teacher;
  select s.instrument into v_instrument from public.students s where s.id = p_student;

  -- Bookable starts come from the existing slot calculation, week by week,
  -- within the same window maestro_booking_slots accepts.
  for v_week in select generate_series(p_start - (extract(isodow from p_start)::integer - 1),
      v_end, interval '7 days')::date loop
    if v_week >= current_date - 7 and v_week <= current_date + 180 then
      v_week_slots := public.maestro_booking_slots(p_teacher, p_student, v_week, null)->'slots';
      v_slots := v_slots || coalesce((select jsonb_agg(s.value) from jsonb_array_elements(v_week_slots) s(value)
        where (s.value->>'date')::date between p_start and v_end), '[]'::jsonb);
    end if;
  end loop;
  v_duration := coalesce((v_slots->0->>'durationMinutes')::integer, v_teacher.default_lesson_duration);
  v_price := (v_slots->0->>'price')::numeric;

  with slot as (
    select (s.value->>'date')::date as day, (s.value->>'startMinute')::integer as start_minute,
      (s.value->>'durationMinutes')::integer as duration
    from jsonb_array_elements(v_slots) s(value)
  ), cell as (
    select d.day::date as day, m.minute, case
      when exists(select 1 from public.lessons l where l.teacher_id=p_teacher and l.student_id=p_student
          and l.lesson_date=d.day::date and l.hour is not null and l.status<>'CANCELED'
          and extract(hour from l.hour)::integer*60+extract(minute from l.hour)::integer < m.minute+15
          and extract(hour from l.hour)::integer*60+extract(minute from l.hour)::integer
            + coalesce(l.duration_minutes, v_teacher.default_lesson_duration) > m.minute)
        then 'confirmed'
      when exists(select 1 from public.lesson_booking_requests r where r.teacher_id=p_teacher
          and r.student_id=p_student and r.status='pending' and r.request_type in ('booking','rescheduling')
          and r.requested_date=d.day::date and r.requested_minute<m.minute+15
          and r.requested_minute+r.duration_minutes>m.minute)
        then 'pending'
      when exists(select 1 from slot s where s.day=d.day::date and s.start_minute<=m.minute
          and s.start_minute+s.duration>=m.minute+15)
        then 'available'
      when not public.maestro_booking_cell_open(p_teacher, d.day::date, m.minute)
        then 'unavailable'
      when exists(select 1 from public.lessons l where l.teacher_id=p_teacher and l.lesson_date=d.day::date
          and l.hour is not null and l.status<>'CANCELED'
          and extract(hour from l.hour)::integer*60+extract(minute from l.hour)::integer < m.minute+15
          and extract(hour from l.hour)::integer*60+extract(minute from l.hour)::integer
            + coalesce(l.duration_minutes, v_teacher.default_lesson_duration) > m.minute)
        or exists(select 1 from public.lesson_booking_requests r where r.teacher_id=p_teacher
          and r.status='pending' and r.request_type in ('booking','rescheduling')
          and r.requested_date=d.day::date and r.requested_minute<m.minute+15
          and r.requested_minute+r.duration_minutes>m.minute)
        or public.maestro_time_block_busy(p_teacher, d.day::date, m.minute, m.minute+15)
        or public.maestro_booking_recurring_busy(p_teacher, d.day::date, m.minute, m.minute+15)
        then 'busy'
      -- Open but not bookable (inside the notice period, in the past, or too
      -- short for a full lesson).
      else 'unavailable' end as state
    from generate_series(p_start, v_end, interval '1 day') d(day)
    cross join generate_series(0, 1425, 15) m(minute)
  ), grouped as (
    select day, minute, state,
      minute - 15 * row_number() over (partition by day, state order by minute) as run
    from cell
  )
  select coalesce(jsonb_agg(jsonb_build_object('date', day, 'start', start_minute,
      'end', end_minute, 'state', state) order by day, start_minute), '[]'::jsonb)
    into v_blocks
  from (select day, state, min(minute) as start_minute, max(minute) + 15 as end_minute
        from grouped group by day, state, run) runs;

  return jsonb_build_object(
    'teacherName', v_teacher.name,
    'instrument', v_instrument,
    'timezone', v_teacher.timezone,
    'today', (now() at time zone v_teacher.timezone)::date,
    'durationMinutes', v_duration,
    'price', v_price,
    'currency', v_teacher.currency,
    'bookingNoticeHours', coalesce(v_settings.booking_notice_hours, 24),
    'allowBooking', coalesce(v_settings.allow_booking, false),
    'start', p_start,
    'days', p_days,
    'blocks', v_blocks,
    'slots', coalesce((select jsonb_agg(jsonb_build_object('date', (s.value->>'date')::date,
        'startMinute', (s.value->>'startMinute')::integer,
        'endMinute', (s.value->>'startMinute')::integer + (s.value->>'durationMinutes')::integer)
        order by (s.value->>'date')::date, (s.value->>'startMinute')::integer)
      from jsonb_array_elements(v_slots) s(value)), '[]'::jsonb));
end;
$$;
revoke all on function public.maestro_student_booking_calendar(uuid,uuid,date,integer) from public, anon;
grant execute on function public.maestro_student_booking_calendar(uuid,uuid,date,integer) to authenticated;

-- Message text helpers (teacher wall time).
create function public.maestro_booking_message_when(p_day date, p_minute integer, p_duration integer,
  p_timezone text)
returns text language sql immutable set search_path = '' as $$
  select 'Date: ' || to_char(p_day, 'FMDay, FMMonth FMDD, YYYY') || E'\n'
    || 'Time: ' || to_char(make_time(p_minute / 60, p_minute % 60, 0), 'HH24:MI') || '–'
    || to_char(make_time(((p_minute + p_duration) / 60) % 24, (p_minute + p_duration) % 60, 0), 'HH24:MI')
    || ' (' || p_timezone || ')' || E'\n'
    || 'Duration: ' || p_duration || ' minutes';
$$;
revoke all on function public.maestro_booking_message_when(date,integer,integer,text) from public, anon, authenticated;

create function public.maestro_post_booking_message(p_request uuid, p_client uuid, p_body text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_request public.lesson_booking_requests%rowtype; v_conversation uuid; v_message public.messages%rowtype;
begin
  select * into v_request from public.lesson_booking_requests where id = p_request;
  v_conversation := public.maestro_open_conversation(v_request.teacher_id, v_request.student_id);
  insert into public.messages(conversation_id, sender_id, client_id, kind, body, reference_id)
    values (v_conversation, auth.uid(), p_client, 'booking', left(p_body, 4000), p_request)
    on conflict (conversation_id, sender_id, client_id) do nothing returning * into v_message;
  if v_message.id is null then
    select * into v_message from public.messages where conversation_id = v_conversation
      and sender_id = auth.uid() and client_id = p_client;
  end if;
  update public.conversations set last_message_at = greatest(last_message_at, v_message.created_at)
    where id = v_conversation;
  return v_message.id;
end;
$$;
revoke all on function public.maestro_post_booking_message(uuid,uuid,text) from public, anon, authenticated;

-- 5. Student booking request with a conversation message. Reuses
--    maestro_submit_booking_request for every rule (permission, notice,
--    availability, conflicts, reservation). p_client_key makes repeated
--    clicks and network retries return the same request and message.
create function public.maestro_request_lesson_booking(p_teacher uuid, p_student uuid,
  p_day date, p_minute integer, p_message text, p_client_key uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_request public.lesson_booking_requests%rowtype;
  v_teacher public.teachers%rowtype;
  v_id uuid;
  v_message_id uuid;
  v_body text;
begin
  if p_client_key is null then
    raise exception 'Request key is required' using errcode = '22023';
  end if;
  if not public.maestro_booking_student(p_teacher, p_student) then
    raise exception 'Booking access denied' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_teacher::text, 0));
  select * into v_request from public.lesson_booking_requests
    where student_id = p_student and client_key = p_client_key;
  if v_request.id is not null then
    if v_request.teacher_id <> p_teacher or v_request.requested_date is distinct from p_day
       or v_request.requested_minute is distinct from p_minute then
      raise exception 'Request key was already used' using errcode = '22023';
    end if;
    return jsonb_build_object('requestId', v_request.id, 'status', v_request.status,
      'messageId', v_request.message_id, 'duplicate', true);
  end if;
  v_id := public.maestro_submit_booking_request(p_teacher, p_student, 'booking', null,
    p_day, p_minute, coalesce(trim(p_message), ''));
  update public.lesson_booking_requests set client_key = p_client_key where id = v_id
    returning * into v_request;
  select * into v_teacher from public.teachers where id = p_teacher;
  v_body := 'New Lesson Booking Request' || E'\n\n'
    || public.maestro_booking_message_when(v_request.requested_date, v_request.requested_minute,
      v_request.duration_minutes, v_teacher.timezone)
    || case when v_request.message <> '' then E'\n\nStudent message: ' || v_request.message else '' end
    || E'\n\nStatus: Pending teacher approval.';
  v_message_id := public.maestro_post_booking_message(v_id, v_id, v_body);
  update public.lesson_booking_requests set message_id = v_message_id where id = v_id;
  return jsonb_build_object('requestId', v_id, 'status', v_request.status,
    'messageId', v_message_id, 'duplicate', false);
end;
$$;
revoke all on function public.maestro_request_lesson_booking(uuid,uuid,date,integer,text,uuid) from public, anon;
grant execute on function public.maestro_request_lesson_booking(uuid,uuid,date,integer,text,uuid) to authenticated;

-- 6. Teacher decision with an optional reason and a conversation message.
--    maestro_decide_booking_request keeps all revalidation. If the lesson
--    insert conflicts (23P01 overlap), the request becomes 'impossible'
--    instead of creating an overlapping lesson.
create function public.maestro_resolve_booking_request(p_request uuid, p_approve boolean,
  p_reason text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_request public.lesson_booking_requests%rowtype;
  v_teacher public.teachers%rowtype;
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
  v_when text;
  v_body text;
begin
  if p_approve is null then raise exception 'Decision is required' using errcode = '22023'; end if;
  if char_length(coalesce(v_reason, '')) > 1000 then
    raise exception 'Reason is too long' using errcode = '22023';
  end if;
  select * into v_request from public.lesson_booking_requests where id = p_request;
  if v_request.id is null or v_request.teacher_id is distinct from public.maestro_current_teacher_id() then
    raise exception 'Request access denied' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_request.teacher_id::text, 0));
  select * into v_request from public.lesson_booking_requests where id = p_request for update;
  if v_request.status <> 'pending' then
    -- Retried or concurrent decision: report the current state, change nothing.
    return jsonb_build_object('requestId', p_request, 'status', v_request.status, 'duplicate', true);
  end if;
  begin
    perform public.maestro_decide_booking_request(p_request, p_approve);
  exception when exclusion_violation then
    update public.lesson_booking_requests set status = 'impossible', decided_at = now()
      where id = p_request and status = 'pending';
  end;
  update public.lesson_booking_requests
    set decision_reason = case when status = 'rejected' then v_reason else decision_reason end,
      decided_at = coalesce(decided_at, now())
    where id = p_request returning * into v_request;
  if v_request.message_id is not null then
    select * into v_teacher from public.teachers where id = v_request.teacher_id;
    v_when := public.maestro_booking_message_when(v_request.requested_date, v_request.requested_minute,
      v_request.duration_minutes, v_teacher.timezone);
    v_body := case v_request.status
      when 'approved' then 'Lesson Booking Approved' || E'\n\n' || v_when
        || E'\n\nStatus: Confirmed. The lesson is now in your calendar.'
      when 'rejected' then 'Lesson Booking Rejected' || E'\n\n' || v_when
        || coalesce(E'\n\nReason: ' || v_reason, '') || E'\n\nStatus: Rejected.'
      else 'Lesson Booking Could Not Be Confirmed' || E'\n\n' || v_when
        || E'\n\nThis time is no longer available. Please choose another time.'
        || E'\n\nStatus: Not available.' end;
    perform public.maestro_post_booking_message(p_request,
      md5(p_request::text || ':decision')::uuid, v_body);
  end if;
  return jsonb_build_object('requestId', p_request, 'status', v_request.status, 'duplicate', false);
end;
$$;
revoke all on function public.maestro_resolve_booking_request(uuid,boolean,text) from public, anon;
grant execute on function public.maestro_resolve_booking_request(uuid,boolean,text) to authenticated;

-- 7. Same request projection, plus the decline reason and linked message.
create or replace function public.maestro_booking_requests(p_teacher uuid,p_student uuid default null)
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
    'message',r.message,'submittedAt',r.submitted_at,'decidedAt',r.decided_at,
    'decisionReason',r.decision_reason,'messageId',r.message_id,'timezone',t.timezone)
    order by r.submitted_at desc),'[]'::jsonb) into v_rows
  from public.lesson_booking_requests r join public.students s on s.id=r.student_id
    join public.teachers t on t.id=r.teacher_id
    left join public.lessons l on l.id=r.lesson_id
  where r.teacher_id=p_teacher and (p_student is null or r.student_id=p_student);
  return v_rows;
end;
$$;
