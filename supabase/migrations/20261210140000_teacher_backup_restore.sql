-- Teacher backups use an explicit table allowlist. The functions run with the
-- caller's JWT, derive the teacher from auth.uid(), and never accept a teacher
-- selector from the client. Token hashes, auth rows and notification queues are
-- deliberately absent.
create schema if not exists maestro_backup;
revoke all on schema maestro_backup from public, anon, authenticated;
alter table public.teachers add column if not exists last_backup_at timestamptz;

create function maestro_backup.student_allowed(p_teacher uuid,p_student uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.teacher_students ts
    where ts.teacher_id=p_teacher and ts.student_id=p_student and ts.active);
$$;
revoke all on function maestro_backup.student_allowed(uuid,uuid)
  from public,anon,authenticated;

create table maestro_backup.tables (
  table_name text primary key,
  ordinal integer not null unique,
  scope_sql text not null,
  key_columns text[] not null,
  restorable boolean not null default true,
  financial boolean not null default false
);
revoke all on maestro_backup.tables from public, anon, authenticated;

insert into maestro_backup.tables
  (table_name, ordinal, scope_sql, key_columns, restorable, financial) values
  ('teachers', 0, 't.id = $1', array['id'], false, false),
  ('profiles', 1, 'exists(select 1 from public.teachers x where x.id=$1 and x.user_id=t.id)', array['id'], false, false),
  ('students', 10, 'maestro_backup.student_allowed($1,t.id)', array['id'], true, false),
  ('teacher_students', 20, 't.teacher_id=$1 and t.active', array['teacher_id','student_id'], true, false),
  ('projects', 30, 'maestro_backup.student_allowed($1,t.student_id)', array['id'], true, false),
  ('lessons', 40, 't.teacher_id=$1 and maestro_backup.student_allowed($1,t.student_id)', array['id'], true, false),
  ('pieces', 50, 'maestro_backup.student_allowed($1,t.student_id)', array['id'], true, false),
  ('lesson_notes', 60, 't.teacher_id=$1 and maestro_backup.student_allowed($1,t.student_id)', array['id'], true, false),
  ('payments', 70, 't.teacher_id=$1 and maestro_backup.student_allowed($1,t.student_id)', array['id'], true, true),
  ('teacher_piece_progress', 80, 't.teacher_id=$1 and exists(select 1 from public.pieces p where p.id=t.piece_id and maestro_backup.student_allowed($1,p.student_id))', array['teacher_id','piece_id'], true, false),
  ('teacher_availability_rules', 90, 't.teacher_id=$1', array['id'], true, false),
  ('teacher_availability_exceptions', 100, 't.teacher_id=$1', array['id'], true, false),
  ('teacher_time_blocks', 110, 't.teacher_id=$1', array['id'], true, false),
  ('teacher_time_block_exceptions', 120, 't.teacher_id=$1', array['block_id','occurrence_date'], true, false),
  ('teacher_booking_settings', 130, 't.teacher_id=$1', array['teacher_id'], true, false),
  ('lesson_booking_requests', 140, 't.teacher_id=$1 and maestro_backup.student_allowed($1,t.student_id)', array['id'], false, false),
  ('invoice_settings', 150, 't.teacher_id=$1', array['teacher_id'], true, false),
  ('invoices', 160, 't.teacher_id=$1 and maestro_backup.student_allowed($1,t.student_id)', array['id'], true, true),
  ('invoice_items', 170, 'exists(select 1 from public.invoices x where x.id=t.invoice_id and x.teacher_id=$1 and maestro_backup.student_allowed($1,x.student_id))', array['id'], true, true),
  ('invoice_lesson_claims', 180, 'exists(select 1 from public.invoices x where x.id=t.invoice_id and x.teacher_id=$1 and maestro_backup.student_allowed($1,x.student_id))', array['lesson_id'], true, true),
  ('invoice_payment_allocations', 190, 'exists(select 1 from public.invoices x where x.id=t.invoice_id and x.teacher_id=$1 and maestro_backup.student_allowed($1,x.student_id))', array['id'], true, true),
  ('invoice_events', 200, 't.teacher_id=$1', array['id'], false, false),
  ('invoice_delivery_logs', 210, 'exists(select 1 from public.invoices x where x.id=t.invoice_id and x.teacher_id=$1 and maestro_backup.student_allowed($1,x.student_id))', array['id'], false, false),
  ('conversations', 220, 't.teacher_id=$1 and public.maestro_can_message(t.id)', array['id'], true, false),
  ('conversation_parents', 225, 'exists(select 1 from public.conversations x where x.id=t.conversation_id and x.teacher_id=$1 and public.maestro_can_message(x.id))', array['conversation_id','parent_user_id'], true, false),
  ('messages', 230, 'exists(select 1 from public.conversations x where x.id=t.conversation_id and x.teacher_id=$1 and public.maestro_can_message(x.id))', array['id'], true, false),
  ('conversation_reads', 235, 'exists(select 1 from public.conversations x where x.id=t.conversation_id and x.teacher_id=$1 and public.maestro_can_message(x.id))', array['conversation_id','user_id'], false, false),
  ('message_attachments', 240, 'exists(select 1 from public.conversations x where x.id=t.conversation_id and x.teacher_id=$1 and public.maestro_can_message(x.id))', array['id'], false, false),
  ('parent_access', 250, 't.teacher_id=$1 and maestro_backup.student_allowed($1,t.student_id)', array['teacher_id','student_id','parent_user_id'], false, false),
  ('student_portal_access', 260, 't.teacher_id=$1 and maestro_backup.student_allowed($1,t.student_id)', array['teacher_id','student_id'], false, false),
  ('message_notification_preferences', 265, 'exists(select 1 from public.teachers x where x.id=$1 and x.user_id=t.user_id)', array['user_id'], true, false),
  ('practice_video_settings', 270, 't.teacher_id=$1', array['teacher_id'], true, false),
  ('practice_video_submissions', 280, 't.teacher_id=$1 and maestro_backup.student_allowed($1,t.student_id)', array['id'], false, false),
  ('practice_video_reviews', 290, 't.teacher_id=$1 and exists(select 1 from public.practice_video_submissions s where s.id=t.submission_id and maestro_backup.student_allowed($1,s.student_id))', array['id'], false, false),
  ('practice_video_charges', 300, 't.teacher_id=$1 and maestro_backup.student_allowed($1,t.student_id)', array['id'], false, true);

