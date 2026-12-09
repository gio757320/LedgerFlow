-- Deposits: where received money went, and grouping cash/checks into one bank deposit.
-- income / client_invoices get deposit_account_id (where the money landed) and deposit_id (the deposit it was part of).
-- A deposit is created/undone only through the functions below (record_deposit / undo_deposit).

create table if not exists public.deposits (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id) on delete cascade,
  deposit_date date not null,
  account_id uuid not null references public.accounts(id) on delete restrict,   -- the bank account that received it
  gross numeric(12,2) not null check (gross > 0),                                -- total of the payments in the deposit
  fee numeric(12,2) not null default 0 check (fee >= 0),                         -- processor fee withheld (card payouts)
  net numeric(12,2) generated always as (gross - fee) stored,                    -- what the bank statement shows
  reference text,
  notes text,
  created_by uuid,
  created_at timestamptz not null default now(),
  check (fee <= gross)
);
create index if not exists deposits_client_idx on public.deposits (client_id, deposit_date desc);

alter table public.income add column if not exists deposit_account_id uuid references public.accounts(id) on delete set null;
alter table public.income add column if not exists deposit_id uuid references public.deposits(id) on delete restrict;
alter table public.client_invoices add column if not exists deposit_account_id uuid references public.accounts(id) on delete set null;
alter table public.client_invoices add column if not exists deposit_id uuid references public.deposits(id) on delete restrict;
alter table public.expenses add column if not exists deposit_id uuid references public.deposits(id) on delete cascade;  -- the processing-fee expense of a deposit
create index if not exists income_deposit_idx on public.income (deposit_id);
create index if not exists client_invoices_deposit_idx on public.client_invoices (deposit_id);
create index if not exists income_deposit_acct_idx on public.income (deposit_account_id);
create index if not exists client_invoices_deposit_acct_idx on public.client_invoices (deposit_account_id);

