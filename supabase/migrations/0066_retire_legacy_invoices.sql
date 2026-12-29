-- Retire the old firm "invoices" table (firm invoices live in client_billing).
-- 1) enqueue_due_alerts(): the firm-invoice due-soon email reads client_billing (paid_at) instead of invoices.
-- 2) Drop trigger trg_invoice_journal and function post_invoice_journal_entry (it posted firm invoices into a client's books).
-- 3) Rename invoices -> invoices_legacy and remove all access; its single sample row is kept until the owner approves deleting it.
-- (Applied live Dec 28 2026; the full enqueue_due_alerts() body is in the live database.)
drop trigger if exists trg_invoice_journal on public.invoices;
drop function if exists public.post_invoice_journal_entry();
alter table public.invoices rename to invoices_legacy;
revoke all on public.invoices_legacy from anon, authenticated;
comment on table public.invoices_legacy is 'Retired Dec 28 2026. Firm invoices now live in client_billing. Kept (1 sample row) until the owner approves deleting it.';
