-- Estimates / quotes that a business client (or firm staff for that client) sends to the client's customers.
-- Dec 17 2026. An accepted estimate can be converted to a normal invoice (done in the app; estimate then shows "invoiced").
create table if not exists public.client_estimates (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id) on delete cascade,
  estimate_number text not null,
  customer_id uuid,
  customer_name text not null,
  customer_email text,
  issue_date date not null default current_date,
  expires_on date,
  status text not null default 'draft' check (status in ('draft','sent','accepted','declined','invoiced')),
  line_items jsonb not null default '[]'::jsonb,
  subtotal numeric not null default 0 check (subtotal >= 0),
  tax_location_id uuid,
  tax_rate numeric not null default 0 check (tax_rate >= 0 and tax_rate <= 100),
  tax_amount numeric not null default 0 check (tax_amount >= 0),
  total numeric not null default 0 check (total >= 0),
  notes text,
  invoice_id uuid references public.client_invoices(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (client_id, estimate_number)
);
create index if not exists client_estimates_client_idx on public.client_estimates (client_id, created_at desc);

create or replace function public.check_estimate_links() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.customer_id is not null and not exists (select 1 from public.client_contacts c where c.id = new.customer_id and c.client_id = new.client_id and c.kind = 'customer') then
    raise exception 'customer_id must be a customer of the same client';
  end if;
  if new.tax_location_id is not null and not exists (select 1 from public.tax_locations l where l.id = new.tax_location_id and l.client_id = new.client_id) then
    raise exception 'tax location must belong to the same client';
  end if;
  if new.invoice_id is not null and not exists (select 1 from public.client_invoices i where i.id = new.invoice_id and i.client_id = new.client_id) then
    raise exception 'invoice must belong to the same client';
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists trg_check_estimate_links on public.client_estimates;
create trigger trg_check_estimate_links before insert or update on public.client_estimates
  for each row execute function public.check_estimate_links();

alter table public.client_estimates enable row level security;
create policy "clients manage own estimates" on public.client_estimates for all to authenticated
  using (client_id = (select c.id from public.clients c where c.auth_user_id = auth.uid()))
  with check (client_id = (select c.id from public.clients c where c.auth_user_id = auth.uid()));
create policy "firm staff manage estimates" on public.client_estimates for all to authenticated
  using (public.is_firm_staff()) with check (public.is_firm_staff());

-- Table access (Data API): signed-in users only, never anon.
revoke all on public.client_estimates from anon;
grant select, insert, update, delete on public.client_estimates to authenticated;
grant select, insert, update, delete on public.client_estimates to service_role;

-- Part 2 (applied as migration "estimates_revoke_trigger_fn"): the trigger function is not meant to be called directly.
revoke execute on function public.check_estimate_links() from public, anon, authenticated;
