// Public invoice page data for a client's customer. No login: access is by the invoice's long private link token.
//  GET  ?token=...                 -> what to show (invoice, business name, whether paying online is on)
//  POST { token, action:'pay' }    -> creates a Stripe Checkout page on the CLIENT'S OWN Stripe account and returns its URL
// Two kinds of invoice share this link: a business client's invoice to its customer (paid into the CLIENT'S Stripe account),
// and the FIRM's own invoice to a client (table client_billing; paid into the FIRM'S Stripe account; the firm absorbs the card fee).
// Needs secret STRIPE_SECRET_KEY. Returns nothing about other invoices or clients.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const PORTAL = Deno.env.get('PORTAL_URL') || 'https://portal.manriqueassociates.com';
const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type', 'Access-Control-Allow-Methods': 'GET, POST, OPTIONS' };
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });

function form(o: Record<string, unknown>, prefix = ''): string[] {
  const out: string[] = [];
  for (const [k, v] of Object.entries(o)) {
    if (v === undefined || v === null || v === '') continue;
    const key = prefix ? `${prefix}[${k}]` : k;
    if (typeof v === 'object') out.push(...form(v as Record<string, unknown>, key));
    else out.push(`${encodeURIComponent(key)}=${encodeURIComponent(String(v))}`);
  }
  return out;
}
const validToken = (t: unknown) => typeof t === 'string' && /^[a-f0-9]{64}$/.test(t);

async function load(admin: any, token: string) {
  const { data: inv } = await admin.from('client_invoices').select('id, client_id, invoice_number, customer_name, customer_email, line_items, subtotal, tax_amount, total, issue_date, due_date, status, paid_at, notes').eq('public_token', token).maybeSingle();
  if (!inv) return null;
  const { data: cl } = await admin.from('clients').select('full_name, email, phone, address, logo_url').eq('id', inv.client_id).maybeSingle();
  const { data: sa } = await admin.from('client_stripe_accounts').select('stripe_account_id, charges_enabled').eq('client_id', inv.client_id).maybeSingle();
  return { inv, cl, sa };
}

