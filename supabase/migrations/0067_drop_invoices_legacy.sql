-- Owner approved Dec 28 2026: delete the retired old invoices table (it held 1 sample row, INV-2026-001 for Bella Vista Bakery).
drop table if exists public.invoices_legacy;
