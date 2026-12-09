-- Bank and credit card statement lines (imported from the bank's CSV file) and matching to the books.
-- A statement line can be matched to: a deposit (its net), a payment sent straight to this account (income row or paid invoice),
-- or an expense. Matching/ignoring/unmatching and deleting an import go through the functions below.
-- Amount sign: money into the account is positive, money out is negative (credit card: purchases negative, payments positive).

create table if not exists public.bank_imports (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id) on delete cascade,
  account_id uuid not null references public.accounts(id) on delete cascade,
  filename text,
  row_count int not null default 0,
  imported_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists bank_imports_account_idx on public.bank_imports (account_id, created_at desc);

create table if not exists public.bank_transactions (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id) on delete cascade,
  account_id uuid not null references public.accounts(id) on delete cascade,
  import_id uuid references public.bank_imports(id) on delete cascade,
  txn_date date not null,
  description text not null default '',
  amount numeric(12,2) not null check (amount <> 0),
  balance numeric(14,2),
  line_key text not null,                                   -- date|amount|description|nth-repeat: stops the same line being imported twice
  status text not null default 'unmatched' check (status in ('unmatched','matched','ignored')),
  match_kind text check (match_kind in ('deposit','income','invoice','expense')),
  match_id uuid,
  matched_at timestamptz,
  matched_by uuid,
  note text,
  created_at timestamptz not null default now(),
  unique (account_id, line_key),
  check ((status = 'matched') = (match_id is not null and match_kind is not null))
);
create unique index if not exists bank_tx_match_uidx on public.bank_transactions (match_kind, match_id) where match_id is not null;
create index if not exists bank_tx_account_date_idx on public.bank_transactions (account_id, txn_date desc);
create index if not exists bank_tx_client_idx on public.bank_transactions (client_id, status);
create index if not exists bank_tx_import_idx on public.bank_transactions (import_id);

