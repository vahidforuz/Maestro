-- Run on a local database with Maestro's synthetic seed. All fixture changes
-- are rolled back. This file never resets a database or sends email.
begin;
set local search_path = public, extensions;

do $$
begin
  if not exists (select 1 from auth.users where id =
    '10000000-0000-0000-0000-000000000001'
    and email='ada.teacher@maestro.example') then
    raise exception 'Synthetic local seed is required';
  end if;
  if not exists (select 1 from pg_indexes where schemaname='public'
    and indexname='invoice_lesson_claims_pkey') then
    raise exception 'Lesson claim uniqueness is missing';
  end if;
  if exists (select 1 from public.invoices where teacher_id=
    '20000000-0000-0000-0000-000000000001') then
    raise exception 'Use a disposable seeded local database without prior invoices';
  end if;
end;
$$;

do $$
begin
  if public.maestro_invoice_period('after_lesson',date '2027-01-01',1,null)
    <>daterange(date '2026-12-31',date '2027-01-01','[)') then
    raise exception 'After-lesson year boundary failed'; end if;
  if public.maestro_invoice_period('weekly',date '2027-01-04',1,null)
    <>daterange(date '2026-12-28',date '2027-01-04','[)') then
    raise exception 'Weekly year boundary failed'; end if;
  if public.maestro_invoice_period('biweekly',date '2027-01-04',1,
    date '2026-12-21')<>daterange(date '2026-12-21',date '2027-01-04','[)') then
    raise exception 'Biweekly year boundary failed'; end if;
  if public.maestro_invoice_period('monthly',date '2027-03-01',1,null)
    <>daterange(date '2027-02-01',date '2027-03-01','[)') then
    raise exception 'Monthly February boundary failed'; end if;
  if public.maestro_invoice_period('weekly',date '2027-01-05',1,null)
    is not null then raise exception 'Weekly off-day ran'; end if;
end;
$$;

-- Four $20 lessons are now historical; the fifth remains a prepaid future
-- lesson. Updating dates/status does not change the existing total charge.
update public.lessons set lesson_date=current_date -
  (5-right(id::text,1)::integer), status='PRESENT'
  where id in (
    '50000000-0000-0000-0000-000000000001',
    '50000000-0000-0000-0000-000000000002',
    '50000000-0000-0000-0000-000000000003',
    '50000000-0000-0000-0000-000000000004');

select set_config('maestro.test.balance_before',
  public.maestro_teacher_student_balance(
    '20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000011')::text,true);
select set_config('maestro.test.lesson_count_before',
  (select count(*) from public.lessons where student_id=
    '30000000-0000-0000-0000-000000000011')::text,true);

set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('maestro.test.invoice',
  public.maestro_create_invoice(11,current_date-4,current_date-1)::text,true);

do $$
declare v_invoice uuid:=current_setting('maestro.test.invoice')::uuid;
begin
  if (select count(*) from public.invoice_items where invoice_id=v_invoice)<>4 then
    raise exception 'Expected four existing lesson items'; end if;
  if exists (select 1 from public.invoice_items where invoice_id=v_invoice
    and service_date>current_date) then
    raise exception 'Future prepaid lesson was invoiced'; end if;
  if (select count(*) from public.lessons where student_id=
    '30000000-0000-0000-0000-000000000011')::text<>
    current_setting('maestro.test.lesson_count_before') then
    raise exception 'Invoice creation inserted lesson rows'; end if;
end;
$$;

-- This arithmetic helper is deliberately not executable by authenticated
-- callers. Check its value as the test owner, keeping the client grant closed.
reset role;
do $$
begin
  if public.maestro_teacher_student_balance(
    '20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000011')::text<>
    current_setting('maestro.test.balance_before') then
    raise exception 'Draft changed the existing balance'; end if;
end;
$$;
set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);

select public.maestro_finalize_invoice(current_setting('maestro.test.invoice')::uuid);

reset role;
do $$
declare blocked boolean:=false;
begin
  begin
    update public.lessons set price=30 where id=
      '50000000-0000-0000-0000-000000000001';
  exception when raise_exception then blocked:=true;
  end;
  if not blocked then
    raise exception 'A finalized lesson charge was mutable'; end if;
  if (select total_cents from public.invoices where id=
    current_setting('maestro.test.invoice')::uuid)<>8000 then
    raise exception 'Finalized snapshot changed after lesson edit attempt'; end if;
end;
$$;
set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);

do $$
declare v_invoice uuid:=current_setting('maestro.test.invoice')::uuid;
begin
  if (select total_cents from public.invoices where id=v_invoice)<>8000 then
    raise exception 'Four $20 lessons did not total $80'; end if;
  if (select paid_cents from public.invoices where id=v_invoice)<>8000 then
    raise exception 'Existing $100 prepayment was not allocated'; end if;
  if (select status from public.invoices where id=v_invoice)<>'paid' then
    raise exception 'Full payment did not mark invoice paid'; end if;
  if public.maestro_create_invoice(11,current_date-4,current_date-1) is not null then
    raise exception 'Already claimed lessons were billed twice'; end if;
