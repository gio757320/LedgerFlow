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

// ── Designed invoice email (kind = 'invoice', row.payload from email_firm_invoice) ──
const money = (n: unknown) => '$' + (Number(n) || 0).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
function invoiceLogo(pl: any): { att: any | null; tag: string } {
  const m = /^data:image\/(png|jpeg);base64,([A-Za-z0-9+\/=]+)$/.exec(String(pl.logo || ''));
  if (!m) return { att: null, tag: `<span style="font-size:20px;font-weight:700;color:#14284b">${esc(pl.firm || '')}</span>` };
  return { att: { filename: m[1] === 'png' ? 'logo.png' : 'logo.jpg', content: m[2], content_id: 'firmlogo' },
    tag: `<img src="cid:firmlogo" alt="${esc(pl.firm || '')}" height="64" style="display:block;height:64px;width:auto;max-width:220px;border:0">` };
}
const toB64 = (u: Uint8Array) => { let b = ''; for (let i = 0; i < u.length; i += 0x8000) b += String.fromCharCode(...u.subarray(i, i + 0x8000)); return btoa(b); };
function renderInvoice(row: any, portal: string, hasPdf = false) {
  const pl = row.payload || {}; const first = String(row.to_name || '').trim().split(/\s+/)[0];
  const logo = invoiceLogo(pl); const items: any[] = pl.items || [];
  const NAVY = '#14284b', TEAL = '#3f7a8c', PINK = '#d6246e', LINE = '#e6e9ee', MUTE = '#6b7280', INK = '#1f2a37';
  const rowsHtml = items.map((it, i) => `<tr style="background:${i % 2 ? '#ffffff' : '#f5f7fa'}"><td style="padding:11px 12px;font-size:14px;color:${INK}">${esc(it.d)}</td><td align="center" style="padding:11px 8px;font-size:14px;color:${MUTE}">${esc(Number(it.q) % 1 ? it.q : Math.round(Number(it.q)))}</td><td align="right" style="padding:11px 12px;font-size:14px;color:${INK};white-space:nowrap">${money(it.a)}</td></tr>`).join('');
  const tr = (label: string, val: string, bold = false) => `<tr><td align="right" style="padding:3px 12px 3px 0;font-size:13.5px;color:${MUTE}">${esc(label)}</td><td align="right" style="padding:3px 12px 3px 0;font-size:13.5px;color:${INK};${bold ? 'font-weight:700;' : ''}white-space:nowrap;width:110px">${val}</td></tr>`;
  const showSub = Number(pl.discount) > 0 || Number(pl.tax) > 0;
  const totals = (showSub ? tr('Subtotal', money(pl.subtotal)) : '') + (Number(pl.discount) > 0 ? tr(pl.discount_label || 'Discount', '−' + money(pl.discount)) : '') + (Number(pl.tax) > 0 ? tr(pl.tax_label || 'Sales tax', money(pl.tax)) : '');
  const pay: any[] = pl.pay || [];
  const payHtml = pay.length ? `<tr><td style="padding:0 32px 8px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f5f7fa;border-radius:8px;border:1px solid ${LINE}"><tr><td style="padding:16px 18px"><div style="font-size:12px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:${TEAL};margin-bottom:8px">How to pay</div>${pay.map((p) => `<div style="font-size:14.5px;color:${INK};padding:3px 0"><b>${esc(p.m)}</b>${p.h ? ` &nbsp;·&nbsp; ${esc(p.h)}` : ''}</div>`).join('')}</td></tr></table></td></tr>` : '';
  // online payment link (token validated; the address comes from the portal address, never from the payload)
  let payUrl = '';
  if (/^[0-9a-f]{64}$/.test(String(pl.pay_token || ''))) { try { payUrl = new URL(portal).origin + '/?pay=' + pl.pay_token; } catch (_) { payUrl = ''; } }
  const payBtn = payUrl ? `<tr><td align="center" style="padding:2px 32px 12px"><a href="${esc(payUrl)}" style="background:${PINK};color:#ffffff;text-decoration:none;padding:14px 30px;border-radius:6px;font-size:16px;font-weight:700;display:inline-block">Pay ${money(pl.total)} online by card</a><div style="font-size:12px;color:${MUTE};margin-top:8px">Secure payment on Stripe. No login needed.</div></td></tr>` : '';
  const contact = [pl.address, pl.phone, pl.email, pl.website].filter(Boolean).map(esc).join(' &nbsp;·&nbsp; ');
  const html = `<!doctype html><html><body style="margin:0;background:#eef0f3;padding:24px 12px;font-family:Arial,Helvetica,sans-serif">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:600px;margin:0 auto;background:#ffffff;border-radius:10px;overflow:hidden;border:1px solid ${LINE}">
<tr><td style="background:${NAVY};height:8px;line-height:8px;font-size:0">&nbsp;</td></tr>
<tr><td style="padding:26px 32px 18px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td valign="middle">${logo.tag}</td><td align="right" valign="middle"><div style="font-size:26px;font-weight:700;color:${TEAL};line-height:1">Invoice</div><div style="font-size:13px;color:${MUTE};margin-top:5px">${esc(pl.invoice_number || '')}</div></td></tr></table></td></tr>
<tr><td style="padding:4px 32px 6px"><p style="margin:0 0 6px;font-size:16px;color:${INK}">Hi${first ? ' ' + esc(first) : ''},</p><p style="margin:0;font-size:14.5px;line-height:1.55;color:${INK}">Thank you for choosing ${esc(pl.firm || 'us')}. Here is your invoice for the services below.${hasPdf ? ' A PDF copy is attached for your records.' : ''}</p></td></tr>
<tr><td style="padding:16px 32px 14px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border:1px solid ${LINE};border-radius:8px"><tr>
<td style="padding:16px 18px" valign="top"><div style="font-size:12px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:${MUTE}">Amount due</div><div style="font-size:32px;font-weight:700;color:${PINK};margin-top:4px">${money(pl.total)}</div></td>
<td style="padding:16px 18px" valign="top" align="right"><div style="font-size:12px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:${MUTE}">Due date</div><div style="font-size:16px;font-weight:700;color:${INK};margin-top:6px">${esc(pl.due || 'Upon receipt')}</div>${pl.issued ? `<div style="font-size:12px;color:${MUTE};margin-top:4px">Issued ${esc(pl.issued)}</div>` : ''}</td></tr></table></td></tr>
<tr><td style="padding:0 32px 8px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse"><tr style="border-bottom:2px solid ${NAVY}"><th align="left" style="padding:9px 12px;font-size:12px;letter-spacing:.06em;text-transform:uppercase;color:${TEAL}">Description</th><th style="padding:9px 8px;font-size:12px;letter-spacing:.06em;text-transform:uppercase;color:${TEAL}">Qty</th><th align="right" style="padding:9px 12px;font-size:12px;letter-spacing:.06em;text-transform:uppercase;color:${TEAL}">Amount</th></tr>${rowsHtml}</table></td></tr>
<tr><td style="padding:6px 32px 18px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0">${totals}<tr><td align="right" style="padding:10px 12px 0 0;border-top:1px solid ${LINE};font-size:15px;font-weight:700;color:${INK}">Total due</td><td align="right" style="padding:10px 12px 0 0;border-top:1px solid ${LINE};font-size:15px;font-weight:700;color:${PINK};white-space:nowrap;width:110px">${money(pl.total)}</td></tr></table></td></tr>
${payBtn}
${row.button_text ? `<tr><td align="center" style="padding:2px 32px 20px"><a href="${esc(portal)}" style="background:${NAVY};color:#ffffff;text-decoration:none;padding:12px 26px;border-radius:6px;font-size:15px;font-weight:700;display:inline-block">${esc(row.button_text)}</a></td></tr>` : ''}
${payHtml}
${pl.note ? `<tr><td style="padding:12px 32px 4px"><p style="margin:0;font-size:13.5px;line-height:1.55;color:${MUTE}">${esc(pl.note)}</p></td></tr>` : ''}
<tr><td style="padding:22px 32px 26px"><div style="border-top:1px solid ${LINE};padding-top:16px;font-size:12.5px;line-height:1.6;color:${MUTE}"><b style="color:${INK}">${esc(pl.firm || '')}</b>${contact ? `<br>${contact}` : ''}<br>Questions about this invoice? Just reply to this email.</div></td></tr>
</table></body></html>`;
  const text = [`Hi${first ? ' ' + first : ''},`, '', ...(row.lines || []), '', payUrl ? `Pay online by card: ${payUrl}` : '', '', row.button_text ? `${row.button_text}: ${portal}` : '', '', `— ${pl.firm || ''}`].join('\n');
  return { text, html, attachments: logo.att ? [logo.att] : undefined };
}