create function public.maestro_backup_snapshot()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_teacher uuid := public.maestro_current_teacher_id();
  v_data jsonb := '{}'::jsonb;
  v_rows jsonb;
  v_table record;
begin
  if v_teacher is null or not exists (
    select 1 from public.teachers t join public.profiles p on p.id=t.user_id
    where t.id=v_teacher and t.user_id=auth.uid() and p.role='teacher'
  ) then
    raise exception 'Teacher access required' using errcode='42501';
  end if;
  for v_table in select * from maestro_backup.tables order by ordinal loop
    execute format('select coalesce(jsonb_agg(to_jsonb(t)),''[]''::jsonb) from public.%I t where %s',
      v_table.table_name, v_table.scope_sql)
      into v_rows using v_teacher;
    -- Keep only references to auth accounts. Auth state and access grants are
    -- never used to create accounts or grant access during a restore.
    v_data := v_data || jsonb_build_object(v_table.table_name, v_rows);
  end loop;
  if octet_length(v_data::text)>16777216 then
    raise exception 'Backup exceeds the 16 MB data limit' using errcode='22023';
  end if;
  if exists(select 1 from public.invoices i where i.teacher_id=v_teacher
    and (i.subtotal_cents>9007199254740991 or i.discount_cents>9007199254740991
      or i.tax_cents>9007199254740991 or i.total_cents>9007199254740991
      or i.paid_cents>9007199254740991)) then
    raise exception 'Financial value exceeds portable JSON integer precision'
      using errcode='22023';
  end if;
  if exists(select 1 from public.invoice_items item
    join public.invoices i on i.id=item.invoice_id
    where i.teacher_id=v_teacher and
      (item.unit_cents>9007199254740991
        or item.amount_cents>9007199254740991))
    or exists(select 1 from public.invoice_payment_allocations a
      join public.invoices i on i.id=a.invoice_id
      where i.teacher_id=v_teacher and a.amount_cents>9007199254740991)
    or exists(select 1 from public.invoice_settings s
      where s.teacher_id=v_teacher and s.next_number>9007199254740991) then
    raise exception 'Financial value exceeds portable JSON integer precision'
      using errcode='22023';
  end if;
  return jsonb_build_object('version', 1, 'schemaVersion', '20261210140000',
    'ownerTeacherId', v_teacher, 'createdAt', now(), 'tables', v_data);
