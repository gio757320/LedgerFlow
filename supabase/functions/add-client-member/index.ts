import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

const ROLES = ['general_partner', 'limited_partner', 'spouse', 'member', 'shareholder', 'other'];
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

function jwtAal(authHeader: string): string | null {
  try {
    const part = authHeader.replace(/^Bearer /i, '').split('.')[1];
    const payload = JSON.parse(atob(part.replace(/-/g, '+').replace(/_/g, '/')));
    return payload.aal ?? null;
  } catch { return null; }
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  try {
    const authHeader = req.headers.get('Authorization');
    if (!authHeader) return json({ error: 'Unauthorized' }, 401);

    const url = Deno.env.get('SUPABASE_URL')!;
    const callerSb = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, { global: { headers: { Authorization: authHeader } } });
    const { data: { user }, error: userErr } = await callerSb.auth.getUser();
    if (userErr || !user) return json({ error: 'Unauthorized' }, 401);

    const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);

    // Firm staff only, and only with two-step sign-in completed
    const { data: staff } = await admin.from('firm_staff').select('id').eq('auth_user_id', user.id).maybeSingle();
    if (!staff) return json({ error: 'Firm staff only' }, 403);
    if (jwtAal(authHeader) !== 'aal2') return json({ error: 'Two-step sign-in required' }, 403);

    const body = await req.json();
    const clientId = String(body.client_id || '');
    const email = String(body.email || '').trim().toLowerCase();
    const name = String(body.display_name || '').trim();
    const role = String(body.member_role || 'other');
    if (!UUID.test(clientId)) return json({ error: 'Invalid client' }, 400);
    if (!EMAIL.test(email) || email.length > 254) return json({ error: 'Enter a valid email address.' }, 400);
    if (name.length < 1 || name.length > 100) return json({ error: 'Enter the person\'s name (up to 100 characters).' }, 400);
    if (!ROLES.includes(role)) return json({ error: 'Invalid role' }, 400);

    const { data: client } = await admin.from('clients').select('id').eq('id', clientId).maybeSingle();
    if (!client) return json({ error: 'Client not found' }, 404);

    // Find or create the sign-in account (people sign in with an emailed one-time code, no password)
    let uid: string | null = null;
    let existing = false;
    const { data: created, error: createErr } = await admin.auth.admin.createUser({
      email, email_confirm: true, user_metadata: { full_name: name },
    });
    if (createErr) {
      if (!/already|registered|exists/i.test(createErr.message || '')) return json({ error: createErr.message }, 400);
      existing = true;
      for (let page = 1; page <= 10 && !uid; page++) {
        const { data: list, error: listErr } = await admin.auth.admin.listUsers({ page, perPage: 1000 });
        if (listErr) return json({ error: listErr.message }, 400);
        uid = list.users.find((u) => (u.email || '').toLowerCase() === email)?.id ?? null;
        if (list.users.length < 1000) break;
      }
      if (!uid) return json({ error: 'Could not find the existing account.' }, 400);
    } else {
      uid = created.user.id;
    }

    if (existing) {
      const { data: asStaff } = await admin.from('firm_staff').select('id').or(`auth_user_id.eq.${uid},email.eq.${email}`).limit(1);
      if (asStaff && asStaff.length) return json({ error: 'That email belongs to firm staff. Use a different email for the partner.' }, 409);
      const { data: asPrimary } = await admin.from('clients').select('id').eq('auth_user_id', uid).neq('id', clientId).limit(1);
      if (asPrimary && asPrimary.length) return json({ error: 'That email is already the main login of another client. Use a different email.' }, 409);
    }

    const { error: memErr } = await admin.from('client_members').upsert(
      { client_id: clientId, auth_user_id: uid, display_name: name, member_role: role, email },
      { onConflict: 'client_id,auth_user_id' },
    );
    if (memErr) return json({ error: memErr.message }, 400);

    return json({ ok: true, existing });
  } catch (err) {
    return json({ error: String(err) }, 500);
  }
});
