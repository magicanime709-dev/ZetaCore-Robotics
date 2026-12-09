-- PHASES 11-12. Run once in Supabase > SQL Editor (after 01-04).

-- ---------- Phase 11: private QR login ----------
alter table qr_tokens drop constraint if exists qr_tokens_status_check;
alter table qr_tokens add constraint qr_tokens_status_check
  check (status in ('pending','requested','approved','denied','used','expired','revoked'));
alter table qr_tokens
  add column if not exists request_secret_hash text,
  add column if not exists verify_code text,
  add column if not exists request_info jsonb,
  add column if not exists requested_at timestamptz;
create index if not exists qr_tokens_open on qr_tokens(user_id, status);
-- (No write policies exist on qr_tokens: only the Edge Functions, using the service role, can change it.)

-- ---------- Phase 12: notifications, reminders, feeds ----------
alter table notifications add column if not exists emailed_at timestamptz;
insert into organization_settings(key, value) values ('email_notification_types', '["task_review","deadline"]')
  on conflict (key) do nothing;

-- Deadline reminders (24h before). Safe to run repeatedly: dedupe_key stops duplicates.
create or replace function send_deadline_reminders() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into notifications(user_id, type, title, body, link, dedupe_key)
  select ta.user_id, 'deadline', 'Deadline approaching: ' || t.title,
         'Due ' || to_char(t.deadline at time zone 'Asia/Dhaka', 'DD Mon YYYY HH24:MI'),   -- change the time zone if needed
         '/tasks/my-tasks.html', 'due:' || ta.id
  from task_assignments ta join tasks t on t.id = ta.task_id
  where ta.status in ('assigned','in_progress','revision_required')
    and t.deadline between now() and now() + interval '24 hours'
  on conflict do nothing;
  get diagnostics n = row_count; return n;
end $$;
revoke execute on function send_deadline_reminders() from public, anon;

-- Post an attendance summary to the organization activity feed (once per date)
create or replace function post_attendance_summary(p_date date) returns void
language plpgsql security definer set search_path = public as $$
declare v_sess uuid; v_p int; v_t int; v_msg text;
begin
  if not has_permission('attendance.manage') then raise exception 'Not authorized' using errcode = '42501'; end if;
  select id into v_sess from attendance_sessions where activity_date = p_date;
  if v_sess is null then raise exception 'No session on that date'; end if;
  select count(*) filter (where status = 'present'), count(*) into v_p, v_t from attendance_records where session_id = v_sess;
  if v_t = 0 then raise exception 'No attendance recorded for that date yet'; end if;
  v_msg := 'Attendance ' || p_date || ': ' || v_p || ' of ' || v_t || ' members present';
  if exists (select 1 from activity_feed where type = 'attendance' and message like 'Attendance ' || p_date || ':%') then
    raise exception 'A summary for that date was already posted'; end if;
  insert into activity_feed(type, message, actor_id) values ('attendance', v_msg, auth.uid());
end $$;

-- Audit user creation too
create trigger a_profile_created after insert on profiles for each row execute function audit_trigger();