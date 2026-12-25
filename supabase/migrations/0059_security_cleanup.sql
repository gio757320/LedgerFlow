-- Security clean-up (Dec 25 2026)

-- 1) Two-step sign-in is now enforced by the database for firm staff, not only by the screen.
--    A staff session that has not entered its authenticator code (aal1) is treated as a plain signed-in user:
--    it cannot read or change any client data. Staff can still read their own row in firm_staff
--    (policy staff_read_own_or_all) so the sign-in screen can show the enroll / verify step.
create or replace function public.is_firm_staff()
returns boolean language sql stable security definer set search_path to 'public' as $$
  select coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
     and exists (select 1 from public.firm_staff fs
    where fs.auth_user_id = auth.uid()
       or (fs.email is not null and lower(fs.email) = lower(coalesce(auth.jwt() ->> 'email',''))))
$$;
create or replace function public.is_firm_admin()
returns boolean language sql stable security definer set search_path to 'public' as $$
  select coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
     and exists (select 1 from public.firm_staff fs where fs.auth_user_id = auth.uid() and fs.role = 'admin')
$$;

-- 2) Trigger functions are never called by people. Nobody needs permission to run them directly.
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prorettype = 'trigger'::regtype loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;

-- 3) Fixed search path on three older functions.
alter function public.set_updated_at() set search_path = public;
alter function public.check_journal_balanced() set search_path = public;
alter function public.post_invoice_journal_entry() set search_path = public;

-- 4) Looking up a login by email is for administrators only (it let any signed-in user test which emails have accounts).
create or replace function public.get_user_id_by_email(p_email text)
returns table(id uuid) language sql stable security definer set search_path to 'public' as $$
  select u.id from auth.users u where public.is_firm_admin() and u.email = lower(trim(p_email)) limit 1;
$$;
revoke execute on function public.get_user_id_by_email(text) from public, anon;
grant execute on function public.get_user_id_by_email(text) to authenticated;

-- 5) About 50 older rules checked the staff lists directly, so they let staff in before the two-step code.
--    Point every one of them at is_firm_staff() / is_firm_admin(). Who can do what stays the same, only the code check is added.
do $m$
declare p record; q text; w text; n int := 0; remaining int; stmt text;
  function_note text;
begin
  for p in
    select pol.polname, pol.polcmd, ns.nspname, c.relname,
           pg_get_expr(pol.polqual, pol.polrelid) as qual, pg_get_expr(pol.polwithcheck, pol.polrelid) as wc
      from pg_policy pol join pg_class c on c.oid = pol.polrelid join pg_namespace ns on ns.oid = c.relnamespace
     where ns.nspname in ('public','storage') and c.relname <> 'firm_staff'
       and (coalesce(pg_get_expr(pol.polqual, pol.polrelid),'') || ' ' || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid),'')) ~* '\m(firm_)?staff\M'
  loop
    q := p.qual; w := p.wc;
    for i in 1..2 loop
      if i = 2 then q := w; end if;
      continue when q is null;
      q := regexp_replace(q, '\(EXISTS \( SELECT 1\s+FROM firm_staff\s+WHERE \(\(firm_staff\.email = \(auth\.jwt\(\) ->> ''email''::text\)\) AND \(firm_staff\.role = ''admin''::text\)\)\)\)', 'public.is_firm_admin()', 'g');
      q := regexp_replace(q, '\(EXISTS \( SELECT 1\s+FROM firm_staff\s+WHERE \(firm_staff\.email = \(auth\.jwt\(\) ->> ''email''::text\)\)\)\)', 'public.is_firm_staff()', 'g');
      q := regexp_replace(q, '\(EXISTS \( SELECT 1\s+FROM firm_staff\s+WHERE \(firm_staff\.auth_user_id = auth\.uid\(\)\)\)\)', 'public.is_firm_staff()', 'g');
      q := regexp_replace(q, '\(EXISTS \( SELECT 1\s+FROM staff\s+WHERE \(staff\.auth_user_id = auth\.uid\(\)\)\)\)', 'public.is_firm_staff()', 'g');
      q := regexp_replace(q, '\(EXISTS \( SELECT 1\s+FROM \(pay_runs pr\s+JOIN staff s ON \(\(s\.auth_user_id = auth\.uid\(\)\)\)\)\s+WHERE \(pr\.id = pay_run_lines\.pay_run_id\)\)\)',
                          '(public.is_firm_staff() AND EXISTS (SELECT 1 FROM public.pay_runs pr WHERE pr.id = pay_run_lines.pay_run_id))', 'g');
      q := regexp_replace(q, '\(EXISTS \( SELECT 1\s+FROM \(tax_returns tr\s+JOIN staff s ON \(\(s\.auth_user_id = auth\.uid\(\)\)\)\)\s+WHERE \(tr\.id = tax_return_steps\.tax_return_id\)\)\)',
                          '(public.is_firm_staff() AND EXISTS (SELECT 1 FROM public.tax_returns tr WHERE tr.id = tax_return_steps.tax_return_id))', 'g');
      q := regexp_replace(q, '\(staff_id IN \( SELECT staff\.id\s+FROM staff\s+WHERE \(staff\.auth_user_id = auth\.uid\(\)\)\)\)',
                          '(public.is_firm_staff() AND staff_id IN (SELECT s.id FROM public.staff s WHERE s.auth_user_id = auth.uid()))', 'g');
      if i = 1 then p.qual := q; else p.wc := q; end if;
    end loop;
    stmt := format('alter policy %I on %I.%I', p.polname, p.nspname, p.relname);
    if p.polcmd in ('r','d','w','*') and p.qual is not null then stmt := stmt || format(' using (%s)', p.qual); end if;
    if p.polcmd in ('a','w','*') and p.wc is not null then stmt := stmt || format(' with check (%s)', p.wc); end if;
    execute stmt;
    n := n + 1;
  end loop;

  select count(*) into remaining
    from pg_policy pol join pg_class c on c.oid = pol.polrelid join pg_namespace ns on ns.oid = c.relnamespace
   where ns.nspname in ('public','storage') and c.relname <> 'firm_staff'
     and regexp_replace(coalesce(pg_get_expr(pol.polqual, pol.polrelid),'') || ' ' || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid),''),
                        'FROM (public\.)?staff s\M', '', 'g') ~* '\m(firm_)?staff\M';
  if remaining > 0 then raise exception 'security clean-up stopped: % rules still check the staff lists directly', remaining; end if;
  raise notice 'rules updated: %', n;
end $m$;

-- 6) The old "staff" list was readable by every signed-in client. Firm staff only now.
drop policy if exists "Staff can read all staff" on public.staff;
create policy "firm staff read staff table" on public.staff for select to authenticated using (public.is_firm_staff());

-- 7) The signed-out role has no rule that lets it read anything, so it needs no table permissions at all.
revoke all on all tables in schema public from anon;
revoke all on all sequences in schema public from anon;
alter default privileges in schema public revoke all on tables from anon;
alter default privileges in schema public revoke all on sequences from anon;
