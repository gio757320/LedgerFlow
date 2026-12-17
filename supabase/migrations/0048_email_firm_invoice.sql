-- Applied via the Supabase connector (Dec 17 2026). Documentation stub.
-- client_billing.last_emailed_at.
-- email_firm_invoice(p_bill uuid, p_send boolean default false): firm staff only (security definer, execute for authenticated only).
--   p_send=false -> returns who it would go to + email settings state (enabled, test_redirect), last emailed time.
--   p_send=true  -> queues one row in email_outbox (kind 'invoice') with invoice number, due date, services, subtotal/discount/tax,
--   total and "How to pay" lines from firm_profile.payments; the existing send-client-emails function delivers it (test redirect and
--   the enabled switch still apply). Refuses void/paid invoices, clients with no email, firm records, and a second send within 1 minute.
--   Works whether or not the client has a portal login or email alerts on (it is an explicit staff action).

-- Dec 17 2026 (second part, applied via connector): designed invoice email.
-- email_outbox.payload jsonb; email_firm_invoice(p_bill, p_send, p_logo) now also stores a structured payload
--   (items, subtotal/discount/tax/total, pay methods, note, firm contact respecting the Firm Profile show_* switches, logo data URI
--   validated as png/jpeg <450 KB, passed in by the browser). Edge function send-client-emails (v3) renders kind='invoice' rows
--   with a branded HTML layout (logo attached inline via Resend content_id, amount-due box, services table, totals, "How to pay"),
--   all other emails keep the old layout. Rendering errors are caught per email.

-- Dec 17 2026 (third part): PDF copy attached to the invoice email.
-- Migration email_invoice_payload_client_info (applied via connector) added client_name, client_email, client_address and payable_to to the payload.
-- send-client-emails (v4) builds the PDF with pdf-lib (lazy import from esm.sh, see invoicePdf.ts) and attaches it as <invoice number>.pdf.
--   The PDF is optional: if it fails, the email is still sent and email_outbox.last_error says "sent without PDF: ...".

-- Dec 17 2026 (fourth part): same branded layout for the automatic client emails (message, letter, bills/invoice due soon, checklist reminder).
-- send-client-emails (v6): renderBranded(); logo = firm_profile.logo_data if uploaded, otherwise the firm name as text. Falls back to the old template on any error.
