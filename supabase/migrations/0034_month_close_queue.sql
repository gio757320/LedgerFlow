-- 0034: month-end close queue for the firm dashboard.
-- month_closes records which client-months the firm has closed. Staff read it; writes only through the functions below.
create table if not exists public.month_closes (
  client_id uuid not null references public.clients(id) on delete cascade,
  period date not null check (period = date_trunc('month', period)::date),
  closed_at timestamptz not null default now(),
  closed_by uuid references auth.users(id) on delete set null,
  primary key (client_id, period)
);
alter table public.month_closes enable row level security;
drop policy if exists month_closes_staff_select on public.month_closes;
create policy month_closes_staff_select on public.month_closes for select to authenticated using (public.is_firm_staff());
revoke all on public.month_closes from anon, authenticated, public;
grant select on public.month_closes to authenticated;
grant all on public.month_closes to service_role;

create or replace function public.close_month(p_client uuid, p_period date) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_firm_staff() then raise exception 'Only firm staff can close a month'; end if;
  insert into public.month_closes (client_id, period, closed_by) values (p_client, date_trunc('month', p_period)::date, auth.uid()) on conflict do nothing;
end $$;

create or replace function public.reopen_month(p_client uuid, p_period date) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_firm_staff() then raise exception 'Only firm staff can reopen a month'; end if;
  delete from public.month_closes where client_id = p_client and period = date_trunc('month', p_period)::date;
end $$;

-- One row per active business bookkeeping client whose month is not closed yet, with the suggested next step.
-- Order of steps: statements missing -> transactions to review -> bank/card accounts to reconcile -> final review.
-- Due date = the 10th of the following month.
create or replace function public.firm_close_queue(p_period date)
returns table (client_id uuid, full_name text, step text, detail text, due_date date)
language plpgsql security definer set search_path = public as $$
declare v_start date := date_trunc('month', p_period)::date;
      v_end date := (date_trunc('month', p_period) + interval '1 month - 1 day')::date;
begin
  if not public.is_firm_staff() then raise exception 'Only firm staff can see the close queue'; end if;
  return query
  with biz as (
    select c.id, c.full_name from public.clients c
    where c.status = 'active' and c.client_type = 'business' and 'bookkeeping' = any(coalesce(c.services, '{}'::text[]))
      and not exists (select 1 from public.month_closes m where m.client_id = c.id and m.period = v_start)
  ), accts as (
    select a.client_id, a.id from public.accounts a join biz on biz.id = a.client_id
    where a.is_active and a.type in ('Asset','Liability') and coalesce(a.subtype,'') in ('cash','bank','checking','credit_card')
  ), txn as (
    select t.client_id, count(*) n, count(*) filter (where t.status = 'unmatched') unmatched
    from public.bank_transactions t join biz on biz.id = t.client_id
    where t.txn_date between v_start and v_end group by t.client_id
  ), pend as (
    select e.client_id, count(*) n from public.expenses e join biz on biz.id = e.client_id
    where e.status = 'pending' and e.entered_by_role = 'client' and e.expense_date between v_start and v_end group by e.client_id
  ), rec as (
    select a.client_id, count(*) total,
      count(*) filter (where exists (select 1 from public.bank_reconciliations r where r.account_id = a.id and r.period_end >= v_end and r.signed_at is not null)) done
    from accts a group by a.client_id
  ), pick as (
    select biz.id, biz.full_name,
      coalesce(txn.n,0) tn, coalesce(txn.unmatched,0) tu, coalesce(pend.n,0) pn, coalesce(rec.total,0) rt, coalesce(rec.done,0) rd
    from biz left join txn on txn.client_id = biz.id left join pend on pend.client_id = biz.id left join rec on rec.client_id = biz.id
  )
  select pick.id, pick.full_name,
    case when pick.tn = 0 then 'Waiting for statements'
         when pick.tu > 0 or pick.pn > 0 then 'Review transactions'
         when pick.rt > pick.rd then 'Reconcile accounts'
         else 'Final review' end,
    case when pick.tn = 0 then 'No bank or card activity for the month yet'
         when pick.tu > 0 or pick.pn > 0 then array_to_string(array[
              case when pick.tu > 0 then pick.tu || ' bank line' || case when pick.tu = 1 then '' else 's' end || ' to match' end,
              case when pick.pn > 0 then pick.pn || ' expense' || case when pick.pn = 1 then '' else 's' end || ' to review' end], ' · ')
         when pick.rt > pick.rd then pick.rd || ' of ' || pick.rt || ' accounts reconciled'
         else 'Ready to close' end,
    ((v_start + interval '1 month')::date + 9)
  from pick order by 5, 2;
end $$;

revoke all on function public.close_month(uuid, date) from public, anon;
revoke all on function public.reopen_month(uuid, date) from public, anon;
revoke all on function public.firm_close_queue(date) from public, anon;
grant execute on function public.close_month(uuid, date) to authenticated;
grant execute on function public.reopen_month(uuid, date) to authenticated;
grant execute on function public.firm_close_queue(date) to authenticated;
