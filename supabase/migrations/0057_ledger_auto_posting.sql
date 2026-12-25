-- 0057 Automatic journal entries ("the ledger side")
-- Every new expense, bill, bill payment, income entry, client invoice, invoice payment and
-- deposit gets exactly one journal entry, built and kept up to date by the database.
-- Only records created after clients.ledger_auto_since are posted (owner decision Dec 25 2026:
-- "only new records from now on"). Older records and old hand-made entries are left alone.
-- Auto entries are locked: change the source record instead.

-- ── 1. Switch-on moment per client and source markers on entries ─────────────────────────────
alter table public.clients add column if not exists ledger_auto_since timestamptz not null default now();

alter table public.journal_entries add column if not exists source_kind text;
alter table public.journal_entries add column if not exists source_id uuid;
alter table public.journal_entries drop constraint if exists journal_entries_source_chk;
alter table public.journal_entries add constraint journal_entries_source_chk check (
  (source_kind is null and source_id is null) or
  (source_kind in ('expense','bill_payment','income','invoice','invoice_payment','deposit') and source_id is not null));
create unique index if not exists journal_entries_source_uq
  on public.journal_entries (source_kind, source_id) where source_kind is not null;

-- ── 2. Helpers: which account plays which role for a client ─────────────────────────────────
create or replace function public.ledger_since(p_client uuid) returns timestamptz
language sql stable security definer set search_path = public as $$
  select ledger_auto_since from public.clients where id = p_client
$$;

create or replace function public.ledger_acct(p_client uuid, p_role text) returns uuid
language sql stable security definer set search_path = public as $$
  select a.id from public.accounts a
   where a.client_id = p_client and a.is_active and (
        (p_role = 'ar'          and lower(a.type) = 'asset'     and (a.subtype in ('accounts_receivable','receivable') or a.name ilike '%receivable%'))
     or (p_role = 'ap'          and lower(a.type) = 'liability' and (a.subtype = 'accounts_payable' or a.name ilike '%accounts payable%'))
     or (p_role = 'tax'         and lower(a.type) = 'liability' and (a.subtype in ('sales_tax_payable','tax_payable') or a.name ilike '%sales tax%'))
     or (p_role = 'undeposited' and a.subtype = 'undeposited_funds')
     or (p_role = 'revenue'     and lower(a.type) in ('income','revenue'))
     or (p_role = 'misc'        and lower(a.type) = 'expense'))
   order by
     case when p_role = 'revenue' then (case when a.subtype in ('service','sales','revenue','service_revenue','income') then 0 else 1 end)
          when p_role = 'misc'    then (case when a.subtype = 'other' then 0 else 1 end)
          else 0 end,
     a.account_number
   limit 1
$$;

-- The client's everyday bank account: prefers one that has imported statements, skips petty cash.
create or replace function public.ledger_default_bank(p_client uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select a.id from public.accounts a
      where a.client_id = p_client and a.is_active and lower(a.type) = 'asset'
        and a.subtype in ('bank','checking','savings','cash')
        and a.name not ilike '%petty%' and a.name not ilike '%on hand%'
      order by exists (select 1 from public.bank_transactions b where b.account_id = a.id) desc,
               (case when a.subtype in ('bank','checking') then 0 else 1 end), a.account_number
      limit 1),
    (select a.id from public.accounts a
      where a.client_id = p_client and a.is_active and lower(a.type) = 'asset' and a.subtype in ('bank','checking','savings','cash')
      order by a.account_number limit 1))
$$;