// ── Branded layout for the automatic client emails (messages, letters, bill/invoice reminders, checklist) ──
// The logo is the one uploaded in Firm Profile (firm_profile.logo_data); with none uploaded the firm name is shown as text.
const KIND_LABEL: Record<string, string> = { message: 'New message', letter: 'Action needed', bills: 'Payment reminder', requests: 'Friendly reminder' };
function renderBranded(row: any, portal: string, fp: any) {
  const NAVY = '#14284b', TEAL = '#3f7a8c', LINE = '#e6e9ee', MUTE = '#6b7280', INK = '#1f2a37';
  const firm = (fp && fp.firm_name) || 'Manrique & Associates LLC';
  const first = String(row.to_name || '').trim().split(/\s+/)[0];
  const lines: string[] = row.lines || [];
  const logo = invoiceLogo({ logo: (fp && fp.logo_data) || '', firm });
  const asList = row.kind === 'bills' || row.kind === 'requests';
  const intro = lines[0] || '';
  const rest = lines.slice(1);
  const body = asList
    ? `<p style="margin:0 0 12px;font-size:15px;line-height:1.55;color:${INK}">${esc(intro)}</p><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border:1px solid ${LINE};border-radius:8px;border-collapse:separate;overflow:hidden">${rest.map((l, i) => `<tr style="background:${i % 2 ? '#ffffff' : '#f5f7fa'}"><td style="padding:10px 14px;font-size:14px;color:${INK}">${esc(l)}</td></tr>`).join('')}</table>`
    : lines.map((l) => `<p style="margin:0 0 12px;font-size:15px;line-height:1.55;color:${INK}">${esc(l)}</p>`).join('');
  const contact = [fp && fp.show_phone && fp.phone, fp && fp.show_email && fp.email, fp && fp.website].filter(Boolean).map(esc).join(' &nbsp;·&nbsp; ');
  const html = `<!doctype html><html><body style="margin:0;background:#eef0f3;padding:24px 12px;font-family:Arial,Helvetica,sans-serif">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:600px;margin:0 auto;background:#ffffff;border-radius:10px;overflow:hidden;border:1px solid ${LINE}">
<tr><td style="background:${NAVY};height:8px;line-height:8px;font-size:0">&nbsp;</td></tr>
<tr><td style="padding:26px 32px 14px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td valign="middle">${logo.tag}</td><td align="right" valign="middle"><div style="font-size:12px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:${TEAL}">${esc(KIND_LABEL[row.kind] || 'Update')}</div></td></tr></table></td></tr>
<tr><td style="padding:6px 32px 4px"><div style="font-size:21px;font-weight:700;color:${NAVY};line-height:1.25;margin-bottom:14px">${esc(row.subject || '')}</div><p style="margin:0 0 12px;font-size:16px;color:${INK}">Hi${first ? ' ' + esc(first) : ''},</p>${body}</td></tr>
${row.button_text ? `<tr><td align="center" style="padding:10px 32px 24px"><a href="${esc(portal)}" style="background:${NAVY};color:#ffffff;text-decoration:none;padding:13px 28px;border-radius:6px;font-size:15px;font-weight:700;display:inline-block">${esc(row.button_text)}</a></td></tr>` : ''}
<tr><td style="padding:8px 32px 26px"><div style="border-top:1px solid ${LINE};padding-top:16px;font-size:12.5px;line-height:1.6;color:${MUTE}"><b style="color:${INK}">${esc(firm)}</b>${contact ? `<br>${contact}` : ''}<br>This is an automated message. Please do not include sensitive information when replying.</div></td></tr>
</table></body></html>`;
  const text = [`Hi${first ? ' ' + first : ''},`, '', ...lines, '', row.button_text ? `${row.button_text}: ${portal}` : portal, '', `— ${firm}`, 'This is an automated message. Please do not include sensitive information when replying.'].join('\n');
  return { text, html, attachments: logo.att ? [logo.att] : undefined };
}

