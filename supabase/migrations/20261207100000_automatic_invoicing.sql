-- Invoices describe existing charges. They never write lessons or payments.
-- Monetary values are integer cents; existing numeric(12,2) values are
-- converted only in PostgreSQL, where the arithmetic is exact.
create table public.invoice_settings (
  teacher_id uuid primary key references public.teachers(id),
  enabled boolean not null default false,
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  studio_name text not null default '',
  billing_address text not null default '',
  contact_email text not null default '',
  phone text not null default '',
  logo_path text,
  number_prefix text not null default 'INV',
  next_number bigint not null default 1 check (next_number > 0),
  payment_instructions text not null default '',
  tax_basis_points integer not null default 0 check (tax_basis_points between 0 and 10000),
  tax_label text not null default '',
  frequency text not null default 'manual' check (frequency in
    ('after_lesson','weekly','biweekly','monthly','manual')),
  billing_day integer not null default 1 check (billing_day between 1 and 28),
  billing_anchor date,
  due_days integer not null default 15 check (due_days between 0 and 365),
  delivery_mode text not null default 'draft' check (delivery_mode in
    ('send','draft','manual')),
  include_completed boolean not null default true,
  include_missed boolean not null default true,
  include_cancelled boolean not null default false,
  include_future_prepaid boolean not null default false,
  reminders_enabled boolean not null default false,
  reminder_offsets integer[] not null default array[-3,0,3,7],
  updated_at timestamptz not null default now()
);

create table public.invoices (
  id uuid primary key default gen_random_uuid(),
  teacher_id uuid not null references public.teachers(id),
  student_id uuid not null references public.students(id),
  source text not null check (source in ('manual','automatic')),
  trigger_lesson_id uuid references public.lessons(id),
  period_start date not null,
  period_end date not null,
  issue_date date,
  due_date date,
  invoice_number text,
  status text not null default 'draft' check (status in
    ('draft','issued','partially_paid','paid','overdue','void')),
  delivery_status text not null default 'pending' check (delivery_status in
    ('pending','sent','failed')),
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  studio_snapshot jsonb not null default '{}'::jsonb,
  student_snapshot jsonb not null default '{}'::jsonb,
  recipient_snapshot jsonb not null default '{}'::jsonb,
  payment_instructions text not null default '',
  subtotal_cents bigint not null default 0,
  discount_cents bigint not null default 0,
  tax_cents bigint not null default 0,
  total_cents bigint not null default 0,
  paid_cents bigint not null default 0,
  void_reason text,
  finalized_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (period_start <= period_end),
  check (subtotal_cents >= 0 and discount_cents >= 0 and tax_cents >= 0
    and total_cents >= 0 and paid_cents >= 0 and paid_cents <= total_cents),
  foreign key (teacher_id, student_id)
    references public.teacher_students(teacher_id, student_id),
  unique (teacher_id, invoice_number)
);
create unique index invoices_automatic_period on public.invoices
  (teacher_id, student_id, period_start, period_end)
  where source = 'automatic' and trigger_lesson_id is null;
create unique index invoices_automatic_lesson on public.invoices(trigger_lesson_id)
  where source = 'automatic' and trigger_lesson_id is not null;
create index invoices_teacher_history on public.invoices
  (teacher_id, created_at desc, id);
create index invoices_student_history on public.invoices
  (student_id, created_at desc, id);
create index invoices_due on public.invoices (due_date)
  where status in ('issued','partially_paid','overdue');

create table public.invoice_items (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.invoices(id),
  lesson_id uuid references public.lessons(id),
  kind text not null check (kind in ('lesson','service','discount')),
  description text not null,
  service_date date,
  duration_minutes integer,
  quantity integer not null default 1 check (quantity between 1 and 10000),
  unit_cents bigint not null check (unit_cents >= 0),
  amount_cents bigint generated always as (quantity * unit_cents) stored,
  created_at timestamptz not null default now(),
  check ((kind = 'lesson') = (lesson_id is not null))
);
create index invoice_items_invoice on public.invoice_items(invoice_id);
create unique index invoice_items_one_lesson on public.invoice_items
  (invoice_id,lesson_id) where lesson_id is not null;

-- Claims are retained for the lifetime of a finalized, non-voided invoice.
-- A unique key protects against concurrent finalization across periods.
create table public.invoice_lesson_claims (
  lesson_id uuid primary key references public.lessons(id),
  invoice_id uuid not null references public.invoices(id)
);
create index invoice_lesson_claims_invoice on public.invoice_lesson_claims(invoice_id);

create function public.maestro_guard_invoiced_lesson()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists(select 1 from public.invoice_lesson_claims where lesson_id=old.id)
    and (new.price is distinct from old.price
      or new.lesson_date is distinct from old.lesson_date
      or new.student_id is distinct from old.student_id
      or new.teacher_id is distinct from old.teacher_id
      or (old.status in ('NOTHING','PRESENT','ABSENT')) <>
         (new.status in ('NOTHING','PRESENT','ABSENT'))) then
    raise exception 'Void the invoice before changing an invoiced lesson charge';
  end if;
  return new;
end;
$$;
create trigger invoiced_lesson_guard before update on public.lessons
  for each row execute function public.maestro_guard_invoiced_lesson();

create table public.invoice_payment_allocations (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.invoices(id),
  payment_id uuid not null references public.payments(id),
  amount_cents bigint not null check (amount_cents > 0),
  created_at timestamptz not null default now(),
  unique (invoice_id, payment_id)
);
create index invoice_allocations_payment on public.invoice_payment_allocations(payment_id);

create function public.maestro_guard_invoice_allocation()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_i public.invoices%rowtype; v_p public.payments%rowtype;
  v_used bigint; v_invoice_used bigint; v_total_available bigint;
  v_delta bigint;
begin
  if tg_op='UPDATE' and (new.invoice_id<>old.invoice_id
    or new.payment_id<>old.payment_id) then
    raise exception 'Allocation identity cannot change'; end if;
  v_delta:=new.amount_cents-case when tg_op='UPDATE' then old.amount_cents else 0 end;
  select * into v_i from public.invoices where id=new.invoice_id;
  if v_i.id is null then raise exception 'Invoice not found'; end if;
  perform 1 from public.students where id=v_i.student_id for update;
  select * into v_p from public.payments where id=new.payment_id for update;
  select * into v_i from public.invoices where id=new.invoice_id for update;
  if v_p.id is null or v_i.status in ('draft','void')
    or v_i.teacher_id<>v_p.teacher_id or v_i.student_id<>v_p.student_id
    or v_i.currency<>v_p.currency or v_p.amount<=0 then
    raise exception 'Invalid invoice payment relationship'; end if;
  if v_delta>0 then
    select coalesce(sum(amount_cents),0) into v_used
      from public.invoice_payment_allocations where payment_id=new.payment_id;
    select coalesce(sum(amount_cents),0) into v_invoice_used
      from public.invoice_payment_allocations where invoice_id=new.invoice_id;
    select (coalesce(sum(amount),0)*100)::bigint
      - coalesce((select sum(a.amount_cents) from public.invoice_payment_allocations a
        join public.payments ap on ap.id=a.payment_id
        where ap.teacher_id=v_i.teacher_id and ap.student_id=v_i.student_id
          and ap.currency=v_i.currency),0)
      into v_total_available from public.payments
      where teacher_id=v_i.teacher_id and student_id=v_i.student_id
        and currency=v_i.currency;
    if v_used+v_delta>(v_p.amount*100)::bigint
      - coalesce((select sum((-c.amount*100)::bigint) from public.payments c
        where c.correction_of=v_p.id and c.amount<0),0)
      or v_invoice_used+v_delta>v_i.total_cents
      or v_delta>v_total_available then
      raise exception 'Allocation exceeds available amount'; end if;
  end if;
  return new;
