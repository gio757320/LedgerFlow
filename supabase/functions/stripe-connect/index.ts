// Lets a client connect THEIR OWN Stripe account (Stripe Connect "Standard") so customers can pay invoices online.
// Needs secret STRIPE_SECRET_KEY (the firm's platform key; typed by the owner in the Supabase dashboard only).
// Body: { action: 'link' | 'status', client_id }.  'link' returns a Stripe-hosted setup page URL; 'status' refreshes and returns the connection state.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const PORTAL = Deno.env.get('PORTAL_URL') || 'https://portal.manriqueassociates.com';
const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type', 'Access-Control-Allow-Methods': 'POST, OPTIONS' };
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

// Stripe wants form-encoded bodies with bracket keys for nested values.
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
async function stripe(path: string, method: string, body?: Record<string, unknown>) {
  const key = Deno.env.get('STRIPE_SECRET_KEY');
  if (!key) throw new Error('STRIPE_SECRET_KEY is not set');
  const r = await fetch(`https://api.stripe.com/v1/${path}`, {
    method, headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/x-www-form-urlencoded' },
    body: body ? form(body).join('&') : undefined,
  });
  const j = await r.json();
  if (!r.ok) throw new Error(j?.error?.message || `Stripe error ${r.status}`);
  return j;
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
      const a = await stripe(`accounts/${row.stripe_account_id}`, 'GET');
      const upd = { charges_enabled: !!a.charges_enabled, payouts_enabled: !!a.payouts_enabled, details_submitted: !!a.details_submitted, updated_at: new Date().toISOString() };
      await admin.from('client_stripe_accounts').update(upd).eq('client_id', client_id);
      return json({ connected: true, ...upd });
    }

    // action === 'link'
    let acct = row?.stripe_account_id as string | undefined;
    if (!acct) {
      const a = await stripe('accounts', 'POST', {
        type: 'standard', email: client.email || undefined,
        business_profile: { name: client.full_name },
        metadata: { ledgerflow_client_id: client_id },
      });
      acct = a.id as string;
      const { error } = await admin.from('client_stripe_accounts').insert({ client_id, stripe_account_id: acct });
      if (error) return json({ error: 'Could not save the connection: ' + error.message }, 500);
    }
    const link = await stripe('account_links', 'POST', {
      account: acct, type: 'account_onboarding',
      refresh_url: `${PORTAL}/?stripe=refresh`, return_url: `${PORTAL}/?stripe=return`,
    });
    return json({ url: link.url });
  } catch (e) {
    return json({ error: String((e as Error).message || e).slice(0, 300) }, 500);
  }
});
