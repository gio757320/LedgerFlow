-- 0035: email alerts to clients.
-- Events create rows in email_outbox (a queue). The edge function `send-client-emails`
-- sends them through Resend. Nothing is sent until email_settings.enabled = true.
-- Server-only tables: service_role access only (never anon / authenticated).

alter table public.clients add column if not exists email_alerts boolean not null default true;

create table if not exists public.email_settings (
  id           int primary key default 1 check (id = 1),
  enabled      boolean not null default false,
  from_name    text not null default 'Manrique & Associates',
  from_email   text not null default 'no-reply@manriqueassociates.com',
  reply_to     text,
  test_redirect text,           -- if set, every email goes here instead (for testing)
  portal_url   text not null default 'https://portal.manriqueassociates.com'
);
insert into public.email_settings (id) values (1) on conflict do nothing;
alter table public.email_settings enable row level security;
revoke all on public.email_settings from anon, authenticated, public;
grant all on public.email_settings to service_role;

create table if not exists public.email_outbox (
  id          uuid primary key default gen_random_uuid(),
  client_id   uuid references public.clients(id) on delete cascade,
  kind        text not null,                    -- message | letter | bills | requests
  to_email    text not null,
  to_name     text,
  subject     text not null,
  lines       text[] not null default '{}',     -- plain text lines shown in the email body
  button_text text,
  dedupe_key  text not null unique,
  send_after  timestamptz not null default now(),
  sent_at     timestamptz,
  attempts    int not null default 0,
  last_error  text,
  created_at  timestamptz not null default now()
);
create index if not exists email_outbox_pending on public.email_outbox (send_after) where sent_at is null;
alter table public.email_outbox enable row level security;
revoke all on public.email_outbox from anon, authenticated, public;
grant all on public.email_outbox to service_role;

-- Internal helper: queue one email for a client (only active clients with portal login + alerts on).
create or replace function public.queue_client_email(
  p_client uuid, p_kind text, p_subject text, p_lines text[], p_button text, p_dedupe text, p_delay interval default '0')
returns void language plpgsql security definer set search_path = public as $$
declare c record;
begin
  select id, full_name, email into c from public.clients
   where id = p_client and status = 'active' and auth_user_id is not null
     and email is not null and email_alerts and coalesce(is_firm, false) = false;
  if not found then return; end if;
  insert into public.email_outbox (client_id, kind, to_email, to_name, subject, lines, button_text, dedupe_key, send_after)
  values (c.id, p_kind, c.email, c.full_name, p_subject, p_lines, p_button, p_dedupe, now() + p_delay)
  on conflict (dedupe_key) do nothing;
end $$;
revoke all on function public.queue_client_email(uuid, text, text, text[], text, text, interval) from public, anon, authenticated;
grant execute on function public.queue_client_email(uuid, text, text, text[], text, text, interval) to service_role;

-- New message from staff: one email per client per hour (10-minute delay so a burst becomes one email).
create or replace function public.trg_email_staff_message() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.sender_role = 'staff' then
    perform public.queue_client_email(new.client_id, 'message', 'You have a new message from Manrique & Associates',
      array['Your accountant sent you a new message in your client portal.'], 'Read your message',
      'msg:' || new.client_id || ':' || floor(extract(epoch from now()) / 3600)::bigint, interval '10 minutes');
  end if;
  return new;
end $$;
drop trigger if exists email_staff_message on public.client_messages;
create trigger email_staff_message after insert on public.client_messages
  for each row execute function public.trg_email_staff_message();

-- Engagement letter sent for signature.
create or replace function public.trg_email_letter() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'sent' and (tg_op = 'INSERT' or old.status is distinct from 'sent') then
    perform public.queue_client_email(new.client_id, 'letter', 'Your engagement letter is ready to sign',
      array['Your engagement letter for tax year ' || coalesce(new.tax_year::text, '') || ' is ready for your review and signature.',
            'Please sign in to your client portal to read and sign it.'], 'Review and sign',
      'letter:' || new.id || ':' || coalesce(extract(epoch from new.sent_at)::bigint::text, '0'), interval '2 minutes');
  end if;
  return new;
end $$;
drop trigger if exists email_letter on public.engagement_letters;
create trigger email_letter after insert or update of status on public.engagement_letters
  for each row execute function public.trg_email_letter();

-- Daily: bills / invoices due within 3 days. Mondays: open requests (checklist) reminder.
create or replace function public.enqueue_due_alerts() returns int
language plpgsql security definer set search_path = public as $$
declare today date := (now() at time zone 'America/New_York')::date;
        r record; n int := 0; ls text[]; cnt int;
begin
  -- Bills the client has entered, due in the next 3 days (or already overdue by up to 14 days)
  for r in
    select e.client_id,
           array_agg(coalesce(nullif(e.merchant, ''), 'Bill') || ' — $' || to_char(e.amount, 'FM999,999,990.00')
                     || ' due ' || to_char(e.due_date, 'Mon DD') order by e.due_date) as items, count(*) as c
      from public.expenses e
     where e.paid_at is null and e.due_date is not null
       and e.due_date between today - 14 and today + 3
     group by e.client_id
  loop
    perform public.queue_client_email(r.client_id, 'bills', 'Bills due soon',
      array[r.c || ' bill' || case when r.c > 1 then 's are' else ' is' end || ' due soon or past due:'] || r.items[1:8]
        || case when r.c > 8 then array['…and ' || (r.c - 8) || ' more'] else array[]::text[] end,
      'Open Bill Tracker', 'bills:' || r.client_id || ':' || today, interval '0');
    n := n + 1;
  end loop;

  -- Invoices from the firm that are unpaid and due soon
  for r in
    select i.client_id,
           array_agg('Invoice ' || coalesce(i.invoice_number, '') || ' — $' || to_char(i.amount, 'FM999,999,990.00')
                     || ' due ' || to_char(i.due_date, 'Mon DD') order by i.due_date) as items, count(*) as c
      from public.invoices i
     where i.status not in ('paid', 'void') and i.paid_date is null and i.due_date is not null
       and i.due_date between today - 14 and today + 3
     group by i.client_id
  loop
    perform public.queue_client_email(r.client_id, 'bills', 'Invoice from Manrique & Associates due soon',
      array['You have an invoice from Manrique & Associates due soon or past due:'] || r.items[1:8],
      'Open your portal', 'inv:' || r.client_id || ':' || today, interval '0');
    n := n + 1;
  end loop;

  -- Mondays: reminder of items we are still waiting on
  if extract(isodow from today) = 1 then
    for r in
      select k.client_id, count(*) as c,
             (array_agg(k.title order by k.sort_order))[1:8] as items
        from public.client_checklist_items k
       where k.status = 'open' and not coalesce(k.is_checked, false)
       group by k.client_id
    loop
      perform public.queue_client_email(r.client_id, 'requests', 'Items we are still waiting on',
        array['We are still waiting on ' || r.c || ' item' || case when r.c > 1 then 's' else '' end || ' from you:'] || r.items
          || case when r.c > 8 then array['…and ' || (r.c - 8) || ' more'] else array[]::text[] end,
        'Open your checklist', 'req:' || r.client_id || ':' || to_char(today, 'IYYY-IW'), interval '0');
      n := n + 1;
    end loop;
  end if;
  return n;
end $$;
revoke all on function public.enqueue_due_alerts() from public, anon, authenticated;
grant execute on function public.enqueue_due_alerts() to service_role;
