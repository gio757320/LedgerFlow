-- Books Check: compare the bank statement with the ledger AS OF the statement date.
-- Adds net_asof (ledger balance of each account through its last statement date) to ledger_check.
create or replace function public.ledger_check(p_client uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $fn$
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
      (select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.journal_entries j on j.id = l.journal_entry_id
        where l.account_id = a.id and j.status = 'posted'
          and j.entry_date <= (select b.txn_date from public.bank_transactions b where b.account_id = a.id and b.balance is not null
                                order by b.txn_date desc, b.created_at desc limit 1)) as net_asof,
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

  select count(*) into v_old from public.journal_entries j
   where j.client_id = p_client and j.source_kind is null and j.created_by is null and j.created_at >= v_since
     and (j.reference like 'INV-%' or j.reference like 'INV-PAID-%' or j.reference like 'EXP-%');

  return jsonb_build_object('since', v_since, 'accounts', v_accts, 'unposted', v_unposted, 'old_code_entries', v_old,
    'auto_entries', (select count(*) from public.journal_entries j where j.client_id = p_client and j.source_kind is not null));
end $fn$;
revoke all on function public.ledger_check(uuid) from public, anon;
grant execute on function public.ledger_check(uuid) to authenticated;