end;
$$;
create trigger invoice_allocation_guard before insert or update
  on public.invoice_payment_allocations for each row
  execute function public.maestro_guard_invoice_allocation();

create table public.invoice_events (
  id bigint generated always as identity primary key,
  invoice_id uuid references public.invoices(id),
  teacher_id uuid not null references public.teachers(id),
  actor_user_id uuid,
  event text not null,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index invoice_events_invoice on public.invoice_events(invoice_id, created_at);

create table public.invoice_delivery_logs (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.invoices(id),
  kind text not null check (kind in ('invoice','reminder','resend')),
  reminder_offset integer,
  recipient_email text not null,
  status text not null default 'pending' check (status in ('pending','sending','sent','failed')),
  attempts integer not null default 0,
  remaining_cents bigint,
  provider_id text,
  last_error text,
  claimed_at timestamptz,
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  unique (invoice_id, kind, reminder_offset)
);
create unique index invoice_delivery_once on public.invoice_delivery_logs(invoice_id)
  where kind = 'invoice';
create index invoice_delivery_pending on public.invoice_delivery_logs(status, created_at)
  where status in ('pending','failed');

create table public.invoice_notifications (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null unique references public.invoice_delivery_logs(id),
  invoice_id uuid not null references public.invoices(id),
  recipient_user_id uuid not null references public.profiles(id),
  kind text not null check (kind in ('invoice','reminder','resend')),
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index invoice_notifications_recipient on public.invoice_notifications
  (recipient_user_id,created_at desc);

create function public.maestro_invoice_notify()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_i public.invoices%rowtype;
begin
  select * into v_i from public.invoices where id=new.invoice_id;
  if nullif(v_i.recipient_snapshot->>'userId','') is not null then
    insert into public.invoice_notifications(delivery_id,invoice_id,
      recipient_user_id,kind)
    values(new.id,new.invoice_id,
      (v_i.recipient_snapshot->>'userId')::uuid,new.kind);
  end if;
  return new;
end;
$$;
create trigger invoice_delivery_notify after insert on public.invoice_delivery_logs
  for each row execute function public.maestro_invoice_notify();

create function public.maestro_can_read_invoice(p_teacher uuid, p_student uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and (
    (p_teacher = public.maestro_current_teacher_id() and exists (
      select 1 from public.teacher_students ts where ts.teacher_id = p_teacher
        and ts.student_id = p_student and ts.active))
    or exists (select 1 from public.student_portal_access a
      join public.teacher_students ts on ts.teacher_id = a.teacher_id
        and ts.student_id = a.student_id and ts.active
      where a.teacher_id = p_teacher and a.student_id = p_student
        and a.user_id = auth.uid() and a.enabled
        and (a.view_payments or a.view_balance))
    or public.maestro_parent_finance_grant(p_teacher, p_student));
$$;
revoke all on function public.maestro_can_read_invoice(uuid,uuid) from public;
grant execute on function public.maestro_can_read_invoice(uuid,uuid) to authenticated;

alter table public.invoice_settings enable row level security;
alter table public.invoices enable row level security;
alter table public.invoice_items enable row level security;
alter table public.invoice_lesson_claims enable row level security;
alter table public.invoice_payment_allocations enable row level security;
alter table public.invoice_events enable row level security;
alter table public.invoice_delivery_logs enable row level security;
alter table public.invoice_notifications enable row level security;
create policy invoice_settings_teacher on public.invoice_settings for select to authenticated
  using (teacher_id = public.maestro_current_teacher_id());
create policy invoices_read on public.invoices for select to authenticated
  using (status <> 'draft' and status <> 'void'
    and public.maestro_can_read_invoice(teacher_id, student_id)
    or teacher_id = public.maestro_current_teacher_id());
create policy invoice_items_read on public.invoice_items for select to authenticated
  using (exists (select 1 from public.invoices i where i.id = invoice_id
    and (i.teacher_id = public.maestro_current_teacher_id()
      or (i.status <> 'draft' and i.status <> 'void'
        and public.maestro_can_read_invoice(i.teacher_id,i.student_id)))));
create policy invoice_allocations_read on public.invoice_payment_allocations
  for select to authenticated using (exists (select 1 from public.invoices i
    where i.id = invoice_id and (i.teacher_id = public.maestro_current_teacher_id()
      or (i.status <> 'draft' and i.status <> 'void'
        and public.maestro_can_read_invoice(i.teacher_id,i.student_id)))));
create policy invoice_events_teacher on public.invoice_events for select to authenticated
  using (teacher_id = public.maestro_current_teacher_id());
create policy invoice_delivery_teacher on public.invoice_delivery_logs for select to authenticated
  using (exists (select 1 from public.invoices i where i.id = invoice_id
    and i.teacher_id = public.maestro_current_teacher_id()));
create policy invoice_notifications_recipient on public.invoice_notifications
  for select to authenticated using (recipient_user_id=auth.uid()
    and exists (select 1 from public.invoices i where i.id=invoice_id
      and i.status not in ('draft','void')
      and (invoice_notifications.kind<>'reminder'
        or i.paid_cents<i.total_cents)
      and public.maestro_can_read_invoice(i.teacher_id,i.student_id)));
revoke all on public.invoice_settings, public.invoices, public.invoice_items,
  public.invoice_lesson_claims, public.invoice_payment_allocations,
  public.invoice_events, public.invoice_delivery_logs,
  public.invoice_notifications from public, anon, authenticated;
grant select on public.invoice_settings, public.invoices, public.invoice_items,
  public.invoice_payment_allocations, public.invoice_events,
  public.invoice_delivery_logs, public.invoice_notifications to authenticated;

-- Teacher settings are narrow and server-validated. No direct table writes.
create function public.maestro_save_invoice_settings(p_settings jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_teacher uuid := public.maestro_current_teacher_id();
  v_currency text; v_offsets integer[]; v_next bigint;
begin
  if v_teacher is null then raise exception 'Teacher required' using errcode='42501'; end if;
  if coalesce((p_settings->>'includeCancelled')::boolean,false) then
    raise exception 'The current Maestro balance policy does not charge cancelled lessons';
  end if;
  select coalesce(nullif(p_settings->>'currency',''), t.currency) into v_currency
    from public.teachers t where t.id = v_teacher;
  if v_currency !~ '^[A-Z]{3}$' or v_currency <>
    (select currency from public.teachers where id=v_teacher) then
    raise exception 'Invoice currency must match the studio currency'; end if;
  if length(coalesce(p_settings->>'numberPrefix','INV'))>12
    or coalesce(p_settings->>'numberPrefix','INV') !~ '^[A-Za-z0-9_-]+$' then
    raise exception 'Invalid invoice prefix'; end if;
  v_next:=coalesce((p_settings->>'nextNumber')::bigint,1);
  if v_next<1 then raise exception 'Invoice number must be positive'; end if;
  select coalesce(array_agg(value::integer), array[-3,0,3,7]) into v_offsets
    from jsonb_array_elements_text(coalesce(p_settings->'reminderOffsets','[-3,0,3,7]'::jsonb));
  if cardinality(v_offsets) > 12 or exists (select 1 from unnest(v_offsets) x
    where x < -30 or x > 90) then raise exception 'Invalid reminder offsets'; end if;
  insert into public.invoice_settings as s(teacher_id,currency,enabled,studio_name,
    billing_address,contact_email,phone,logo_path,number_prefix,next_number,payment_instructions,
    tax_basis_points,tax_label,frequency,billing_day,billing_anchor,due_days,
    delivery_mode,include_completed,include_missed,include_cancelled,include_future_prepaid,
    reminders_enabled,reminder_offsets)
  values (v_teacher,v_currency,coalesce((p_settings->>'enabled')::boolean,false),
    coalesce(p_settings->>'studioName',''),coalesce(p_settings->>'billingAddress',''),
    coalesce(p_settings->>'contactEmail',''),coalesce(p_settings->>'phone',''),
    nullif(p_settings->>'logoPath',''),coalesce(nullif(p_settings->>'numberPrefix',''),'INV'),
    v_next,
    coalesce(p_settings->>'paymentInstructions',''),
    coalesce((p_settings->>'taxBasisPoints')::integer,0),
    coalesce(p_settings->>'taxLabel',''),
    coalesce(p_settings->>'frequency','manual'),
    coalesce((p_settings->>'billingDay')::integer,1),
    nullif(p_settings->>'billingAnchor','')::date,
    coalesce((p_settings->>'dueDays')::integer,15),
    coalesce(p_settings->>'deliveryMode','draft'),
    coalesce((p_settings->>'includeCompleted')::boolean,true),
    coalesce((p_settings->>'includeMissed')::boolean,true),
    coalesce((p_settings->>'includeCancelled')::boolean,false),
    coalesce((p_settings->>'includeFuturePrepaid')::boolean,false),
    coalesce((p_settings->>'remindersEnabled')::boolean,false),v_offsets)
  on conflict (teacher_id) do update set currency=excluded.currency,
    enabled=excluded.enabled,studio_name=excluded.studio_name,
    billing_address=excluded.billing_address,contact_email=excluded.contact_email,
    phone=excluded.phone,logo_path=excluded.logo_path,
    number_prefix=excluded.number_prefix,
    next_number=greatest(s.next_number,excluded.next_number),
    payment_instructions=excluded.payment_instructions,
    tax_basis_points=excluded.tax_basis_points,tax_label=excluded.tax_label,
    frequency=excluded.frequency,billing_day=excluded.billing_day,
    billing_anchor=excluded.billing_anchor,due_days=excluded.due_days,
    delivery_mode=excluded.delivery_mode,include_completed=excluded.include_completed,
    include_missed=excluded.include_missed,include_cancelled=excluded.include_cancelled,
    include_future_prepaid=excluded.include_future_prepaid,
    reminders_enabled=excluded.reminders_enabled,reminder_offsets=excluded.reminder_offsets,
    updated_at=now();
  insert into public.invoice_events(teacher_id,actor_user_id,event)
    values(v_teacher,auth.uid(),'settings_updated');
  return (select to_jsonb(s) from public.invoice_settings s where teacher_id=v_teacher);
end;
$$;
revoke all on function public.maestro_save_invoice_settings(jsonb) from public;
grant execute on function public.maestro_save_invoice_settings(jsonb) to authenticated;

-- Only lesson fees already counted in the existing balance are eligible.
create function public.maestro_invoice_lesson_eligible(p_lesson public.lessons,
  p_settings public.invoice_settings)
returns boolean language sql stable set search_path = '' as $$
  select (p_lesson).price > 0 and (p_lesson).lesson_date is not null
    and ((p_lesson).lesson_date <= (now() at time zone
      (select timezone from public.teachers where id=(p_settings).teacher_id))::date
      or (p_settings).include_future_prepaid)
    and ((p_lesson).status <> 'NOTHING'
      or (p_lesson).lesson_date < (now() at time zone
        (select timezone from public.teachers
          where id=(p_settings).teacher_id))::date
      or (p_settings).include_future_prepaid)
    and (((p_lesson).status = 'PRESENT' and (p_settings).include_completed)
      or ((p_lesson).status = 'ABSENT' and (p_settings).include_missed)
      or ((p_lesson).status = 'NOTHING' and (p_settings).include_completed))
    -- CANCELED/MOVED are excluded by the existing balance policy.
$$;
revoke all on function public.maestro_invoice_lesson_eligible(public.lessons,public.invoice_settings) from public;

create function public.maestro_invoice_refresh(p_invoice uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v public.invoices%rowtype; v_paid bigint;
begin
  select * into v from public.invoices where id=p_invoice for update;
  if v.id is null or v.status in ('draft','void') then return; end if;
  select coalesce(sum(amount_cents),0) into v_paid
    from public.invoice_payment_allocations where invoice_id=p_invoice;
  update public.invoices set paid_cents=v_paid,
    status=case when v_paid >= v.total_cents then 'paid'
      when v.due_date < (now() at time zone
        (select timezone from public.teachers where id=v.teacher_id))::date
        then 'overdue'
      when v_paid > 0 then 'partially_paid' else 'issued' end,
    updated_at=now() where id=p_invoice;
end;
$$;
revoke all on function public.maestro_invoice_refresh(uuid) from public,anon,authenticated;

-- All allocations lock the payment, then the invoice. Total payment and
-- invoice capacities are checked in the same transaction as the insert.
create function public.maestro_allocate_invoice_payment(p_invoice uuid,
  p_payment uuid,p_cents bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare v_i public.invoices%rowtype; v_p public.payments%rowtype;
  v_used bigint; v_invoice_used bigint; v_total_available bigint;
begin
  if p_cents is null or p_cents <= 0 then raise exception 'Positive amount required'; end if;
  select * into v_i from public.invoices where id=p_invoice;
  if v_i.id is null then raise exception 'Invoice access denied' using errcode='42501'; end if;
  perform 1 from public.students where id=v_i.student_id for update;
  select * into v_p from public.payments where id=p_payment for update;
  select * into v_i from public.invoices where id=p_invoice for update;
  if v_p.id is null or v_i.id is null or auth.uid() is null
    or v_i.teacher_id is distinct from public.maestro_current_teacher_id()
    or v_i.status in ('draft','void') or v_p.teacher_id <> v_i.teacher_id
    or v_p.student_id <> v_i.student_id or v_p.currency <> v_i.currency
    or v_p.amount <= 0 then raise exception 'Allocation access denied' using errcode='42501'; end if;
  select coalesce(sum(amount_cents),0) into v_used from public.invoice_payment_allocations
    where payment_id=p_payment;
  select coalesce(sum(amount_cents),0) into v_invoice_used from public.invoice_payment_allocations
    where invoice_id=p_invoice;
  select (coalesce(sum(p.amount),0)*100)::bigint
    - coalesce((select sum(a.amount_cents) from public.invoice_payment_allocations a
      join public.payments ap on ap.id=a.payment_id
      where ap.teacher_id=v_i.teacher_id and ap.student_id=v_i.student_id
        and ap.currency=v_i.currency),0)
    into v_total_available from public.payments p
    where p.teacher_id=v_i.teacher_id and p.student_id=v_i.student_id
      and p.currency=v_i.currency;
  if v_used+p_cents > (v_p.amount*100)::bigint
      - coalesce((select sum((-c.amount*100)::bigint) from public.payments c
        where c.correction_of=v_p.id and c.amount<0),0)
    or p_cents>v_total_available
    or v_invoice_used+p_cents > v_i.total_cents then
    raise exception 'Allocation exceeds available amount'; end if;
  insert into public.invoice_payment_allocations(invoice_id,payment_id,amount_cents)
    values(p_invoice,p_payment,p_cents);
  perform public.maestro_invoice_refresh(p_invoice);
  insert into public.invoice_events(invoice_id,teacher_id,actor_user_id,event,details)
    values(p_invoice,v_i.teacher_id,auth.uid(),'payment_allocated',
      jsonb_build_object('paymentId',p_payment,'amountCents',p_cents));
end;
$$;
revoke all on function public.maestro_allocate_invoice_payment(uuid,uuid,bigint) from public;
grant execute on function public.maestro_allocate_invoice_payment(uuid,uuid,bigint) to authenticated;

create function public.maestro_invoice_autocredit(p_invoice uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_i public.invoices%rowtype; v_p public.payments%rowtype;
  v_free bigint; v_take bigint; v_unlinked_reversal bigint;
begin
  select * into v_i from public.invoices where id=p_invoice for update;
  if v_i.status in ('draft','void','paid') then return; end if;
  select coalesce(sum((-amount*100)::bigint),0) into v_unlinked_reversal
    from public.payments where teacher_id=v_i.teacher_id and student_id=v_i.student_id
      and currency=v_i.currency and amount<0 and correction_of is null;
  for v_p in select * from public.payments where teacher_id=v_i.teacher_id
    and student_id=v_i.student_id and currency=v_i.currency and amount>0
    order by payment_date nulls last,created_at,id for update loop
    select (v_p.amount*100)::bigint-coalesce(sum(a.amount_cents),0) into v_free
      from public.invoice_payment_allocations a where a.payment_id=v_p.id;
    v_free:=greatest(0,v_free-coalesce((select sum((-c.amount*100)::bigint)
      from public.payments c where c.correction_of=v_p.id and c.amount<0),0));
    v_take:=least(v_free,v_unlinked_reversal);
    v_free:=v_free-v_take;
    v_unlinked_reversal:=v_unlinked_reversal-v_take;
    v_take:=least(v_free,v_i.total_cents-v_i.paid_cents);
    if v_take > 0 then
      insert into public.invoice_payment_allocations(invoice_id,payment_id,amount_cents)
        values(p_invoice,v_p.id,v_take) on conflict do nothing;
      perform public.maestro_invoice_refresh(p_invoice);
      select * into v_i from public.invoices where id=p_invoice;
    end if;
    exit when v_i.paid_cents >= v_i.total_cents;
  end loop;
end;
$$;
revoke all on function public.maestro_invoice_autocredit(uuid) from public,anon,authenticated;

create function public.maestro_invoice_payment_insert()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_a public.invoice_payment_allocations%rowtype;
  v_reverse bigint; v_take bigint; v_unallocated bigint;
begin
  perform 1 from public.students where id=new.student_id for update;
  if new.amount > 0 then
    for v_id in select id from public.invoices where teacher_id=new.teacher_id
      and student_id=new.student_id and currency=new.currency
      and status in ('issued','partially_paid','overdue')
      order by due_date,id loop
      perform public.maestro_invoice_autocredit(v_id);
    end loop;
  elsif new.amount < 0 then
    v_reverse:=(-new.amount*100)::bigint;
    -- A correction first consumes credit that has not been allocated to an
    -- invoice. Only the remainder can reduce an invoice's paid amount.
    if new.correction_of is not null then
      select greatest(0,(p.amount*100)::bigint
        - coalesce((select sum(a.amount_cents)
            from public.invoice_payment_allocations a
            where a.payment_id=p.id),0)
        - coalesce((select sum((-c.amount*100)::bigint)
            from public.payments c where c.correction_of=p.id
              and c.amount<0 and c.id<>new.id),0))
        into v_unallocated from public.payments p
        where p.id=new.correction_of for update;
    else
      select greatest(0,(coalesce(sum(p.amount),0)*100)::bigint
        - coalesce((select sum(a.amount_cents)
            from public.invoice_payment_allocations a
            join public.payments ap on ap.id=a.payment_id
            where ap.teacher_id=new.teacher_id
              and ap.student_id=new.student_id
              and ap.currency=new.currency),0))
        into v_unallocated from public.payments p
        where p.teacher_id=new.teacher_id and p.student_id=new.student_id
          and p.currency=new.currency and p.id<>new.id;
    end if;
    v_reverse:=greatest(0,v_reverse-coalesce(v_unallocated,0));
    if v_reverse=0 then return new; end if;
    for v_a in select a.* from public.invoice_payment_allocations a
      join public.invoices i on i.id=a.invoice_id
      join public.payments p on p.id=a.payment_id
      where i.teacher_id=new.teacher_id and i.student_id=new.student_id
        and p.currency=new.currency
        and (new.correction_of is null or a.payment_id=new.correction_of)
      order by a.created_at desc,a.id desc for update of a loop
      v_take:=least(v_a.amount_cents,v_reverse);
      if v_take=v_a.amount_cents then
        delete from public.invoice_payment_allocations where id=v_a.id;
      else
        update public.invoice_payment_allocations
          set amount_cents=amount_cents-v_take where id=v_a.id;
      end if;
      perform public.maestro_invoice_refresh(v_a.invoice_id);
      insert into public.invoice_events(invoice_id,teacher_id,actor_user_id,event,details)
        values(v_a.invoice_id,new.teacher_id,auth.uid(),'payment_reversed',
          jsonb_build_object('correctionPaymentId',new.id,'amountCents',v_take));
      v_reverse:=v_reverse-v_take;
      exit when v_reverse=0;
    end loop;
  end if;
  return new;
end;
$$;
create trigger invoice_payment_insert after insert on public.payments
  for each row execute function public.maestro_invoice_payment_insert();

create function public.maestro_invoice_recipient(p_teacher uuid,p_student uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_student public.students%rowtype; v_recipient jsonb;
begin
  select * into v_student from public.students where id=p_student;
  select jsonb_build_object('name',v_student.name,'email',u.email,
    'userId',a.user_id,'role','student') into v_recipient
    from public.student_portal_access a join auth.users u on u.id=a.user_id
    join public.teacher_students ts on ts.teacher_id=a.teacher_id
      and ts.student_id=a.student_id and ts.active
    where a.teacher_id=p_teacher and a.student_id=p_student and a.enabled
      and (a.view_payments or a.view_balance) limit 1;
  if v_recipient is null then
    select jsonb_build_object('name',p.display_name,'email',u.email,
      'userId',a.parent_user_id,'role','parent') into v_recipient
      from public.parent_access a
      join public.parent_students ps on ps.parent_user_id=a.parent_user_id
        and ps.student_id=a.student_id and ps.active and ps.can_view_finances
      join public.profiles p on p.id=a.parent_user_id
      join public.teacher_students ts on ts.teacher_id=a.teacher_id
        and ts.student_id=a.student_id and ts.active
      join auth.users u on u.id=a.parent_user_id
      where a.teacher_id=p_teacher and a.student_id=p_student and a.active
        and a.can_view_finances order by a.parent_user_id limit 1;
  end if;
  return coalesce(v_recipient,jsonb_build_object('name',v_student.name));
end;
$$;
revoke all on function public.maestro_invoice_recipient(uuid,uuid)
  from public,anon,authenticated;

create function public.maestro_invoice_build(p_teacher uuid,p_student uuid,
  p_start date,p_end date,p_source text,p_only_lesson uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_settings public.invoice_settings%rowtype; v_student public.students%rowtype;
  v_invoice uuid; v_l public.lessons%rowtype; v_t public.teachers%rowtype;
  v_recipient jsonb;
begin
  select * into v_t from public.teachers where id=p_teacher;
  select * into v_student from public.students where id=p_student;
  select * into v_settings from public.invoice_settings where teacher_id=p_teacher;
  if v_settings.teacher_id is null then
    insert into public.invoice_settings(teacher_id,currency)
      values(p_teacher,v_t.currency) on conflict do nothing;
    select * into v_settings from public.invoice_settings where teacher_id=p_teacher;
  end if;
  if v_settings.currency<>v_t.currency then
    raise exception 'Update invoicing settings to match the studio currency';
  end if;
  if p_start is null or p_end is null or p_start>p_end
    or (p_end>(now() at time zone v_t.timezone)::date and not v_settings.include_future_prepaid)
    or p_start < current_date-3660 then raise exception 'Invalid billing period'; end if;
  if not exists (select 1 from public.teacher_students where teacher_id=p_teacher
    and student_id=p_student and active) then raise exception 'Student access denied' using errcode='42501'; end if;
  v_recipient:=public.maestro_invoice_recipient(p_teacher,p_student);
  insert into public.invoices(teacher_id,student_id,source,trigger_lesson_id,
    period_start,period_end,
    currency,studio_snapshot,student_snapshot,recipient_snapshot,payment_instructions)
  values(p_teacher,p_student,p_source,p_only_lesson,p_start,p_end,v_settings.currency,
    jsonb_build_object('name',coalesce(nullif(v_settings.studio_name,''),nullif(v_t.studio_name,''),v_t.name),
      'address',v_settings.billing_address,'email',v_settings.contact_email,
      'phone',v_settings.phone,'logoPath',v_settings.logo_path,
      'taxLabel',v_settings.tax_label,
      'taxBasisPoints',v_settings.tax_basis_points),
    jsonb_build_object('name',v_student.name,'email',v_student.email),
    v_recipient,
    v_settings.payment_instructions)
  on conflict do nothing returning id into v_invoice;
  if v_invoice is null then return null; end if;
  for v_l in select l.* from public.lessons l where l.teacher_id=p_teacher
    and l.student_id=p_student and l.lesson_date between p_start and p_end
    and (p_only_lesson is null or l.id=p_only_lesson)
    and not exists (select 1 from public.invoice_lesson_claims c where c.lesson_id=l.id)
    order by l.lesson_date,l.id loop
    if public.maestro_invoice_lesson_eligible(v_l,v_settings) then
      insert into public.invoice_items(invoice_id,lesson_id,kind,description,
        service_date,duration_minutes,unit_cents)
      values(v_invoice,v_l.id,'lesson',v_l.title,v_l.lesson_date,
        v_l.duration_minutes,(v_l.price*100)::bigint);
    end if;
  end loop;
  if not exists (select 1 from public.invoice_items where invoice_id=v_invoice) then
    delete from public.invoices where id=v_invoice;
    return null;
  end if;
  insert into public.invoice_events(invoice_id,teacher_id,actor_user_id,event)
    values(v_invoice,p_teacher,auth.uid(),'created');
  return v_invoice;
end;
$$;
revoke all on function public.maestro_invoice_build(uuid,uuid,date,date,text,uuid) from public,anon,authenticated;

create function public.maestro_create_invoice(p_student_app_id bigint,
  p_start date,p_end date)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_teacher uuid:=public.maestro_current_teacher_id(); v_student uuid;
begin
  if v_teacher is null then raise exception 'Teacher required' using errcode='42501'; end if;
  select id into v_student from public.students where app_id=p_student_app_id;
  return public.maestro_invoice_build(v_teacher,v_student,p_start,p_end,'manual',null);
end;
$$;
revoke all on function public.maestro_create_invoice(bigint,date,date) from public;
grant execute on function public.maestro_create_invoice(bigint,date,date) to authenticated;

create function public.maestro_finalize_invoice(p_invoice uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare v_i public.invoices%rowtype; v_s public.invoice_settings%rowtype;
  v_item public.invoice_items%rowtype; v_l public.lessons%rowtype;
  v_student public.students%rowtype; v_t public.teachers%rowtype;
  v_sub bigint; v_discount bigint; v_tax bigint; v_total bigint;
  v_number text; v_local_date date;
begin
  select * into v_i from public.invoices where id=p_invoice;
  if v_i.id is null then raise exception 'Invoice access denied' using errcode='42501'; end if;
  select * into v_s from public.invoice_settings where teacher_id=v_i.teacher_id for update;
  perform 1 from public.students where id=v_i.student_id for update;
  select * into v_i from public.invoices where id=p_invoice for update;
  if v_i.id is null or not coalesce(auth.role()='service_role'
    or (auth.uid() is not null and
      v_i.teacher_id=public.maestro_current_teacher_id()),false) then
    raise exception 'Invoice access denied' using errcode='42501'; end if;
  if v_i.status <> 'draft' then raise exception 'Only drafts can be finalized'; end if;
  select * into v_t from public.teachers where id=v_i.teacher_id;
  if v_i.currency<>v_s.currency or v_s.currency<>v_t.currency then
    raise exception 'Invoice currency no longer matches the studio currency'; end if;
  for v_item in select * from public.invoice_items where invoice_id=p_invoice loop
    if v_item.lesson_id is not null then
      select * into v_l from public.lessons where id=v_item.lesson_id for update;
      if v_l.id is null or v_l.student_id <> v_i.student_id
        or v_l.teacher_id <> v_i.teacher_id
        or not public.maestro_invoice_lesson_eligible(v_l,v_s)
        or v_l.lesson_date not between v_i.period_start and v_i.period_end
        or (v_l.price*100)::bigint <> v_item.unit_cents then
        raise exception 'Lesson charge changed; rebuild this draft'; end if;
      insert into public.invoice_lesson_claims(lesson_id,invoice_id)
        values(v_l.id,p_invoice);
      update public.invoice_items set description=v_l.title,
        service_date=v_l.lesson_date,duration_minutes=v_l.duration_minutes
        where id=v_item.id;
    end if;
  end loop;
  select coalesce(sum(amount_cents) filter(where kind <> 'discount'),0),
    coalesce(sum(amount_cents) filter(where kind='discount'),0)
    into v_sub,v_discount from public.invoice_items where invoice_id=p_invoice;
  if v_sub <= 0 or v_discount>v_sub then raise exception 'Invoice total must be positive'; end if;
  -- Tax is an included portion of the existing charge. Adding tax on top
  -- would create a new debt outside Maestro's lesson/payment ledger.
  if v_discount<>0 then raise exception 'Discount requires a recorded financial adjustment'; end if;
  v_tax:=(v_sub*v_s.tax_basis_points+(10000+v_s.tax_basis_points)/2)
    /(10000+v_s.tax_basis_points);
  v_total:=v_sub;
  v_local_date:=(now() at time zone (select timezone from public.teachers where id=v_i.teacher_id))::date;
  v_number:=v_s.number_prefix||'-'||lpad(v_s.next_number::text,6,'0');
  update public.invoice_settings set next_number=next_number+1 where teacher_id=v_i.teacher_id;
  select * into v_student from public.students where id=v_i.student_id;
  update public.invoices set status='issued',invoice_number=v_number,
    issue_date=v_local_date,due_date=v_local_date+v_s.due_days,
    studio_snapshot=jsonb_build_object('name',coalesce(
      nullif(v_s.studio_name,''),nullif(v_t.studio_name,''),v_t.name),
      'address',v_s.billing_address,'email',v_s.contact_email,
      'phone',v_s.phone,'logoPath',v_s.logo_path,
      'taxLabel',v_s.tax_label,'taxBasisPoints',v_s.tax_basis_points),
    student_snapshot=jsonb_build_object('name',v_student.name,'email',v_student.email),
    recipient_snapshot=public.maestro_invoice_recipient(v_i.teacher_id,v_i.student_id),
    subtotal_cents=v_sub-v_tax,discount_cents=0,tax_cents=v_tax,
    total_cents=v_total,finalized_at=now(),updated_at=now()
    where id=p_invoice;
  perform public.maestro_invoice_autocredit(p_invoice);
  select * into v_i from public.invoices where id=p_invoice;
  insert into public.invoice_events(invoice_id,teacher_id,actor_user_id,event)
    values(p_invoice,v_i.teacher_id,auth.uid(),'finalized');
  if v_s.delivery_mode='send' then
    insert into public.invoice_delivery_logs(invoice_id,kind,recipient_email)
      select p_invoice,'invoice',v_i.recipient_snapshot->>'email'
      where nullif(v_i.recipient_snapshot->>'email','') is not null
      on conflict do nothing;
    if not found then
      update public.invoices set delivery_status='failed' where id=p_invoice;
      insert into public.invoice_events(invoice_id,teacher_id,event,details)
        values(p_invoice,v_i.teacher_id,'delivery_failed',
          '{"reason":"No authorized billing recipient"}'::jsonb);
    end if;
  end if;
  return v_number;
end;
$$;
revoke all on function public.maestro_finalize_invoice(uuid) from public;
grant execute on function public.maestro_finalize_invoice(uuid) to authenticated,service_role;

create function public.maestro_void_invoice(p_invoice uuid,p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_i public.invoices%rowtype;
begin
  select * into v_i from public.invoices where id=p_invoice for update;
  if v_i.id is null or auth.uid() is null
    or v_i.teacher_id is distinct from public.maestro_current_teacher_id()
    or v_i.status='void' or length(trim(coalesce(p_reason,'')))<5 then
    raise exception 'Cannot void invoice' using errcode='42501'; end if;
  delete from public.invoice_payment_allocations where invoice_id=p_invoice;
  update public.invoices set status='void',paid_cents=0,
    void_reason=p_reason,updated_at=now()
    where id=p_invoice;
  delete from public.invoice_lesson_claims where invoice_id=p_invoice;
  update public.invoice_delivery_logs set status='failed',attempts=5,
    last_error='Invoice voided' where invoice_id=p_invoice and status<>'sent';
  insert into public.invoice_events(invoice_id,teacher_id,actor_user_id,event,details)
    values(p_invoice,v_i.teacher_id,auth.uid(),'voided',
      jsonb_build_object('reason',p_reason,'releasedPaymentCents',v_i.paid_cents));
end;
$$;
revoke all on function public.maestro_void_invoice(uuid,text) from public;
grant execute on function public.maestro_void_invoice(uuid,text) to authenticated;

create function public.maestro_invoice_period(p_frequency text,p_today date,
  p_billing_day integer,p_anchor date)
returns daterange language plpgsql immutable set search_path = '' as $$
declare v_anchor date; v_days integer;
begin
  if p_frequency='after_lesson' then
    return daterange(p_today-1,p_today,'[)');
  elsif p_frequency in ('weekly','biweekly') then
    v_days:=case when p_frequency='weekly' then 7 else 14 end;
    v_anchor:=coalesce(p_anchor,date '2020-01-06'+(p_billing_day-1));
    if (p_today-v_anchor)%v_days=0 then
      return daterange(p_today-v_days,p_today,'[)');
    end if;
  elsif p_frequency='monthly' and
    extract(day from p_today)::integer=p_billing_day then
    return daterange((p_today-interval '1 month')::date,p_today,'[)');
  end if;
  return null;
end;
$$;
revoke all on function public.maestro_invoice_period(text,date,integer,date)
  from public,anon,authenticated;
grant execute on function public.maestro_invoice_period(text,date,integer,date)
  to service_role;

-- Server-only scheduler. Call daily from pg_cron or the invoice worker using
-- service_role. Per-teacher settings rows serialize concurrent runs.
create function public.maestro_run_invoicing()
returns integer language plpgsql security definer set search_path = '' as $$
declare v_s public.invoice_settings%rowtype; v_t public.teachers%rowtype;
  v_today date; v_start date; v_end date; v_student uuid; v_invoice uuid;
  v_lesson uuid;
  v_count integer:=0; v_period daterange;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Server only' using errcode='42501'; end if;
  update public.invoices i set status='overdue',updated_at=now()
    from public.teachers t where t.id=i.teacher_id
      and i.status in ('issued','partially_paid')
      and i.paid_cents<i.total_cents
      and i.due_date<(now() at time zone t.timezone)::date;
  for v_s in select * from public.invoice_settings where enabled
    and frequency<>'manual' and delivery_mode<>'manual'
    order by teacher_id for update skip locked loop
    select * into v_t from public.teachers where id=v_s.teacher_id;
    if v_t.status <> 'ACTIVE' then continue; end if;
    v_today:=(now() at time zone v_t.timezone)::date;
    v_period:=public.maestro_invoice_period(v_s.frequency,v_today,
      v_s.billing_day,v_s.billing_anchor);
    if v_period is null then continue; end if;
    v_start:=lower(v_period); v_end:=upper(v_period)-1;
    for v_student in select student_id from public.teacher_students
      where teacher_id=v_s.teacher_id and active loop
      if v_s.frequency='after_lesson' then
        for v_lesson in select l.id from public.lessons l
          where l.teacher_id=v_s.teacher_id and l.student_id=v_student
            and l.lesson_date=v_end loop
          begin
            v_invoice:=public.maestro_invoice_build(v_s.teacher_id,v_student,
              v_start,v_end,'automatic',v_lesson);
            if v_invoice is not null then
              if v_s.delivery_mode='send' then
                perform public.maestro_finalize_invoice(v_invoice);
              end if;
              v_count:=v_count+1;
            end if;
          exception when others then
            insert into public.invoice_events(teacher_id,event,details)
              values(v_s.teacher_id,'generation_failed',
                jsonb_build_object('studentId',v_student,'lessonId',v_lesson,
                  'error',sqlerrm));
          end;
        end loop;
      else
        begin
          v_invoice:=public.maestro_invoice_build(v_s.teacher_id,v_student,
            v_start,v_end,'automatic',null);
          if v_invoice is not null then
            if v_s.delivery_mode='send' then
              perform public.maestro_finalize_invoice(v_invoice);
            end if;
            v_count:=v_count+1;
          end if;
        exception when others then
          insert into public.invoice_events(teacher_id,event,details)
            values(v_s.teacher_id,'generation_failed',
              jsonb_build_object('studentId',v_student,'periodStart',v_start,
                'periodEnd',v_end,'error',sqlerrm));
        end;
      end if;
    end loop;
  end loop;
  return v_count;
end;
$$;
revoke all on function public.maestro_run_invoicing() from public,anon,authenticated;
grant execute on function public.maestro_run_invoicing() to service_role;

create function public.maestro_queue_invoice_reminders()
returns integer language plpgsql security definer set search_path = '' as $$
declare v_i public.invoices%rowtype; v_s public.invoice_settings%rowtype;
  v_offset integer; v_count integer:=0; v_today date;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Server only' using errcode='42501'; end if;
  for v_i in select * from public.invoices where status in
    ('issued','partially_paid','overdue') and paid_cents<total_cents
    for update loop
    select * into v_s from public.invoice_settings where teacher_id=v_i.teacher_id;
    if not v_s.reminders_enabled then continue; end if;
    v_today:=(now() at time zone (select timezone from public.teachers
      where id=v_i.teacher_id))::date;
    foreach v_offset in array v_s.reminder_offsets loop
      if v_today=v_i.due_date+v_offset then
        insert into public.invoice_delivery_logs(invoice_id,kind,reminder_offset,recipient_email)
        select v_i.id,'reminder',v_offset,v_i.recipient_snapshot->>'email'
        where nullif(v_i.recipient_snapshot->>'email','') is not null
          and not exists (select 1 from public.invoice_delivery_logs d
            where d.invoice_id=v_i.id and d.kind='reminder'
              and d.created_at>now()-interval '24 hours')
        on conflict do nothing;
        if found then v_count:=v_count+1; end if;
      end if;
    end loop;
  end loop;
  return v_count;
end;
$$;
revoke all on function public.maestro_queue_invoice_reminders() from public,anon,authenticated;
grant execute on function public.maestro_queue_invoice_reminders() to service_role;

-- Draft editing replaces the selected lesson set atomically. Lesson values
-- always come from the database, never client-supplied prices.
create function public.maestro_set_invoice_draft(p_invoice uuid,
  p_lesson_ids uuid[],p_instructions text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_i public.invoices%rowtype; v_s public.invoice_settings%rowtype;
  v_l public.lessons%rowtype; v_lesson uuid;
begin
  select * into v_i from public.invoices where id=p_invoice for update;
  if v_i.id is null or auth.uid() is null
    or v_i.teacher_id is distinct from public.maestro_current_teacher_id()
    or v_i.status <> 'draft' then raise exception 'Draft access denied' using errcode='42501'; end if;
  if cardinality(p_lesson_ids)>1000 then raise exception 'Too many lessons'; end if;
  select * into v_s from public.invoice_settings where teacher_id=v_i.teacher_id;
  delete from public.invoice_items where invoice_id=p_invoice;
  foreach v_lesson in array coalesce(p_lesson_ids,array[]::uuid[]) loop
    select * into v_l from public.lessons where id=v_lesson;
    if v_l.id is null or v_l.teacher_id<>v_i.teacher_id
      or v_l.student_id<>v_i.student_id
      or v_l.lesson_date not between v_i.period_start and v_i.period_end
      or not public.maestro_invoice_lesson_eligible(v_l,v_s)
      or exists(select 1 from public.invoice_lesson_claims c where c.lesson_id=v_l.id) then
      raise exception 'Lesson is not billable or already invoiced'; end if;
    insert into public.invoice_items(invoice_id,lesson_id,kind,description,
      service_date,duration_minutes,unit_cents)
    values(p_invoice,v_l.id,'lesson',v_l.title,v_l.lesson_date,
      v_l.duration_minutes,(v_l.price*100)::bigint);
  end loop;
  update public.invoices set payment_instructions=left(coalesce(p_instructions,''),4000),
    updated_at=now() where id=p_invoice;
  insert into public.invoice_events(invoice_id,teacher_id,actor_user_id,event)
    values(p_invoice,v_i.teacher_id,auth.uid(),'draft_edited');
end;
$$;
revoke all on function public.maestro_set_invoice_draft(uuid,uuid[],text) from public;
grant execute on function public.maestro_set_invoice_draft(uuid,uuid[],text) to authenticated;

create function public.maestro_resend_invoice(p_invoice uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_i public.invoices%rowtype; v_id uuid;
begin
  select * into v_i from public.invoices where id=p_invoice for update;
  if v_i.id is null or auth.uid() is null
    or v_i.teacher_id is distinct from public.maestro_current_teacher_id()
    or v_i.status in ('draft','void') then
    raise exception 'Invoice access denied' using errcode='42501'; end if;
  if nullif(v_i.recipient_snapshot->>'email','') is null then
    raise exception 'Recipient email is missing'; end if;
  if exists (select 1 from public.invoice_delivery_logs d
    where d.invoice_id=p_invoice and d.kind in ('invoice','resend')
      and d.created_at>now()-interval '5 minutes') then
    raise exception 'Wait five minutes before resending'; end if;
  insert into public.invoice_delivery_logs(invoice_id,kind,recipient_email)
    values(p_invoice,'resend',v_i.recipient_snapshot->>'email') returning id into v_id;
  update public.invoices set delivery_status='pending',updated_at=now()
    where id=p_invoice;
  insert into public.invoice_events(invoice_id,teacher_id,actor_user_id,event)
    values(p_invoice,v_i.teacher_id,auth.uid(),'resend_requested');
  return v_id;
end;
$$;
revoke all on function public.maestro_resend_invoice(uuid) from public;
grant execute on function public.maestro_resend_invoice(uuid) to authenticated;

create function public.maestro_send_invoice_reminder(p_invoice uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_i public.invoices%rowtype; v_id uuid; v_offset integer;
begin
  select * into v_i from public.invoices where id=p_invoice for update;
  if v_i.id is null or auth.uid() is null
    or v_i.teacher_id is distinct from public.maestro_current_teacher_id()
    or v_i.status not in ('issued','partially_paid','overdue')
    or v_i.paid_cents>=v_i.total_cents then
    raise exception 'Invoice is not eligible for a reminder' using errcode='42501'; end if;
  if nullif(v_i.recipient_snapshot->>'email','') is null then
    raise exception 'Recipient email is missing'; end if;
  if exists (select 1 from public.invoice_delivery_logs d
    where d.invoice_id=p_invoice and d.kind='reminder'
      and d.created_at>now()-interval '24 hours') then
    raise exception 'A reminder was already queued today'; end if;
  v_offset:=1000+((now() at time zone (select timezone from public.teachers
    where id=v_i.teacher_id))::date-v_i.due_date);
  insert into public.invoice_delivery_logs(invoice_id,kind,reminder_offset,
    recipient_email)
    values(p_invoice,'reminder',v_offset,v_i.recipient_snapshot->>'email')
    returning id into v_id;
  insert into public.invoice_events(invoice_id,teacher_id,actor_user_id,event)
    values(p_invoice,v_i.teacher_id,auth.uid(),'manual_reminder_requested');
  return v_id;
end;
$$;
revoke all on function public.maestro_send_invoice_reminder(uuid) from public;
grant execute on function public.maestro_send_invoice_reminder(uuid) to authenticated;

create function public.maestro_claim_invoice_delivery()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_d public.invoice_delivery_logs%rowtype; v_i public.invoices%rowtype;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Server only' using errcode='42501'; end if;
  -- Resend retains idempotency keys for 24 hours. An ambiguous delivery older
  -- than 23 hours requires a teacher-requested resend with a fresh log ID.
  update public.invoice_delivery_logs set status='failed',attempts=5,
    last_error='Delivery outcome uncertain; teacher review required'
    where status in ('sending','failed') and claimed_at<now()-interval '23 hours'
      and attempts<=5;
  select * into v_d from public.invoice_delivery_logs d
    where (d.status in ('pending','failed')
      or d.status='sending' and d.claimed_at<now()-interval '20 minutes')
      and d.attempts<5
      and (d.status<>'failed' or d.claimed_at<now()-interval '15 minutes')
    order by d.created_at,d.id for update skip locked limit 1;
  if v_d.id is null then return null; end if;
  select * into v_i from public.invoices where id=v_d.invoice_id for update;
  if v_i.status in ('draft','void')
    or coalesce(v_i.recipient_snapshot->>'role','') not in ('student','parent')
    or not exists (select 1 from auth.users u
      where u.id=(v_i.recipient_snapshot->>'userId')::uuid
        and lower(u.email)=lower(v_d.recipient_email))
    or (v_d.kind='reminder'
    and (v_i.paid_cents>=v_i.total_cents
      or (v_d.remaining_cents is not null and
        v_d.remaining_cents<>v_i.total_cents-v_i.paid_cents)))
    or (v_i.recipient_snapshot->>'role'='student' and not exists (
      select 1 from public.student_portal_access a
      join public.teacher_students ts on ts.teacher_id=a.teacher_id
        and ts.student_id=a.student_id and ts.active
      where a.teacher_id=v_i.teacher_id and a.student_id=v_i.student_id
        and a.user_id=(v_i.recipient_snapshot->>'userId')::uuid
        and a.enabled and (a.view_payments or a.view_balance)))
    or (v_i.recipient_snapshot->>'role'='parent' and not exists (
      select 1 from public.parent_access a
      join public.parent_students ps on ps.parent_user_id=a.parent_user_id
        and ps.student_id=a.student_id and ps.active and ps.can_view_finances
      where a.teacher_id=v_i.teacher_id and a.student_id=v_i.student_id
        and a.parent_user_id=(v_i.recipient_snapshot->>'userId')::uuid
        and a.active and a.can_view_finances)) then
    update public.invoice_delivery_logs set status='failed',attempts=5,
      last_error='Invoice no longer eligible' where id=v_d.id;
    if v_d.kind in ('invoice','resend') then
      update public.invoices set delivery_status='failed',updated_at=now()
        where id=v_i.id;
    end if;
    return null;
  end if;
  update public.invoice_delivery_logs set status='sending',attempts=attempts+1,
    claimed_at=now(),remaining_cents=coalesce(remaining_cents,
      v_i.total_cents-v_i.paid_cents) where id=v_d.id;
  return jsonb_build_object('id',v_d.id,'kind',v_d.kind,'invoiceId',v_i.id,
    'invoiceNumber',v_i.invoice_number,'studentName',v_i.student_snapshot->>'name',
    'studioName',v_i.studio_snapshot->>'name','recipient',v_d.recipient_email,
    'periodStart',v_i.period_start,'periodEnd',v_i.period_end,
    'dueDate',v_i.due_date,'currency',v_i.currency,
    'totalCents',v_i.total_cents::text,'remainingCents',
      coalesce(v_d.remaining_cents,v_i.total_cents-v_i.paid_cents)::text,
    'instructions',v_i.payment_instructions);
end;
$$;
revoke all on function public.maestro_claim_invoice_delivery() from public,anon,authenticated;
grant execute on function public.maestro_claim_invoice_delivery() to service_role;

create function public.maestro_finish_invoice_delivery(p_id uuid,p_provider text,
  p_error text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_d public.invoice_delivery_logs%rowtype; v_i public.invoices%rowtype;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Server only' using errcode='42501'; end if;
  select * into v_d from public.invoice_delivery_logs where id=p_id for update;
  if v_d.id is null or v_d.status<>'sending' then raise exception 'Delivery not claimed'; end if;
  select * into v_i from public.invoices where id=v_d.invoice_id;
  update public.invoice_delivery_logs set status=case when p_error is null then 'sent' else 'failed' end,
    provider_id=p_provider,last_error=left(p_error,500),
    sent_at=case when p_error is null then now() else null end where id=p_id;
  if v_d.kind in ('invoice','resend') then
    update public.invoices set delivery_status=case when p_error is null then 'sent' else 'failed' end,
      updated_at=now() where id=v_i.id;
  end if;
  insert into public.invoice_events(invoice_id,teacher_id,event,details)
    values(v_i.id,v_i.teacher_id,case when p_error is null then 'delivery_sent' else 'delivery_failed' end,
      jsonb_build_object('deliveryId',p_id,'kind',v_d.kind,'error',p_error));
end;
$$;
revoke all on function public.maestro_finish_invoice_delivery(uuid,text,text) from public,anon,authenticated;
grant execute on function public.maestro_finish_invoice_delivery(uuid,text,text) to service_role;

create function public.maestro_invoice_overview()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('currencies',coalesce(jsonb_agg(to_jsonb(grouped)
    order by grouped.currency),'[]'::jsonb)) from (
    select i.currency,
      coalesce(sum(i.total_cents),0) as "invoicedCents",
      coalesce(sum(i.paid_cents),0) as "receivedCents",
      coalesce(sum(i.total_cents-i.paid_cents),0) as "outstandingCents",
      coalesce(sum(i.total_cents-i.paid_cents)
        filter(where i.due_date<(now() at time zone t.timezone)::date),0)
        as "overdueCents",
      count(*) filter(where i.paid_cents<i.total_cents) as "unpaidCount"
    from public.invoices i join public.teachers t on t.id=i.teacher_id
    where i.teacher_id=public.maestro_current_teacher_id()
      and i.status not in ('draft','void')
    group by i.currency
  ) grouped;
$$;
revoke all on function public.maestro_invoice_overview() from public;
grant execute on function public.maestro_invoice_overview() to authenticated;
