-- Items (products/services) and stock movements for business clients.
create table if not exists public.client_items (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id) on delete cascade,
  kind text not null default 'product' check (kind in ('product','service')),
  name text not null check (length(trim(name)) > 0),
  sku text,
  description text,
  unit text,
  price numeric(12,2) not null default 0 check (price >= 0),
  cost numeric(12,2) not null default 0 check (cost >= 0),
  track_stock boolean not null default false,
  reorder_point numeric(12,2) not null default 0 check (reorder_point >= 0),
  active boolean not null default true,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists client_items_name_uidx on public.client_items (client_id, lower(trim(name)));
create index if not exists client_items_client_idx on public.client_items (client_id);

create table if not exists public.stock_movements (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.clients(id) on delete cascade,
  item_id uuid not null references public.client_items(id) on delete cascade,
  qty_change numeric(12,2) not null check (qty_change <> 0),
  reason text not null check (reason in ('opening','purchase','adjustment','return','sale')),
  note text,
  invoice_id uuid references public.client_invoices(id) on delete cascade,
  moved_on date not null default current_date,
  created_at timestamptz not null default now()
);
create index if not exists stock_movements_item_idx on public.stock_movements (item_id);
create index if not exists stock_movements_client_idx on public.stock_movements (client_id);
create index if not exists stock_movements_invoice_idx on public.stock_movements (invoice_id);

drop trigger if exists trg_client_items_updated on public.client_items;
create trigger trg_client_items_updated before update on public.client_items for each row execute function public.set_updated_at();

-- A movement must belong to an item of the same client
create or replace function public.check_stock_item() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.client_items i where i.id = new.item_id and i.client_id = new.client_id) then
    raise exception 'item must belong to the same client';
  end if;
  return new;
end $$;
drop trigger if exists trg_check_stock_item on public.stock_movements;
create trigger trg_check_stock_item before insert or update of item_id, client_id on public.stock_movements for each row execute function public.check_stock_item();

-- Sales: when an invoice is Sent or Paid, take its tracked items out of stock; Draft/Void/deleted puts them back.
create or replace function public.sync_invoice_stock() returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from public.stock_movements where invoice_id = new.id and reason = 'sale';
  if new.status in ('sent','paid') then
    insert into public.stock_movements (client_id, item_id, qty_change, reason, note, invoice_id, moved_on)
    select new.client_id, i.id, -sum((l->>'qty')::numeric), 'sale', 'Invoice ' || new.invoice_number, new.id, new.issue_date
      from jsonb_array_elements(new.line_items) l
      join public.client_items i on i.id = nullif(l->>'item_id','')::uuid and i.client_id = new.client_id and i.track_stock
     where coalesce((l->>'qty')::numeric, 0) > 0
     group by i.id;
  end if;
  return new;
end $$;
drop trigger if exists trg_sync_invoice_stock on public.client_invoices;
create trigger trg_sync_invoice_stock after insert or update of status, line_items, issue_date, invoice_number on public.client_invoices
  for each row execute function public.sync_invoice_stock();
-- (deleting an invoice removes its sale movements through ON DELETE CASCADE)

-- Security
alter table public.client_items enable row level security;
alter table public.stock_movements enable row level security;

drop policy if exists clients_own_items on public.client_items;
create policy clients_own_items on public.client_items for all to authenticated
  using (client_id in (select id from public.clients where auth_user_id = auth.uid()))
  with check (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists firm_staff_all_items on public.client_items;
create policy firm_staff_all_items on public.client_items for all to authenticated
  using (public.is_firm_staff()) with check (public.is_firm_staff());

-- Clients/staff may read all movements and add/remove manual ones; 'sale' rows are written only by the invoice trigger
drop policy if exists clients_own_stock_read on public.stock_movements;
create policy clients_own_stock_read on public.stock_movements for select to authenticated
  using (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists clients_own_stock_insert on public.stock_movements;
create policy clients_own_stock_insert on public.stock_movements for insert to authenticated
  with check (reason <> 'sale' and client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists clients_own_stock_delete on public.stock_movements;
create policy clients_own_stock_delete on public.stock_movements for delete to authenticated
  using (reason <> 'sale' and client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists firm_staff_stock_read on public.stock_movements;
create policy firm_staff_stock_read on public.stock_movements for select to authenticated using (public.is_firm_staff());
drop policy if exists firm_staff_stock_insert on public.stock_movements;
create policy firm_staff_stock_insert on public.stock_movements for insert to authenticated with check (public.is_firm_staff() and reason <> 'sale');
drop policy if exists firm_staff_stock_delete on public.stock_movements;
create policy firm_staff_stock_delete on public.stock_movements for delete to authenticated using (public.is_firm_staff() and reason <> 'sale');

-- Access: tables created in public no longer get Data API access automatically
revoke all on public.client_items, public.stock_movements from anon;
grant select, insert, update, delete on public.client_items to authenticated;
grant select, insert, delete on public.stock_movements to authenticated;
grant all on public.client_items, public.stock_movements to service_role;
