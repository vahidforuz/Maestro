-- Run only on a disposable local database with the synthetic Maestro seed.
-- Every fixture and restore is rolled back; this test never resets a database.
begin;
set local search_path = public, extensions;

do $$
begin
  if not exists(select 1 from auth.users where id=
    '10000000-0000-0000-0000-000000000001' and
    email='ada.teacher@maestro.example') then
    raise exception 'Synthetic local seed is required';
  end if;
  if to_regprocedure('public.maestro_backup_snapshot()') is null then
    raise exception 'Backup migration is not applied';
  end if;
  if to_regprocedure('public.maestro_backup_replace(jsonb)') is not null then
    raise exception 'Unsafe replacement endpoint must not be exposed';
  end if;
  if (select restorable from maestro_backup.tables where table_name=
      'lesson_booking_requests') or
     (select restorable from maestro_backup.tables where table_name=
      'message_attachments') then
    raise exception 'Unverifiable student activity or media must be reference-only';
  end if;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('maestro.test.backup',
  public.maestro_backup_snapshot()::text,true);

do $$
declare b jsonb:=current_setting('maestro.test.backup')::jsonb;
  p jsonb;
begin
  if b->>'ownerTeacherId'<>'20000000-0000-0000-0000-000000000001' then
    raise exception 'Snapshot owner is wrong'; end if;
  if exists(select 1 from jsonb_array_elements(b#>'{tables,lessons}') r
    where r->>'teacher_id'<>'20000000-0000-0000-0000-000000000001') then
    raise exception 'Other teacher lessons were exported'; end if;
  if exists(select 1 from jsonb_array_elements(b#>'{tables,payments}') r
    where r->>'teacher_id'<>'20000000-0000-0000-0000-000000000001') then
    raise exception 'Other teacher payments were exported'; end if;
  if b#>'{tables,student_invitations}' is not null or
     b#>'{tables,parent_invitations}' is not null or
     b#>'{tables,availability_share_links}' is not null then
    raise exception 'Invitation or share token table was exported'; end if;
  p:=public.maestro_backup_validate(b);
  if (p->>'students')::integer<>3 or (p->>'payments')::integer<>1 or
     (p->>'financialConflicts')::integer<>0 then
    raise exception 'Snapshot preview counts are incorrect: %',p; end if;
  if (public.maestro_backup_merge(b)->>'inserted')::integer<>0 then
    raise exception 'Repeated backup imported duplicates'; end if;
end;
$$;

-- A new student and relationship are restored together in dependency order.
do $$
declare b jsonb:=current_setting('maestro.test.backup')::jsonb;
  new_student jsonb;
  new_link jsonb;
  inserted jsonb;
begin
  select to_jsonb(s) || jsonb_build_object('id',
    'aaaaaaaa-0000-4000-8000-000000000001', 'name','Backup Test',
    'first_name','Backup','family_name','Test','user_id',null)
    into new_student from public.students s where s.id=
      '30000000-0000-0000-0000-000000000012';
  new_link:=jsonb_build_object(
    'teacher_id','20000000-0000-0000-0000-000000000001',
    'student_id','aaaaaaaa-0000-4000-8000-000000000001',
    'active',true,'created_at',now());
  b:=jsonb_set(b,'{tables,students}',b#>'{tables,students}'||jsonb_build_array(new_student));
  b:=jsonb_set(b,'{tables,teacher_students}',
    b#>'{tables,teacher_students}'||jsonb_build_array(new_link));
  inserted:=public.maestro_backup_merge(b);
  if (inserted->>'inserted')::integer<>2 or not exists(
    select 1 from public.teacher_students where teacher_id=
      '20000000-0000-0000-0000-000000000001' and student_id=
      'aaaaaaaa-0000-4000-8000-000000000001') then
    raise exception 'Student merge failed: %',inserted; end if;
  if (public.maestro_backup_merge(b)->>'inserted')::integer<>0 then
    raise exception 'Student merge was not idempotent'; end if;
end;
$$;

-- A changed existing payment must be previewed and refused, without updating
-- its amount or creating an allocation.
do $$
declare b jsonb:=current_setting('maestro.test.backup')::jsonb;
  p jsonb;
  blocked boolean:=false;
begin
  b:=jsonb_set(b,'{tables,payments,0,amount}','999'::jsonb);
  p:=public.maestro_backup_validate(b);
  if (p->>'financialConflicts')::integer<1 then
    raise exception 'Payment conflict was not previewed'; end if;
  begin
    perform public.maestro_backup_merge(b);
  exception when unique_violation then blocked:=true;
  end;
  if not blocked or (select amount from public.payments where id=
    '60000000-0000-0000-0000-000000000011')<>100 then
    raise exception 'Conflicting payment changed existing history'; end if;
end;
$$;

-- An invalid project after a new student must roll back both earlier inserts.
do $$
declare b jsonb:=current_setting('maestro.test.backup')::jsonb;
  new_student jsonb;
  new_link jsonb;
  bad_project jsonb;
  blocked boolean:=false;
begin
  select to_jsonb(s) || jsonb_build_object('id',
    'aaaaaaaa-0000-4000-8000-000000000002','name','Rollback Test',
    'user_id',null) into new_student from public.students s where s.id=
      '30000000-0000-0000-0000-000000000012';
  new_link:=jsonb_build_object(
    'teacher_id','20000000-0000-0000-0000-000000000001',
    'student_id','aaaaaaaa-0000-4000-8000-000000000002',
    'active',true,'created_at',now());
  select to_jsonb(p) || jsonb_build_object('id',
    'bbbbbbbb-0000-4000-8000-000000000002','student_id',
    'aaaaaaaa-0000-4000-8000-000000000099') into bad_project
    from public.projects p where p.id=
      '40000000-0000-0000-0000-000000000012';
  b:=jsonb_set(b,'{tables,students}',b#>'{tables,students}'||jsonb_build_array(new_student));
  b:=jsonb_set(b,'{tables,teacher_students}',
    b#>'{tables,teacher_students}'||jsonb_build_array(new_link));
  b:=jsonb_set(b,'{tables,projects}',
    b#>'{tables,projects}'||jsonb_build_array(bad_project));
  begin
    perform public.maestro_backup_merge(b);
  exception when others then blocked:=true;
  end;
  if not blocked or exists(select 1 from public.students where id=
    'aaaaaaaa-0000-4000-8000-000000000002') then
    raise exception 'Failed restore did not roll back'; end if;
end;
$$;

-- A forged link to Ben's student is rejected before any access is granted.
reset role;
select set_config('maestro.test.victim',
  (select to_jsonb(s)::text from public.students s where s.id=
    '30000000-0000-0000-0000-000000000013'),true);
set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);
do $$
declare b jsonb:=current_setting('maestro.test.backup')::jsonb;
  victim jsonb;
  forged_link jsonb;
  blocked boolean:=false;
begin
  victim:=current_setting('maestro.test.victim')::jsonb;
  forged_link:=jsonb_build_object(
    'teacher_id','20000000-0000-0000-0000-000000000001',
    'student_id','30000000-0000-0000-0000-000000000013');
  b:=jsonb_set(b,'{tables,students}',b#>'{tables,students}'||jsonb_build_array(victim));
  b:=jsonb_set(b,'{tables,teacher_students}',
    b#>'{tables,teacher_students}'||jsonb_build_array(forged_link));
  begin
    perform public.maestro_backup_validate(b);
  exception when insufficient_privilege then blocked:=true;
  end;
  if not blocked or exists(select 1 from public.teacher_students where
    teacher_id='20000000-0000-0000-0000-000000000001' and
    student_id='30000000-0000-0000-0000-000000000013') then
    raise exception 'Cross-teacher relationship was accepted'; end if;
end;
$$;

-- Version and owner binding are enforced on the backend as well as in ZIP.
do $$
declare b jsonb:=current_setting('maestro.test.backup')::jsonb;
  blocked boolean:=false;
begin
  begin
    perform public.maestro_backup_validate(jsonb_set(b,'{version}','2'::jsonb));
  exception when invalid_parameter_value then blocked:=true;
  end;
  if not blocked then raise exception 'Incompatible version was accepted'; end if;
  blocked:=false;
  begin
    perform public.maestro_backup_validate(jsonb_set(b,'{ownerTeacherId}',
      '"20000000-0000-0000-0000-000000000002"'::jsonb));
  exception when invalid_parameter_value then blocked:=true;
  end;
  if not blocked then raise exception 'Foreign owner was accepted'; end if;
end;
$$;

-- Ben sees only Ben's data; students and parents cannot call backup RPCs.
reset role;
insert into public.lessons(id,student_id,project_id,teacher_id,title,
  lesson_date,hour,duration_minutes,price,status)
values('cccccccc-0000-4000-8000-000000000001',
  '30000000-0000-0000-0000-000000000012',
  '40000000-0000-0000-0000-000000000012',
  '20000000-0000-0000-0000-000000000001',
  'Backup invoice lesson',current_date-1,'10:00',60,20,'PRESENT');
set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);
select set_config('maestro.test.invoice',
  public.maestro_create_invoice(12,current_date-1,current_date-1)::text,true);
select public.maestro_finalize_invoice(current_setting('maestro.test.invoice')::uuid);
do $$
declare b jsonb:=public.maestro_backup_snapshot();
  p jsonb;
begin
  p:=public.maestro_backup_validate(b);
  if (p->>'invoices')::integer<>1 or
     (p->>'financialConflicts')::integer<>0 then
    raise exception 'Invoice preview is incorrect: %',p; end if;
  if (public.maestro_backup_merge(b)->>'inserted')::integer<>0 then
    raise exception 'Invoice, item or claim was duplicated'; end if;
  if (select count(*) from public.invoice_items where invoice_id=
    current_setting('maestro.test.invoice')::uuid)<>1 or
     (select count(*) from public.invoice_lesson_claims where invoice_id=
    current_setting('maestro.test.invoice')::uuid)<>1 then
    raise exception 'Invoice financial links changed during merge'; end if;
end;
$$;

select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000002',true);
do $$
declare b jsonb:=public.maestro_backup_snapshot();
  blocked boolean:=false;
begin
  if b->>'ownerTeacherId'<>'20000000-0000-0000-0000-000000000002' or
     exists(select 1 from jsonb_array_elements(b#>'{tables,payments}') r
       where r->>'teacher_id'<>'20000000-0000-0000-0000-000000000002') then
    raise exception 'Teacher isolation failed'; end if;
  begin
    perform public.maestro_backup_validate(
      current_setting('maestro.test.backup')::jsonb);
  exception when invalid_parameter_value then blocked:=true;
  end;
  if not blocked then raise exception 'Teacher accepted another owner backup'; end if;
end;
$$;

select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000011',true);
do $$
declare blocked boolean:=false;
  b jsonb:=current_setting('maestro.test.backup')::jsonb;
begin
  begin perform public.maestro_backup_snapshot();
  exception when insufficient_privilege then blocked:=true; end;
  if not blocked then raise exception 'Student accessed backup'; end if;
  blocked:=false;
  begin perform public.maestro_backup_validate(b);
  exception when insufficient_privilege then blocked:=true; end;
  if not blocked then raise exception 'Student previewed backup'; end if;
  blocked:=false;
  begin perform public.maestro_backup_merge(b);
  exception when insufficient_privilege then blocked:=true; end;
  if not blocked then raise exception 'Student imported backup'; end if;
end;
$$;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000021',true);
do $$
declare blocked boolean:=false;
  b jsonb:=current_setting('maestro.test.backup')::jsonb;
begin
  begin perform public.maestro_backup_snapshot();
  exception when insufficient_privilege then blocked:=true; end;
  if not blocked then raise exception 'Parent accessed backup'; end if;
  blocked:=false;
  begin perform public.maestro_backup_merge(b);
  exception when insufficient_privilege then blocked:=true; end;
  if not blocked then raise exception 'Parent imported backup'; end if;
end;
$$;
rollback;
