-- Final tax summary (sent to the client when the return is done): per return, refund or balance due, amount and payment/deposit method.
-- Staff send it; the client reads it in the portal. Nobody writes to the table directly.

create table if not exists public.tax_summaries (
  id         uuid primary key default gen_random_uuid(),
  client_id  uuid not null references public.clients(id) on delete cascade,
  tax_year   integer not null check (tax_year between 2000 and 2100),
  status     text not null default 'sent' check (status in ('sent','void')),
  addressee  text not null,
  address    text,
  greeting   text not null,
  lines      jsonb not null,
  signer     text not null default 'Giovanny Manrique',
  body       text not null check (char_length(body) between 100 and 10000),
  sent_at    timestamptz not null default now(),
  sent_by    uuid,
  viewed_at  timestamptz,
  void_reason text,
  voided_at  timestamptz,
  constraint tax_summary_lines_array check (jsonb_typeof(lines) = 'array' and jsonb_array_length(lines) between 1 and 8)
);
create index if not exists tax_summaries_client_idx on public.tax_summaries (client_id, tax_year);

alter table public.tax_summaries enable row level security;
drop policy if exists tax_summaries_read on public.tax_summaries;
create policy tax_summaries_read on public.tax_summaries for select to authenticated
  using (public.is_firm_staff() or client_id in (select id from public.clients where auth_user_id = auth.uid()));

revoke all on public.tax_summaries from anon, authenticated, public;
grant select on public.tax_summaries to authenticated;
grant all on public.tax_summaries to service_role;

create or replace function public.send_tax_summary(p_client uuid, p_tax_year integer, p_addressee text, p_address text, p_greeting text, p_lines jsonb, p_signer text, p_body text)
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
  update public.tax_summaries set status = 'void', void_reason = 'Replaced by a newer summary', voided_at = now()
    where client_id = p_client and tax_year = p_tax_year and status = 'sent';
  insert into public.tax_summaries (client_id, tax_year, addressee, address, greeting, lines, signer, body, sent_by)
    values (p_client, p_tax_year, btrim(p_addressee), nullif(btrim(coalesce(p_address,'')), ''), btrim(p_greeting), p_lines, coalesce(nullif(btrim(p_signer),''), 'Giovanny Manrique'), p_body, auth.uid())
    returning id into v_id;
  insert into public.client_messages (client_id, sender_role, sender_id, body, read_by_staff, read_by_client)
    values (p_client, 'staff', auth.uid(), 'Your ' || p_tax_year || ' tax summary is ready. You can view it on your Home page.', true, false);
  return v_id;
end $$;

create or replace function public.void_tax_summary(p_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_firm_staff() then raise exception 'Only firm staff can withdraw tax summaries'; end if;
  update public.tax_summaries set status = 'void', void_reason = nullif(btrim(p_reason), ''), voided_at = now() where id = p_id and status = 'sent';
  if not found then raise exception 'Summary not found or already withdrawn'; end if;
end $$;

create or replace function public.view_tax_summary(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.tax_summaries set viewed_at = now()
    where id = p_id and viewed_at is null and status = 'sent'
      and client_id in (select id from public.clients where auth_user_id = auth.uid());
end $$;

revoke all on function public.send_tax_summary(uuid, integer, text, text, text, jsonb, text, text) from public, anon;
revoke all on function public.void_tax_summary(uuid, text) from public, anon;
revoke all on function public.view_tax_summary(uuid) from public, anon;
grant execute on function public.send_tax_summary(uuid, integer, text, text, text, jsonb, text, text) to authenticated;
grant execute on function public.void_tax_summary(uuid, text) to authenticated;
grant execute on function public.view_tax_summary(uuid) to authenticated;
