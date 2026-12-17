// Builds the PDF copy of a firm invoice from the email payload (see email_firm_invoice).
// `lib` is pdf-lib ({ PDFDocument, StandardFonts, rgb }); passed in so it can be loaded lazily and tested under Node.
const W = 612, H = 792, M = 48;
const NAVY = [20, 40, 75], TEAL = [63, 122, 140], PINK = [214, 36, 110], INK = [31, 42, 55], MUTE = [107, 114, 128], LINE = [226, 230, 236], SHADE = [243, 245, 248], RED = [139, 26, 26];

const money = (n: unknown) => '$' + (Number(n) || 0).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
// Standard PDF fonts only know Latin-1 / Windows-1252: swap anything else so drawing never throws.
const MAP: Record<string, string> = { '\u2212': '-', '\u2013': '-', '\u2014': '-', '\u2018': "'", '\u2019': "'", '\u201c': '"', '\u201d': '"', '\u2022': '-', '\u2026': '...', '\u00a0': ' ', '\u00d7': 'x' };
const safe = (s: unknown) => String(s ?? '').replace(/[^\x20-\x7E\u00A1-\u00FF]/g, (c) => MAP[c] ?? '?');

export async function buildInvoicePdf(lib: any, pl: any): Promise<Uint8Array> {
  const { PDFDocument, StandardFonts, rgb } = lib;
  const col = (c: number[]) => rgb(c[0] / 255, c[1] / 255, c[2] / 255);
  const doc = await PDFDocument.create();
  const reg = await doc.embedFont(StandardFonts.Helvetica), bold = await doc.embedFont(StandardFonts.HelveticaBold);
  doc.setTitle(`Invoice ${safe(pl.invoice_number)}`); doc.setAuthor(safe(pl.firm)); doc.setCreator(safe(pl.firm));

  let logo: any = null;
  const m = /^data:image\/(png|jpeg);base64,([A-Za-z0-9+\/=]+)$/.exec(String(pl.logo || ''));
  if (m) { try { const bytes = Uint8Array.from(atob(m[2]), (c) => c.charCodeAt(0)); logo = m[1] === 'png' ? await doc.embedPng(bytes) : await doc.embedJpg(bytes); } catch (_) { logo = null; } }

  let page = doc.addPage([W, H]);
  const text = (t: unknown, x: number, y: number, size = 10, font = reg, color = INK, align: 'l' | 'r' = 'l') => {
    const s = safe(t); const w = font.widthOfTextAtSize(s, size);
    page.drawText(s, { x: align === 'r' ? x - w : x, y, size, font, color: col(color) });
  };
  const wrap = (t: unknown, width: number, size: number, font = reg): string[] => {
    const out: string[] = []; let cur = '';
    for (const word of safe(t).split(/\s+/).filter(Boolean)) {
      const test = cur ? cur + ' ' + word : word;
      if (font.widthOfTextAtSize(test, size) <= width) cur = test;
      else { if (cur) out.push(cur); cur = word; }
    }
    if (cur) out.push(cur); return out.length ? out : [''];
  };
  const rect = (x: number, y: number, w: number, h: number, c: number[]) => page.drawRectangle({ x, y, width: w, height: h, color: col(c) });
  const hline = (y: number, c = LINE, x1 = M, x2 = W - M) => page.drawLine({ start: { x: x1, y }, end: { x: x2, y }, thickness: 0.8, color: col(c) });

  // ── header ──
  rect(0, H - 12, W, 12, NAVY);
  let y = H - 36;
  if (logo) { const h = 56, w = Math.min(150, (logo.width / logo.height) * h), hh = w / (logo.width / logo.height); page.drawImage(logo, { x: M, y: y - hh, width: w, height: hh }); y -= hh + 8; }
  else { text(pl.firm, M, y - 14, 16, bold, NAVY); y -= 26; }
  for (const l of [pl.address, pl.phone, pl.email, pl.website].filter(Boolean)) { text(l, M, y - 9, 9, reg, TEAL); y -= 12; }
  // pay-by (top right)
  let py = H - 36; const pay: any[] = pl.pay || [];
  if (pay.length) { text('PAY BY', W - M, py - 9, 9, bold, RED, 'r'); py -= 15; for (const p of pay) { text(`${p.m}${p.h ? ': ' : ''}`, W - M - (p.h ? bold.widthOfTextAtSize(safe(p.h), 9.5) : 0), py - 9, 9.5, reg, TEAL, 'r'); if (p.h) text(p.h, W - M, py - 9, 9.5, bold, NAVY, 'r'); py -= 13; } }

  y = Math.min(y, py) - 24;
  text('Invoice', M, y - 24, 30, bold, TEAL);
  text(`Submitted on:  ${pl.issued || ''}`, W - M, y - 14, 10, reg, TEAL, 'r');
  y -= 52;

  // ── three info columns ──
  const cx = [M, M + 215, M + 395]; const top = y;
  const label = (t: string, x: number, yy: number) => text(t, x, yy, 9, bold, RED);
  label('Invoice for', cx[0], top); let a = top - 14;
  text(pl.client_name, cx[0], a, 10.5, bold); a -= 13;
  if (pl.client_email) { text(pl.client_email, cx[0], a, 9.5, reg, MUTE); a -= 12; }
  for (const l of wrap(pl.client_address || '', 190, 9.5)) { if (l) { text(l, cx[0], a, 9.5, reg, MUTE); a -= 12; } }
  label('Payable to', cx[1], top); text(pl.payable_to || pl.firm, cx[1], top - 14, 10.5); label('Project', cx[1], top - 38); text('Accounting', cx[1], top - 52, 10.5);
  label('Invoice #', cx[2], top); text(pl.invoice_number, cx[2], top - 14, 10.5, bold);
  label('Invoice date', cx[2], top - 38); text(pl.issued, cx[2], top - 52, 10.5);
  label('Due date', cx[2], top - 76); text(pl.due || 'Upon receipt', cx[2], top - 90, 10.5, bold);
  y = Math.min(a, top - 100) - 14; hline(y); y -= 22;

  // ── table ──
  const cQty = W - M - 175, cPrice = W - M - 95, cAmt = W - M - 8, descW = cQty - M - 24;
  const header = () => { text('Description', M + 8, y, 9, bold, TEAL); text('Qty', cQty, y, 9, bold, TEAL, 'r'); text('Unit Price', cPrice, y, 9, bold, TEAL, 'r'); text('Total Price', cAmt, y, 9, bold, TEAL, 'r'); y -= 8; hline(y, NAVY); y -= 4; };
  header();
  const items: any[] = pl.items || [];
  items.forEach((it, i) => {
    const lines = wrap(it.d, descW, 10); const rh = lines.length * 13 + 10;
    if (y - rh < M + 150) { page = doc.addPage([W, H]); rect(0, H - 12, W, 12, NAVY); y = H - 48; header(); }
    if (i % 2 === 0) rect(M, y - rh + 4, W - 2 * M, rh, SHADE);
    lines.forEach((l, k) => text(l, M + 8, y - 10 - k * 13, 10));
    const q = Number(it.q); text(q % 1 ? q : Math.round(q), cQty, y - 10, 10, reg, MUTE, 'r');
    text(money(it.p), cPrice, y - 10, 10, reg, INK, 'r'); text(money(it.a), cAmt, y - 10, 10, reg, INK, 'r');
    y -= rh;
  });
  y -= 6; hline(y); y -= 20;

  // ── totals ──
  if (y < M + 140) { page = doc.addPage([W, H]); rect(0, H - 12, W, 12, NAVY); y = H - 60; }
  const row = (l: string, v: string, bolded = false) => { text(l, W - M - 130, y, 10, bolded ? bold : reg, NAVY, 'r'); text(v, cAmt, y, 10, bolded ? bold : reg, INK, 'r'); y -= 16; };
  row('Subtotal', money(pl.subtotal), true);
  if (Number(pl.discount) > 0) row(pl.discount_label || 'Discount', '-' + money(pl.discount));
  if (Number(pl.tax) > 0) row(pl.tax_label || 'Sales tax', money(pl.tax));
  y -= 8; text(money(pl.total), cAmt, y - 14, 26, bold, PINK, 'r'); y -= 36; text('Amount due', cAmt, y, 10, reg, MUTE, 'r'); y -= 30;
  if (pl.note) for (const l of wrap(pl.note, W - 2 * M, 10)) { text(l, M, y, 10, reg, MUTE); y -= 14; }

  // ── footer on every page ──
  const pages = doc.getPages();
  pages.forEach((p: any, i: number) => {
    page = p; hline(M - 8, LINE);
    text([pl.firm, pl.website].filter(Boolean).join('  |  '), M, M - 22, 8.5, reg, MUTE);
    text(`${pl.invoice_number || ''}   ${pages.length > 1 ? `Page ${i + 1} of ${pages.length}` : ''}`.trim(), W - M, M - 22, 8.5, reg, MUTE, 'r');
  });
  return await doc.save();
}
