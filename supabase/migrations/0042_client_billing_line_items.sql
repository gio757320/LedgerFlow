-- Applied via the Supabase connector. Firm charges can list several services.
-- client_billing.line_items jsonb: array of {service_id, description, qty, price}; null for older charges.
-- description and amount stay as the summary and the total, so every existing screen keeps working.
alter table public.client_billing add column if not exists line_items jsonb;
alter table public.client_billing add constraint client_billing_line_items_is_array
  check (line_items is null or jsonb_typeof(line_items) = 'array');
