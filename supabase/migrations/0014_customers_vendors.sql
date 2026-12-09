-- Customers and vendors share client_contacts (one address each).
alter table public.client_contacts add column if not exists kind text not null default 'customer';
alter table public.client_contacts drop constraint if exists client_contacts_kind_check;
alter table public.client_contacts add constraint client_contacts_kind_check check (kind in ('customer','vendor'));
create index if not exists client_contacts_client_kind_idx on public.client_contacts(client_id, kind);

alter table public.client_invoices add column if not exists customer_id uuid references public.client_contacts(id) on delete set null;
alter table public.expenses add column if not exists vendor_id uuid references public.client_contacts(id) on delete set null;
create index if not exists client_invoices_customer_idx on public.client_invoices(customer_id);
create index if not exists expenses_vendor_idx on public.expenses(vendor_id);

-- A link must point at a contact of the same client and the right kind
create or replace function public.check_invoice_customer() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.customer_id is not null and not exists (select 1 from public.client_contacts c where c.id = new.customer_id and c.client_id = new.client_id and c.kind = 'customer') then
    raise exception 'customer_id must be a customer of the same client';
  end if;
  return new;
end $$;
create or replace function public.check_expense_vendor() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.vendor_id is not null and not exists (select 1 from public.client_contacts c where c.id = new.vendor_id and c.client_id = new.client_id and c.kind = 'vendor') then
    raise exception 'vendor_id must be a vendor of the same client';
  end if;
  return new;
end $$;
drop trigger if exists trg_check_invoice_customer on public.client_invoices;
create trigger trg_check_invoice_customer before insert or update of customer_id, client_id on public.client_invoices for each row execute function public.check_invoice_customer();
drop trigger if exists trg_check_expense_vendor on public.expenses;
create trigger trg_check_expense_vendor before insert or update of vendor_id, client_id on public.expenses for each row execute function public.check_expense_vendor();

-- Link existing invoices to customers with the same name
update public.client_invoices i set customer_id = c.id
  from public.client_contacts c
 where i.customer_id is null and c.client_id = i.client_id and c.kind = 'customer'
   and lower(trim(c.company_name)) = lower(trim(i.customer_name));

-- Firm staff (any firm_staff login) can manage these, like the owner can today
drop policy if exists firm_staff_manage_client_invoices on public.client_invoices;
create policy firm_staff_manage_client_invoices on public.client_invoices for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());
drop policy if exists firm_staff_manage_expenses on public.expenses;
create policy firm_staff_manage_expenses on public.expenses for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());

-- Finance data is never for anon
revoke all on public.client_contacts, public.client_invoices, public.expenses from anon;
