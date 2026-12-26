// Creates (or links) a client's portal login and queues a welcome email.
// Clients sign in with a one-time code sent to their email, so there is no password to set up.
// The welcome email goes through email_outbox / send-client-emails, so test mode and the on/off switch apply.
// Who may call it: people in the old `staff` table (today only the owner), with two-step sign-in done.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

function jwtAal(authHeader: string): string | null {
  try {
    const part = authHeader.replace(/^Bearer /i, '').split('.')[1];
    return JSON.parse(atob(part.replace(/-/g, '+').replace(/_/g, '/'))).aal ?? null;
  } catch { return null; }
}

// Returns 'queued' | 'test' | 'off' | 'failed'
async function queueWelcome(admin: any, clientId: string, name: string, to: string): Promise<string> {
  const { data: st } = await admin.from('email_settings').select('enabled, test_redirect, portal_url').eq('id', 1).maybeSingle();
  if (!st || !st.enabled) return 'off';
  const address = String(st.portal_url || 'https://portal.manriqueassociates.com').replace(/^https?:\/\//, '').replace(/\/$/, '');
  const { error } = await admin.from('email_outbox').insert({
    client_id: clientId, kind: 'welcome', to_email: to, to_name: name, subject: 'Your client portal is ready',
    lines: [
      'You now have your own private area to share documents, send us messages and see your information.',
      `To sign in, go to ${address} and choose "Client". Type this email address (${to}) and press "Send Code".`,
      'We will email you a code. Type it in and you are in. There is no password to remember.',
    ],
    button_text: 'Open your portal',
    dedupe_key: `welcome:${clientId}:${Math.floor(Date.now() / 60000)}`,
  });
  if (error && error.code !== '23505') { console.error('welcome email', error.message); return 'failed'; }
  return st.test_redirect ? 'test' : 'queued';
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405);
  try {
    const authHeader = req.headers.get('Authorization');
    if (!authHeader) return json({ error: 'Unauthorized' }, 401);
    const url = Deno.env.get('SUPABASE_URL')!;
    const callerSb = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, { global: { headers: { Authorization: authHeader } } });
    const { data: { user: caller } } = await callerSb.auth.getUser();
    if (!caller) return json({ error: 'Unauthorized' }, 401);

    const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
    const { data: staffRow } = await admin.from('staff').select('id').eq('auth_user_id', caller.id).maybeSingle();
    if (!staffRow) return json({ error: 'Only the firm owner can create client logins.' }, 403);
    if (jwtAal(authHeader) !== 'aal2') return json({ error: 'Two-step sign-in required' }, 403);

    const body = await req.json().catch(() => null);
    const clientId = String(body?.client_id || '');
    const email = String(body?.email || '').trim().toLowerCase();
    if (!clientId || !EMAIL.test(email) || email.length > 254) return json({ error: 'Enter a valid email address.' }, 400);

    const { data: client } = await admin.from('clients').select('id, full_name, auth_user_id').eq('id', clientId).maybeSingle();
    if (!client) return json({ error: 'Client not found' }, 404);

    // Already has a login: only send the welcome email again, to the address that login uses
    if (client.auth_user_id) {
      const { data: u } = await admin.auth.admin.getUserById(client.auth_user_id);
      const to = u?.user?.email;
      if (!to) return json({ error: 'This client\'s login has no email address.' }, 400);
      return json({ ok: true, existing: true, sent_to: to, mail: await queueWelcome(admin, clientId, client.full_name, to) });
    }

    let uid: string | null = null;
    let existing = false;
    const { data: created, error: createErr } = await admin.auth.admin.createUser({
      email, email_confirm: true, user_metadata: { ledgerflow_role: 'client' },
    });
    if (createErr) {
      if (!/already|registered|exists/i.test(createErr.message || '')) return json({ error: createErr.message }, 400);
      existing = true;
      for (let page = 1; page <= 10 && !uid; page++) {
        const { data: list, error: listErr } = await admin.auth.admin.listUsers({ page, perPage: 1000 });
        if (listErr) return json({ error: listErr.message }, 400);
        uid = list.users.find((x: any) => (x.email || '').toLowerCase() === email)?.id ?? null;
        if (list.users.length < 1000) break;
      }
      if (!uid) return json({ error: 'Could not find the existing account.' }, 400);
      // One login opens one client, and staff logins always open the staff side
      const { data: asStaff } = await admin.from('firm_staff').select('id').eq('auth_user_id', uid).limit(1);
      if (asStaff?.length) return json({ error: 'That email belongs to firm staff. Use a different email for the client.' }, 409);
      const { data: asClient } = await admin.from('clients').select('id').eq('auth_user_id', uid).limit(1);
      if (asClient?.length) return json({ error: 'That email is already the login of another client. Use a different email.' }, 409);
    } else uid = created.user.id;

    const { error: linkErr } = await admin.from('clients').update({ auth_user_id: uid }).eq('id', clientId);
    if (linkErr) return json({ error: 'The login was created but could not be linked: ' + linkErr.message }, 500);
    return json({ ok: true, existing, sent_to: email, mail: await queueWelcome(admin, clientId, client.full_name, email) });
  } catch (err) {
    return json({ error: String((err as Error).message || err) }, 500);
  }
});
