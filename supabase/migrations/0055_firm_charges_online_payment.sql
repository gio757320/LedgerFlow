-- Online payment of the firm's own invoices (client_billing) on the firm's own Stripe account.
alter table public.client_billing
  add column public_token text unique default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  add column payment_method text,
  add column stripe_session_id text,
  add column stripe_payment_intent text;
create index client_billing_stripe_session_idx on public.client_billing (stripe_session_id) where stripe_session_id is not null;
