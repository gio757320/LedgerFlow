-- Time tracking for business clients (hours per customer, optional timer, bill unbilled hours onto a draft invoice).
-- Dec 17 2026.
create table if not exists public.client_time_entries (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id) on delete cascade,
  entry_date date not null default current_date,
  customer_id uuid,
  customer_name text,
  description text not null default '',
  hours numeric(6,2) not null default 0 check (hours >= 0 and hours <= 24),
  hourly_rate numeric(10,2) not null default 0 check (hourly_rate >= 0),
  billable boolean not null default true,
  timer_started_at timestamptz,            -- set while a timer is running (hours = 0 until stopped)
  invoice_id uuid references public.client_invoices(id) on delete set null,   -- set once billed
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists client_time_entries_client_idx on public.client_time_entries (client_id, entry_date desc);
-- only one running timer per client
create unique index if not exists client_time_one_timer on public.client_time_entries (client_id) where timer_started_at is not null;

create or replace function public.check_time_entry() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.customer_id is not null and not exists (select 1 from public.client_contacts c where c.id = new.customer_id and c.client_id = new.client_id and c.kind = 'customer') then
    raise exception 'customer_id must be a customer of the same client';
  end if;
  if new.invoice_id is not null and not exists (select 1 from public.client_invoices i where i.id = new.invoice_id and i.client_id = new.client_id) then
    raise exception 'invoice must belong to the same client';
  end if;
  if tg_op = 'UPDATE' and old.invoice_id is not null and new.invoice_id is not null
     and (new.hours is distinct from old.hours or new.hourly_rate is distinct from old.hourly_rate or new.customer_id is distinct from old.customer_id
          or new.entry_date is distinct from old.entry_date or new.billable is distinct from old.billable or new.description is distinct from old.description) then
    raise exception 'This time entry is already on an invoice and cannot be changed';
  end if;
  if new.invoice_id is not null and new.timer_started_at is not null then
    raise exception 'A running timer cannot be billed';
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists trg_check_time_entry on public.client_time_entries;
create trigger trg_check_time_entry before insert or update on public.client_time_entries
  for each row execute function public.check_time_entry();
revoke execute on function public.check_time_entry() from public, anon, authenticated;

alter table public.client_time_entries enable row level security;
create policy "clients manage own time" on public.client_time_entries for all to authenticated
  using (client_id = (select c.id from public.clients c where c.auth_user_id = auth.uid()))
  with check (client_id = (select c.id from public.clients c where c.auth_user_id = auth.uid()));
create policy "firm staff manage time" on public.client_time_entries for all to authenticated
  using (public.is_firm_staff()) with check (public.is_firm_staff());

-- Table access (Data API): signed-in users only, never anon.
revoke all on public.client_time_entries from anon;
grant select, insert, update, delete on public.client_time_entries to authenticated;
grant select, insert, update, delete on public.client_time_entries to service_role;
