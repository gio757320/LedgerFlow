// Receives Stripe's "payment completed" notices for connected accounts and marks the invoice paid.
// Needs secrets — typed by the owner in the Supabase dashboard only:
//   STRIPE_WEBHOOK_SECRET           the "whsec_..." of the CONNECT webhook (clients' own Stripe accounts)
//   STRIPE_WEBHOOK_SECRET_PLATFORM  the "whsec_..." of the webhook on the FIRM'S OWN account (the firm's invoices to its clients)
// Safety: the signature must verify, the notice must come from the Stripe account connected to that invoice's client,
// and the amount must equal the invoice total. Each Stripe event id is handled once.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'Content-Type': 'application/json' } });
const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, '0')).join('');

async function verify(raw: string, header: string, secret: string, nowSec = Math.floor(Date.now() / 1000)): Promise<boolean> {
  const parts = Object.fromEntries(header.split(',').map((p) => p.split('=') as [string, string]));
  const t = Number(parts['t']); const sigs = header.split(',').filter((p) => p.startsWith('v1=')).map((p) => p.slice(3));
  if (!t || !sigs.length || Math.abs(nowSec - t) > 300) return false;
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const mac = hex(await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(`${t}.${raw}`)));
  return sigs.some((s) => s.length === mac.length && [...s].reduce((d, c, i) => d | (c.charCodeAt(0) ^ mac.charCodeAt(i)), 0) === 0);
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);
  const secrets = [Deno.env.get('STRIPE_WEBHOOK_SECRET'), Deno.env.get('STRIPE_WEBHOOK_SECRET_PLATFORM')].filter(Boolean) as string[];
  if (!secrets.length) return json({ error: 'not configured' }, 503);
  const raw = await req.text();
  const sigHeader = req.headers.get('Stripe-Signature') || '';
  let okSig = false;
  for (const sec of secrets) if (await verify(raw, sigHeader, sec)) { okSig = true; break; }
  if (!okSig) return json({ error: 'bad signature' }, 400);

  const ev = JSON.parse(raw);
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  try {
    // handled once only
    const { error: dup } = await admin.from('stripe_events').insert({ id: ev.id, type: ev.type });
    if (dup) return json({ ok: true, duplicate: true });

    if (ev.type === 'account.updated' && ev.data?.object?.id) {
      const a = ev.data.object;
      await admin.from('client_stripe_accounts').update({ charges_enabled: !!a.charges_enabled, payouts_enabled: !!a.payouts_enabled, details_submitted: !!a.details_submitted, updated_at: new Date().toISOString() }).eq('stripe_account_id', a.id);
      return json({ ok: true });
    }

    if (ev.type === 'checkout.session.completed' || ev.type === 'checkout.session.async_payment_succeeded') {
      const s = ev.data.object;
      if (s.payment_status !== 'paid') return json({ ok: true, ignored: 'not paid yet' });
      // The firm's own invoice (paid into the firm's own Stripe account: no connected account on the event)
      if (s.metadata?.billing_id) {
        if (ev.account) return json({ ok: true, ignored: 'billing event from a connected account' });
        const { data: bl } = await admin.from('client_billing').select('id, amount, status').eq('id', s.metadata.billing_id).maybeSingle();
        if (!bl) return json({ ok: true, ignored: 'unknown billing' });
        if (s.currency !== 'usd' || s.amount_total !== Math.round(Number(bl.amount) * 100)) return json({ ok: true, ignored: 'amount mismatch' });
        if (bl.status === 'unpaid') {
          const { error } = await admin.from('client_billing').update({ status: 'paid', paid_at: new Date().toISOString(), payment_method: 'Card (Stripe)', stripe_payment_intent: s.payment_intent || null }).eq('id', bl.id).eq('status', 'unpaid');
          if (error) throw error;
        }
        return json({ ok: true, paid: bl.id });
      }
      const invoiceId = s.metadata?.invoice_id || s.client_reference_id;
      if (!invoiceId || !ev.account) return json({ ok: true, ignored: 'no invoice' });
      const { data: inv } = await admin.from('client_invoices').select('id, client_id, total, status').eq('id', invoiceId).maybeSingle();
      if (!inv) return json({ ok: true, ignored: 'unknown invoice' });
      const { data: sa } = await admin.from('client_stripe_accounts').select('stripe_account_id').eq('client_id', inv.client_id).maybeSingle();
      if (!sa || sa.stripe_account_id !== ev.account) return json({ ok: true, ignored: 'account mismatch' });
      if (s.currency !== 'usd' || s.amount_total !== Math.round(Number(inv.total) * 100)) return json({ ok: true, ignored: 'amount mismatch' });
      if (inv.status === 'sent') {
        const { error } = await admin.from('client_invoices').update({ status: 'paid', paid_at: new Date().toISOString(), payment_method: 'Card (Stripe)', stripe_payment_intent: s.payment_intent || null }).eq('id', inv.id).eq('status', 'sent');
        if (error) throw error;
      }
      return json({ ok: true, paid: inv.id });
    }
    return json({ ok: true, ignored: ev.type });
  } catch (e) {
    // let Stripe retry: forget that we saw this event
    await admin.from('stripe_events').delete().eq('id', ev.id);
    return json({ error: String((e as Error).message || e).slice(0, 200) }, 500);
  }
});
