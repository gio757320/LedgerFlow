-- 0062: staff profile details (name, phone, job title) + private team notes on each client.

-- 1) Staff profile fields
alter table public.firm_staff add column if not exists full_name text;
alter table public.firm_staff add column if not exists phone text;
alter table public.firm_staff add column if not exists job_title text;

-- 2) Guard: only a firm admin may change a staff member's email, role or permissions.
--    (The old "link own row" policy let a not-yet-linked staff row be updated in any column.)
create or replace function public.firm_staff_guard() returns trigger language plpgsql as $$
begin
  if not public.is_firm_admin() then
    if new.email is distinct from old.email
       or new.role is distinct from old.role
       or new.permissions is distinct from old.permissions then
      raise exception 'Only an admin can change email, role or permissions';
    end if;
  end if;
  return new;
end $$;
revoke all on function public.firm_staff_guard() from public, anon, authenticated;
drop trigger if exists trg_firm_staff_guard on public.firm_staff;
create trigger trg_firm_staff_guard before update on public.firm_staff
  for each row execute function public.firm_staff_guard();

-- 3) Edit profile details: an admin can edit anyone, a staff member only their own row.
create or replace function public.staff_update_profile(p_id uuid, p_full_name text, p_phone text, p_job_title text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_firm_staff() then raise exception 'Staff access required'; end if;
  if not (public.is_firm_admin() or exists (
        select 1 from public.firm_staff fs
         where fs.id = p_id
           and (fs.auth_user_id = auth.uid() or lower(fs.email) = lower(coalesce(auth.jwt() ->> 'email', ''))))) then
    raise exception 'You can only edit your own profile';
  end if;
  update public.firm_staff
     set full_name = nullif(btrim(p_full_name), ''),
         phone     = nullif(btrim(p_phone), ''),
         job_title = nullif(btrim(p_job_title), '')
   where id = p_id;
end $$;
revoke all on function public.staff_update_profile(uuid, text, text, text) from public, anon;
grant execute on function public.staff_update_profile(uuid, text, text, text) to authenticated;

-- 4) Team notes: private notes about a client, staff only (never visible to the client).
create table if not exists public.client_team_notes (
  id          uuid primary key default gen_random_uuid(),
  client_id   uuid not null references public.clients(id) on delete cascade,
  author_id   uuid references public.firm_staff(id) on delete set null,
  body        text not null check (length(btrim(body)) > 0 and length(body) <= 5000),
  pinned      boolean not null default false,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists client_team_notes_client_idx on public.client_team_notes (client_id, created_at desc);

alter table public.client_team_notes enable row level security;
revoke all on public.client_team_notes from anon, authenticated;
grant select, insert, update, delete on public.client_team_notes to authenticated;

create policy team_notes_read on public.client_team_notes for select to authenticated
  using (public.is_firm_staff());
create policy team_notes_insert on public.client_team_notes for insert to authenticated
  with check (public.is_firm_staff() and author_id in (
    select fs.id from public.firm_staff fs
     where fs.auth_user_id = auth.uid() or lower(fs.email) = lower(coalesce(auth.jwt() ->> 'email', ''))));
create policy team_notes_update on public.client_team_notes for update to authenticated
  using (public.is_firm_staff() and (public.is_firm_admin() or author_id in (
    select fs.id from public.firm_staff fs
     where fs.auth_user_id = auth.uid() or lower(fs.email) = lower(coalesce(auth.jwt() ->> 'email', '')))))
  with check (public.is_firm_staff());
create policy team_notes_delete on public.client_team_notes for delete to authenticated
  using (public.is_firm_staff() and (public.is_firm_admin() or author_id in (
    select fs.id from public.firm_staff fs
     where fs.auth_user_id = auth.uid() or lower(fs.email) = lower(coalesce(auth.jwt() ->> 'email', '')))));

create or replace function public.team_notes_touch() returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;
revoke all on function public.team_notes_touch() from public, anon, authenticated;
create trigger trg_team_notes_touch before update on public.client_team_notes
  for each row execute function public.team_notes_touch();