Deno.serve(async () => {
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const { data: st } = await admin.from('email_settings').select('*').eq('id', 1).single();
  if (!st || !st.enabled) return json({ sent: 0, paused: true });
  const { data: fp } = await admin.from('firm_profile').select('firm_name, website, phone, email, show_phone, show_email, logo_data').eq('id', true).maybeSingle();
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
    try {
      let pdfErr = '';
      let out: any;
      if (row.kind === 'invoice' && row.payload) {
        let pdf: any = null;
        try { // the PDF copy is optional: if anything goes wrong the email is still sent without it
          const lib = await import('https://esm.sh/pdf-lib@1.17.1');
          const { buildInvoicePdf } = await import('./invoicePdf.ts');
          pdf = { filename: `${String(row.payload.invoice_number || 'Invoice').replace(/[^A-Za-z0-9._-]/g, '')}.pdf`, content: toB64(await buildInvoicePdf(lib, row.payload)) };
        } catch (e) { pdfErr = String((e as Error).message).slice(0, 200); }
        out = renderInvoice(row, st.portal_url, !!pdf);
        if (pdf) out.attachments = [...(out.attachments || []), pdf];
      } else { try { out = renderBranded(row, st.portal_url, fp); } catch (_) { out = render(row, st.portal_url, st.from_name); } }
      const { text, html, attachments } = out;
      const r = await fetch('https://api.resend.com/emails', {
        method: 'POST', headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json', 'Idempotency-Key': row.id },
        body: JSON.stringify({ from: `${st.from_name} <${st.from_email}>`, to: [to], reply_to: st.reply_to || undefined,
          subject: (st.test_redirect ? '[TEST] ' : '') + row.subject, text, html, attachments }),
      });
      if (r.ok) { await admin.from('email_outbox').update({ sent_at: new Date().toISOString(), last_error: pdfErr ? `sent without PDF: ${pdfErr}` : null }).eq('id', row.id); sent++; }
      else { await admin.from('email_outbox').update({ last_error: `Resend ${r.status}: ${(await r.text()).slice(0, 300)}` }).eq('id', row.id); failed++; }
    } catch (e) {
      await admin.from('email_outbox').update({ last_error: String((e as Error).message).slice(0, 300) }).eq('id', row.id); failed++;
    }
  }
  return json({ sent, failed });
});
