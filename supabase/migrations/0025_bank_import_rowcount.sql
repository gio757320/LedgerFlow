-- clients may only update the row_count of their own import records (set after duplicates are skipped)
drop policy if exists clients_update_bank_import_count on public.bank_imports;
create policy clients_update_bank_import_count on public.bank_imports for update to authenticated
  using (client_id in (select id from public.clients where auth_user_id = auth.uid()))
  with check (client_id in (select id from public.clients where auth_user_id = auth.uid()));
revoke update on public.bank_imports from authenticated;
grant update (row_count) on public.bank_imports to authenticated;
