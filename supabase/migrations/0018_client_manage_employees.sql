-- Business clients can keep their own basic employee list (the firm still manages payroll and W-4 details).
drop policy if exists client_insert_own_employees on public.employees;
create policy client_insert_own_employees on public.employees for insert to authenticated
  with check (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists client_update_own_employees on public.employees;
create policy client_update_own_employees on public.employees for update to authenticated
  using (client_id in (select id from public.clients where auth_user_id = auth.uid()))
  with check (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists client_delete_own_employees on public.employees;
create policy client_delete_own_employees on public.employees for delete to authenticated
  using (client_id in (select id from public.clients where auth_user_id = auth.uid()));
revoke all on public.employees from anon;
grant select, insert, update, delete on public.employees to authenticated;
