-- 0036: schedule the email sender (every 5 min) and the daily alert queueing (13:00 UTC).
-- The anon key below is the project's public key; the function takes no input and only sends what the database queued.
create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;
select cron.unschedule(jobid) from cron.job where jobname in ('lf-send-client-emails', 'lf-enqueue-due-alerts');
select cron.schedule('lf-send-client-emails', '*/5 * * * *', $job$
  select net.http_post(
    url := 'https://ssflitvilylhdeuabfyu.supabase.co/functions/v1/send-client-emails',
    headers := '{"Content-Type":"application/json","Authorization":"Bearer <ANON KEY>"}'::jsonb,
    body := '{}'::jsonb);
$job$);
select cron.schedule('lf-enqueue-due-alerts', '0 13 * * *', $job$ select public.enqueue_due_alerts(); $job$);
