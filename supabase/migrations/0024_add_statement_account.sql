-- Lets a client (or staff) add a bank or credit card account to the client's chart of accounts.
create or replace function public.add_statement_account(p_client uuid, p_name text, p_kind text) returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; n int; v_type text; v_sub text; v_start int; v_name text := left(trim(coalesce(p_name, '')), 80);
begin
  if not public.deposit_can_access(p_client) then raise exception 'not allowed'; end if;
  if length(v_name) = 0 then raise exception 'enter a name for the account'; end if;
  if p_kind = 'bank' then v_type := 'Asset'; v_sub := 'cash'; v_start := 1020;
  elsif p_kind = 'credit_card' then v_type := 'Liability'; v_sub := 'credit_card'; v_start := 2400;
  else raise exception 'kind must be bank or credit_card'; end if;
  if exists (select 1 from public.accounts where client_id = p_client and type = v_type and lower(name) = lower(v_name)) then
    raise exception 'an account with that name already exists';
  end if;
  n := v_start;
  while exists (select 1 from public.accounts where client_id = p_client and account_number = n::text) loop n := n + 1; end loop;
  insert into public.accounts (client_id, account_number, name, type, subtype, is_active) values (p_client, n::text, v_name, v_type, v_sub, true) returning id into v_id;
  return v_id;
end $$;
revoke all on function public.add_statement_account(uuid,text,text) from public, anon;
grant execute on function public.add_statement_account(uuid,text,text) to authenticated;
