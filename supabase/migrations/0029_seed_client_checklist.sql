-- Clients cannot read checklist_templates (staff only), so the portal could not create a client's checklist itself.
-- This function does it safely: only for the caller's own client (or staff), and only when the client has no items yet.
create or replace function public.seed_client_checklist(p_client uuid) returns integer
language plpgsql security definer set search_path = public as $$
declare v_type text; n integer;
begin
  select client_type into v_type from public.clients c
   where c.id = p_client and (c.auth_user_id = auth.uid() or public.is_firm_staff());
  if v_type is null then raise exception 'Not allowed'; end if;
  if exists (select 1 from public.client_checklist_items where client_id = p_client) then return 0; end if;
  insert into public.client_checklist_items (client_id, title, description, sort_order, group_key, doc_type)
    select p_client, t.title, t.description, t.sort_order, t.group_key, t.doc_type
    from public.checklist_templates t
    where t.portal_type = case when v_type = 'business' then 'business' else 'personal' end and t.is_active;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.seed_client_checklist(uuid) from public, anon;
grant execute on function public.seed_client_checklist(uuid) to authenticated;

-- fill in individual clients that have no checklist yet
insert into public.client_checklist_items (client_id, title, description, sort_order, group_key, doc_type)
  select c.id, t.title, t.description, t.sort_order, t.group_key, t.doc_type
  from public.clients c cross join public.checklist_templates t
  where c.client_type = 'personal' and t.portal_type = 'personal' and t.is_active
    and not exists (select 1 from public.client_checklist_items x where x.client_id = c.id);
