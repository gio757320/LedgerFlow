-- Staff birthday (so the team can congratulate each other). Visible to firm staff only (existing firm_staff RLS).
alter table public.firm_staff add column if not exists birth_date date;

drop function if exists public.staff_update_profile(uuid, text, text, text);
create or replace function public.staff_update_profile(p_id uuid, p_full_name text, p_phone text, p_job_title text, p_birth_date date default null)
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
     set full_name  = nullif(btrim(p_full_name), ''),
         phone      = nullif(btrim(p_phone), ''),
         job_title  = nullif(btrim(p_job_title), ''),
         birth_date = p_birth_date
   where id = p_id;
end $$;
revoke all on function public.staff_update_profile(uuid, text, text, text, date) from public, anon;
grant execute on function public.staff_update_profile(uuid, text, text, text, date) to authenticated;
