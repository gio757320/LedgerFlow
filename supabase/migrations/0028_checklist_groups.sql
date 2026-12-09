-- Grouped document checklist for individual clients (like the "Individual Tax Filing Checklist" graphic).
-- Each checklist item can have uploaded files attached to it, or be marked "I don't have this".

alter table public.checklist_templates add column if not exists group_key text,
  add column if not exists doc_type text;
alter table public.client_checklist_items add column if not exists group_key text,
  add column if not exists doc_type text,
  add column if not exists status text not null default 'open';
alter table public.client_checklist_items drop constraint if exists client_checklist_items_status_chk;
alter table public.client_checklist_items add constraint client_checklist_items_status_chk
  check (status in ('open','uploaded','none','done'));
alter table public.checklist_templates drop constraint if exists checklist_templates_group_chk;
alter table public.checklist_templates add constraint checklist_templates_group_chk
  check (group_key is null or group_key in ('income','deductions','filing','other'));
alter table public.client_checklist_items drop constraint if exists client_checklist_items_group_chk;
alter table public.client_checklist_items add constraint client_checklist_items_group_chk
  check (group_key is null or group_key in ('income','deductions','filing','other'));

-- items already ticked by hand keep their state
update public.client_checklist_items set status = 'done' where is_checked and status = 'open';

alter table public.client_documents add column if not exists checklist_item_id uuid
  references public.client_checklist_items(id) on delete set null;
create index if not exists client_documents_checklist_item_idx on public.client_documents(checklist_item_id);

-- a file can only be attached to an item of the same client
create or replace function public.check_doc_checklist_item() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.checklist_item_id is not null and not exists
     (select 1 from public.client_checklist_items i where i.id = new.checklist_item_id and i.client_id = new.client_id) then
    raise exception 'That checklist item belongs to another client';
  end if;
  return new;
end $$;
drop trigger if exists trg_check_doc_checklist_item on public.client_documents;
create trigger trg_check_doc_checklist_item before insert or update of checklist_item_id, client_id
  on public.client_documents for each row execute function public.check_doc_checklist_item();

-- new individual template list (Social Security / bank account numbers are NOT collected through the checklist)
delete from public.checklist_templates where portal_type = 'personal';
insert into public.checklist_templates (portal_type, title, description, sort_order, is_active, group_key, doc_type) values
 ('personal','W-2 Forms','Wages and salaries. Upload one for each employer.',10,true,'income','w2'),
 ('personal','1099-INT','Interest income from banks.',20,true,'income','1099'),
 ('personal','1099-DIV','Dividend income.',30,true,'income','1099'),
 ('personal','1099-NEC / 1099-K','Freelance, gig work, or payment-app income.',40,true,'income','1099'),
 ('personal','1099-B','Stock and crypto sales.',50,true,'income','1099'),
 ('personal','1099-R','Retirement distributions (pension, IRA, 401(k)).',60,true,'income','1099'),
 ('personal','SSA-1099','Social Security benefits.',70,true,'income','1099'),
 ('personal','Unemployment records','Form 1099-G or state unemployment statements.',80,true,'income','1099'),
 ('personal','Mortgage interest (1098)','If you have a mortgage, upload your 1098 form.',110,true,'deductions','1098'),
 ('personal','Property and state tax records','State tax paid or property tax receipts.',120,true,'deductions','other'),
 ('personal','Charitable donations','Receipts for cash and non-cash donations.',130,true,'deductions','other'),
 ('personal','Student loan interest (1098-E)','Interest paid on student loans.',140,true,'deductions','1098'),
 ('personal','Education expenses (1098-T)','If you or a dependent attended college.',150,true,'deductions','1098'),
 ('personal','Medical expenses','Only if large, such as hospital bills or insurance premiums you paid yourself.',160,true,'deductions','other'),
 ('personal','Child and dependent care','Daycare or care provider receipts, with the provider name and address.',170,true,'deductions','other'),
 ('personal','Retirement contributions (5498)','IRA or HSA contribution statements.',180,true,'deductions','other'),
 ('personal','Prior-year tax return','Your most recent filed federal return (1040).',210,true,'filing','prior_return'),
 ('personal','Health insurance (1095)','Form 1095-A, B, or C if you received one.',220,true,'filing','other'),
 ('personal','Estimated tax payments','Proof of any estimated payments made to the IRS or your state.',230,true,'filing','other');

-- existing individual clients: drop untouched auto-created items, then add the new list
create temp table _cl as select distinct client_id from public.client_checklist_items i
  join public.clients c on c.id = i.client_id where c.client_type = 'personal';
delete from public.client_checklist_items i using public.clients c
  where c.id = i.client_id and c.client_type = 'personal' and not i.is_checked;
update public.client_checklist_items set group_key = 'other' where group_key is null
  and client_id in (select id from public.clients where client_type = 'personal');
insert into public.client_checklist_items (client_id, title, description, sort_order, group_key, doc_type)
  select l.client_id, t.title, t.description, t.sort_order, t.group_key, t.doc_type
  from _cl l cross join public.checklist_templates t
  where t.portal_type = 'personal' and t.is_active
    and not exists (select 1 from public.client_checklist_items x where x.client_id = l.client_id and x.title = t.title);
