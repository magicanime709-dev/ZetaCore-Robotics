-- OPTIONAL. Runs deadline reminders + overdue marking automatically every 30 minutes.
-- The dashboard already triggers these when anyone opens it, so the app works without this file.
-- First enable the extension: Supabase > Database > Extensions > pg_cron > Enable. Then run:
select cron.schedule('org-maintenance', '*/30 * * * *',
  $$ select public.send_deadline_reminders(); select public.mark_overdue_tasks(); $$);
-- To remove later:  select cron.unschedule('org-maintenance');