-- 0037: trigger functions must not be callable through the API.
revoke all on function public.trg_email_staff_message() from public, anon, authenticated;
revoke all on function public.trg_email_letter() from public, anon, authenticated;
