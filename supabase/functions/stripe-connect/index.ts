// Lets a client connect THEIR OWN Stripe account (Stripe Connect, Accounts v2: full Dashboard, Stripe collects fees and covers losses
// = the old "Standard" model) so customers can pay invoices online.
// Needs secret STRIPE_SECRET_KEY (the firm's platform key; typed by the owner in the Supabase dashboard only).
// Body: { action: 'link' | 'status', client_id }.  'link' returns a Stripe-hosted setup page URL; 'status' refreshes and returns the connection state.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const PORTAL = Deno.env.get('PORTAL_URL') || 'https://portal.manriqueassociates.com';
const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type', 'Access-Control-Allow-Methods': 'POST, OPTIONS' };
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

// Accounts v2 API: JSON bodies, versioned header.
const V2 = '2026-12-16.preview';
async function stripeV2(path: string, method: string, body?: Record<string, unknown>) {
  const key = Deno.env.get('STRIPE_SECRET_KEY');
  if (!key) throw new Error('STRIPE_SECRET_KEY is not set');
  const r = await fetch(`https://api.stripe.com/v2/${path}`, {
    method, headers: { Authorization: `Bearer ${key}`, 'Stripe-Version': V2, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  const j = await r.json();
  if (!r.ok) throw new Error(j?.error?.message || `Stripe error ${r.status}`);
  return j;
}
// Reads what we need from a v2 account: can it take card payments, and is anything still required from the owner?
function readState(a: any) {
  const card = a?.configuration?.merchant?.capabilities?.card_payments?.status;
  const entries = Array.isArray(a?.requirements?.entries) ? a.requirements.entries : [];
  const due = entries.filter((e: any) => ['currently_due', 'past_due'].includes(e?.minimum_deadline?.status));
  const charges_enabled = card === 'active';
  return { charges_enabled, payouts_enabled: charges_enabled, details_submitted: charges_enabled || due.length === 0 };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);
  try {
    const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
    const jwt = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
    const { data: u } = await admin.auth.getUser(jwt);
    const user = u?.user;
    if (!user) return json({ error: 'Please sign in again.' }, 401);

    const { action, client_id } = await req.json();
    if (!client_id || !['link', 'status'].includes(action)) return json({ error: 'Bad request' }, 400);

    const { data: client } = await admin.from('clients').select('id, auth_user_id, full_name, email, is_firm').eq('id', client_id).maybeSingle();
    if (!client) return json({ error: 'Client not found' }, 404);
    const isOwnerLogin = client.auth_user_id === user.id;
    let isStaff = false;
    if (!isOwnerLogin) {
      const { data: fs } = await admin.from('firm_staff').select('id').or(`auth_user_id.eq.${user.id},email.ilike.${(user.email || '').replace(/[,()]/g, '')}`).limit(1);
      isStaff = !!(fs && fs.length);
    }
    if (!isOwnerLogin && !isStaff) return json({ error: 'Not allowed' }, 403);

    const { data: row } = await admin.from('client_stripe_accounts').select('*').eq('client_id', client_id).maybeSingle();

    if (action === 'status') {
      if (!row) return json({ connected: false });
      const a = await stripeV2(`core/accounts/${row.stripe_account_id}?include=configuration.merchant&include=requirements`, 'GET');
      const upd = { ...readState(a), updated_at: new Date().toISOString() };
      await admin.from('client_stripe_accounts').update(upd).eq('client_id', client_id);
      return json({ connected: true, ...upd });
    }

    // action === 'link'
    let acct = row?.stripe_account_id as string | undefined;
    if (!acct) {
      const a = await stripeV2('core/accounts', 'POST', {
        contact_email: client.email || undefined,
        display_name: client.full_name,
        dashboard: 'full',
        identity: { country: 'us' },
        configuration: { merchant: { capabilities: { card_payments: { requested: true } } } },
        defaults: { currency: 'usd', responsibilities: { fees_collector: 'stripe', losses_collector: 'stripe' }, locales: ['en-US'] },
        metadata: { ledgerflow_client_id: client_id },
        include: ['configuration.merchant', 'requirements'],
      });
      acct = a.id as string;
      const { error } = await admin.from('client_stripe_accounts').insert({ client_id, stripe_account_id: acct });
      if (error) return json({ error: 'Could not save the connection: ' + error.message }, 500);
    }
    const link = await stripeV2('core/account_links', 'POST', {
      account: acct,
      use_case: { type: 'account_onboarding', account_onboarding: {
        configurations: ['merchant'],
        refresh_url: `${PORTAL}/?stripe=refresh`, return_url: `${PORTAL}/?stripe=return`,
      } },
    });
    return json({ url: link.url });
  } catch (e) {
    return json({ error: String((e as Error).message || e).slice(0, 300) }, 500);
  }
});