-- Does this record get an automatic entry? (created after the client's switch-on moment)
create or replace function public.ledger_income_ok(i public.income) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(i.amount, 0) > 0
     and lower(coalesce(i.status, '')) not in ('rejected','void','declined')
     and coalesce(i.notes, '') not ilike 'Auto-recorded from Invoice%'
     and i.created_at >= coalesce(public.ledger_since(i.client_id), 'infinity'::timestamptz)
$$;

create or replace function public.ledger_invoice_ar_ok(v public.client_invoices) returns boolean
language sql stable security definer set search_path = public as $$
  select v.status in ('sent','paid') and coalesce(v.total, 0) > 0
     and v.created_at >= coalesce(public.ledger_since(v.client_id), 'infinity'::timestamptz)
$$;

-- A payment is posted when it happened after the switch-on moment and the invoice itself is in the
-- ledger: either created after the switch-on, or issued earlier by the old browser code (its
-- "Invoice issued" entry exists), so the old receivable still gets cleared.
create or replace function public.ledger_invoice_pay_ok(v public.client_invoices) returns boolean
language sql stable security definer set search_path = public as $$
  select v.status = 'paid' and coalesce(v.total, 0) > 0
     and coalesce(v.paid_at, v.updated_at) >= coalesce(public.ledger_since(v.client_id), 'infinity'::timestamptz)
     and (v.created_at >= coalesce(public.ledger_since(v.client_id), 'infinity'::timestamptz)
          or exists (select 1 from public.journal_entries j
                      where j.client_id = v.client_id and j.source_kind is null
                        and j.reference = 'INV-' || upper(right(coalesce(v.invoice_number, ''), 8))
                        and j.description like 'Invoice issued%'))
$$;

-- ── 3. The posting engine ────────────────────────────────────────────────────────────────────
create or replace function public.ledger_post(p_client uuid, p_date date, p_ref text, p_desc text,
                                              p_kind text, p_id uuid, p_lines jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_je uuid; v_n int; v_dr numeric; v_cr numeric;
begin
  select count(*), coalesce(sum(coalesce((e->>'debit')::numeric,0)),0), coalesce(sum(coalesce((e->>'credit')::numeric,0)),0)
    into v_n, v_dr, v_cr
    from jsonb_array_elements(p_lines) e
   where (e->>'account') is not null and coalesce((e->>'debit')::numeric,0) + coalesce((e->>'credit')::numeric,0) > 0;
  -- missing account or unbalanced: post nothing (the Books Check lists the record as not posted)
  if v_n < 2 or round(v_dr, 2) <> round(v_cr, 2) then return; end if;

  insert into public.journal_entries (client_id, entry_date, reference, description, status, source_kind, source_id)
  values (p_client, p_date, p_ref, left(p_desc, 300), 'posted', p_kind, p_id) returning id into v_je;

  insert into public.journal_lines (journal_entry_id, account_id, debit, credit, memo, sort_order)
  select v_je, (e->>'account')::uuid, round(coalesce((e->>'debit')::numeric,0), 2), round(coalesce((e->>'credit')::numeric,0), 2),
         left(coalesce(e->>'memo', p_desc), 200), (o - 1)::int
    from jsonb_array_elements(p_lines) with ordinality as t(e, o)
   where (e->>'account') is not null and coalesce((e->>'debit')::numeric,0) + coalesce((e->>'credit')::numeric,0) > 0;
end $$;

create or replace function public.ledger_build(p_kind text, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  e public.expenses; i public.income; v public.client_invoices; d public.deposits;
  v_client uuid; v_exp uuid; v_pay uuid; v_ap uuid; v_cr uuid; v_dr uuid; v_ar uuid; v_rev uuid; v_tax uuid; v_hold uuid;
  v_tax_amt numeric; v_gross numeric; v_date date; v_ref text; v_desc text; v_label text;
begin
  if p_kind in ('expense', 'bill_payment') then
    select * into e from public.expenses where id = p_id;
    if not found then return; end if;
    v_client := e.client_id;
    if e.created_at < coalesce(public.ledger_since(v_client), 'infinity'::timestamptz)
       or coalesce(e.amount, 0) <= 0 or lower(coalesce(e.status, '')) in ('rejected','void','declined') then return; end if;

    v_exp := case when e.account_id is not null and exists (select 1 from public.accounts a where a.id = e.account_id and a.client_id = v_client)
                  then e.account_id else public.ledger_acct(v_client, 'misc') end;
    -- which account the money left: the deposit's bank (processing fees), else the bank line it was matched to, else the everyday bank
    v_pay := coalesce(
      (select dd.account_id from public.deposits dd where dd.id = e.deposit_id),
      (select b.account_id from public.bank_transactions b where b.match_kind = 'expense' and b.match_id = e.id and b.status = 'matched'
        order by b.matched_at desc nulls last limit 1),
      public.ledger_default_bank(v_client));
    v_ap := public.ledger_acct(v_client, 'ap');
    v_label := coalesce(nullif(e.merchant, ''), nullif(e.category, ''), 'Expense');

    if p_kind = 'expense' then
      v_cr := case when e.due_date is not null then v_ap else v_pay end;
      perform public.ledger_post(v_client, coalesce(e.expense_date, e.created_at::date), 'EXP-' || upper(left(e.id::text, 8)),
        (case when e.due_date is not null then 'Bill: ' else 'Expense: ' end) || v_label, 'expense', e.id,
        jsonb_build_array(
          jsonb_build_object('account', v_exp, 'debit', e.amount, 'credit', 0, 'memo', v_label),
          jsonb_build_object('account', v_cr,  'debit', 0, 'credit', e.amount, 'memo', v_label)));
    elsif e.due_date is not null and e.paid_at is not null then
      perform public.ledger_post(v_client, (e.paid_at at time zone 'America/New_York')::date, 'PAY-' || upper(left(e.id::text, 8)),
        'Bill paid: ' || v_label, 'bill_payment', e.id,
        jsonb_build_array(
          jsonb_build_object('account', v_ap,  'debit', e.amount, 'credit', 0, 'memo', v_label),
          jsonb_build_object('account', v_pay, 'debit', 0, 'credit', e.amount, 'memo', v_label)));
    end if;

  elsif p_kind = 'income' then
    select * into i from public.income where id = p_id;
    if not found or not public.ledger_income_ok(i) then return; end if;
    v_client := i.client_id;
    v_hold := public.ledger_acct(v_client, 'undeposited');
    -- money that went into a deposit arrived as "undeposited"; the deposit entry moves it to the bank
    v_dr := case when i.deposit_id is not null then v_hold else coalesce(i.deposit_account_id, public.ledger_default_bank(v_client)) end;
    v_rev := case when i.account_id is not null and exists (select 1 from public.accounts a where a.id = i.account_id and a.client_id = v_client)
                  then i.account_id else public.ledger_acct(v_client, 'revenue') end;
    v_label := coalesce(nullif(i.source, ''), nullif(i.category, ''), 'Income');
    perform public.ledger_post(v_client, coalesce(i.income_date, i.created_at::date), 'INC-' || upper(left(i.id::text, 8)),
      'Income: ' || v_label, 'income', i.id,
      jsonb_build_array(
        jsonb_build_object('account', v_dr,  'debit', i.amount, 'credit', 0, 'memo', v_label),
        jsonb_build_object('account', v_rev, 'debit', 0, 'credit', i.amount, 'memo', v_label)));

  elsif p_kind in ('invoice', 'invoice_payment') then
    select * into v from public.client_invoices where id = p_id;
    if not found then return; end if;
    v_client := v.client_id;
    v_ar := public.ledger_acct(v_client, 'ar');
    v_ref := coalesce(nullif(v.invoice_number, ''), 'INV-' || upper(left(v.id::text, 8)));
    v_label := v_ref || coalesce(' — ' || nullif(v.customer_name, ''), '');
    if p_kind = 'invoice' then
      if not public.ledger_invoice_ar_ok(v) then return; end if;
      v_rev := public.ledger_acct(v_client, 'revenue');
      v_tax := public.ledger_acct(v_client, 'tax');
      v_tax_amt := case when v_tax is null or coalesce(v.tax_amount, 0) <= 0 or v.tax_amount >= v.total then 0 else round(v.tax_amount, 2) end;
      perform public.ledger_post(v_client, coalesce(v.issue_date, v.created_at::date), v_ref,
        'Invoice: ' || v_label, 'invoice', v.id,
        jsonb_build_array(
          jsonb_build_object('account', v_ar,  'debit', v.total, 'credit', 0, 'memo', v_label),
          jsonb_build_object('account', v_rev, 'debit', 0, 'credit', v.total - v_tax_amt, 'memo', 'Revenue — ' || v_label),
          jsonb_build_object('account', v_tax, 'debit', 0, 'credit', v_tax_amt, 'memo', 'Sales tax — ' || v_label)));
    else
      if not public.ledger_invoice_pay_ok(v) then return; end if;
      v_hold := public.ledger_acct(v_client, 'undeposited');
      v_dr := case when v.deposit_id is not null then v_hold else coalesce(v.deposit_account_id, public.ledger_default_bank(v_client)) end;
      perform public.ledger_post(v_client,
        coalesce((v.paid_at at time zone 'America/New_York')::date, v.issue_date, v.created_at::date), v_ref || '-PMT',
        'Payment received: ' || v_label, 'invoice_payment', v.id,
        jsonb_build_array(
          jsonb_build_object('account', v_dr, 'debit', v.total, 'credit', 0, 'memo', v_label),
          jsonb_build_object('account', v_ar, 'debit', 0, 'credit', v.total, 'memo', v_label)));
    end if;

  elsif p_kind = 'deposit' then
    select * into d from public.deposits where id = p_id;
    if not found then return; end if;
    -- only the payments that are themselves in the ledger move from undeposited funds to the bank
    v_gross := coalesce((select sum(x.amount) from public.income x where x.deposit_id = d.id and public.ledger_income_ok(x)), 0)
             + coalesce((select sum(y.total) from public.client_invoices y where y.deposit_id = d.id and public.ledger_invoice_pay_ok(y)), 0);
    if v_gross <= 0 then return; end if;
    perform public.ledger_post(d.client_id, d.deposit_date, 'DEP-' || upper(left(d.id::text, 8)),
      'Deposit' || coalesce(' — ' || nullif(d.reference, ''), ''), 'deposit', d.id,
      jsonb_build_array(
        jsonb_build_object('account', d.account_id, 'debit', v_gross, 'credit', 0, 'memo', 'Deposit'),
        jsonb_build_object('account', public.ledger_acct(d.client_id, 'undeposited'), 'debit', 0, 'credit', v_gross, 'memo', 'Deposit')));
  end if;
end $$;

-- Rebuild the entry for one record (delete the old one, build the new one).
create or replace function public.ledger_sync(p_kind text, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform set_config('app.ledger_sync', '1', true);
  delete from public.journal_entries where source_kind = p_kind and source_id = p_id;
  perform public.ledger_build(p_kind, p_id);
  perform set_config('app.ledger_sync', '', true);
end $$;

create or replace function public.ledger_unpost(p_kinds text[], p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform set_config('app.ledger_sync', '1', true);
  delete from public.journal_entries where source_kind = any (p_kinds) and source_id = p_id;
  perform set_config('app.ledger_sync', '', true);
end $$;

-- A posting problem must never stop someone from saving their record: log it and carry on.
create or replace function public.ledger_safe_sync(p_kind text, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.ledger_sync(p_kind, p_id);
exception when others then
  perform set_config('app.ledger_sync', '', true);
  raise warning 'ledger_sync(%, %) failed: %', p_kind, p_id, sqlerrm;
end $$;

-- ── 4. Triggers on the records ───────────────────────────────────────────────────────────────
create or replace function public.trg_ledger_expense() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    perform public.ledger_unpost(array['expense','bill_payment'], old.id);
    return old;
  end if;
  if tg_op = 'UPDATE' and
     (new.client_id, new.expense_date, new.merchant, new.category, new.account_id, new.amount, new.status, new.due_date, new.paid_at, new.deposit_id)
     is not distinct from
     (old.client_id, old.expense_date, old.merchant, old.category, old.account_id, old.amount, old.status, old.due_date, old.paid_at, old.deposit_id)
  then return new; end if;
  perform public.ledger_safe_sync('expense', new.id);
  perform public.ledger_safe_sync('bill_payment', new.id);
  return new;
end $$;

create or replace function public.trg_ledger_income() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    perform public.ledger_unpost(array['income'], old.id);
    return old;
  end if;
  if tg_op = 'UPDATE' and
     (new.client_id, new.income_date, new.source, new.category, new.account_id, new.amount, new.status, new.notes, new.deposit_account_id, new.deposit_id)
     is not distinct from
     (old.client_id, old.income_date, old.source, old.category, old.account_id, old.amount, old.status, old.notes, old.deposit_account_id, old.deposit_id)
  then return new; end if;
  perform public.ledger_safe_sync('income', new.id);
  if new.deposit_id is not null then perform public.ledger_safe_sync('deposit', new.deposit_id); end if;
  if tg_op = 'UPDATE' and old.deposit_id is not null and old.deposit_id is distinct from new.deposit_id then
    perform public.ledger_safe_sync('deposit', old.deposit_id);
  end if;
  return new;
end $$;

create or replace function public.trg_ledger_invoice() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    perform public.ledger_unpost(array['invoice','invoice_payment'], old.id);
    return old;
  end if;
  if tg_op = 'UPDATE' and
     (new.client_id, new.invoice_number, new.customer_name, new.status, new.subtotal, new.tax_amount, new.total, new.issue_date, new.paid_at, new.deposit_account_id, new.deposit_id)
     is not distinct from
     (old.client_id, old.invoice_number, old.customer_name, old.status, old.subtotal, old.tax_amount, old.total, old.issue_date, old.paid_at, old.deposit_account_id, old.deposit_id)
  then return new; end if;
  perform public.ledger_safe_sync('invoice', new.id);
  perform public.ledger_safe_sync('invoice_payment', new.id);
  if new.deposit_id is not null then perform public.ledger_safe_sync('deposit', new.deposit_id); end if;
  if tg_op = 'UPDATE' and old.deposit_id is not null and old.deposit_id is distinct from new.deposit_id then
    perform public.ledger_safe_sync('deposit', old.deposit_id);
  end if;
  return new;
end $$;

create or replace function public.trg_ledger_deposit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    perform public.ledger_unpost(array['deposit'], old.id);
    return old;
  end if;
  perform public.ledger_safe_sync('deposit', new.id);
  return new;
end $$;

-- Matching an expense to a bank line tells us which account the money really left.
create or replace function public.trg_ledger_bank_match() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' and (new.status, new.match_kind, new.match_id, new.account_id)
       is not distinct from (old.status, old.match_kind, old.match_id, old.account_id) then
    return new;
  end if;
  if tg_op in ('UPDATE', 'DELETE') and old.match_kind = 'expense' and old.match_id is not null then
    perform public.ledger_safe_sync('expense', old.match_id);
    perform public.ledger_safe_sync('bill_payment', old.match_id);
  end if;
  if tg_op in ('INSERT', 'UPDATE') and new.match_kind = 'expense' and new.match_id is not null
     and (tg_op = 'INSERT' or new.match_id is distinct from old.match_id or old.match_kind is distinct from new.match_kind or old.status is distinct from new.status) then
    perform public.ledger_safe_sync('expense', new.match_id);
    perform public.ledger_safe_sync('bill_payment', new.match_id);
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;

drop trigger if exists trg_ledger_expense on public.expenses;
create trigger trg_ledger_expense after insert or update or delete on public.expenses
  for each row execute function public.trg_ledger_expense();
drop trigger if exists trg_ledger_income on public.income;
create trigger trg_ledger_income after insert or update or delete on public.income
  for each row execute function public.trg_ledger_income();
drop trigger if exists trg_ledger_invoice on public.client_invoices;
create trigger trg_ledger_invoice after insert or update or delete on public.client_invoices
  for each row execute function public.trg_ledger_invoice();
drop trigger if exists trg_ledger_deposit on public.deposits;
create trigger trg_ledger_deposit after insert or update or delete on public.deposits
  for each row execute function public.trg_ledger_deposit();
drop trigger if exists trg_ledger_bank_match on public.bank_transactions;
create trigger trg_ledger_bank_match after insert or update or delete on public.bank_transactions
  for each row execute function public.trg_ledger_bank_match();

-- ── 5. Locks: automatic entries change only through their source record ─────────────────────
create or replace function public.guard_auto_journal() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_kind text; v_entry uuid;
begin
  -- allowed: the engine itself, and cascades (deleting a client removes its entries)
  if pg_trigger_depth() > 1 or coalesce(current_setting('app.ledger_sync', true), '') = '1' then
    return case when tg_op = 'DELETE' then old else new end;
  end if;

  if tg_table_name = 'journal_entries' then
    if tg_op = 'INSERT' then
      if new.source_kind is not null then raise exception 'Automatic entries are created by the system only.'; end if;
      return new;
    end if;
    if old.source_kind is not null then
      raise exception 'This entry was created automatically from a record (%). Change that record instead.', old.source_kind;
    end if;
    if tg_op = 'UPDATE' and new.source_kind is not null then raise exception 'Automatic entries are created by the system only.'; end if;
    return case when tg_op = 'DELETE' then old else new end;
  end if;

  -- journal_lines
  if tg_op in ('INSERT', 'UPDATE') then
    select source_kind into v_kind from public.journal_entries where id = new.journal_entry_id;
    if v_kind is not null then raise exception 'This entry was created automatically from a record (%). Change that record instead.', v_kind; end if;
  end if;
  if tg_op in ('UPDATE', 'DELETE') then
    select source_kind into v_kind from public.journal_entries where id = old.journal_entry_id;
    if v_kind is not null then raise exception 'This entry was created automatically from a record (%). Change that record instead.', v_kind; end if;
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;

drop trigger if exists trg_guard_auto_journal_entries on public.journal_entries;
create trigger trg_guard_auto_journal_entries before insert or update or delete on public.journal_entries
  for each row execute function public.guard_auto_journal();
drop trigger if exists trg_guard_auto_journal_lines on public.journal_lines;
create trigger trg_guard_auto_journal_lines before insert or update or delete on public.journal_lines
  for each row execute function public.guard_auto_journal();

-- Only an administrator may move the switch-on moment.
create or replace function public.guard_ledger_since() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.ledger_auto_since is distinct from old.ledger_auto_since and auth.uid() is not null and not public.is_firm_admin() then
    raise exception 'Only an administrator can change when automatic posting starts.';
  end if;
  return new;
end $$;
drop trigger if exists trg_guard_ledger_since on public.clients;
create trigger trg_guard_ledger_since before update on public.clients
  for each row execute function public.guard_ledger_since();

-- ── 6. Hardening: the ledger is written by the system and by staff only ─────────────────────
-- (clients could previously insert journal entries directly, which would change the firm's reports)
drop policy if exists client_insert_own_journal_entries on public.journal_entries;
drop policy if exists client_insert_own_journal_lines on public.journal_lines;
revoke all on public.journal_entries from anon;
revoke all on public.journal_lines from anon;

-- ── 7. Books Check (staff only) ─────────────────────────────────────────────────────────────
create or replace function public.ledger_check(p_client uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_since timestamptz; v_accts jsonb; v_unposted jsonb; v_old int;
begin
  if not public.is_firm_staff() then raise exception 'Only firm staff can run the Books Check'; end if;
  select ledger_auto_since into v_since from public.clients where id = p_client;
  if v_since is null then raise exception 'Client not found'; end if;

  select coalesce(jsonb_agg(to_jsonb(t) order by t.account_number), '[]'::jsonb) into v_accts from (
    select a.id, a.account_number, a.name, a.type, a.subtype,
      (select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.journal_entries j on j.id = l.journal_entry_id
        where l.account_id = a.id and j.status = 'posted') as net,
      (select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.journal_entries j on j.id = l.journal_entry_id
        where l.account_id = a.id and j.status = 'posted' and j.source_kind is not null) as net_auto,
      (select b.balance from public.bank_transactions b where b.account_id = a.id and b.balance is not null
        order by b.txn_date desc, b.created_at desc limit 1) as stmt_balance,
      (select b.txn_date from public.bank_transactions b where b.account_id = a.id and b.balance is not null
        order by b.txn_date desc, b.created_at desc limit 1) as stmt_date,
      (select r.ending_balance from public.bank_reconciliations r where r.account_id = a.id order by r.period_end desc limit 1) as recon_balance,
      (select r.period_end from public.bank_reconciliations r where r.account_id = a.id order by r.period_end desc limit 1) as recon_date,
      (select count(*) from public.bank_transactions b where b.account_id = a.id and b.status = 'unmatched') as unmatched
    from public.accounts a
    where a.client_id = p_client and a.is_active and (
      (lower(a.type) = 'asset' and a.subtype in ('bank','checking','savings','cash','undeposited_funds'))
      or (lower(a.type) = 'liability' and a.subtype in ('credit_card','credit card')))
  ) t;

  select coalesce(jsonb_agg(to_jsonb(u) order by u.d desc), '[]'::jsonb) into v_unposted from (
    select * from (
      select 'Expense' as kind, e.id, e.expense_date as d, coalesce(nullif(e.merchant,''), e.category) as label, e.amount
        from public.expenses e
       where e.client_id = p_client and e.created_at >= v_since and coalesce(e.amount,0) > 0
         and lower(coalesce(e.status,'')) not in ('rejected','void','declined')
         and not exists (select 1 from public.journal_entries j where j.source_kind = 'expense' and j.source_id = e.id)
      union all
      select 'Bill payment', e.id, (e.paid_at at time zone 'America/New_York')::date, coalesce(nullif(e.merchant,''), e.category), e.amount
        from public.expenses e
       where e.client_id = p_client and e.created_at >= v_since and coalesce(e.amount,0) > 0 and e.due_date is not null and e.paid_at is not null
         and lower(coalesce(e.status,'')) not in ('rejected','void','declined')
         and not exists (select 1 from public.journal_entries j where j.source_kind = 'bill_payment' and j.source_id = e.id)
      union all
      select 'Income', i.id, i.income_date, coalesce(nullif(i.source,''), i.category), i.amount
        from public.income i
       where i.client_id = p_client and public.ledger_income_ok(i)
         and not exists (select 1 from public.journal_entries j where j.source_kind = 'income' and j.source_id = i.id)
      union all
      select 'Invoice', v.id, v.issue_date, coalesce(v.invoice_number,'') || ' ' || coalesce(v.customer_name,''), v.total
        from public.client_invoices v
       where v.client_id = p_client and public.ledger_invoice_ar_ok(v)
         and not exists (select 1 from public.journal_entries j where j.source_kind = 'invoice' and j.source_id = v.id)
      union all
      select 'Invoice payment', v.id, (v.paid_at at time zone 'America/New_York')::date, coalesce(v.invoice_number,'') || ' ' || coalesce(v.customer_name,''), v.total
        from public.client_invoices v
       where v.client_id = p_client and public.ledger_invoice_pay_ok(v)
         and not exists (select 1 from public.journal_entries j where j.source_kind = 'invoice_payment' and j.source_id = v.id)
    ) z order by z.d desc nulls last limit 100
  ) u;

  -- entries made by the old browser code after the switch-on (should be none once everyone has refreshed)
  select count(*) into v_old from public.journal_entries j
   where j.client_id = p_client and j.source_kind is null and j.created_by is null and j.created_at >= v_since
     and (j.reference like 'INV-%' or j.reference like 'INV-PAID-%' or j.reference like 'EXP-%');

  return jsonb_build_object('since', v_since, 'accounts', v_accts, 'unposted', v_unposted, 'old_code_entries', v_old,
    'auto_entries', (select count(*) from public.journal_entries j where j.client_id = p_client and j.source_kind is not null));
end $$;

-- ── 8. Nobody outside the database calls these directly ─────────────────────────────────────
revoke all on function public.ledger_since(uuid), public.ledger_acct(uuid, text), public.ledger_default_bank(uuid),
  public.ledger_income_ok(public.income), public.ledger_invoice_ar_ok(public.client_invoices), public.ledger_invoice_pay_ok(public.client_invoices),
  public.ledger_post(uuid, date, text, text, text, uuid, jsonb), public.ledger_build(text, uuid), public.ledger_sync(text, uuid),
  public.ledger_unpost(text[], uuid), public.ledger_safe_sync(text, uuid),
  public.trg_ledger_expense(), public.trg_ledger_income(), public.trg_ledger_invoice(), public.trg_ledger_deposit(), public.trg_ledger_bank_match(),
  public.guard_auto_journal(), public.guard_ledger_since()
  from public, anon, authenticated;
revoke all on function public.ledger_check(uuid) from public, anon;
grant execute on function public.ledger_check(uuid) to authenticated;
