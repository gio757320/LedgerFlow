-- Basic tax profile an individual client reviews and confirms in the portal ("Confirm your details").
-- No Social Security numbers or bank account numbers are collected here: the firm asks for those through a secure channel.
create table if not exists public.client_tax_profiles (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null unique references public.clients(id) on delete cascade,
  legal_name text check (char_length(legal_name) <= 150),
  phone text check (char_length(phone) <= 40),
  address text check (char_length(address) <= 300),
  state text check (char_length(state) <= 40),
  filing_status text check (filing_status in ('single','married_joint','married_separate','head_of_household','qualifying_surviving_spouse')),
  dependents jsonb not null default '[]'::jsonb check (jsonb_typeof(dependents) = 'array' and jsonb_array_length(dependents) <= 20),
  refund_method text check (refund_method in ('direct_deposit','check','not_sure')),
  notes text check (char_length(notes) <= 1000),
  confirmed_year int,
  confirmed_at timestamptz,
  updated_by uuid,
  updated_at timestamptz not null default now()
);
alter table public.client_tax_profiles enable row level security;
drop policy if exists client_own_tax_profile_select on public.client_tax_profiles;
create policy client_own_tax_profile_select on public.client_tax_profiles for select to authenticated using (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists client_own_tax_profile_insert on public.client_tax_profiles;
create policy client_own_tax_profile_insert on public.client_tax_profiles for insert to authenticated with check (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists client_own_tax_profile_update on public.client_tax_profiles;
create policy client_own_tax_profile_update on public.client_tax_profiles for update to authenticated using (client_id in (select id from public.clients where auth_user_id = auth.uid())) with check (client_id in (select id from public.clients where auth_user_id = auth.uid()));
drop policy if exists staff_tax_profile on public.client_tax_profiles;
create policy staff_tax_profile on public.client_tax_profiles for all to authenticated using (public.is_firm_staff()) with check (public.is_firm_staff());
revoke all on public.client_tax_profiles from anon, authenticated;
grant select, insert, update on public.client_tax_profiles to authenticated;
grant all on public.client_tax_profiles to service_role;

-- each dependent: name (required, <= 100), relationship (<= 60), birth year (optional, 1900..current year)
create or replace function public.check_tax_profile() returns trigger language plpgsql set search_path = public as $$
declare d jsonb;
begin
  for d in select * from jsonb_array_elements(new.dependents) loop
    if jsonb_typeof(d) <> 'object' or coalesce(trim(d->>'name'), '') = '' or char_length(d->>'name') > 100 or char_length(coalesce(d->>'relationship','')) > 60 then
      raise exception 'each dependent needs a name (up to 100 characters) and a relationship (up to 60)';
    end if;
    if d ? 'birth_year' and d->>'birth_year' is not null and d->>'birth_year' <> '' and ((d->>'birth_year') !~ '^\d{4}$' or (d->>'birth_year')::int < 1900 or (d->>'birth_year')::int > extract(year from now())::int) then
      raise exception 'birth year must be a 4-digit year';
    end if;
  end loop;
  new.updated_at := now();
  new.updated_by := auth.uid();
  return new;
end $$;
drop trigger if exists trg_check_tax_profile on public.client_tax_profiles;
create trigger trg_check_tax_profile before insert or update on public.client_tax_profiles for each row execute function public.check_tax_profile();