alter table public.deposits enable row level security;
drop policy if exists clients_read_own_deposits on public.deposits;
create policy clients_read_own_deposits on public.deposits for select to authenticated
  using (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists firm_staff_read_deposits on public.deposits;
create policy firm_staff_read_deposits on public.deposits for select to authenticated using (public.is_firm_staff());
revoke all on public.deposits from anon, authenticated;
grant select on public.deposits to authenticated;
grant all on public.deposits to service_role;

-- who may act for a client
create or replace function public.deposit_can_access(p_client uuid) returns boolean language sql stable security definer set search_path = public as $$
  select public.is_firm_staff() or exists (select 1 from public.clients c where c.id = p_client and c.auth_user_id = auth.uid());
$$;

-- the "cash & checks on hand, not yet deposited" holding account (created on first use)
create or replace function public.ensure_undeposited_account(p_client uuid) returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; n int := 1005;
begin
  if not public.deposit_can_access(p_client) then raise exception 'not allowed'; end if;
  select id into v_id from public.accounts where client_id = p_client and subtype = 'undeposited_funds' order by created_at limit 1;
  if v_id is not null then return v_id; end if;
  while exists (select 1 from public.accounts where client_id = p_client and account_number = n::text) loop n := n + 1; end loop;
  insert into public.accounts (client_id, account_number, name, type, subtype, description, is_active)
  values (p_client, n::text, 'Undeposited Funds (cash & checks on hand)', 'Asset', 'undeposited_funds', 'Payments received but not yet taken to the bank', true)
  returning id into v_id;
  return v_id;
end $$;

-- a deposit account must be an asset of the same client; deposited payments are frozen
create or replace function public.check_deposit_fields() returns trigger language plpgsql security definer set search_path = public as $$
declare v_in_rpc boolean := coalesce(current_setting('app.in_deposit_rpc', true), '') = '1';
begin
  if tg_op = 'DELETE' then
    if old.deposit_id is not null and not v_in_rpc then raise exception 'This payment is part of a deposit. Undo the deposit first.'; end if;
    return old;
  end if;
  if new.deposit_account_id is not null and not exists (select 1 from public.accounts a where a.id = new.deposit_account_id and a.client_id = new.client_id and a.type = 'Asset') then
    raise exception 'deposit account must be an asset account of the same client';
  end if;
  if tg_op = 'INSERT' then
    if new.deposit_id is not null and not v_in_rpc then raise exception 'deposits are recorded with Record a deposit'; end if;
  elsif not v_in_rpc then
    if new.deposit_id is distinct from old.deposit_id then raise exception 'deposits are recorded with Record a deposit'; end if;
    if old.deposit_id is not null then
      if new.deposit_account_id is distinct from old.deposit_account_id
         or to_jsonb(new)->>'amount' is distinct from to_jsonb(old)->>'amount'
         or to_jsonb(new)->>'total' is distinct from to_jsonb(old)->>'total'
         or to_jsonb(new)->>'status' is distinct from to_jsonb(old)->>'status' then
        raise exception 'This payment is part of a deposit. Undo the deposit first.';
      end if;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_check_income_deposit on public.income;
create trigger trg_check_income_deposit before insert or update or delete on public.income for each row execute function public.check_deposit_fields();
drop trigger if exists trg_check_invoice_deposit on public.client_invoices;
create trigger trg_check_invoice_deposit before insert or update or delete on public.client_invoices for each row execute function public.check_deposit_fields();

-- record a deposit: moves the chosen payments from "not yet deposited" into the bank account
create or replace function public.record_deposit(p_client uuid, p_date date, p_account uuid, p_income_ids uuid[], p_invoice_ids uuid[], p_fee numeric default 0, p_reference text default null, p_notes text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_hold uuid; v_gross numeric := 0; v_dep uuid; v_n int; v_is_staff boolean := public.is_firm_staff(); v_fee_acct uuid;
begin
  if not public.deposit_can_access(p_client) then raise exception 'not allowed'; end if;
  p_income_ids := coalesce(p_income_ids, '{}'); p_invoice_ids := coalesce(p_invoice_ids, '{}'); p_fee := coalesce(p_fee, 0);
  if cardinality(p_income_ids) + cardinality(p_invoice_ids) = 0 then raise exception 'choose at least one payment'; end if;
  if p_fee < 0 then raise exception 'fee cannot be negative'; end if;
  if not exists (select 1 from public.accounts a where a.id = p_account and a.client_id = p_client and a.type = 'Asset' and a.subtype <> 'undeposited_funds') then
    raise exception 'choose the bank account the deposit went into';
  end if;
  v_hold := public.ensure_undeposited_account(p_client);
  perform set_config('app.in_deposit_rpc', '1', true);

  select coalesce(sum(amount), 0), count(*) into v_gross, v_n from public.income
   where id = any(p_income_ids) and client_id = p_client and deposit_account_id = v_hold and deposit_id is null;
  if v_n <> cardinality(p_income_ids) then raise exception 'some income entries are not waiting for a deposit'; end if;
  declare v_g2 numeric; v_n2 int; begin
    select coalesce(sum(total), 0), count(*) into v_g2, v_n2 from public.client_invoices
     where id = any(p_invoice_ids) and client_id = p_client and status = 'paid' and deposit_account_id = v_hold and deposit_id is null;
    if v_n2 <> cardinality(p_invoice_ids) then raise exception 'some invoices are not waiting for a deposit'; end if;
    v_gross := v_gross + v_g2;
  end;
  if v_gross <= 0 then raise exception 'deposit total must be more than zero'; end if;
  if p_fee > v_gross then raise exception 'fee cannot be more than the deposit total'; end if;

  insert into public.deposits (client_id, deposit_date, account_id, gross, fee, reference, notes, created_by)
  values (p_client, p_date, p_account, round(v_gross, 2), round(p_fee, 2), nullif(trim(p_reference), ''), nullif(trim(p_notes), ''), auth.uid()) returning id into v_dep;
  update public.income set deposit_account_id = p_account, deposit_id = v_dep where id = any(p_income_ids);
  update public.client_invoices set deposit_account_id = p_account, deposit_id = v_dep where id = any(p_invoice_ids);
  if p_fee > 0 then
    select id into v_fee_acct from public.accounts where client_id = p_client and subtype = 'bank_fees' and is_active order by account_number limit 1;
    insert into public.expenses (client_id, expense_date, merchant, category, account_id, amount, payment_method, notes, status, entered_by_role, entered_by, deposit_id)
    values (p_client, p_date, 'Processing / bank fee', 'Bank Fees & Charges', v_fee_acct, round(p_fee, 2), 'Bank Transfer', 'Fee withheld from deposit', 'pending',
            case when v_is_staff then 'staff' else 'client' end, auth.uid(), v_dep);
  end if;
  return v_dep;
end $$;

-- undo a deposit: payments go back to "not yet deposited", the fee expense is removed
create or replace function public.undo_deposit(p_deposit uuid) returns void language plpgsql security definer set search_path = public as $$
declare v_client uuid; v_hold uuid;
begin
  select client_id into v_client from public.deposits where id = p_deposit;
  if v_client is null then raise exception 'deposit not found'; end if;
  if not public.deposit_can_access(v_client) then raise exception 'not allowed'; end if;
  v_hold := public.ensure_undeposited_account(v_client);
  perform set_config('app.in_deposit_rpc', '1', true);
  update public.income set deposit_account_id = v_hold, deposit_id = null where deposit_id = p_deposit;
  update public.client_invoices set deposit_account_id = v_hold, deposit_id = null where deposit_id = p_deposit;
  delete from public.expenses where deposit_id = p_deposit;
  delete from public.deposits where id = p_deposit;
end $$;

revoke all on function public.deposit_can_access(uuid), public.ensure_undeposited_account(uuid), public.record_deposit(uuid,date,uuid,uuid[],uuid[],numeric,text,text), public.undo_deposit(uuid) from public, anon;
grant execute on function public.ensure_undeposited_account(uuid), public.record_deposit(uuid,date,uuid,uuid[],uuid[],numeric,text,text), public.undo_deposit(uuid) to authenticated;
