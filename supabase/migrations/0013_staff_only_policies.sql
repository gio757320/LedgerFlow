-- 0013 (applied Dec 8 2026): staff-only access for workpapers, filing statuses and the staff list.
-- Before: policies named firm_staff_* used "true" for every signed-in user, so any client login could
-- read/change tax_packages (preparer workpapers) and filing_statuses, and edit firm_staff rows.
create or replace function public.is_firm_admin() returns boolean
  language sql stable security definer set search_path = public
  as $$ select exists (select 1 from public.firm_staff fs where fs.auth_user_id = auth.uid() and fs.role = 'admin') $$;
revoke all on function public.is_firm_admin() from public, anon;
grant execute on function public.is_firm_admin() to authenticated;
drop policy if exists firm_staff_filing_statuses on public.filing_statuses;
create policy firm_staff_filing_statuses on public.filing_statuses for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());
drop policy if exists firm_staff_all_tax_packages on public.tax_packages;
create policy firm_staff_all_tax_packages on public.tax_packages for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());
drop policy if exists authenticated_read_all on public.firm_staff;
create policy staff_read_own_or_all on public.firm_staff for select to authenticated using (public.is_firm_staff() or auth_user_id = auth.uid() or lower(email) = lower(auth.jwt() ->> 'email'));
drop policy if exists authenticated_update_own_email on public.firm_staff;
create policy admin_update_firm_staff on public.firm_staff for update to authenticated using (public.is_firm_admin()) with check (public.is_firm_admin());
create policy link_own_staff_row on public.firm_staff for update to authenticated using (auth_user_id is null and lower(email) = lower(auth.jwt() ->> 'email')) with check (auth_user_id = auth.uid() and lower(email) = lower(auth.jwt() ->> 'email'));
drop policy if exists admin_insert_firm_staff on public.firm_staff;
create policy admin_insert_firm_staff on public.firm_staff for insert to authenticated with check (public.is_firm_admin());
drop policy if exists admin_delete_firm_staff on public.firm_staff;
create policy admin_delete_firm_staff on public.firm_staff for delete to authenticated using (public.is_firm_admin());
revoke all on public.filing_statuses, public.tax_packages, public.firm_staff, public.tax_deliveries from anon;
