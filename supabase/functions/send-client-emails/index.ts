// Sends queued client emails (table email_outbox) through Resend.
// Takes no input: it can only send what the database queued, and does nothing while
// email_settings.enabled is false. Needs secret RESEND_API_KEY.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const esc = (s: string) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'Content-Type': 'application/json' } });

function render(row: any, portal: string, firm: string) {
  const first = String(row.to_name || '').trim().split(/\s+/)[0];
  const lines: string[] = row.lines || [];
  const text = [`Hi${first ? ' ' + first : ''},`, '', ...lines, '', row.button_text ? `${row.button_text}: ${portal}` : portal, '',
    `— ${firm}`, 'This is an automated message. Please do not include sensitive information when replying.'].join('\n');
  const body = lines.map((l) => `<p style="margin:0 0 10px;font-size:15px;line-height:1.5;color:#1f2a37">${esc(l)}</p>`).join('');
  const html = `<!doctype html><html><body style="margin:0;background:#f6f1e7;padding:24px;font-family:Arial,Helvetica,sans-serif">
<table role="presentation" width="100%" style="max-width:560px;margin:0 auto;background:#fff;border-radius:10px;overflow:hidden"><tr><td style="background:#14284b;padding:16px 24px;color:#fff;font-size:18px;font-weight:bold">Ledger Flow <span style="font-size:12px;font-weight:normal;opacity:.8">by ${esc(firm)}</span></td></tr>
<tr><td style="padding:24px"><p style="margin:0 0 14px;font-size:15px;color:#1f2a37">Hi${first ? ' ' + esc(first) : ''},</p>${body}
${row.button_text ? `<p style="margin:18px 0"><a href="${esc(portal)}" style="background:#2e7d32;color:#fff;text-decoration:none;padding:11px 20px;border-radius:6px;font-size:15px;display:inline-block">${esc(row.button_text)}</a></p>` : ''}
<p style="margin:18px 0 0;font-size:12px;color:#6b7280">This is an automated message from ${esc(firm)}. Please do not include sensitive information when replying.</p></td></tr></table></body></html>`;
  return { text, html };
}

Deno.serve(async () => {
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const { data: st } = await admin.from('email_settings').select('*').eq('id', 1).single();
  if (!st || !st.enabled) return json({ sent: 0, paused: true });
  const key = Deno.env.get('RESEND_API_KEY');
  if (!key) return json({ sent: 0, error: 'RESEND_API_KEY is not set' });

  // Anything queued more than 2 days ago is stale: drop it instead of sending late.
  await admin.from('email_outbox').update({ sent_at: new Date().toISOString(), last_error: 'expired (not sent)' })
    .is('sent_at', null).lt('send_after', new Date(Date.now() - 2 * 86400000).toISOString());

  const { data: rows } = await admin.from('email_outbox').select('*').is('sent_at', null).lt('attempts', 5)
    .lte('send_after', new Date().toISOString()).order('send_after').limit(20);
  let sent = 0, failed = 0;
  for (const row of rows || []) {
    // claim the row so two overlapping runs cannot send it twice
    const { data: claimed } = await admin.from('email_outbox').update({ attempts: row.attempts + 1 })
      .eq('id', row.id).eq('attempts', row.attempts).is('sent_at', null).select('id');
    if (!claimed || !claimed.length) continue;
    const to = st.test_redirect || row.to_email;
    const { text, html } = render(row, st.portal_url, st.from_name);
    try {
      const r = await fetch('https://api.resend.com/emails', {
        method: 'POST', headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json', 'Idempotency-Key': row.id },
        body: JSON.stringify({ from: `${st.from_name} <${st.from_email}>`, to: [to], reply_to: st.reply_to || undefined,
          subject: (st.test_redirect ? '[TEST] ' : '') + row.subject, text, html }),
      });
      if (r.ok) { await admin.from('email_outbox').update({ sent_at: new Date().toISOString(), last_error: null }).eq('id', row.id); sent++; }
      else { await admin.from('email_outbox').update({ last_error: `Resend ${r.status}: ${(await r.text()).slice(0, 300)}` }).eq('id', row.id); failed++; }
    } catch (e) {
      await admin.from('email_outbox').update({ last_error: String((e as Error).message).slice(0, 300) }).eq('id', row.id); failed++;
    }
  }
  return json({ sent, failed });
});
