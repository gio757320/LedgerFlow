-- Opening balances and posting older records (Dec 25 2026). Both are staff tools used from Reports -> Books Check.

-- 0) "Who made this" columns (journal entries, pay runs, tax return preparer, ...) pointed at the old one-person `staff` list,
--    but the app saves the id from `firm_staff`, so anyone but the first account would be refused. Point them at firm_staff.
--    NOT VALID = old rows are left exactly as they are; every new or changed value is checked.
do $$
declare c record; act text;
begin
  for c in select conrelid::regclass as tbl, conname, confdeltype,
                  (select attname from pg_attribute where attrelid = conrelid and attnum = conkey[1]) as col
             from pg_constraint where contype = 'f' and confrelid = 'public.staff'::regclass loop
    act := case c.confdeltype when 'n' then 'set null' when 'c' then 'cascade' else 'no action' end;
    execute format('alter table %s drop constraint %I', c.tbl, c.conname);
    execute format('alter table %s add constraint %I foreign key (%I) references public.firm_staff(id) on delete %s not valid', c.tbl, c.conname, c.col, act);
  end loop;
end $$;

-- 1) Opening balances: ONE entry that sets the starting balance of each balance-sheet account. The part that does not balance
--    goes to "Opening Balance Equity" (created if the chart does not have it).
--    p_lines: [{"account": "<account id>", "amount": 1234.56}]  amount = the natural balance
--    (assets: money you have; liabilities and equity: amount owed / owner's share). Use a negative number for an overdrawn
--    bank or a contra account such as Accumulated Depreciation.
create or replace function public.opening_balances_post(p_client uuid, p_date date, p_lines jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_je uuid; v_eq uuid; v_num text; v_dr numeric := 0; v_cr numeric := 0; v_lines jsonb := '[]'::jsonb;
  e jsonb; a record; v_amt numeric; v_seen uuid[] := '{}'; v_acct uuid; v_plug numeric;
begin
  if not public.is_firm_staff() then raise exception 'Only firm staff can enter opening balances.'; end if;
  if p_date is null then raise exception 'Choose the date of the balances.'; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'Enter at least one balance.'; end if;
  if exists (select 1 from public.journal_entries where client_id = p_client and reference = 'OPEN-BAL' and source_kind is null) then
    raise exception 'Opening balances were already entered for this client. Delete that entry under Journal Entries first if it has to be redone.';
  end if;

  for e in select * from jsonb_array_elements(p_lines) loop
    v_acct := nullif(e->>'account', '')::uuid;
    v_amt := round(coalesce((e->>'amount')::numeric, 0), 2);
    continue when v_amt = 0;
    if v_acct = any (v_seen) then raise exception 'The same account appears twice.'; end if;
    v_seen := v_seen || v_acct;
    select id, type, name into a from public.accounts where id = v_acct and client_id = p_client;
    if a.id is null then raise exception 'An account does not belong to this client.'; end if;
    if a.type not in ('Asset', 'Liability', 'Equity') then raise exception '% is not a balance-sheet account.', a.name; end if;
    if a.name ilike 'Opening Balance Equity' then continue; end if;
    if a.type = 'Asset' then
      v_lines := v_lines || jsonb_build_object('account', a.id, 'debit', greatest(v_amt, 0), 'credit', greatest(-v_amt, 0));
      v_dr := v_dr + greatest(v_amt, 0); v_cr := v_cr + greatest(-v_amt, 0);
    else
      v_lines := v_lines || jsonb_build_object('account', a.id, 'debit', greatest(-v_amt, 0), 'credit', greatest(v_amt, 0));
      v_dr := v_dr + greatest(-v_amt, 0); v_cr := v_cr + greatest(v_amt, 0);
    end if;
  end loop;
  if jsonb_array_length(v_lines) = 0 then raise exception 'Enter at least one balance.'; end if;

  v_plug := round(v_dr - v_cr, 2);
  if v_plug <> 0 then
    select id into v_eq from public.accounts where client_id = p_client and name ilike 'Opening Balance Equity' order by created_at limit 1;
    if v_eq is null then
      v_num := '3900';
      while exists (select 1 from public.accounts where client_id = p_client and account_number = v_num) loop v_num := (v_num::int + 1)::text; end loop;
      insert into public.accounts (client_id, account_number, name, type, subtype, is_active)
      values (p_client, v_num, 'Opening Balance Equity', 'Equity', 'owners_equity', true) returning id into v_eq;
    end if;
    v_lines := v_lines || jsonb_build_object('account', v_eq, 'debit', greatest(-v_plug, 0), 'credit', greatest(v_plug, 0));
  end if;

  insert into public.journal_entries (client_id, entry_date, reference, description, status, created_by)
  values (p_client, p_date, 'OPEN-BAL', 'Opening balances as of ' || to_char(p_date, 'Mon DD, YYYY'), 'posted',
          (select fs.id from public.firm_staff fs where fs.auth_user_id = auth.uid() limit 1))
  returning id into v_je;
  insert into public.journal_lines (journal_entry_id, account_id, debit, credit, memo, sort_order)
  select v_je, (x->>'account')::uuid, (x->>'debit')::numeric, (x->>'credit')::numeric, 'Opening balance', (o - 1)::int
    from jsonb_array_elements(v_lines) with ordinality as t(x, o);
  return jsonb_build_object('entry_id', v_je, 'lines', jsonb_array_length(v_lines), 'equity_plug', v_plug);
end $$;

-- 2) Post older records. Moves the client's automatic-posting start date earlier and posts every record created since then.
--    p_apply = false shows exactly what would happen and then undoes it (nothing is saved).
create or replace function public.ledger_backpost(p_client uuid, p_from date, p_apply boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_old timestamptz; v_new timestamptz; v_before jsonb; v_after jsonb; v_res jsonb; v_counts jsonb; v_legacy jsonb; v_unposted int; r record;
begin
  if not public.is_firm_admin() then raise exception 'Only an administrator can post older records.'; end if;
  select ledger_auto_since into v_old from public.clients where id = p_client;
  if v_old is null then raise exception 'Client not found.'; end if;
  if p_from is null or p_from < date '2000-01-01' then raise exception 'Choose a start date.'; end if;
  v_new := (p_from::timestamp at time zone 'America/New_York');
  if v_new >= v_old then
    raise exception 'Choose a date before the current start (%).', to_char(v_old at time zone 'America/New_York', 'Mon DD, YYYY');
  end if;

  begin
    select coalesce(jsonb_object_agg(k, jsonb_build_object('n', n, 'amt', amt)), '{}'::jsonb) into v_before from (
      select j.source_kind k, count(distinct j.id) n, coalesce(sum(l.debit), 0) amt
        from public.journal_entries j join public.journal_lines l on l.journal_entry_id = j.id
       where j.client_id = p_client and j.source_kind is not null group by 1) t;

    v_counts := jsonb_build_object(
      'expenses', (select count(*) from public.expenses where client_id = p_client and created_at >= v_new and created_at < v_old),
      'income', (select count(*) from public.income where client_id = p_client and created_at >= v_new and created_at < v_old),
      'invoices', (select count(*) from public.client_invoices where client_id = p_client
                    and (created_at >= v_new or (status = 'paid' and coalesce(paid_at, updated_at) >= v_new))),
      'deposits', (select count(*) from public.deposits where client_id = p_client and created_at >= v_new and created_at < v_old));

    update public.clients set ledger_auto_since = v_new where id = p_client;

    for r in select id from public.income where client_id = p_client and created_at >= v_new and created_at < v_old loop
      perform public.ledger_safe_sync('income', r.id); end loop;
    for r in select id from public.client_invoices where client_id = p_client
              and (created_at >= v_new or (status = 'paid' and coalesce(paid_at, updated_at) >= v_new)) loop
      perform public.ledger_safe_sync('invoice', r.id); perform public.ledger_safe_sync('invoice_payment', r.id); end loop;
    for r in select id from public.expenses where client_id = p_client and created_at >= v_new and created_at < v_old loop
      perform public.ledger_safe_sync('expense', r.id); perform public.ledger_safe_sync('bill_payment', r.id); end loop;
    for r in select id from public.deposits where client_id = p_client and created_at >= v_new and created_at < v_old loop
      perform public.ledger_safe_sync('deposit', r.id); end loop;

    select coalesce(jsonb_object_agg(k, jsonb_build_object('n', n, 'amt', amt)), '{}'::jsonb) into v_after from (
      select j.source_kind k, count(distinct j.id) n, coalesce(sum(l.debit), 0) amt
        from public.journal_entries j join public.journal_lines l on l.journal_entry_id = j.id
       where j.client_id = p_client and j.source_kind is not null group by 1) t;

    select jsonb_build_object('entries', count(distinct j.id), 'amount', coalesce(sum(l.debit), 0)) into v_legacy
      from public.journal_entries j join public.journal_lines l on l.journal_entry_id = j.id
     where j.client_id = p_client and j.source_kind is null and j.created_by is null;
    v_unposted := coalesce(jsonb_array_length(public.ledger_check(p_client) -> 'unposted'), 0);

    v_res := jsonb_build_object(
      'records', v_counts,
      'posted', coalesce((select jsonb_object_agg(k, jsonb_build_object(
                  'entries', (v_after -> k ->> 'n')::int - coalesce((v_before -> k ->> 'n')::int, 0),
                  'amount', (v_after -> k ->> 'amt')::numeric - coalesce((v_before -> k ->> 'amt')::numeric, 0)))
                 from jsonb_object_keys(v_after) k), '{}'::jsonb),
      'old_code_entries', v_legacy, 'not_posted', v_unposted,
      'old_start', v_old, 'new_start', v_new);

    if not p_apply then raise exception 'LFPREVIEW:%', v_res::text; end if;
  exception when others then
    if sqlerrm like 'LFPREVIEW:%' then return substr(sqlerrm, 11)::jsonb || jsonb_build_object('preview', true); end if;
    raise;
  end;
  return v_res || jsonb_build_object('applied', true);
end $$;

revoke all on function public.opening_balances_post(uuid, date, jsonb), public.ledger_backpost(uuid, date, boolean) from public, anon;
grant execute on function public.opening_balances_post(uuid, date, jsonb), public.ledger_backpost(uuid, date, boolean) to authenticated;
