-- Any firm_staff login (not only the owner in the legacy `staff` table) gets the same access on the older tables.
-- 1) is_firm_staff() also recognises a staff member by e-mail (their auth_user_id is filled in only after first sign-in).
create or replace function public.is_firm_staff() returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.firm_staff fs
    where fs.auth_user_id = auth.uid()
       or (fs.email is not null and lower(fs.email) = lower(coalesce(auth.jwt() ->> 'email','')))) $$;

-- 2) For every legacy policy of the form "exists (select 1 from staff where staff.auth_user_id = auth.uid())"
--    add a matching policy (same command) that uses is_firm_staff(). Existing policies stay as they are.
do $$
declare p record; q text;
begin
  for p in
    select tablename, policyname, cmd, qual, with_check from pg_policies
     where schemaname = 'public'
       and (coalesce(qual,'') || coalesce(with_check,'')) ~ 'FROM staff\s+WHERE \(staff\.auth_user_id = auth\.uid\(\)\)'
       and policyname not like 'firm_staff\_%'
  loop
    q := format('create policy %I on public.%I for %s to authenticated', 'firm_staff_' || substr(md5(p.tablename||p.policyname),1,8) || '_' || left(p.tablename,30), p.tablename, lower(p.cmd));
    if p.cmd in ('SELECT','DELETE') then q := q || ' using (public.is_firm_staff())';
    elsif p.cmd = 'INSERT' then q := q || ' with check (public.is_firm_staff())';
    else q := q || ' using (public.is_firm_staff())' || case when p.with_check is not null then ' with check (public.is_firm_staff())' else '' end;
    end if;
    execute 'drop policy if exists ' || quote_ident('firm_staff_' || substr(md5(p.tablename||p.policyname),1,8) || '_' || left(p.tablename,30)) || ' on public.' || quote_ident(p.tablename);
    execute q;
  end loop;
end $$;

-- 3) Policies that join through another table
drop policy if exists firm_staff_pay_run_lines on public.pay_run_lines;
create policy firm_staff_pay_run_lines on public.pay_run_lines for all to authenticated
  using (public.is_firm_staff() and exists (select 1 from public.pay_runs pr where pr.id = pay_run_lines.pay_run_id));
drop policy if exists firm_staff_tax_return_steps on public.tax_return_steps;
create policy firm_staff_tax_return_steps on public.tax_return_steps for all to authenticated
  using (public.is_firm_staff() and exists (select 1 from public.tax_returns tr where tr.id = tax_return_steps.tax_return_id));

-- 4) Tables whose policies already used firm_staff.auth_user_id directly
drop policy if exists firm_staff_all_client_contacts on public.client_contacts;
create policy firm_staff_all_client_contacts on public.client_contacts for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());
drop policy if exists firm_staff_all_checklist_templates on public.checklist_templates;
create policy firm_staff_all_checklist_templates on public.checklist_templates for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());
drop policy if exists firm_staff_all_client_checklist_items on public.client_checklist_items;
create policy firm_staff_all_client_checklist_items on public.client_checklist_items for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());
