-- Optional start and end time on time entries (hours are calculated from them in the app). Dec 18 2026.
alter table public.client_time_entries add column if not exists start_time time, add column if not exists end_time time;
alter table public.client_time_entries drop constraint if exists client_time_start_end_pair;
alter table public.client_time_entries add constraint client_time_start_end_pair check ((start_time is null) = (end_time is null));
alter table public.firm_time_entries add column if not exists start_time time, add column if not exists end_time time;
alter table public.firm_time_entries drop constraint if exists firm_time_start_end_pair;
alter table public.firm_time_entries add constraint firm_time_start_end_pair check ((start_time is null) = (end_time is null));
