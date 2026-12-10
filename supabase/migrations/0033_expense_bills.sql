-- 0033: bills = expenses with a due date. Unpaid until paid_at is set.
-- Existing expenses have no due date, so they count as already paid (not bills).
alter table public.expenses add column if not exists due_date date;
alter table public.expenses add column if not exists paid_at timestamptz;
create index if not exists expenses_bill_due_idx on public.expenses(client_id, due_date) where due_date is not null;

-- Clients can add and read their own expenses but not edit them, so marking a bill paid goes through this function
-- (the client's own login, or firm staff). It changes only paid_at, and only on a row that has a due date.
create or replace function public.mark_bill_paid(p_expense uuid, p_paid boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_client uuid;
begin
  select client_id into v_client from public.expenses where id = p_expense and due_date is not null;
  if v_client is null then raise exception 'Bill not found'; end if;
  if not (public.is_firm_staff() or exists (select 1 from public.clients c where c.id = v_client and c.auth_user_id = auth.uid())) then
    raise exception 'Not allowed';
  end if;
  update public.expenses set paid_at = case when p_paid then now() else null end where id = p_expense;
end $$;
revoke all on function public.mark_bill_paid(uuid, boolean) from public, anon;
grant execute on function public.mark_bill_paid(uuid, boolean) to authenticated;
