// Copy of the deployed function (version 8), saved to GitHub on Dec 25 2026 so it is not only in the dashboard.
// Known limits, not changed yet: it checks the old `staff` table (only the owner is in it) and lists only the first
// page of users when looking for an existing login.
import { createClient } from 'jsr:@supabase/supabase-js@2';

Deno.serve(async (req: Request) => {
  if (req.method !== 'POST') {
    return new Response(JSON.stringify({ error: 'Method not allowed' }), { status: 405, headers: { 'Content-Type': 'application/json' } });
  }
  const authHeader = req.headers.get('Authorization') ?? '';
  const callerToken = authHeader.replace('Bearer ', '');
  if (!callerToken) {
    return new Response(JSON.stringify({ error: 'Unauthorized' }), { status: 401, headers: { 'Content-Type': 'application/json' } });
  }
  const anonClient = createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_ANON_KEY')!,
    { global: { headers: { Authorization: `Bearer ${callerToken}` } } }
  );
  const { data: { user: caller } } = await anonClient.auth.getUser();
  if (!caller) {
    return new Response(JSON.stringify({ error: 'Unauthorized' }), { status: 401, headers: { 'Content-Type': 'application/json' } });
  }
  const { data: staffRow } = await anonClient.from('staff').select('id,role').eq('auth_user_id', caller.id).maybeSingle();
  if (!staffRow) {
    return new Response(JSON.stringify({ error: 'Only firm staff can create client logins.' }), { status: 403, headers: { 'Content-Type': 'application/json' } });
  }
  let body: { client_id?: string; email?: string };
  try {
    body = await req.json();
  } catch {
    return new Response(JSON.stringify({ error: 'Invalid JSON body' }), { status: 400, headers: { 'Content-Type': 'application/json' } });
  }
  const { client_id, email } = body;
  if (!client_id || !email) {
    return new Response(JSON.stringify({ error: 'client_id and email are required' }), { status: 400, headers: { 'Content-Type': 'application/json' } });
  }
  const admin = createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
  );
  const { data: clientRow, error: clientErr } = await admin.from('clients').select('id,auth_user_id').eq('id', client_id).maybeSingle();
  if (clientErr || !clientRow) {
    return new Response(JSON.stringify({ error: 'Client not found' }), { status: 404, headers: { 'Content-Type': 'application/json' } });
  }
  if (clientRow.auth_user_id) {
    await admin.auth.admin.generateLink({ type: 'recovery', email });
    return new Response(JSON.stringify({ ok: true, existing: true }), { headers: { 'Content-Type': 'application/json' } });
  }
  const { data: existingList } = await admin.auth.admin.listUsers();
  const existingUser = existingList?.users?.find((u: { email?: string }) => u.email?.toLowerCase() === email.toLowerCase());
  let authUserId: string;
  let existing = false;
  if (existingUser) {
    authUserId = existingUser.id;
    existing = true;
    await admin.auth.admin.generateLink({ type: 'recovery', email });
  } else {
    const { data: newUser, error: createErr } = await admin.auth.admin.createUser({
      email,
      email_confirm: true,
      user_metadata: { ledgerflow_role: 'client' }
    });
    if (createErr || !newUser?.user) {
      return new Response(JSON.stringify({ error: createErr?.message ?? 'Failed to create user' }), { status: 500, headers: { 'Content-Type': 'application/json' } });
    }
    authUserId = newUser.user.id;
    await admin.auth.admin.generateLink({ type: 'recovery', email });
  }
  const { error: updateErr } = await admin.from('clients').update({ auth_user_id: authUserId }).eq('id', client_id);
  if (updateErr) {
    return new Response(JSON.stringify({ error: 'Created user but failed to link: ' + updateErr.message }), { status: 500, headers: { 'Content-Type': 'application/json' } });
  }
  return new Response(JSON.stringify({ ok: true, existing }), { headers: { 'Content-Type': 'application/json' } });
});
