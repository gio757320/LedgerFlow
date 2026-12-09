-- check_bank_account is shared by bank_imports (no import_id column) and bank_transactions: read import_id through jsonb.
create or replace function public.check_bank_account() returns trigger language plpgsql security definer set search_path = public as $$
declare v_import uuid := nullif(to_jsonb(new)->>'import_id', '')::uuid;
begin
  if not exists (select 1 from public.accounts a where a.id = new.account_id and a.client_id = new.client_id and a.type in ('Asset','Liability') and coalesce(a.subtype,'') <> 'undeposited_funds') then
    raise exception 'statement account must be a bank or credit card account of the same client';
  end if;
  if v_import is not null and not exists (select 1 from public.bank_imports i where i.id = v_import and i.account_id = new.account_id and i.client_id = new.client_id) then
    raise exception 'import does not belong to this account';
  end if;
  return new;
end $$;
