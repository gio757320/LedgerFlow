-- Pin search_path on the two trigger helper functions added in 0062 (Supabase security advisor warning).
alter function public.firm_staff_guard() set search_path = public;
alter function public.team_notes_touch() set search_path = public;
