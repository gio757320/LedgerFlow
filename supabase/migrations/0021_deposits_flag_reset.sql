-- Reset the in-RPC flag at the end of the deposit functions so it never lingers in the transaction.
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
  perform set_config('app.in_deposit_rpc', '', true);
  return v_dep;
end $$;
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
  perform set_config('app.in_deposit_rpc', '', true);
end $$;
