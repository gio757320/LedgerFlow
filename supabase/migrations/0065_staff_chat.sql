-- Staff-only chat: one Team channel for everyone on staff, plus direct messages between two staff.
-- Clients never see any of it. Admins cannot read other people's direct messages.

create or replace function public.my_staff_id() returns uuid
language sql stable security definer set search_path = public as $$
  select fs.id from public.firm_staff fs
   where public.is_firm_staff()
     and (fs.auth_user_id = auth.uid() or lower(fs.email) = lower(coalesce(auth.jwt() ->> 'email', '')))
   order by (fs.auth_user_id = auth.uid()) desc nulls last
   limit 1
$$;
revoke all on function public.my_staff_id() from public, anon;
grant execute on function public.my_staff_id() to authenticated;

create table if not exists public.staff_messages (
  id           uuid primary key default gen_random_uuid(),
  sender_id    uuid references public.firm_staff(id) on delete set null,
  recipient_id uuid references public.firm_staff(id) on delete cascade,   -- null = the Team channel
  body         text not null check (length(btrim(body)) > 0 and length(body) <= 4000),
  created_at   timestamptz not null default now()
);
create index if not exists staff_messages_team_idx on public.staff_messages (created_at desc) where recipient_id is null;
create index if not exists staff_messages_dm_idx on public.staff_messages (recipient_id, sender_id, created_at desc);

create table if not exists public.staff_chat_reads (
  staff_id     uuid not null references public.firm_staff(id) on delete cascade,
  thread       text not null,            -- 'team' or the other person's staff id
  last_read_at timestamptz not null default now(),
  primary key (staff_id, thread)
);

alter table public.staff_messages enable row level security;
alter table public.staff_chat_reads enable row level security;
revoke all on public.staff_messages from anon, authenticated;
revoke all on public.staff_chat_reads from anon, authenticated;
grant select, insert, delete on public.staff_messages to authenticated;
grant select, insert, update on public.staff_chat_reads to authenticated;

create policy staff_msg_read on public.staff_messages for select to authenticated
  using (public.is_firm_staff() and (recipient_id is null or sender_id = public.my_staff_id() or recipient_id = public.my_staff_id()));
create policy staff_msg_insert on public.staff_messages for insert to authenticated
  with check (public.is_firm_staff() and sender_id = public.my_staff_id() and (recipient_id is null or recipient_id <> sender_id));
create policy staff_msg_delete on public.staff_messages for delete to authenticated
  using (public.is_firm_staff() and sender_id = public.my_staff_id());

create policy staff_reads_all on public.staff_chat_reads for select to authenticated
  using (public.is_firm_staff() and staff_id = public.my_staff_id());
create policy staff_reads_ins on public.staff_chat_reads for insert to authenticated
  with check (public.is_firm_staff() and staff_id = public.my_staff_id());
create policy staff_reads_upd on public.staff_chat_reads for update to authenticated
  using (public.is_firm_staff() and staff_id = public.my_staff_id())
  with check (public.is_firm_staff() and staff_id = public.my_staff_id());

-- Unread counts per conversation for the caller (messages from other people newer than the last read mark).
create or replace function public.staff_chat_unread() returns table(thread text, n bigint)
language sql stable security definer set search_path = public as $$
  with me as (select public.my_staff_id() as id)
  select case when m.recipient_id is null then 'team' else m.sender_id::text end as thread, count(*) as n
    from public.staff_messages m cross join me
    left join public.staff_chat_reads r on r.staff_id = me.id
     and r.thread = case when m.recipient_id is null then 'team' else m.sender_id::text end
   where me.id is not null
     and m.sender_id is distinct from me.id
     and (m.recipient_id is null or m.recipient_id = me.id)
     and m.created_at > coalesce(r.last_read_at, (select created_at from public.firm_staff where id = me.id), '-infinity')
   group by 1
$$;
revoke all on function public.staff_chat_unread() from public, anon;
grant execute on function public.staff_chat_unread() to authenticated;
