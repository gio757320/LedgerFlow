-- Firm-side time tracking: staff log hours per client (or internal), with a timer, then bill them as a firm charge.
-- Dec 18 2026. Separate from client_time_entries (which are the clients' own time for their own customers).
create table if not exists public.firm_time_entries (
  id uuid primary key default gen_random_uuid(),
  client_id uuid references public.clients(id) on delete cascade,      -- null = internal firm time (never billable)
  staff_user_id uuid default auth.uid(),
  staff_label text,                                                    -- who logged it (their sign-in email)
  entry_date date not null default current_date,
  description text not null default '',
  hours numeric(6,2) not null default 0 check (hours >= 0 and hours <= 24),
  hourly_rate numeric(10,2) not null default 0 check (hourly_rate >= 0),
  billable boolean not null default true,
  timer_started_at timestamptz,
  billing_id uuid references public.client_billing(id) on delete set null,   -- set once billed (firm charge)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint firm_time_billable_needs_client check (not billable or client_id is not null)
);
create index if not exists firm_time_entries_client_idx on public.firm_time_entries (client_id, entry_date desc);
create index if not exists firm_time_entries_date_idx on public.firm_time_entries (entry_date desc);
-- one running timer per staff member
create unique index if not exists firm_time_one_timer on public.firm_time_entries (staff_user_id) where timer_started_at is not null;

create or replace function public.check_firm_time_entry() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.billing_id is not null and not exists (select 1 from public.client_billing b where b.id = new.billing_id and b.client_id = new.client_id) then
    raise exception 'billing record must belong to the same client';
  end if;
  if tg_op = 'UPDATE' and old.billing_id is not null and new.billing_id is not null
     and (new.hours is distinct from old.hours or new.hourly_rate is distinct from old.hourly_rate or new.client_id is distinct from old.client_id
          or new.entry_date is distinct from old.entry_date or new.billable is distinct from old.billable or new.description is distinct from old.description) then
    raise exception 'This time entry is already on a charge and cannot be changed';
  end if;
  if new.billing_id is not null and new.timer_started_at is not null then
    raise exception 'A running timer cannot be billed';
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists trg_check_firm_time_entry on public.firm_time_entries;
create trigger trg_check_firm_time_entry before insert or update on public.firm_time_entries
  for each row execute function public.check_firm_time_entry();
revoke execute on function public.check_firm_time_entry() from public, anon, authenticated;

alter table public.firm_time_entries enable row level security;
create policy "firm staff manage firm time" on public.firm_time_entries for all to authenticated
  using (public.is_firm_staff()) with check (public.is_firm_staff());

-- Table access (Data API): signed-in users only, never anon. Clients get no policy, so they see nothing.
revoke all on public.firm_time_entries from anon;
grant select, insert, update, delete on public.firm_time_entries to authenticated;
grant select, insert, update, delete on public.firm_time_entries to service_role;