end;
$$;
revoke all on function public.maestro_backup_snapshot() from public, anon;
grant execute on function public.maestro_backup_snapshot() to authenticated;

create function public.maestro_backup_mark_created()
returns timestamptz language plpgsql security definer set search_path = '' as $$
declare v_teacher uuid := public.maestro_current_teacher_id(); v_created timestamptz;
begin
  if v_teacher is null or not exists(select 1 from public.profiles p
    where p.id=auth.uid() and p.role='teacher') then
    raise exception 'Teacher access required' using errcode='42501';
  end if;
  update public.teachers set last_backup_at=now() where id=v_teacher and user_id=auth.uid()
    returning last_backup_at into v_created;
  return v_created;
end;
$$;
revoke all on function public.maestro_backup_mark_created() from public, anon;
grant execute on function public.maestro_backup_mark_created() to authenticated;

-- Preview and import share the same ownership and structural validation. A
-- failed import raises inside one PostgREST transaction and rolls back every
-- inserted row. No caller-supplied table or SQL identifier is interpolated.
create function public.maestro_backup_validate(p_backup jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_teacher uuid := public.maestro_current_teacher_id();
  v_table record;
  v_rows jsonb;
  v_count integer;
  v_conflicts integer := 0;
  v_other integer := 0;
  v_total integer := 0;
  v_key_match text;
  v_key_json text;
  v_key_missing text;
  v_bad integer;
  v_duplicates integer := 0;
  v_other_conflicts integer := 0;
  v_exact integer;
  v_missing_attachments integer := 0;
  v_unrestorable_messages integer := 0;
begin
  if v_teacher is null or not exists (
    select 1 from public.teachers t join public.profiles p on p.id=t.user_id
    where t.id=v_teacher and t.user_id=auth.uid() and p.role='teacher'
  ) then raise exception 'Teacher access required' using errcode='42501'; end if;
  if p_backup is null or octet_length(p_backup::text)>16777216
    or p_backup->>'version' is distinct from '1'
    or p_backup->>'schemaVersion' is distinct from '20261210140000'
    or p_backup->>'ownerTeacherId' is distinct from v_teacher::text
    or jsonb_typeof(p_backup->'tables') is distinct from 'object' then
    raise exception 'Invalid, incompatible or unauthorized backup' using errcode='22023';
  end if;
  if exists(select 1 from jsonb_object_keys(p_backup->'tables') name
    where not exists(select 1 from maestro_backup.tables x where x.table_name=name)) then
    raise exception 'Unknown backup table' using errcode='22023';
  end if;
  for v_table in select * from maestro_backup.tables order by ordinal loop
    v_rows := p_backup->'tables'->v_table.table_name;
    if jsonb_typeof(v_rows) is distinct from 'array' then
      raise exception 'Missing or invalid backup table: %', v_table.table_name using errcode='22023';
    end if;
    v_count := jsonb_array_length(v_rows);
    v_total := v_total+v_count;
    if v_count>20000 or v_total>40000 then
      raise exception 'Backup has too many records' using errcode='22023';
    end if;
    if not v_table.restorable then v_other:=v_other+v_count; end if;
    if exists(select 1 from jsonb_array_elements(v_rows) r
      where jsonb_typeof(r) is distinct from 'object') then
      raise exception 'Invalid backup row' using errcode='22023';
    end if;
    if exists(select 1 from jsonb_array_elements(v_rows) r
      cross join lateral jsonb_object_keys(r) k(name)
      where not exists(select 1 from pg_catalog.pg_attribute a
        where a.attrelid=format('public.%I',v_table.table_name)::regclass
          and a.attname=k.name and a.attnum>0 and not a.attisdropped)) then
      raise exception 'Unknown backup column in %',v_table.table_name
        using errcode='22023';
    end if;
    select string_agg(format('t.%I::text=r.value->>%L', col, col), ' and ')
      into v_key_match from unnest(v_table.key_columns) col;
    select string_agg(format('r.value->>%L',col),','),
      string_agg(format('r.value->>%L is null',col),' or ')
      into v_key_json,v_key_missing from unnest(v_table.key_columns) col;
    execute format('select count(*) from jsonb_array_elements($1) r(value)
      where %s',v_key_missing) into v_bad using v_rows;
    if v_bad>0 then
      raise exception 'Missing backup identity in %',v_table.table_name
        using errcode='22023';
    end if;
    execute format('select count(*)-count(distinct jsonb_build_array(%s))
      from jsonb_array_elements($1) r(value)',v_key_json)
      into v_bad using v_rows;
    if v_bad>0 then
      raise exception 'Duplicate backup identity in %',v_table.table_name
        using errcode='22023';
    end if;
    -- A matching identifier owned elsewhere is never silently skipped.
    execute format('select count(*) from jsonb_array_elements($2) r(value)
      where exists(select 1 from public.%I t where %s and not (%s))',
      v_table.table_name, v_key_match, v_table.scope_sql)
      into v_bad using v_teacher, v_rows;
    if v_bad>0 then
      raise exception 'Backup contains identifiers owned by another teacher' using errcode='42501';
    end if;
    execute format('select count(*), count(*) filter (where
        (to_jsonb(t) - ''app_id'' - ''amount_cents'') @>
        (r.value - ''app_id'' - ''amount_cents''))
      from jsonb_array_elements($2) r(value)
      join public.%I t on %s where %s',
      v_table.table_name,v_key_match,v_table.scope_sql)
      into v_bad,v_exact using v_teacher,v_rows;
    v_duplicates:=v_duplicates+v_exact;
    if not v_table.financial then
      v_other_conflicts:=v_other_conflicts+v_bad-v_exact;
    end if;
    if v_table.financial and v_table.restorable then
      execute format('select count(*) from jsonb_array_elements($2) r(value)
        join public.%I t on %s where %s and not
        ((to_jsonb(t) - ''app_id'' - ''amount_cents'') @>
          (r.value - ''app_id'' - ''amount_cents''))',
        v_table.table_name, v_key_match, v_table.scope_sql)
        into v_bad using v_teacher, v_rows;
      v_conflicts:=v_conflicts+v_bad;
    end if;
  end loop;
  -- Prevent a forged relationship from linking an existing student belonging
  -- to another teacher. Only already-owned or genuinely new student IDs pass.
  if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'students') r
    join public.students s on s.id=(r->>'id')::uuid
    where not exists(select 1 from public.teacher_students x
      where x.teacher_id=v_teacher and x.student_id=s.id)) then
    raise exception 'Backup contains a student owned elsewhere' using errcode='42501';
  end if;
  if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'teacher_students') r
    where r->>'teacher_id' is distinct from v_teacher::text
      or not exists(select 1 from jsonb_array_elements(p_backup->'tables'->'students') s
        where s->>'id'=r->>'student_id')) then
    raise exception 'Invalid student relationships' using errcode='42501';
  end if;
  -- A merge must not silently retain a changed stored balance, charge or
  -- attendance state while importing a different financial history.
  select count(*) into v_bad
    from jsonb_array_elements(p_backup->'tables'->'students') r
    join public.students s on s.id=(r->>'id')::uuid
    where s.payment_credit_balance is distinct from (r->>'payment_credit_balance')::numeric
      or s.course_price is distinct from (r->>'course_price')::numeric;
  v_conflicts:=v_conflicts+v_bad;
  select count(*) into v_bad
    from jsonb_array_elements(p_backup->'tables'->'projects') r
    join public.projects p on p.id=(r->>'id')::uuid
    where p.paid_course_count is distinct from (r->>'paid_course_count')::integer;
  v_conflicts:=v_conflicts+v_bad;
  select count(*) into v_bad
    from jsonb_array_elements(p_backup->'tables'->'lessons') r
    join public.lessons l on l.id=(r->>'id')::uuid
    where l.price is distinct from (r->>'price')::numeric
      or l.status is distinct from r->>'status';
  v_conflicts:=v_conflicts+v_bad;
  select count(*) into v_missing_attachments
    from jsonb_array_elements(p_backup->'tables'->'message_attachments') r
    where not exists(select 1 from public.message_attachments a
      join storage.objects o on o.bucket_id='maestro-messages'
        and o.name=a.storage_path
      where a.id=(r->>'id')::uuid and a.storage_path=r->>'storage_path');
  select v_missing_attachments+count(*) into v_missing_attachments
    from jsonb_array_elements(p_backup->'tables'->'messages') m
    where m->>'kind' in ('audio','file')
      and not exists(select 1 from jsonb_array_elements(
        p_backup->'tables'->'message_attachments') a
        where a->>'message_id'=m->>'id');
  select count(*) into v_unrestorable_messages
    from jsonb_array_elements(p_backup->'tables'->'messages') r
    where r->>'sender_id' is distinct from auth.uid()::text
      and not exists(select 1 from public.messages m
        where m.id=(r->>'id')::uuid
          and m.sender_id=(r->>'sender_id')::uuid
          and m.conversation_id=(r->>'conversation_id')::uuid);
  return jsonb_build_object('students',jsonb_array_length(p_backup->'tables'->'students'),
    'lessons',jsonb_array_length(p_backup->'tables'->'lessons'),
    'payments',jsonb_array_length(p_backup->'tables'->'payments'),
    'invoices',jsonb_array_length(p_backup->'tables'->'invoices'),
    'otherRecords',v_total-jsonb_array_length(p_backup->'tables'->'students')
      -jsonb_array_length(p_backup->'tables'->'lessons')
      -jsonb_array_length(p_backup->'tables'->'payments')
      -jsonb_array_length(p_backup->'tables'->'invoices'),
    'financialConflicts',v_conflicts,'otherConflicts',v_other_conflicts,
    'duplicates',v_duplicates,'referenceOnlyRecords',v_other,
    'unrestorableAttachments',v_missing_attachments,
    'unrestorableMessages',v_unrestorable_messages);
