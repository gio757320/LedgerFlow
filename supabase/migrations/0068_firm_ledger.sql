-- 0068 The firm's own ledger ("Firm Books")
-- Every firm invoice (client_billing), invoice payment, firm expense, bill and bill payment gets exactly one
-- journal entry, built and kept current by the database. Plus: opening balances and manual entries (administrators).
-- Everything here is separate from client data. Administrators only (is_firm_admin(), which needs the two-step sign-in).
-- Grants: authenticated can only READ the two tables; every write goes through the guarded functions below.
-- anon has nothing. service_role has everything.

-- ── 1. Tables ───────────────────────────────────────────────────────────────────────────────
create table if not exists public.firm_journal_entries (
  id          uuid primary key default gen_random_uuid(),
  entry_date  date not null,
  reference   text,
  description text,
  source_kind text,
  source_id   uuid,
  created_by  uuid,
  created_at  timestamptz not null default now(),
  constraint firm_journal_entries_source_chk check (
    (source_kind is null and source_id is null) or
    (source_kind in ('firm_invoice','firm_invoice_payment','firm_expense','firm_bill_payment') and source_id is not null))
);
create unique index if not exists firm_journal_entries_source_uq
  on public.firm_journal_entries (source_kind, source_id) where source_kind is not null;
create index if not exists firm_journal_entries_date_idx on public.firm_journal_entries (entry_date);

create table if not exists public.firm_journal_lines (
  id         uuid primary key default gen_random_uuid(),
  entry_id   uuid not null references public.firm_journal_entries(id) on delete cascade,
  account_id uuid not null references public.firm_accounts(id),
  debit      numeric(14,2) not null default 0 check (debit >= 0),
  credit     numeric(14,2) not null default 0 check (credit >= 0),
  memo       text,
  sort_order int not null default 0,
  check (not (debit > 0 and credit > 0))
);
create index if not exists firm_journal_lines_entry_idx on public.firm_journal_lines (entry_id);
create index if not exists firm_journal_lines_acct_idx on public.firm_journal_lines (account_id);

alter table public.firm_journal_entries enable row level security;
alter table public.firm_journal_lines   enable row level security;
drop policy if exists firm_admin_read on public.firm_journal_entries;
create policy firm_admin_read on public.firm_journal_entries for select to authenticated using (public.is_firm_admin());
drop policy if exists firm_admin_read on public.firm_journal_lines;
create policy firm_admin_read on public.firm_journal_lines for select to authenticated using (public.is_firm_admin());

revoke all on public.firm_journal_entries from anon, authenticated;
revoke all on public.firm_journal_lines   from anon, authenticated;
grant select on public.firm_journal_entries to authenticated;
grant select on public.firm_journal_lines   to authenticated;
grant all on public.firm_journal_entries to service_role;
grant all on public.firm_journal_lines   to service_role;

-- ── 2. Which account plays which role ──────────────────────────────────────────────────────
create or replace function public.firm_acct(p_role text) returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select a.id from public.firm_accounts a where a.is_active and a.account_number =
        case p_role when 'cash' then '1000' when 'ar' then '1100' when 'ap' then '2000' when 'card' then '2100'
                    when 'tax' then '2300' when 'equity' then '3000' when 'revenue' then '4000' when 'misc' then '5900' end
      limit 1),
    (select a.id from public.firm_accounts a where a.is_active and (
        (p_role = 'cash'    and a.type = 'Asset'     and a.name ilike '%checking%')
     or (p_role = 'ar'      and a.type = 'Asset'     and a.name ilike '%receivable%')
     or (p_role = 'ap'      and a.type = 'Liability' and a.name ilike '%accounts payable%')
     or (p_role = 'card'    and a.type = 'Liability' and a.name ilike '%credit card%')
     or (p_role = 'tax'     and a.type = 'Liability' and a.name ilike '%sales tax%')
     or (p_role = 'equity'  and a.type = 'Equity')
     or (p_role = 'revenue' and a.type = 'Income')
     or (p_role = 'misc'    and a.type = 'Expense')) order by a.account_number limit 1))
$$;
revoke all on function public.firm_acct(text) from public, anon, authenticated;