end;
$$;
reset role;
do $$
begin
  if public.maestro_teacher_student_balance(
    '20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000011')::text<>
    current_setting('maestro.test.balance_before') then
    raise exception 'Finalizing changed the existing balance'; end if;
end;
$$;

-- A new student's four lessons show partial and full payment transitions.
reset role;
insert into public.lessons(student_id,project_id,teacher_id,title,lesson_date,
  duration_minutes,price,status)
select '30000000-0000-0000-0000-000000000012',
  '40000000-0000-0000-0000-000000000012',
  '20000000-0000-0000-0000-000000000001','Test lesson '||n,
  current_date-n,60,20,'PRESENT' from generate_series(1,4) n;
set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);
select set_config('maestro.test.second_invoice',
  public.maestro_create_invoice(12,current_date-4,current_date-1)::text,true);
select public.maestro_finalize_invoice(
  current_setting('maestro.test.second_invoice')::uuid);
select public.maestro_record_payment(12,
  '{"amount":50,"method":"CASH"}'::jsonb,gen_random_uuid());

do $$
begin
  if (select paid_cents from public.invoices where id=
    current_setting('maestro.test.second_invoice')::uuid)<>5000 then
    raise exception 'Partial payment allocation failed'; end if;
  if (select status from public.invoices where id=
    current_setting('maestro.test.second_invoice')::uuid)<>'partially_paid' then
    raise exception 'Partial payment status failed'; end if;
end;
$$;

select public.maestro_record_payment(12,
  '{"amount":30,"method":"INTERAC"}'::jsonb,gen_random_uuid());
do $$
begin
  if (select paid_cents from public.invoices where id=
    current_setting('maestro.test.second_invoice')::uuid)<>8000 then
    raise exception 'Multiple payment allocation failed'; end if;
  if (select status from public.invoices where id=
    current_setting('maestro.test.second_invoice')::uuid)<>'paid' then
    raise exception 'Full payment status failed'; end if;
end;
$$;

reset role;
insert into public.lessons(student_id,project_id,teacher_id,title,lesson_date,
  duration_minutes,price,status) values (
  '30000000-0000-0000-0000-000000000012',
  '40000000-0000-0000-0000-000000000012',
  '20000000-0000-0000-0000-000000000001',
  'Automatic yesterday',(now() at time zone (select timezone
    from public.teachers where id='20000000-0000-0000-0000-000000000001'))::date-1,
  60,20,'PRESENT');
update public.invoice_settings set enabled=true,frequency='after_lesson',
  delivery_mode='draft' where teacher_id=
  '20000000-0000-0000-0000-000000000001';
set local role service_role;
select set_config('request.jwt.claim.role','service_role',true);
do $$
begin
  if public.maestro_run_invoicing()<>1 then
    raise exception 'After-lesson automation did not create one draft'; end if;
  if public.maestro_run_invoicing()<>0 then
    raise exception 'Repeated scheduler run created a duplicate invoice'; end if;
  if (select count(*) from public.invoices where source='automatic'
    and teacher_id='20000000-0000-0000-0000-000000000001')<>1 then
    raise exception 'Automatic invoice uniqueness failed'; end if;
end;
$$;

-- Direct role and row policy checks. The student receives access only after
-- an explicit finance permission; parent A has a linked finance grant.
reset role;
select set_config('request.jwt.claim.role','authenticated',true);
insert into public.student_portal_access(teacher_id,student_id,user_id,
  enabled,view_balance) values (
  '20000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000011',
  '10000000-0000-0000-0000-000000000011',true,true)
on conflict (teacher_id,student_id) do update set
  user_id=excluded.user_id,enabled=true,view_balance=true;
set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000002',true);
do $$
begin
  if exists (select 1 from public.invoices where id=
    current_setting('maestro.test.invoice')::uuid) then
    raise exception 'Teacher B can read Teacher A invoice'; end if;
  begin
    perform public.maestro_finalize_invoice(current_setting('maestro.test.invoice')::uuid);
    raise exception 'Teacher B could finalize Teacher A invoice';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000011',true);
do $$
begin
  if (select count(*) from public.invoices)<>1 then
    raise exception 'Student A cannot see only own authorized invoice'; end if;
end;
$$;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000012',true);
do $$
begin
  if exists (select 1 from public.invoices where student_id=
    '30000000-0000-0000-0000-000000000011') then
    raise exception 'Student B can read Student A invoice'; end if;
end;
$$;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000021',true);
do $$
begin
  if (select count(*) from public.invoices)<>1 then
    raise exception 'Linked parent finance grant failed'; end if;
