-- 0069 firm_ledger_totals: one jsonb value with the totals per account per DAY (not per month), so any period works.
-- A single jsonb value is not cut off at the server's 1,000-row limit. Administrators only (needs the two-step sign-in).
drop function if exists public.firm_ledger_totals();
create or replace function public.firm_ledger_totals() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  if not public.is_firm_admin() then raise exception 'Administrators only.'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('a', t.account_id, 'd', t.d, 'dr', t.dr, 'cr', t.cr) order by t.d), '[]'::jsonb) into v
    from (select l.account_id, e.entry_date as d, sum(l.debit) as dr, sum(l.credit) as cr
            from public.firm_journal_lines l join public.firm_journal_entries e on e.id = l.entry_id
           group by 1, 2) t;
  return v;
end $$;
revoke all on function public.firm_ledger_totals() from public, anon;
grant execute on function public.firm_ledger_totals() to authenticated;
