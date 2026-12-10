-- Draft invoice items snapshot service dates too. Require the draft to be
-- removed or voided before changing a referenced lesson's schedule.
create function public.maestro_guard_rescheduled_invoice_item()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if (old.lesson_date is distinct from new.lesson_date
      or old.hour is distinct from new.hour)
      and exists (select 1 from public.invoice_items item
        join public.invoices invoice on invoice.id=item.invoice_id
        where item.lesson_id=old.id and invoice.status<>'void') then
    raise exception 'Remove or void the invoice before moving this lesson'
      using errcode='22023';
  end if;
  return new;
end;
$$;
revoke all on function public.maestro_guard_rescheduled_invoice_item()
  from public,anon,authenticated;
create trigger maestro_guard_rescheduled_invoice_item
  before update of lesson_date,hour on public.lessons
  for each row execute function public.maestro_guard_rescheduled_invoice_item();
