-- Online invoice payments (Stripe Connect, direct charges). Each client connects their OWN Stripe account.
create table public.client_stripe_accounts (
  client_id uuid primary key references public.clients(id) on delete cascade,
  stripe_account_id text not null unique,
  charges_enabled boolean not null default false,
  payouts_enabled boolean not null default false,
  details_submitted boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.client_stripe_accounts enable row level security;
create policy stripe_acct_client_read on public.client_stripe_accounts for select to authenticated
  using (client_id in (select id from public.clients where auth_user_id = auth.uid()));
create policy stripe_acct_staff_read on public.client_stripe_accounts for select to authenticated
  using (public.is_firm_staff());
-- (the project gives new tables broad default grants: keep only what is needed; never anon)
revoke all on public.client_stripe_accounts from anon, authenticated;
grant select on public.client_stripe_accounts to authenticated;
grant select, insert, update, delete on public.client_stripe_accounts to service_role;

create table public.stripe_events (
  id text primary key,
  type text,
  received_at timestamptz not null default now()
);
alter table public.stripe_events enable row level security;
revoke all on public.stripe_events from anon, authenticated;
grant select, insert, delete on public.stripe_events to service_role;

alter table public.client_invoices
  add column public_token text unique default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  add column stripe_session_id text,
  add column stripe_payment_intent text;
create index client_invoices_stripe_session_idx on public.client_invoices (stripe_session_id) where stripe_session_id is not null;
