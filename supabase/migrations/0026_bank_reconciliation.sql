-- Reconciliation sign-off (staff only). The firm confirms that a bank/credit-card statement agrees with the books:
--   beginning balance + all statement lines up to the statement date = statement ending balance (difference must be 0),
--   and every line has been matched or ignored. Signed lines are locked until the firm reopens the reconciliation.
-- Credit cards: balances are "amount owed"; purchases (negative lines) raise it, payments (positive lines) lower it.

create table if not exists public.bank_reconciliations (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id) on delete cascade,
  account_id uuid not null references public.accounts(id) on delete cascade,
  period_end date not null,
  beginning_balance numeric(14,2) not null,
  ending_balance numeric(14,2) not null,
  lines_total numeric(14,2) not null,
  line_count int not null,
  note text,
  signed_by uuid,
  signed_by_email text,
  signed_at timestamptz not null default now(),
  unique (account_id, period_end)
);
create index if not exists bank_recon_account_idx on public.bank_reconciliations (account_id, period_end desc);
alter table public.bank_transactions add column if not exists reconciliation_id uuid references public.bank_reconciliations(id);
create index if not exists bank_tx_recon_idx on public.bank_transactions (reconciliation_id);

alter table public.bank_reconciliations enable row level security;
drop policy if exists clients_read_bank_recon on public.bank_reconciliations;
create policy clients_read_bank_recon on public.bank_reconciliations for select to authenticated using (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists staff_read_bank_recon on public.bank_reconciliations;
create policy staff_read_bank_recon on public.bank_reconciliations for select to authenticated using (public.is_firm_staff());
revoke all on public.bank_reconciliations from anon, authenticated;
grant select on public.bank_reconciliations to authenticated;
grant all on public.bank_reconciliations to service_role;

-- signed lines cannot be changed or deleted (only the sign-off / reopen functions set the flag)
create or replace function public.check_bank_recon_lock() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('app.in_recon_rpc', true), '') = '1' then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if old.reconciliation_id is not null and tg_op = 'DELETE' and not exists (select 1 from public.clients c where c.id = old.client_id) then
    return old;                                             -- the whole client is being deleted
  end if;
  if old.reconciliation_id is not null then
    raise exception 'This line is in a signed-off reconciliation. Ask your accountant to reopen it first.';
  end if;
  if tg_op = 'UPDATE' and new.reconciliation_id is not null then
    raise exception 'Only the firm can sign off a reconciliation.';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
drop trigger if exists trg_bank_recon_lock on public.bank_transactions;
create trigger trg_bank_recon_lock before update or delete on public.bank_transactions for each row execute function public.check_bank_recon_lock();

-- an import with signed lines cannot be removed
create or replace function public.delete_bank_import(p_import uuid) returns void language plpgsql security definer set search_path = public as $$
declare v_client uuid;
begin
  select client_id into v_client from public.bank_imports where id = p_import;
  if v_client is null then raise exception 'import not found'; end if;
  if not public.deposit_can_access(v_client) then raise exception 'not allowed'; end if;
  if exists (select 1 from public.bank_transactions where import_id = p_import and reconciliation_id is not null) then
    raise exception 'some lines from this file are in a signed-off reconciliation, so it cannot be removed.';
  end if;
  if exists (select 1 from public.bank_transactions where import_id = p_import and status = 'matched') then
    raise exception 'some lines from this file are matched. Unmatch them first.';
  end if;
  delete from public.bank_imports where id = p_import;
end $$;

-- the numbers for a statement date (used by the screen and by the sign-off)
create or replace function public.bank_recon_preview(p_account uuid, p_end date) returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.accounts; prev public.bank_reconciliations; v_sum numeric; v_cnt int; v_open int; v_factor int;
begin
  select * into a from public.accounts where id = p_account;
  if a.id is null then raise exception 'account not found'; end if;
  if not public.is_firm_staff() then raise exception 'Only the firm can reconcile.'; end if;
  select * into prev from public.bank_reconciliations where account_id = p_account order by period_end desc limit 1;
  v_factor := case when a.type = 'Liability' then -1 else 1 end;
  select coalesce(sum(amount),0), count(*), count(*) filter (where status = 'unmatched')
    into v_sum, v_cnt, v_open from public.bank_transactions
    where account_id = p_account and txn_date <= p_end and reconciliation_id is null;
  return jsonb_build_object('previous_end', prev.period_end, 'previous_ending_balance', prev.ending_balance,
    'line_count', v_cnt, 'unreviewed', v_open, 'lines_total', v_sum, 'factor', v_factor);
