-- Applied via the Supabase connector (Dec 19 2026). email_firm_invoice now also stores payload.pay_token (client_billing.public_token, only when amount >= 0.50);
-- send-client-emails builds the "Pay online by card" button from it. Full function body below.
CREATE OR REPLACE FUNCTION public.email_firm_invoice(p_bill uuid, p_send boolean DEFAULT false, p_logo text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  b record; c record; st record; fp record;
  lines text[] := '{}'; e jsonb; sub numeric := 0; disc numeric := 0; tx numeric; q numeric; p numeric;
  money text := 'FM999,999,990.00'; pay text[] := '{}'; paylist jsonb := '[]'::jsonb; items jsonb := '[]'::jsonb;
  firm text; subj text; qtxt text; dlabel text; tlabel text; logo text := null; pl jsonb;
begin
  if not public.is_firm_staff() then raise exception 'Only firm staff can email invoices'; end if;
  select * into b from public.client_billing where id = p_bill;
  if not found then raise exception 'Invoice not found'; end if;
  select id, full_name, email, auth_user_id, coalesce(is_firm,false) as is_firm into c from public.clients where id = b.client_id;
  if c.is_firm then raise exception 'This is a firm record, not a client'; end if;
  if c.email is null or btrim(c.email) = '' then raise exception 'This client has no email address on file'; end if;
  if b.status = 'void' then raise exception 'This invoice is void'; end if;
  if b.status = 'paid' then raise exception 'This invoice is already paid'; end if;
  select enabled, test_redirect into st from public.email_settings where id = 1;
  if not p_send then
    return jsonb_build_object('to', c.email, 'name', c.full_name, 'invoice_number', b.invoice_number, 'total', b.amount,
      'enabled', coalesce(st.enabled,false), 'test_redirect', st.test_redirect, 'last_emailed_at', b.last_emailed_at);
  end if;
  if b.last_emailed_at is not null and b.last_emailed_at > now() - interval '1 minute' then
    raise exception 'This invoice was just emailed a moment ago';
  end if;
  if p_logo is not null and p_logo ~ '^data:image/(png|jpeg);base64,[A-Za-z0-9+/=]+$' and length(p_logo) < 450000 then logo := p_logo; end if;
  select * into fp from public.firm_profile where id = true;
  firm := coalesce(nullif(fp.firm_name,''), 'Manrique & Associates');

  lines := lines || ('Here is your invoice from ' || firm || '.');
  lines := lines || ('Invoice ' || coalesce(b.invoice_number,'') || case when b.due_date is not null then ' — due ' || to_char(b.due_date,'FMMonth FMDD, YYYY') else '' end);
  if b.line_items is not null and jsonb_typeof(b.line_items) = 'array' and jsonb_array_length(b.line_items) > 0 then
    for e in select * from jsonb_array_elements(b.line_items) loop
      q := coalesce((e->>'qty')::numeric,0); p := coalesce((e->>'price')::numeric,0); sub := sub + q*p;
      qtxt := case when q = 1 then '' else trim(trailing '.' from trim(trailing '0' from q::text)) || ' × $' || to_char(p, money) || ' = ' end;
      lines := lines || ('• ' || coalesce(e->>'description','') || ' — ' || qtxt || '$' || to_char(q*p, money));
      items := items || jsonb_build_array(jsonb_build_object('d', coalesce(e->>'description',''), 'q', q, 'p', p, 'a', q*p));
    end loop;
  else
    sub := b.amount; lines := lines || ('• ' || coalesce(b.description,'Professional services') || ' — $' || to_char(b.amount, money));
    items := jsonb_build_array(jsonb_build_object('d', coalesce(b.description,'Professional services'), 'q', 1, 'p', b.amount, 'a', b.amount));
  end if;
  disc := case when b.discount_type = 'percent' then round(sub * least(b.discount_value,100) / 100, 2)
               when b.discount_type = 'amount' then least(b.discount_value, sub) else 0 end;
  tx := round((sub - disc) * b.tax_rate / 100, 2);
  dlabel := 'Discount' || case when b.discount_type = 'percent' then ' (' || trim(trailing '.' from trim(trailing '0' from b.discount_value::text)) || '%)' else '' end;
  tlabel := 'Sales tax (' || trim(trailing '.' from trim(trailing '0' from b.tax_rate::text)) || '%)';
  if disc > 0 or tx > 0 then lines := lines || ('Subtotal: $' || to_char(sub, money)); end if;
  if disc > 0 then lines := lines || (dlabel || ': -$' || to_char(disc, money)); end if;
  if tx > 0 then lines := lines || (tlabel || ': $' || to_char(tx, money)); end if;
  lines := lines || ('Total due: $' || to_char(b.amount, money));
  if fp.payments is not null and jsonb_typeof(fp.payments) = 'array' then
    for e in select * from jsonb_array_elements(fp.payments) loop
      if coalesce((e->>'show')::boolean, true) and coalesce(e->>'method','') <> '' then
        pay := pay || (e->>'method' || case when coalesce(e->>'handle','') <> '' then ': ' || (e->>'handle') else '' end);
        paylist := paylist || jsonb_build_array(jsonb_build_object('m', e->>'method', 'h', coalesce(e->>'handle','')));
      end if;
    end loop;
  end if;
  if array_length(pay,1) > 0 then lines := lines || array['How to pay:'] || pay; end if;
  if coalesce(fp.invoice_note,'') <> '' then lines := lines || array[fp.invoice_note]; end if;
  subj := 'Invoice ' || coalesce(b.invoice_number,'') || ' from ' || firm || ' — $' || to_char(b.amount, money) || ' due';

  pl := jsonb_build_object(
    'v', 1, 'firm', firm, 'client_name', c.full_name, 'client_email', c.email, 'client_address', (select nullif(btrim(concat_ws(', ', nullif(cl.address,''), nullif(cl.state,''))),'') from public.clients cl where cl.id = c.id), 'payable_to', coalesce(nullif(fp.payable_to,''), firm), 'logo', logo, 'invoice_number', b.invoice_number, 'due', to_char(b.due_date,'FMMonth FMDD, YYYY'),
    'issued', to_char(coalesce(b.created_at, now()) at time zone 'America/New_York', 'FMMonth FMDD, YYYY'),
    'items', items, 'subtotal', sub, 'discount', disc, 'discount_label', dlabel, 'tax', tx, 'tax_label', tlabel, 'total', b.amount,
    'pay', paylist, 'note', coalesce(fp.invoice_note,''),
    'pay_token', case when b.public_token ~ '^[0-9a-f]{64}$' and b.amount >= 0.5 then b.public_token else null end,
    'phone', case when fp.show_phone then fp.phone else null end,
    'email', case when fp.show_email then fp.email else null end,
    'website', fp.website,
    'address', case when fp.show_address then nullif(btrim(concat_ws(', ', nullif(fp.street,''), nullif(fp.city,''), nullif(concat_ws(' ', nullif(fp.state,''), nullif(fp.zip,'')), ''))), '') else null end);

  insert into public.email_outbox (client_id, kind, to_email, to_name, subject, lines, button_text, dedupe_key, send_after, payload)
  values (c.id, 'invoice', c.email, c.full_name, subj, lines,
          case when c.auth_user_id is not null then 'Open your portal' else null end,
          'invoice:' || b.id || ':' || (extract(epoch from clock_timestamp()) * 1000)::bigint, now(), pl);
  update public.client_billing set last_emailed_at = now() where id = b.id;
  return jsonb_build_object('queued', true, 'to', c.email, 'enabled', coalesce(st.enabled,false), 'test_redirect', st.test_redirect);
end $function$
