-- Tax summary: add a "personal information on file" section the client reviews (name, address, filing status, dependents ...).
-- Social Security numbers and long account numbers are refused.
alter table public.tax_summaries add column if not exists personal_info jsonb not null default '[]'::jsonb;
alter table public.tax_summaries drop constraint if exists tax_summary_personal_array;
alter table public.tax_summaries add constraint tax_summary_personal_array check (jsonb_typeof(personal_info) = 'array' and jsonb_array_length(personal_info) <= 20);

drop function if exists public.send_tax_summary(uuid, integer, text, text, text, jsonb, text, text);
create or replace function public.send_tax_summary(p_client uuid, p_tax_year integer, p_addressee text, p_address text, p_greeting text, p_lines jsonb, p_signer text, p_body text, p_personal jsonb default '[]'::jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; r jsonb;
begin
  if not public.is_firm_staff() then raise exception 'Only firm staff can send tax summaries'; end if;
  if not exists (select 1 from public.clients where id = p_client) then raise exception 'Client not found'; end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 8 then raise exception 'Add between 1 and 8 returns'; end if;
  for r in select * from jsonb_array_elements(p_lines) loop
    if jsonb_typeof(r) <> 'object'
       or char_length(btrim(coalesce(r->>'return_type',''))) not between 2 and 60
       or coalesce(r->>'kind','') not in ('refund','balance_due')
       or coalesce(r->>'amount','') !~ '^[0-9]{1,9}(\.[0-9]{1,2})?$'
       or char_length(coalesce(r->>'method','')) > 40
       or coalesce(r->>'last4','') !~ '^[0-9]{0,4}$' then
      raise exception 'Each return needs a name, refund or balance due, and an amount (account digits: last 4 only)';
    end if;
  end loop;
  p_personal := coalesce(p_personal, '[]'::jsonb);
  if jsonb_typeof(p_personal) <> 'array' or jsonb_array_length(p_personal) > 20 then raise exception 'Too many personal information lines'; end if;
  for r in select * from jsonb_array_elements(p_personal) loop
    if jsonb_typeof(r) <> 'object'
       or char_length(btrim(coalesce(r->>'label',''))) not between 1 and 60
       or char_length(btrim(coalesce(r->>'value',''))) not between 1 and 300 then
      raise exception 'Each personal information line needs a label and a value';
    end if;
    if (r->>'value') ~ '[0-9]{3}[- ]?[0-9]{2}[- ]?[0-9]{4}' or (r->>'value') ~ '[0-9]{9,}' then
      raise exception 'Do not include Social Security or account numbers in the personal information (%)', r->>'label';
    end if;
  end loop;
  update public.tax_summaries set status = 'void', void_reason = 'Replaced by a newer summary', voided_at = now()
    where client_id = p_client and tax_year = p_tax_year and status = 'sent';
  insert into public.tax_summaries (client_id, tax_year, addressee, address, greeting, lines, personal_info, signer, body, sent_by)
    values (p_client, p_tax_year, btrim(p_addressee), nullif(btrim(coalesce(p_address,'')), ''), btrim(p_greeting), p_lines, p_personal, coalesce(nullif(btrim(p_signer),''), 'Giovanny Manrique'), p_body, auth.uid())
    returning id into v_id;
  insert into public.client_messages (client_id, sender_role, sender_id, body, read_by_staff, read_by_client)
    values (p_client, 'staff', auth.uid(), 'Your ' || p_tax_year || ' tax summary is ready. You can view it on your Home page. Please also review the personal information listed in it.', true, false);
  return v_id;
end $$;

revoke all on function public.send_tax_summary(uuid, integer, text, text, text, jsonb, text, text, jsonb) from public, anon;
grant execute on function public.send_tax_summary(uuid, integer, text, text, text, jsonb, text, text, jsonb) to authenticated;