end $$;

create or replace function public.sign_off_reconciliation(p_account uuid, p_end date, p_ending_balance numeric, p_beginning_balance numeric default null, p_note text default null) returns uuid language plpgsql security definer set search_path = public as $$
declare a public.accounts; prev public.bank_reconciliations; v_begin numeric; v_sum numeric; v_cnt int; v_open int; v_factor int; v_id uuid; v_email text;
begin
  if not public.is_firm_staff() then raise exception 'Only the firm can reconcile.'; end if;
  select * into a from public.accounts where id = p_account;
  if a.id is null or a.type not in ('Asset','Liability') then raise exception 'account not found'; end if;
  perform 1 from public.accounts where id = p_account for update;       -- one sign-off at a time per account
  select * into prev from public.bank_reconciliations where account_id = p_account order by period_end desc limit 1;
  if prev.id is not null and p_end <= prev.period_end then raise exception 'This statement date is on or before the last signed-off date (%).', prev.period_end; end if;
  v_begin := case when prev.id is not null then prev.ending_balance else p_beginning_balance end;
  if v_begin is null then raise exception 'Enter the beginning balance (the balance on the previous statement).'; end if;
  v_factor := case when a.type = 'Liability' then -1 else 1 end;
  select coalesce(sum(amount),0), count(*), count(*) filter (where status = 'unmatched')
    into v_sum, v_cnt, v_open from public.bank_transactions
    where account_id = p_account and txn_date <= p_end and reconciliation_id is null;
  if v_cnt = 0 then raise exception 'There are no statement lines up to that date.'; end if;
  if v_open > 0 then raise exception '% statement line(s) are still to review. Match or ignore them first.', v_open; end if;
  if abs(p_ending_balance - (v_begin + v_factor * v_sum)) >= 0.005 then
    raise exception 'The statement does not agree with the books yet (difference %).', round(p_ending_balance - (v_begin + v_factor * v_sum), 2);
  end if;
  select email into v_email from auth.users where id = auth.uid();
  insert into public.bank_reconciliations (client_id, account_id, period_end, beginning_balance, ending_balance, lines_total, line_count, note, signed_by, signed_by_email)
    values (a.client_id, p_account, p_end, v_begin, p_ending_balance, v_sum, v_cnt, nullif(trim(p_note), ''), auth.uid(), v_email) returning id into v_id;
  perform set_config('app.in_recon_rpc', '1', true);
  update public.bank_transactions set reconciliation_id = v_id where account_id = p_account and txn_date <= p_end and reconciliation_id is null;
  perform set_config('app.in_recon_rpc', '', true);
  return v_id;
end $$;

-- reopen the most recent sign-off of an account (earlier ones stay locked)
create or replace function public.reopen_reconciliation(p_recon uuid) returns void language plpgsql security definer set search_path = public as $$
declare r public.bank_reconciliations;
begin
  if not public.is_firm_staff() then raise exception 'Only the firm can reopen a reconciliation.'; end if;
  select * into r from public.bank_reconciliations where id = p_recon;
  if r.id is null then raise exception 'reconciliation not found'; end if;
  if exists (select 1 from public.bank_reconciliations where account_id = r.account_id and period_end > r.period_end) then
    raise exception 'Reopen the later reconciliation first.';
  end if;
  perform set_config('app.in_recon_rpc', '1', true);
  update public.bank_transactions set reconciliation_id = null where reconciliation_id = p_recon;
  perform set_config('app.in_recon_rpc', '', true);
  delete from public.bank_reconciliations where id = p_recon;
end $$;

revoke all on function public.bank_recon_preview(uuid,date), public.sign_off_reconciliation(uuid,date,numeric,numeric,text), public.reopen_reconciliation(uuid), public.delete_bank_import(uuid), public.check_bank_recon_lock() from public, anon;
grant execute on function public.bank_recon_preview(uuid,date), public.sign_off_reconciliation(uuid,date,numeric,numeric,text), public.reopen_reconciliation(uuid), public.delete_bank_import(uuid) to authenticated;
