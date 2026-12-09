-- Sales tax (and related taxes) per location, with remittance records.
create table if not exists public.tax_locations (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id) on delete cascade,
  name text not null check (length(trim(name)) > 0),
  state text,
  jurisdiction text,
  components jsonb not null default '[]'::jsonb,   -- [{ "name": "State sales tax", "rate": 6 }, ...]
  rate numeric(7,4) not null default 0 check (rate >= 0 and rate <= 100),  -- combined rate in percent (sum of components)
  filing_frequency text not null default 'monthly' check (filing_frequency in ('monthly','quarterly','annual')),
  due_day int not null default 20 check (due_day between 1 and 28),  -- day of the month after the period ends
  permit_number text,
  active boolean not null default true,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists tax_locations_name_uidx on public.tax_locations (client_id, lower(trim(name)));
create index if not exists tax_locations_client_idx on public.tax_locations (client_id);

create table if not exists public.tax_payments (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id) on delete cascade,
  location_id uuid not null references public.tax_locations(id) on delete cascade,
  period_start date not null,
  period_end date not null check (period_end >= period_start),
  amount numeric(12,2) not null check (amount > 0),
  paid_on date not null default current_date,
  reference text,
  note text,
  created_at timestamptz not null default now()
);
create index if not exists tax_payments_location_idx on public.tax_payments (location_id, period_start);
create index if not exists tax_payments_client_idx on public.tax_payments (client_id);

alter table public.client_invoices add column if not exists tax_location_id uuid references public.tax_locations(id) on delete set null;
create index if not exists client_invoices_tax_location_idx on public.client_invoices (tax_location_id);

drop trigger if exists trg_tax_locations_updated on public.tax_locations;
create trigger trg_tax_locations_updated before update on public.tax_locations for each row execute function public.set_updated_at();

create or replace function public.check_tax_location_link() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'client_invoices' then
    if new.tax_location_id is not null and not exists (select 1 from public.tax_locations l where l.id = new.tax_location_id and l.client_id = new.client_id) then
      raise exception 'tax location must belong to the same client';
    end if;
  else
    if not exists (select 1 from public.tax_locations l where l.id = new.location_id and l.client_id = new.client_id) then
      raise exception 'tax location must belong to the same client';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_check_invoice_tax_location on public.client_invoices;
create trigger trg_check_invoice_tax_location before insert or update of tax_location_id, client_id on public.client_invoices for each row execute function public.check_tax_location_link();
drop trigger if exists trg_check_tax_payment_location on public.tax_payments;
create trigger trg_check_tax_payment_location before insert or update of location_id, client_id on public.tax_payments for each row execute function public.check_tax_location_link();

alter table public.tax_locations enable row level security;
alter table public.tax_payments enable row level security;
drop policy if exists clients_own_tax_locations on public.tax_locations;
create policy clients_own_tax_locations on public.tax_locations for all to authenticated
  using (client_id in (select id from public.clients where auth_user_id = auth.uid()))
  with check (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists firm_staff_tax_locations on public.tax_locations;
create policy firm_staff_tax_locations on public.tax_locations for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());
drop policy if exists clients_own_tax_payments on public.tax_payments;
create policy clients_own_tax_payments on public.tax_payments for all to authenticated
  using (client_id in (select id from public.clients where auth_user_id = auth.uid()))
  with check (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists firm_staff_tax_payments on public.tax_payments;
create policy firm_staff_tax_payments on public.tax_payments for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());

revoke all on public.tax_locations, public.tax_payments from anon;
grant select, insert, update, delete on public.tax_locations, public.tax_payments to authenticated;
grant all on public.tax_locations, public.tax_payments to service_role;
