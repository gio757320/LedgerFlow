-- Private bucket for expense / income receipt photos. Path: <auth user id>/<kind>/<file>
-- (the app already uploaded here, but the bucket was never created in this project)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('receipts', 'receipts', false, 15728640,
        array['image/jpeg','image/png','image/webp','image/heic','image/heif','application/pdf'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

create policy receipts_own_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'receipts' and (storage.foldername(name))[1] = auth.uid()::text);
create policy receipts_own_select on storage.objects for select to authenticated
  using (bucket_id = 'receipts' and (storage.foldername(name))[1] = auth.uid()::text);
create policy receipts_staff_all on storage.objects for all to authenticated
  using (bucket_id = 'receipts' and is_firm_staff())
  with check (bucket_id = 'receipts' and is_firm_staff());

-- A client can also open a receipt attached to one of their own expenses or income records
create policy receipts_client_linked_select on storage.objects for select to authenticated
  using (bucket_id = 'receipts' and (
    exists (select 1 from public.expenses e where e.receipt_url = objects.name
            and e.client_id in (select id from public.clients where auth_user_id = auth.uid()))
    or exists (select 1 from public.income i where i.receipt_url = objects.name
            and i.client_id in (select id from public.clients where auth_user_id = auth.uid()))
  ));