// The firm's own invoice (client_billing) found by its link token
const r2 = (n: number) => Math.round(n * 100) / 100;
async function loadFirm(admin: any, token: string) {
  const { data: b } = await admin.from('client_billing').select('id, client_id, invoice_number, description, amount, due_date, status, paid_at, notes, created_at, line_items, discount_type, discount_value, tax_rate').eq('public_token', token).maybeSingle();
  if (!b) return null;
  const { data: cl } = await admin.from('clients').select('full_name').eq('id', b.client_id).maybeSingle();
  const { data: fp } = await admin.from('firm_profile').select('firm_name, street, city, state, zip, phone, email, logo_data, show_address, show_phone, show_email').maybeSingle();
  const lines = (Array.isArray(b.line_items) ? b.line_items : []).filter((l: any) => l && (l.description || l.price));
  const items = lines.length ? lines.map((l: any) => ({ description: l.description || '', qty: l.qty ?? 1, price: l.price ?? 0 })) : [{ description: b.description || 'Services', qty: 1, price: Number(b.amount) || 0 }];
  const sub = r2(items.reduce((t: number, l: any) => t + (parseFloat(l.qty) || 0) * (parseFloat(l.price) || 0), 0));
  const v = parseFloat(b.discount_value) || 0, rate = parseFloat(b.tax_rate) || 0;
  const disc = b.discount_type === 'percent' ? r2(sub * Math.min(v, 100) / 100) : b.discount_type === 'amount' ? Math.min(v, sub) : 0;
  const tax = r2((sub - disc) * rate / 100);
  return { b, cl, fp, items, sub, disc, tax };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);

    if (req.method === 'GET') {
      const token = new URL(req.url).searchParams.get('token');
      if (!validToken(token)) return json({ error: 'not_found' }, 404);
      const r = await load(admin, token!);
      if (!r) {
        const f = await loadFirm(admin, token!);
        if (!f || f.b.status === 'void') return json({ error: 'not_found' }, 404);
        const { b, cl, fp } = f;
        const addr = fp?.show_address ? [fp.street, [fp.city, [fp.state, fp.zip].filter(Boolean).join(' ')].filter(Boolean).join(', ')].filter(Boolean).join(', ') : '';
        return json({
          kind: 'firm',
          invoice: { number: b.invoice_number, customer: cl?.full_name || '', items: f.items, subtotal: f.sub, discount: f.disc, tax: f.tax, total: b.amount, issued: (b.created_at || '').slice(0, 10), due: b.due_date, status: b.status === 'paid' ? 'paid' : 'sent', paid_at: b.paid_at, notes: b.notes },
          business: { name: fp?.firm_name || 'Manrique & Associates LLC', email: fp?.show_email ? fp?.email || '' : '', phone: fp?.show_phone ? fp?.phone || '' : '', address: addr, logo: fp?.logo_data || '' },
          can_pay: b.status === 'unpaid' && Number(b.amount) > 0,
        });
      }
      // drafts and voided invoices are not shown to customers
      if (r.inv.status === 'draft' || r.inv.status === 'void') return json({ error: 'not_found' }, 404);
      const { inv, cl, sa } = r;
      return json({
        invoice: { number: inv.invoice_number, customer: inv.customer_name, items: inv.line_items || [], subtotal: inv.subtotal, tax: inv.tax_amount, total: inv.total, issued: inv.issue_date, due: inv.due_date, status: inv.status, paid_at: inv.paid_at, notes: inv.notes },
        business: { name: cl?.full_name || '', email: cl?.email || '', phone: cl?.phone || '', address: cl?.address || '', logo: cl?.logo_url || '' },
        can_pay: inv.status === 'sent' && !!sa?.charges_enabled && Number(inv.total) > 0,
      });
    }

    if (req.method === 'POST') {
      const { token, action } = await req.json();
      if (!validToken(token) || action !== 'pay') return json({ error: 'not_found' }, 404);
      const r = await load(admin, token);
      if (!r) {
        // the firm's own invoice: paid into the firm's Stripe account (no Stripe-Account header); the firm covers the card fee
        const f = await loadFirm(admin, token);
        if (!f || f.b.status !== 'unpaid') return json({ error: 'This invoice cannot be paid online.' }, 400);
        const fcents = Math.round(Number(f.b.amount) * 100);
        if (!(fcents >= 50)) return json({ error: 'Online payment is not available for this amount.' }, 400);
        const fkey = Deno.env.get('STRIPE_SECRET_KEY');
        if (!fkey) return json({ error: 'Online payment is not set up yet.' }, 503);
        const fbody = form({
          mode: 'payment',
          client_reference_id: f.b.id,
          success_url: `${PORTAL}/?pay=${token}&paid=1`,
          cancel_url: `${PORTAL}/?pay=${token}`,
          line_items: { 0: { quantity: 1, price_data: { currency: 'usd', unit_amount: fcents, product_data: { name: `Invoice ${f.b.invoice_number || ''} — ${f.fp?.firm_name || 'Manrique & Associates LLC'}`.replace('Invoice  —', 'Invoice —') } } } },
          metadata: { billing_id: f.b.id },
          payment_intent_data: { metadata: { billing_id: f.b.id } },
        }).join('&');
        const fr = await fetch('https://api.stripe.com/v1/checkout/sessions', { method: 'POST', headers: { Authorization: `Bearer ${fkey}`, 'Content-Type': 'application/x-www-form-urlencoded' }, body: fbody });
        const fs = await fr.json();
        if (!fr.ok) return json({ error: 'Could not start the payment. Please try again later.' }, 502);
        await admin.from('client_billing').update({ stripe_session_id: fs.id }).eq('id', f.b.id);
        return json({ url: fs.url });
      }
      if (r.inv.status !== 'sent') return json({ error: 'This invoice cannot be paid online.' }, 400);
      const { inv, cl, sa } = r;
      if (!sa?.charges_enabled) return json({ error: 'Online payment is not available for this invoice.' }, 400);
      const cents = Math.round(Number(inv.total) * 100);
      if (!(cents >= 50)) return json({ error: 'Online payment is not available for this amount.' }, 400);

      const key = Deno.env.get('STRIPE_SECRET_KEY');
      if (!key) return json({ error: 'Online payment is not set up yet.' }, 503);
      const body = form({
        mode: 'payment',
        client_reference_id: inv.id,
        customer_email: inv.customer_email || undefined,
        success_url: `${PORTAL}/?pay=${token}&paid=1`,
        cancel_url: `${PORTAL}/?pay=${token}`,
        line_items: { 0: { quantity: 1, price_data: { currency: 'usd', unit_amount: cents, product_data: { name: `Invoice ${inv.invoice_number}${cl?.full_name ? ' — ' + cl.full_name : ''}` } } } },
        metadata: { invoice_id: inv.id },
        payment_intent_data: { metadata: { invoice_id: inv.id } },
      }).join('&');
      const sr = await fetch('https://api.stripe.com/v1/checkout/sessions', {
        method: 'POST', headers: { Authorization: `Bearer ${key}`, 'Stripe-Account': sa.stripe_account_id, 'Content-Type': 'application/x-www-form-urlencoded' }, body,
      });
      const s = await sr.json();
      if (!sr.ok) return json({ error: 'Could not start the payment. Please try again later.' }, 502);
      await admin.from('client_invoices').update({ stripe_session_id: s.id }).eq('id', inv.id);
      return json({ url: s.url });
    }
    return json({ error: 'Not allowed' }, 405);
  } catch (_e) {
    return json({ error: 'Something went wrong. Please try again.' }, 500);
  }
});
