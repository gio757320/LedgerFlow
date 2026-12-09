-- Engagement letters (terms of engagement): staff send one per client per tax year; the client signs in the portal.
-- The exact wording is stored with each letter, so what the client agreed to can never change afterwards.
-- Nobody writes to the table directly: staff send/void and clients sign only through the functions below.

create table if not exists public.engagement_letters (
  id            uuid primary key default gen_random_uuid(),
  client_id     uuid not null references public.clients(id) on delete cascade,
  tax_year      integer not null check (tax_year between 2000 and 2100),
  status        text not null default 'sent' check (status in ('sent','signed','void')),
  addressee     text not null,
  body          text not null check (char_length(body) between 200 and 20000),
  body_version  text not null default 'terms-v1',
  sent_at       timestamptz not null default now(),
  sent_by       uuid,
  signed_name   text,
  signed_at     timestamptz,
  signed_by     uuid,
  void_reason   text,
  voided_at     timestamptz,
  constraint engagement_signed_complete check (status <> 'signed' or (signed_name is not null and signed_at is not null))
);
create unique index if not exists engagement_letters_one_active
  on public.engagement_letters (client_id, tax_year) where status in ('sent','signed');
create index if not exists engagement_letters_client_idx on public.engagement_letters (client_id);

alter table public.engagement_letters enable row level security;
drop policy if exists engagement_letters_read on public.engagement_letters;
create policy engagement_letters_read on public.engagement_letters for select to authenticated
  using (public.is_firm_staff() or client_id in (select id from public.clients where auth_user_id = auth.uid()));

revoke all on public.engagement_letters from anon, authenticated, public;
grant select on public.engagement_letters to authenticated;
grant all on public.engagement_letters to service_role;

-- staff: send a letter
create or replace function public.send_engagement_letter(p_client uuid, p_tax_year integer, p_addressee text, p_body text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not public.is_firm_staff() then raise exception 'Only firm staff can send engagement letters'; end if;
  if not exists (select 1 from public.clients where id = p_client) then raise exception 'Client not found'; end if;
  if exists (select 1 from public.engagement_letters where client_id = p_client and tax_year = p_tax_year and status in ('sent','signed')) then
    raise exception 'An engagement letter for % is already sent or signed. Withdraw it first to send a new one.', p_tax_year;
  end if;
  insert into public.engagement_letters (client_id, tax_year, addressee, body, sent_by)
    values (p_client, p_tax_year, btrim(p_addressee), p_body, auth.uid()) returning id into v_id;
  if not exists (select 1 from public.client_tasks where client_id = p_client and title = 'Sign engagement letter' and not completed) then
    insert into public.client_tasks (client_id, title, description, priority, created_by)
      values (p_client, 'Sign engagement letter', 'Review and sign your ' || p_tax_year || ' engagement letter on your Home page.', 'urgent', auth.uid());
  end if;
  insert into public.client_messages (client_id, sender_role, sender_id, body, read_by_staff, read_by_client)
    values (p_client, 'staff', auth.uid(), 'Your ' || p_tax_year || ' engagement letter is ready. Please review and sign it from your Home page.', true, false);
  return v_id;
end $$;

-- staff: withdraw a letter that has not been signed yet (signed letters are kept as the record)
create or replace function public.void_engagement_letter(p_letter uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_firm_staff() then raise exception 'Only firm staff can withdraw engagement letters'; end if;
  update public.engagement_letters set status = 'void', void_reason = nullif(btrim(p_reason), ''), voided_at = now()
    where id = p_letter and status = 'sent';
  if not found then raise exception 'Only a letter that is waiting for a signature can be withdrawn'; end if;
end $$;

-- client: sign by typing their full name
create or replace function public.sign_engagement_letter(p_letter uuid, p_name text)
returns void language plpgsql security definer set search_path = public as $$
declare l public.engagement_letters; v_name text := btrim(coalesce(p_name, ''));
begin
  select * into l from public.engagement_letters where id = p_letter;
  if not found or not exists (select 1 from public.clients where id = l.client_id and auth_user_id = auth.uid()) then
    raise exception 'Letter not found';
  end if;
  if l.status <> 'sent' then raise exception 'This letter is no longer waiting for a signature'; end if;
  if char_length(v_name) < 3 or char_length(v_name) > 150 then raise exception 'Please type your full name'; end if;
  update public.engagement_letters set status = 'signed', signed_name = v_name, signed_at = now(), signed_by = auth.uid() where id = p_letter;
  update public.client_tasks set completed = true, completed_at = now()
    where client_id = l.client_id and title = 'Sign engagement letter' and not completed;
  insert into public.client_messages (client_id, sender_role, sender_id, body, read_by_staff, read_by_client)
    values (l.client_id, 'client', auth.uid(), '✍️ I signed the ' || l.tax_year || ' engagement letter.', false, true);
end $$;

revoke all on function public.send_engagement_letter(uuid, integer, text, text) from public, anon;
revoke all on function public.void_engagement_letter(uuid, text) from public, anon;
revoke all on function public.sign_engagement_letter(uuid, text) from public, anon;
grant execute on function public.send_engagement_letter(uuid, integer, text, text) to authenticated;
grant execute on function public.void_engagement_letter(uuid, text) to authenticated;
grant execute on function public.sign_engagement_letter(uuid, text) to authenticated;