end;
$$;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000022',true);
do $$
begin
  if exists (select 1 from public.invoices) then
    raise exception 'Unrelated parent can read invoices'; end if;
end;
$$;

reset role;
update public.student_portal_access set view_balance=false,
  view_payments=false where teacher_id=
  '20000000-0000-0000-0000-000000000001' and student_id=
  '30000000-0000-0000-0000-000000000011';
set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000011',true);
do $$
begin
  if exists (select 1 from public.invoices) then
    raise exception 'Student permission revocation did not hide invoice'; end if;
end;
$$;
reset role;
update public.student_portal_access set view_balance=true
  where teacher_id='20000000-0000-0000-0000-000000000001'
    and student_id='30000000-0000-0000-0000-000000000011';
update public.parent_access set can_view_finances=false where teacher_id=
  '20000000-0000-0000-0000-000000000001' and student_id=
  '30000000-0000-0000-0000-000000000011' and parent_user_id=
  '10000000-0000-0000-0000-000000000021';
set local role authenticated;
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000021',true);
do $$
begin
  if exists (select 1 from public.invoices) then
    raise exception 'Parent permission revocation did not hide invoice'; end if;
end;
$$;
reset role;
update public.parent_access set can_view_finances=true where teacher_id=
  '20000000-0000-0000-0000-000000000001' and student_id=
  '30000000-0000-0000-0000-000000000011' and parent_user_id=
  '10000000-0000-0000-0000-000000000021';

-- A correction row reduces the allocation, leaving the original recorded
-- payment and invoice snapshot intact. It changes the existing balance only
-- by the correction amount, as it did before invoicing.
insert into public.payments(student_id,teacher_id,amount,currency,payment_date,
  method,correction_of) values (
  '30000000-0000-0000-0000-000000000011',
  '20000000-0000-0000-0000-000000000001',-20,'CAD',current_date,
  'CORRECTION','60000000-0000-0000-0000-000000000011');
do $$
begin
  if (select paid_cents from public.invoices where id=
    current_setting('maestro.test.invoice')::uuid)<>8000 then
    raise exception 'Correction consumed invoiced funds before unused credit'; end if;
end;
$$;
insert into public.payments(student_id,teacher_id,amount,currency,payment_date,
  method,correction_of) values (
  '30000000-0000-0000-0000-000000000011',
  '20000000-0000-0000-0000-000000000001',-20,'CAD',current_date,
  'CORRECTION','60000000-0000-0000-0000-000000000011');
do $$
begin
  if (select paid_cents from public.invoices where id=
    current_setting('maestro.test.invoice')::uuid)<>6000 then
    raise exception 'Correction did not reverse invoice allocation'; end if;
  if public.maestro_teacher_student_balance(
    '20000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000011')
    <>current_setting('maestro.test.balance_before')::numeric+40 then
    raise exception 'Correction changed the ledger by the wrong amount'; end if;
end;
$$;

update public.invoice_settings set reminders_enabled=true,
  reminder_offsets=array[0] where teacher_id=
  '20000000-0000-0000-0000-000000000001';
update public.invoices i set due_date=(now() at time zone t.timezone)::date
  from public.teachers t where t.id=i.teacher_id
    and i.id=current_setting('maestro.test.invoice')::uuid;
set local role service_role;
select set_config('request.jwt.claim.role','service_role',true);
select public.maestro_queue_invoice_reminders();
select public.maestro_queue_invoice_reminders();
do $$
begin
  if (select count(*) from public.invoice_delivery_logs where invoice_id=
    current_setting('maestro.test.invoice')::uuid and kind='reminder')<>1 then
    raise exception 'Duplicate reminder was queued'; end if;
end;
$$;

reset role;
insert into public.payments(student_id,teacher_id,amount,currency,payment_date,
  method) values (
  '30000000-0000-0000-0000-000000000011',
  '20000000-0000-0000-0000-000000000001',20,'CAD',current_date,'CASH');
set local role service_role;
select set_config('request.jwt.claim.role','service_role',true);
do $$
begin
  if public.maestro_claim_invoice_delivery() is not null then
    raise exception 'Reminder was delivered after full payment'; end if;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',
  '10000000-0000-0000-0000-000000000001',true);
select public.maestro_void_invoice(current_setting('maestro.test.invoice')::uuid,
  'Test correction and reissue');
do $$
begin
  if exists (select 1 from public.invoice_lesson_claims where invoice_id=
    current_setting('maestro.test.invoice')::uuid) then
    raise exception 'Voiding did not release lesson claims'; end if;
  if (select count(*) from public.invoice_events where invoice_id=
    current_setting('maestro.test.invoice')::uuid and event='voided')<>1 then
    raise exception 'Void audit event missing'; end if;
end;
$$;

rollback;
