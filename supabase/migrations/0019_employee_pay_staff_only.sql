-- Pay and W-4 fields can only be set by firm staff. A client adding an employee gets default (unset) pay.
create or replace function public.guard_employee_pay() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or public.is_firm_staff() then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.pay_type := 'hourly'; new.pay_rate := 0; new.pay_frequency := 'bi-weekly';
    new.w4_filing_status := 'single'; new.w4_multiple_jobs := false; new.w4_dependents_amt := 0; new.w4_other_income := 0; new.w4_deductions := 0; new.w4_extra_wh := 0;
  else
    if new.pay_type is distinct from old.pay_type or new.pay_rate is distinct from old.pay_rate or new.pay_frequency is distinct from old.pay_frequency
       or new.w4_filing_status is distinct from old.w4_filing_status or new.w4_multiple_jobs is distinct from old.w4_multiple_jobs
       or new.w4_dependents_amt is distinct from old.w4_dependents_amt or new.w4_other_income is distinct from old.w4_other_income
       or new.w4_deductions is distinct from old.w4_deductions or new.w4_extra_wh is distinct from old.w4_extra_wh then
      raise exception 'Pay details can only be changed by your accountant';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_guard_employee_pay on public.employees;
create trigger trg_guard_employee_pay before insert or update on public.employees for each row execute function public.guard_employee_pay();