-- ── 3. Posting engine ──────────────────────────────────────────────────────────────────────
create or replace function public.firm_post(p_date date, p_ref text, p_desc text, p_kind text, p_id uuid, p_lines jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_je uuid; v_n int; v_dr numeric; v_cr numeric;
begin
  select count(*), coalesce(sum(coalesce((e->>'debit')::numeric,0)),0), coalesce(sum(coalesce((e->>'credit')::numeric,0)),0)
    into v_n, v_dr, v_cr
    from jsonb_array_elements(p_lines) e
   where (e->>'account') is not null and coalesce((e->>'debit')::numeric,0) + coalesce((e->>'credit')::numeric,0) > 0;
  if v_n < 2 or round(v_dr, 2) <> round(v_cr, 2) then return; end if;   -- nothing posted; the check screen lists it
  insert into public.firm_journal_entries (entry_date, reference, description, source_kind, source_id)
  values (p_date, p_ref, left(p_desc, 300), p_kind, p_id) returning id into v_je;
  insert into public.firm_journal_lines (entry_id, account_id, debit, credit, memo, sort_order)
  select v_je, (e->>'account')::uuid, round(coalesce((e->>'debit')::numeric,0), 2), round(coalesce((e->>'credit')::numeric,0), 2),
         left(coalesce(e->>'memo', p_desc), 200), (o - 1)::int
    from jsonb_array_elements(p_lines) with ordinality as t(e, o)
   where (e->>'account') is not null and coalesce((e->>'debit')::numeric,0) + coalesce((e->>'credit')::numeric,0) > 0;
end $$;
revoke all on function public.firm_post(date, text, text, text, uuid, jsonb) from public, anon, authenticated;

create or replace function public.firm_build(p_kind text, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  b public.client_billing; e public.firm_expenses;
  v_cash uuid := public.firm_acct('cash'); v_ar uuid := public.firm_acct('ar'); v_ap uuid := public.firm_acct('ap');
  v_card uuid := public.firm_acct('card'); v_tax uuid := public.firm_acct('tax'); v_rev uuid := public.firm_acct('revenue');
  v_misc uuid := public.firm_acct('misc');
  v_name text; v_rev_amt numeric; v_tax_amt numeric; v_acct uuid;
begin
  if p_kind in ('firm_invoice', 'firm_invoice_payment') then
    select * into b from public.client_billing where id = p_id;
    if not found or b.status not in ('unpaid', 'paid') or coalesce(b.amount, 0) <= 0 then return; end if;
    select full_name into v_name from public.clients where id = b.client_id;
    if p_kind = 'firm_invoice' then
      v_rev_amt := round(b.amount / (1 + coalesce(b.tax_rate, 0) / 100), 2);
      v_tax_amt := round(b.amount - v_rev_amt, 2);
      perform public.firm_post((b.created_at at time zone 'America/New_York')::date, b.invoice_number,
        'Firm invoice ' || coalesce(b.invoice_number, '') || ' · ' || coalesce(v_name, ''), p_kind, p_id,
        jsonb_build_array(
          jsonb_build_object('account', v_ar,  'debit',  b.amount),
          jsonb_build_object('account', v_rev, 'credit', v_rev_amt),
          jsonb_build_object('account', case when v_tax_amt > 0 then v_tax end, 'credit', v_tax_amt)));
    elsif b.status = 'paid' and b.paid_at is not null then
      perform public.firm_post((b.paid_at at time zone 'America/New_York')::date, b.invoice_number,
        'Payment received ' || coalesce(b.invoice_number, '') || ' · ' || coalesce(v_name, ''), p_kind, p_id,
        jsonb_build_array(
          jsonb_build_object('account', v_cash, 'debit',  b.amount),
          jsonb_build_object('account', v_ar,   'credit', b.amount)));
    end if;
  elsif p_kind in ('firm_expense', 'firm_bill_payment') then
    select * into e from public.firm_expenses where id = p_id;
    if not found or coalesce(e.amount, 0) <= 0 then return; end if;
    v_acct := coalesce(e.account_id, v_misc);
    if p_kind = 'firm_expense' then
      perform public.firm_post(e.expense_date, e.reference, coalesce(nullif(btrim(e.merchant), ''), 'Firm expense'), p_kind, p_id,
        jsonb_build_array(
          jsonb_build_object('account', v_acct, 'debit', e.amount),
          jsonb_build_object('account',
            case when e.due_date is not null then v_ap
                 when e.payment_method = 'credit_card' then v_card
                 else v_cash end, 'credit', e.amount)));
    elsif e.due_date is not null and e.paid_at is not null then
      perform public.firm_post((e.paid_at at time zone 'America/New_York')::date, e.reference,
        'Bill paid · ' || coalesce(nullif(btrim(e.merchant), ''), 'Firm expense'), p_kind, p_id,
        jsonb_build_array(
          jsonb_build_object('account', v_ap,   'debit',  e.amount),
          jsonb_build_object('account', v_cash, 'credit', e.amount)));
    end if;
  end if;
end $$;
revoke all on function public.firm_build(text, uuid) from public, anon, authenticated;

create or replace function public.firm_unpost(p_kinds text[], p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from public.firm_journal_entries where source_kind = any (p_kinds) and source_id = p_id;
end $$;
revoke all on function public.firm_unpost(text[], uuid) from public, anon, authenticated;

-- A posting problem must never stop anyone from saving an invoice or expense: warn and carry on.
create or replace function public.firm_safe_sync(p_kinds text[], p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare k text;
begin
  perform public.firm_unpost(p_kinds, p_id);
  foreach k in array p_kinds loop perform public.firm_build(k, p_id); end loop;
exception when others then
  raise warning 'firm_safe_sync(%, %) failed: %', p_kinds, p_id, sqlerrm;
end $$;
revoke all on function public.firm_safe_sync(text[], uuid) from public, anon, authenticated;

-- ── 4. Triggers on the firm's records ───────────────────────────────────────────────────────
create or replace function public.trg_firm_ledger_billing() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    perform public.firm_unpost(array['firm_invoice','firm_invoice_payment'], old.id);
    return old;
  end if;
  if tg_op = 'UPDATE' and
     (new.client_id, new.amount, new.status, new.paid_at, new.created_at, new.tax_rate, new.invoice_number)
     is not distinct from
     (old.client_id, old.amount, old.status, old.paid_at, old.created_at, old.tax_rate, old.invoice_number)
  then return new; end if;
  perform public.firm_safe_sync(array['firm_invoice','firm_invoice_payment'], new.id);
  return new;
end $$;
revoke all on function public.trg_firm_ledger_billing() from public, anon, authenticated;
drop trigger if exists trg_firm_ledger_billing on public.client_billing;
create trigger trg_firm_ledger_billing after insert or update or delete on public.client_billing
  for each row execute function public.trg_firm_ledger_billing();

create or replace function public.trg_firm_ledger_expense() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    perform public.firm_unpost(array['firm_expense','firm_bill_payment'], old.id);
    return old;
  end if;
  if tg_op = 'UPDATE' and
     (new.expense_date, new.merchant, new.account_id, new.amount, new.payment_method, new.due_date, new.paid_at, new.reference)
     is not distinct from
     (old.expense_date, old.merchant, old.account_id, old.amount, old.payment_method, old.due_date, old.paid_at, old.reference)
  then return new; end if;
  perform public.firm_safe_sync(array['firm_expense','firm_bill_payment'], new.id);
  return new;
end $$;
revoke all on function public.trg_firm_ledger_expense() from public, anon, authenticated;
drop trigger if exists trg_firm_ledger_expense on public.firm_expenses;
create trigger trg_firm_ledger_expense after insert or update or delete on public.firm_expenses
  for each row execute function public.trg_firm_ledger_expense();

-- ── 5. Reading: totals per account per month (all time; the screen builds every report from this) ─
create or replace function public.firm_ledger_totals()
returns table (account_id uuid, month date, debit numeric, credit numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_firm_admin() then raise exception 'Administrators only.'; end if;
  return query
    select l.account_id, date_trunc('month', e.entry_date)::date, sum(l.debit), sum(l.credit)
      from public.firm_journal_lines l join public.firm_journal_entries e on e.id = l.entry_id
     group by 1, 2;
end $$;
revoke all on function public.firm_ledger_totals() from public, anon;
grant execute on function public.firm_ledger_totals() to authenticated;

-- ── 6. Writing: manual entries and opening balances (administrators) ───────────────────────
-- p_lines: [{"account": "<firm_accounts id>", "debit": 10, "credit": 0, "memo": "..."}]
create or replace function public.firm_manual_entry(p_date date, p_memo text, p_ref text, p_lines jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_je uuid; v_n int; v_dr numeric; v_cr numeric; v_bad int;
begin
  if not public.is_firm_admin() then raise exception 'Administrators only.'; end if;
  if p_date is null then raise exception 'Please choose a date.'; end if;
  select count(*), coalesce(sum(coalesce((e->>'debit')::numeric,0)),0), coalesce(sum(coalesce((e->>'credit')::numeric,0)),0)
    into v_n, v_dr, v_cr
    from jsonb_array_elements(p_lines) e
   where coalesce((e->>'debit')::numeric,0) + coalesce((e->>'credit')::numeric,0) > 0;
  select count(*) into v_bad from jsonb_array_elements(p_lines) e
   where coalesce((e->>'debit')::numeric,0) + coalesce((e->>'credit')::numeric,0) > 0
     and (coalesce((e->>'debit')::numeric,0) < 0 or coalesce((e->>'credit')::numeric,0) < 0
          or (coalesce((e->>'debit')::numeric,0) > 0 and coalesce((e->>'credit')::numeric,0) > 0)
          or not exists (select 1 from public.firm_accounts a where a.id::text = e->>'account'));
  if v_bad > 0 then raise exception 'Each line needs an account and either a debit or a credit.'; end if;
  if v_n < 2 then raise exception 'An entry needs at least two lines.'; end if;
  if round(v_dr, 2) <> round(v_cr, 2) then raise exception 'Debits (%) and credits (%) must be equal.', round(v_dr,2), round(v_cr,2); end if;
  insert into public.firm_journal_entries (entry_date, reference, description, created_by)
  values (p_date, nullif(btrim(p_ref), ''), left(coalesce(nullif(btrim(p_memo), ''), 'Manual entry'), 300), auth.uid()) returning id into v_je;
  insert into public.firm_journal_lines (entry_id, account_id, debit, credit, memo, sort_order)
  select v_je, (e->>'account')::uuid, round(coalesce((e->>'debit')::numeric,0), 2), round(coalesce((e->>'credit')::numeric,0), 2),
         left(nullif(btrim(coalesce(e->>'memo','')), ''), 200), (o - 1)::int
    from jsonb_array_elements(p_lines) with ordinality as t(e, o)
   where coalesce((e->>'debit')::numeric,0) + coalesce((e->>'credit')::numeric,0) > 0;
  return v_je;
end $$;
revoke all on function public.firm_manual_entry(date, text, text, jsonb) from public, anon;
grant execute on function public.firm_manual_entry(date, text, text, jsonb) to authenticated;

create or replace function public.firm_delete_manual_entry(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_firm_admin() then raise exception 'Administrators only.'; end if;
  if exists (select 1 from public.firm_journal_entries where id = p_id and source_kind is not null) then
    raise exception 'This entry was created automatically from an invoice or expense. Change that record instead.';
  end if;
  delete from public.firm_journal_entries where id = p_id and source_kind is null;
end $$;
revoke all on function public.firm_delete_manual_entry(uuid) from public, anon;
grant execute on function public.firm_delete_manual_entry(uuid) to authenticated;

-- p_lines: [{"account": id, "amount": 1234.56}] for Asset / Liability / Equity accounts, entered on the account's normal side
-- (negative flips it). Owner Equity is the automatic balancing line. One time only (reference OPEN-BAL).
create or replace function public.firm_opening_balances(p_date date, p_lines jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_je uuid; r record; v_dr numeric := 0; v_cr numeric := 0; v_o int := 0; v_eq uuid := public.firm_acct('equity'); v_amt numeric;
begin
  if not public.is_firm_admin() then raise exception 'Administrators only.'; end if;
  if p_date is null then raise exception 'Please choose the opening date.'; end if;
  if exists (select 1 from public.firm_journal_entries where reference = 'OPEN-BAL') then
    raise exception 'Opening balances were already entered. Delete that entry first if you need to redo it.';
  end if;
  if v_eq is null then raise exception 'There is no Owner Equity account to balance against.'; end if;
  insert into public.firm_journal_entries (entry_date, reference, description, created_by)
  values (p_date, 'OPEN-BAL', 'Opening balances', auth.uid()) returning id into v_je;
  for r in
    select a.id, a.type, (e->>'amount')::numeric as amt
      from jsonb_array_elements(p_lines) e join public.firm_accounts a on a.id::text = e->>'account'
     where a.type in ('Asset', 'Liability', 'Equity') and coalesce((e->>'amount')::numeric, 0) <> 0
  loop
    v_amt := round(r.amt, 2);
    -- Asset normal side = debit; Liability / Equity = credit
    if (r.type = 'Asset') = (v_amt > 0) then
      insert into public.firm_journal_lines (entry_id, account_id, debit, credit, memo, sort_order) values (v_je, r.id, abs(v_amt), 0, 'Opening balance', v_o);
      v_dr := v_dr + abs(v_amt);
    else
      insert into public.firm_journal_lines (entry_id, account_id, debit, credit, memo, sort_order) values (v_je, r.id, 0, abs(v_amt), 'Opening balance', v_o);
      v_cr := v_cr + abs(v_amt);
    end if;
    v_o := v_o + 1;
  end loop;
  if v_o = 0 then raise exception 'Enter at least one balance.'; end if;
  if round(v_dr, 2) <> round(v_cr, 2) then
    if v_dr > v_cr then
      insert into public.firm_journal_lines (entry_id, account_id, debit, credit, memo, sort_order) values (v_je, v_eq, 0, round(v_dr - v_cr, 2), 'Opening balance equity (balancing line)', v_o);
    else
      insert into public.firm_journal_lines (entry_id, account_id, debit, credit, memo, sort_order) values (v_je, v_eq, round(v_cr - v_dr, 2), 0, 'Opening balance equity (balancing line)', v_o);
    end if;
  end if;
  return v_je;
end $$;
revoke all on function public.firm_opening_balances(date, jsonb) from public, anon;
grant execute on function public.firm_opening_balances(date, jsonb) to authenticated;

-- ── 7. Proof that the ledger and the records agree ─────────────────────────────────────────
create or replace function public.firm_ledger_check() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_ar numeric; v_ap numeric; v_open_inv numeric; v_open_bills numeric; v_missing_inv int; v_missing_exp int; v_missing_pay int;
begin
  if not public.is_firm_admin() then raise exception 'Administrators only.'; end if;
  select coalesce(sum(l.debit - l.credit), 0) into v_ar from public.firm_journal_lines l where l.account_id = public.firm_acct('ar');
  select coalesce(sum(l.credit - l.debit), 0) into v_ap from public.firm_journal_lines l where l.account_id = public.firm_acct('ap');
  select coalesce(sum(amount), 0) into v_open_inv from public.client_billing where status = 'unpaid';
  select coalesce(sum(amount), 0) into v_open_bills from public.firm_expenses where due_date is not null and paid_at is null;
  select count(*) into v_missing_inv from public.client_billing b
    where b.status in ('unpaid','paid') and b.amount > 0
      and not exists (select 1 from public.firm_journal_entries e where e.source_kind = 'firm_invoice' and e.source_id = b.id);
  select count(*) into v_missing_pay from public.client_billing b
    where b.status = 'paid' and b.paid_at is not null and b.amount > 0
      and not exists (select 1 from public.firm_journal_entries e where e.source_kind = 'firm_invoice_payment' and e.source_id = b.id);
  select count(*) into v_missing_exp from public.firm_expenses x
    where x.amount > 0 and not exists (select 1 from public.firm_journal_entries e where e.source_kind = 'firm_expense' and e.source_id = x.id);
  return jsonb_build_object('ar_ledger', v_ar, 'ar_invoices', v_open_inv, 'ap_ledger', v_ap, 'ap_bills', v_open_bills,
                            'invoices_not_posted', v_missing_inv, 'payments_not_posted', v_missing_pay, 'expenses_not_posted', v_missing_exp);
end $$;
revoke all on function public.firm_ledger_check() from public, anon;
grant execute on function public.firm_ledger_check() to authenticated;

-- ── 8. Post what already exists (the firm has 4 sample charges and no expenses yet) ────────
do $$
declare r record;
begin
  for r in select id from public.client_billing loop
    perform public.firm_safe_sync(array['firm_invoice','firm_invoice_payment'], r.id);
  end loop;
  for r in select id from public.firm_expenses loop
    perform public.firm_safe_sync(array['firm_expense','firm_bill_payment'], r.id);
  end loop;
end $$;