end;
$$;
revoke all on function public.maestro_backup_validate(jsonb) from public, anon;
grant execute on function public.maestro_backup_validate(jsonb) to authenticated;

create function public.maestro_backup_merge(p_backup jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_teacher uuid := public.maestro_current_teacher_id();
  v_preview jsonb;
  v_table record;
  v_columns text;
  v_select text;
  v_key_match text;
  v_bad integer;
  v_inserted integer := 0;
  v_added integer;
begin
  if v_teacher is null then
    raise exception 'Teacher access required' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_teacher::text,0));
  v_preview:=public.maestro_backup_validate(p_backup);
  if (v_preview->>'financialConflicts')::integer>0 then
    raise exception 'Conflicting financial records require manual review' using errcode='23505';
  end if;
  if (v_preview->>'unrestorableAttachments')::integer>0 then
    raise exception 'Attachment objects must already exist before merging messages'
      using errcode='22023';
  end if;
  if (v_preview->>'unrestorableMessages')::integer>0 then
    raise exception 'Cannot create messages attributed to another account'
      using errcode='42501';
  end if;
  -- These triggers create secondary notifications, allocations, or rewrite
  -- review metadata. Their
  -- disabled state and the table locks are transaction scoped; all are enabled
  -- before return and the whole DDL/DML batch rolls back on any error.
  alter table public.payments disable trigger invoice_payment_insert;
  alter table public.messages disable trigger maestro_notify_message_participants;
  alter table public.lessons disable trigger maestro_lesson_insert_resolves_reviews;
  alter table public.lesson_notes disable trigger maestro_note_calendar_review;
  alter table public.lesson_notes disable trigger maestro_aa_skip_duplicate_review_note;
  for v_table in select * from maestro_backup.tables where restorable order by ordinal loop
    -- Reject forged ownership before any row is written. Student membership is
    -- checked again after each insert, once teacher_students has been restored.
    if exists(select 1 from pg_catalog.pg_attribute a
      where a.attrelid=format('public.%I',v_table.table_name)::regclass
        and a.attname='teacher_id' and not a.attisdropped) then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->v_table.table_name) r
        where r->>'teacher_id' is distinct from v_teacher::text) then
        raise exception 'Invalid teacher identifier in %',v_table.table_name
          using errcode='42501';
      end if;
    end if;
    if v_table.table_name='conversation_parents' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'conversation_parents') r
        where not exists(select 1 from public.conversations c
          join public.parent_access pa on pa.teacher_id=c.teacher_id
            and pa.student_id=c.student_id
          where c.id=(r->>'conversation_id')::uuid and c.teacher_id=v_teacher
            and pa.parent_user_id=(r->>'parent_user_id')::uuid)) then
        raise exception 'Parent conversation access is no longer valid'
          using errcode='42501';
      end if;
    end if;
    select string_agg(format('%I',a.attname),', ' order by a.attnum),
      string_agg(format('r.%I',a.attname),', ' order by a.attnum)
      into v_columns,v_select
      from pg_catalog.pg_attribute a
      where a.attrelid=format('public.%I',v_table.table_name)::regclass
        and a.attnum>0 and not a.attisdropped and a.attgenerated=''
        and a.attname<>'app_id'
        and not (v_table.table_name='students' and a.attname='user_id');
    execute format('insert into public.%I (%s)
      select %s from jsonb_populate_recordset(null::public.%I,$1) r
      on conflict do nothing',v_table.table_name,v_columns,v_select,v_table.table_name)
      using p_backup->'tables'->v_table.table_name;
    get diagnostics v_added = row_count;
    v_inserted:=v_inserted+v_added;
    if v_table.table_name<>'students' then
      select string_agg(format('t.%I::text=r.value->>%L',col,col),' and ')
        into v_key_match from unnest(v_table.key_columns) col;
      execute format('select count(*) from jsonb_array_elements($2) r(value)
        where not exists(select 1 from public.%I t where %s and %s)',
        v_table.table_name,v_key_match,v_table.scope_sql)
        into v_bad using v_teacher,p_backup->'tables'->v_table.table_name;
      if v_bad>0 then
        raise exception 'Restore relationship validation failed for %',v_table.table_name
          using errcode='42501';
      end if;
    end if;
    if v_table.table_name='teacher_students' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'students') r
        where not exists(select 1 from public.teacher_students ts
          where ts.teacher_id=v_teacher and ts.student_id=(r->>'id')::uuid)) then
        raise exception 'Student relationship validation failed' using errcode='42501';
      end if;
    end if;
    if exists(select 1 from pg_catalog.pg_attribute a
      where a.attrelid=format('public.%I',v_table.table_name)::regclass
        and a.attname='student_id' and not a.attisdropped) then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->v_table.table_name) r
        where not exists(select 1 from public.teacher_students x
          where x.teacher_id=v_teacher and x.student_id=(r->>'student_id')::uuid)) then
        raise exception 'Student relationship validation failed for %',v_table.table_name
          using errcode='42501';
      end if;
    end if;
    if v_table.table_name='invoice_items' or v_table.table_name='invoice_lesson_claims'
       or v_table.table_name='invoice_payment_allocations' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->v_table.table_name) r
        where not exists(select 1 from public.invoices i
          where i.id=(r->>'invoice_id')::uuid and i.teacher_id=v_teacher)) then
        raise exception 'Invoice relationship validation failed' using errcode='42501';
      end if;
    end if;
    if v_table.table_name='invoice_items' or v_table.table_name='invoice_lesson_claims' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->v_table.table_name) r
        where r->>'lesson_id' is not null and not exists(select 1 from public.lessons l
          join public.invoices i on i.id=(r->>'invoice_id')::uuid
          where l.id=(r->>'lesson_id')::uuid and l.teacher_id=v_teacher
            and l.student_id=i.student_id)) then
        raise exception 'Lesson charge relationship validation failed' using errcode='42501';
      end if;
    end if;
    if v_table.table_name='invoice_payment_allocations' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->v_table.table_name) r
        where not exists(select 1 from public.payments p
          where p.id=(r->>'payment_id')::uuid and p.teacher_id=v_teacher)) then
        raise exception 'Payment allocation relationship validation failed' using errcode='42501';
      end if;
    end if;
    if v_table.table_name='messages' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'messages') r
        where not exists(select 1 from public.conversations c
          where c.id=(r->>'conversation_id')::uuid and c.teacher_id=v_teacher)
          or not exists(select 1 from public.teachers t
            where t.id=v_teacher and t.user_id=(r->>'sender_id')::uuid)
          and not exists(select 1 from public.student_portal_access a
            join public.conversations c on c.teacher_id=a.teacher_id
              and c.student_id=a.student_id where c.id=(r->>'conversation_id')::uuid
              and a.user_id=(r->>'sender_id')::uuid)
          and not exists(select 1 from public.conversation_parents cp
            join public.conversations c on c.id=cp.conversation_id
            join public.parent_access pa on pa.teacher_id=c.teacher_id
              and pa.student_id=c.student_id and pa.parent_user_id=cp.parent_user_id
            where cp.conversation_id=(r->>'conversation_id')::uuid
              and cp.parent_user_id=(r->>'sender_id')::uuid)) then
        raise exception 'Message participant validation failed' using errcode='42501';
      end if;
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'messages') r
        where (r->>'kind'='lesson' and not exists(
          select 1 from public.lessons l
          join public.conversations c on c.student_id=l.student_id
          where c.id=(r->>'conversation_id')::uuid
            and l.id=(r->>'reference_id')::uuid and l.teacher_id=v_teacher))
          or (r->>'kind'='piece' and not exists(
            select 1 from public.pieces p
            join public.conversations c on c.student_id=p.student_id
            where c.id=(r->>'conversation_id')::uuid
              and p.id=(r->>'reference_id')::uuid and c.teacher_id=v_teacher))) then
        raise exception 'Message reference validation failed' using errcode='42501';
      end if;
    end if;
    if v_table.table_name='lesson_notes' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'lesson_notes') r
        where not exists(select 1 from public.lessons l
          where l.id=(r->>'lesson_id')::uuid and l.teacher_id=v_teacher
            and l.student_id=(r->>'student_id')::uuid)) then
        raise exception 'Lesson note relationship validation failed' using errcode='42501';
      end if;
    end if;
    if v_table.table_name='payments' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'payments') r
        where r->>'correction_of' is not null and not exists(
          select 1 from public.payments p where p.id=(r->>'correction_of')::uuid
            and p.teacher_id=v_teacher and p.student_id=(r->>'student_id')::uuid)) then
        raise exception 'Payment correction relationship validation failed'
          using errcode='42501';
      end if;
    end if;
    if v_table.table_name='invoices' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'invoices') r
        where r->>'trigger_lesson_id' is not null and not exists(
          select 1 from public.lessons l where l.id=(r->>'trigger_lesson_id')::uuid
            and l.teacher_id=v_teacher and l.student_id=(r->>'student_id')::uuid)) then
        raise exception 'Invoice trigger relationship validation failed'
          using errcode='42501';
      end if;
    end if;
    if v_table.table_name='teacher_piece_progress' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'teacher_piece_progress') r
        where not exists(select 1 from public.pieces p
          join public.teacher_students ts on ts.student_id=p.student_id
          where p.id=(r->>'piece_id')::uuid and ts.teacher_id=v_teacher)) then
        raise exception 'Piece progress relationship validation failed'
          using errcode='42501';
      end if;
    end if;
    if v_table.table_name='lesson_booking_requests' then
      if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'lesson_booking_requests') r
        where r->>'lesson_id' is not null and not exists(
          select 1 from public.lessons l where l.id=(r->>'lesson_id')::uuid
            and l.teacher_id=v_teacher and l.student_id=(r->>'student_id')::uuid)) then
        raise exception 'Booking request relationship validation failed'
          using errcode='42501';
      end if;
    end if;
  end loop;
  if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'invoices') r
    join public.invoices i on i.id=(r->>'id')::uuid
    where i.teacher_id=v_teacher and (
      i.subtotal_cents+i.tax_cents-i.discount_cents<>i.total_cents
      or i.paid_cents<>coalesce((select sum(a.amount_cents)
        from public.invoice_payment_allocations a where a.invoice_id=i.id),0)
      or (i.status not in ('draft','void') and i.total_cents<>
        (select coalesce(sum(item.amount_cents)
            filter(where item.kind<>'discount'),0)
          -coalesce(sum(item.amount_cents)
            filter(where item.kind='discount'),0)
          from public.invoice_items item where item.invoice_id=i.id))
    )) then
    raise exception 'Imported invoice totals are inconsistent' using errcode='23514';
  end if;
  if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'invoice_lesson_claims') r
    where not exists(select 1 from public.invoice_items item
      where item.invoice_id=(r->>'invoice_id')::uuid
        and item.lesson_id=(r->>'lesson_id')::uuid)) then
    raise exception 'Imported lesson claim has no charge' using errcode='23514';
  end if;
  if exists(select 1 from jsonb_array_elements(p_backup->'tables'->'payments') r
    join public.payments p on p.id=(r->>'id')::uuid
    where (p.amount<=0 and p.correction_of is null)
      or (p.correction_of is not null and (p.amount>=0 or p.correction_of=p.id
        or exists(select 1 from public.payments original
          where original.id=p.correction_of and original.correction_of is not null)))) then
    raise exception 'Imported payment correction is inconsistent' using errcode='23514';
  end if;
  if exists(select 1 from public.payments original
    where original.teacher_id=v_teacher and original.amount>0
      and exists(select 1 from jsonb_array_elements(p_backup->'tables'->'payments') r
        where r->>'correction_of'=original.id::text)
      and coalesce((select sum(-correction.amount) from public.payments correction
        where correction.correction_of=original.id),0)>original.amount) then
    raise exception 'Payment corrections exceed the original amount'
      using errcode='23514';
  end if;
  alter table public.payments enable trigger invoice_payment_insert;
  alter table public.messages enable trigger maestro_notify_message_participants;
  alter table public.lessons enable trigger maestro_lesson_insert_resolves_reviews;
  alter table public.lesson_notes enable trigger maestro_note_calendar_review;
  alter table public.lesson_notes enable trigger maestro_aa_skip_duplicate_review_note;
  return v_preview || jsonb_build_object('inserted',v_inserted);
end;
$$;
revoke all on function public.maestro_backup_merge(jsonb) from public, anon;
grant execute on function public.maestro_backup_merge(jsonb) to authenticated;