alter table public.bank_imports enable row level security;
alter table public.bank_transactions enable row level security;
drop policy if exists clients_read_bank_imports on public.bank_imports;
create policy clients_read_bank_imports on public.bank_imports for select to authenticated using (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists clients_add_bank_imports on public.bank_imports;
create policy clients_add_bank_imports on public.bank_imports for insert to authenticated with check (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists staff_bank_imports on public.bank_imports;
create policy staff_bank_imports on public.bank_imports for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());
drop policy if exists clients_read_bank_tx on public.bank_transactions;
create policy clients_read_bank_tx on public.bank_transactions for select to authenticated using (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists clients_add_bank_tx on public.bank_transactions;
create policy clients_add_bank_tx on public.bank_transactions for insert to authenticated
  with check (status = 'unmatched' and match_id is null and match_kind is null and client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists staff_read_bank_tx on public.bank_transactions;
create policy staff_read_bank_tx on public.bank_transactions for select to authenticated using (public.is_firm_staff());
drop policy if exists staff_add_bank_tx on public.bank_transactions;
create policy staff_add_bank_tx on public.bank_transactions for insert to authenticated
  with check (status = 'unmatched' and match_id is null and match_kind is null and public.is_firm_staff());
revoke all on public.bank_imports, public.bank_transactions from anon, authenticated;
grant select, insert on public.bank_imports, public.bank_transactions to authenticated;
grant all on public.bank_imports, public.bank_transactions to service_role;

-- statement accounts must be bank/cash/credit-card accounts of the same client
create or replace function public.check_bank_account() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.accounts a where a.id = new.account_id and a.client_id = new.client_id and a.type in ('Asset','Liability') and coalesce(a.subtype,'') <> 'undeposited_funds') then
    raise exception 'statement account must be a bank or credit card account of the same client';
  end if;
  if tg_table_name = 'bank_transactions' and new.import_id is not null and not exists (select 1 from public.bank_imports i where i.id = new.import_id and i.account_id = new.account_id and i.client_id = new.client_id) then
    raise exception 'import does not belong to this account';
  end if;
  return new;
end $$;
drop trigger if exists trg_check_bank_import_account on public.bank_imports;
create trigger trg_check_bank_import_account before insert on public.bank_imports for each row execute function public.check_bank_account();
drop trigger if exists trg_check_bank_tx_account on public.bank_transactions;
create trigger trg_check_bank_tx_account before insert on public.bank_transactions for each row execute function public.check_bank_account();

-- match a statement line to a record (checks same client, same account, same amount, still free)
create or replace function public.match_bank_transaction(p_txn uuid, p_kind text, p_id uuid) returns void language plpgsql security definer set search_path = public as $$
declare t public.bank_transactions; ok boolean := false;
begin
  select * into t from public.bank_transactions where id = p_txn for update;
  if t.id is null then raise exception 'statement line not found'; end if;
  if not public.deposit_can_access(t.client_id) then raise exception 'not allowed'; end if;
  if t.status <> 'unmatched' then raise exception 'this line is already matched or ignored'; end if;
  if p_kind = 'deposit' then
    ok := t.amount > 0 and exists (select 1 from public.deposits d where d.id = p_id and d.client_id = t.client_id and d.account_id = t.account_id and d.net = t.amount);
  elsif p_kind = 'income' then
    ok := t.amount > 0 and exists (select 1 from public.income i where i.id = p_id and i.client_id = t.client_id and i.deposit_account_id = t.account_id and i.deposit_id is null and i.amount = t.amount);
  elsif p_kind = 'invoice' then
    ok := t.amount > 0 and exists (select 1 from public.client_invoices v where v.id = p_id and v.client_id = t.client_id and v.status = 'paid' and v.deposit_account_id = t.account_id and v.deposit_id is null and v.total = t.amount);
  elsif p_kind = 'expense' then
    ok := t.amount < 0 and exists (select 1 from public.expenses e where e.id = p_id and e.client_id = t.client_id and e.deposit_id is null and e.amount = -t.amount);
  else
    raise exception 'unknown match type';
  end if;
  if not ok then raise exception 'that record does not match this line (amount, account or direction differ)'; end if;
  begin
    update public.bank_transactions set status = 'matched', match_kind = p_kind, match_id = p_id, matched_at = now(), matched_by = auth.uid(), note = null where id = p_txn;
  exception when unique_violation then
    raise exception 'that record is already matched to another statement line';
  end;
end $$;

create or replace function public.unmatch_bank_transaction(p_txn uuid) returns void language plpgsql security definer set search_path = public as $$
declare v_client uuid;
begin
  select client_id into v_client from public.bank_transactions where id = p_txn;
  if v_client is null then raise exception 'statement line not found'; end if;
  if not public.deposit_can_access(v_client) then raise exception 'not allowed'; end if;
  update public.bank_transactions set status = 'unmatched', match_kind = null, match_id = null, matched_at = null, matched_by = null, note = null where id = p_txn;
end $$;

create or replace function public.ignore_bank_transaction(p_txn uuid, p_note text default null) returns void language plpgsql security definer set search_path = public as $$
declare v_client uuid; v_status text;
begin
  select client_id, status into v_client, v_status from public.bank_transactions where id = p_txn;
  if v_client is null then raise exception 'statement line not found'; end if;
  if not public.deposit_can_access(v_client) then raise exception 'not allowed'; end if;
  if v_status <> 'unmatched' then raise exception 'only lines still to review can be ignored'; end if;
  update public.bank_transactions set status = 'ignored', note = nullif(trim(p_note), '') where id = p_txn;
end $$;

create or replace function public.delete_bank_import(p_import uuid) returns void language plpgsql security definer set search_path = public as $$
declare v_client uuid;
begin
  select client_id into v_client from public.bank_imports where id = p_import;
  if v_client is null then raise exception 'import not found'; end if;
  if not public.deposit_can_access(v_client) then raise exception 'not allowed'; end if;
  if exists (select 1 from public.bank_transactions where import_id = p_import and status = 'matched') then
    raise exception 'some lines from this file are matched. Unmatch them first.';
  end if;
  delete from public.bank_imports where id = p_import;   -- its lines go with it
end $$;

-- a record matched to a statement line cannot change its amount/account or be deleted until it is unmatched
create or replace function public.check_bank_match_lock() returns trigger language plpgsql security definer set search_path = public as $$
declare v_kind text; v_changed boolean := false; j_old jsonb := to_jsonb(old); j_new jsonb;
begin
  v_kind := case tg_table_name when 'income' then 'income' when 'client_invoices' then 'invoice' else 'expense' end;
  if tg_op = 'UPDATE' then
    j_new := to_jsonb(new);
    v_changed := case tg_table_name
      when 'income' then (j_new->>'amount' is distinct from j_old->>'amount') or (j_new->>'deposit_account_id' is distinct from j_old->>'deposit_account_id')
      when 'client_invoices' then (j_new->>'total' is distinct from j_old->>'total') or (j_new->>'status' is distinct from j_old->>'status') or (j_new->>'deposit_account_id' is distinct from j_old->>'deposit_account_id')
      else (j_new->>'amount' is distinct from j_old->>'amount') end;
    if not v_changed then return new; end if;
  end if;
  if exists (select 1 from public.bank_transactions b where b.match_kind = v_kind and b.match_id = old.id) then
    raise exception 'This is matched to a bank statement line. Unmatch it first.';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
drop trigger if exists trg_bank_lock_income on public.income;
create trigger trg_bank_lock_income before update or delete on public.income for each row execute function public.check_bank_match_lock();
drop trigger if exists trg_bank_lock_invoices on public.client_invoices;
create trigger trg_bank_lock_invoices before update or delete on public.client_invoices for each row execute function public.check_bank_match_lock();
drop trigger if exists trg_bank_lock_expenses on public.expenses;
create trigger trg_bank_lock_expenses before update or delete on public.expenses for each row execute function public.check_bank_match_lock();

-- a matched deposit cannot be undone
create or replace function public.undo_deposit(p_deposit uuid) returns void language plpgsql security definer set search_path = public as $$
declare v_client uuid; v_hold uuid;
begin
  select client_id into v_client from public.deposits where id = p_deposit;
  if v_client is null then raise exception 'deposit not found'; end if;
  if not public.deposit_can_access(v_client) then raise exception 'not allowed'; end if;
  if exists (select 1 from public.bank_transactions where match_kind = 'deposit' and match_id = p_deposit) then
    raise exception 'This deposit is matched to a bank statement line. Unmatch it first.';
  end if;
  v_hold := public.ensure_undeposited_account(v_client);
  perform set_config('app.in_deposit_rpc', '1', true);
  update public.income set deposit_account_id = v_hold, deposit_id = null where deposit_id = p_deposit;
  update public.client_invoices set deposit_account_id = v_hold, deposit_id = null where deposit_id = p_deposit;
  delete from public.expenses where deposit_id = p_deposit;
  delete from public.deposits where id = p_deposit;
  perform set_config('app.in_deposit_rpc', '', true);
end $$;

revoke all on function public.match_bank_transaction(uuid,text,uuid), public.unmatch_bank_transaction(uuid), public.ignore_bank_transaction(uuid,text), public.delete_bank_import(uuid), public.undo_deposit(uuid) from public, anon;
grant execute on function public.match_bank_transaction(uuid,text,uuid), public.unmatch_bank_transaction(uuid), public.ignore_bank_transaction(uuid,text), public.delete_bank_import(uuid), public.undo_deposit(uuid) to authenticated;
