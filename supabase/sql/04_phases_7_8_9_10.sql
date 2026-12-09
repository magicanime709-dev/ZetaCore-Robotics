-- PHASES 7-10. Run once in Supabase > SQL Editor (after 01, 02, 03).

-- ---------- Attendance (cashier) ----------
-- p_status: 'present' | 'absent' | 'clear'. Audited automatically by the attendance trigger.
create or replace function mark_attendance(p_session uuid, p_user uuid, p_status text, p_notes text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not has_permission('attendance.manage') then raise exception 'Not authorized' using errcode = '42501'; end if;
  if not exists (select 1 from profiles where id = p_user and status = 'approved') then raise exception 'Not an approved member'; end if;
  if p_status = 'clear' then
    delete from attendance_records where session_id = p_session and user_id = p_user;
  elsif p_status in ('present','absent') then
    insert into attendance_records(session_id, user_id, status, notes, recorded_by, recorded_at)
    values (p_session, p_user, p_status::attendance_status, p_notes, auth.uid(), now())
    on conflict (session_id, user_id) do update set status = excluded.status,
      notes = coalesce(excluded.notes, attendance_records.notes), recorded_by = excluded.recorded_by, recorded_at = now();
  else raise exception 'Invalid status'; end if;
end $$;

-- Mark everyone who has NO record yet for this session
create or replace function mark_session_all(p_session uuid, p_status text) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not has_permission('attendance.manage') then raise exception 'Not authorized' using errcode = '42501'; end if;
  if p_status not in ('present','absent') then raise exception 'Invalid status'; end if;
  insert into attendance_records(session_id, user_id, status, recorded_by)
    select p_session, p.id, p_status::attendance_status, auth.uid() from profiles p where p.status = 'approved'
    on conflict (session_id, user_id) do nothing;
  get diagnostics n = row_count; return n;
end $$;

-- ---------- Tasks ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
 ('task-files','task-files',false,10485760, array['image/jpeg','image/png','image/webp','application/pdf','text/plain',
   'application/vnd.openxmlformats-officedocument.wordprocessingml.document','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet']),
 ('task-submissions','task-submissions',false,10485760, array['image/jpeg','image/png','image/webp','application/pdf','text/plain',
   'application/vnd.openxmlformats-officedocument.wordprocessingml.document','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'])
on conflict (id) do nothing;
create policy tf_read on storage.objects for select to authenticated using (bucket_id = 'task-files' and is_approved());
create policy tf_write on storage.objects for insert to authenticated with check (bucket_id = 'task-files' and has_permission('tasks.manage'));
-- submissions live in a folder named after the member's user id
create policy ts_files_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'task-submissions' and is_approved() and (storage.foldername(name))[1] = auth.uid()::text);
create policy ts_files_read on storage.objects for select to authenticated
  using (bucket_id = 'task-submissions' and ((storage.foldername(name))[1] = auth.uid()::text
         or has_permission('tasks.review') or has_permission('tasks.manage')));

create or replace function save_task(p_id uuid, p_title text, p_description text, p_attachments jsonb, p_deadline timestamptz,
  p_audience text, p_users uuid[]) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid := p_id;
begin
  if not has_permission('tasks.manage') then raise exception 'Not authorized' using errcode = '42501'; end if;
  if p_audience not in ('all','selected') then raise exception 'Invalid audience'; end if;
  if coalesce(trim(p_title),'') = '' then raise exception 'Title is required'; end if;
  if v_id is null then
    insert into tasks(title, description, attachments, deadline, created_by)
    values (trim(p_title), p_description, coalesce(p_attachments,'[]'), p_deadline, auth.uid()) returning id into v_id;
    insert into activity_feed(type, message, actor_id) values ('task', 'New task: ' || trim(p_title), auth.uid());
  else
    update tasks set title = trim(p_title), description = p_description, attachments = coalesce(p_attachments,'[]'), deadline = p_deadline where id = v_id;
    if not found then raise exception 'Task not found'; end if;
    update task_assignments set status = 'assigned' where task_id = v_id and status = 'overdue' and (p_deadline is null or p_deadline > now());
  end if;
  insert into task_assignments(task_id, user_id)
    select v_id, p.id from profiles p where p.status = 'approved' and (p_audience = 'all' or p.id = any(coalesce(p_users,'{}')))
    on conflict (task_id, user_id) do nothing;
  insert into notifications(user_id, type, title, body, link, dedupe_key)
    select ta.user_id, 'task', 'New task: ' || trim(p_title), case when p_deadline is null then null else 'Due ' || to_char(p_deadline,'DD Mon YYYY HH24:MI') end,
           '/tasks/my-tasks.html', 'task:' || v_id
    from task_assignments ta where ta.task_id = v_id on conflict do nothing;
  perform log_audit('task.saved', 'tasks', v_id::text);
  return v_id;
end $$;

create or replace function mark_overdue_tasks() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update task_assignments ta set status = 'overdue' from tasks t
   where t.id = ta.task_id and ta.status in ('assigned','in_progress') and t.deadline is not null and t.deadline < now();
  get diagnostics n = row_count; return n;
end $$;

create or replace function start_task(p_assignment uuid) returns void
language sql security definer set search_path = public as $$
  update task_assignments set status = 'in_progress' where id = p_assignment and user_id = auth.uid() and status = 'assigned';
$$;

create or replace function submit_task(p_assignment uuid, p_content text, p_file text) returns void
language plpgsql security definer set search_path = public as $$
declare a task_assignments; t tasks;
begin
  if not is_approved() then raise exception 'Not authorized' using errcode = '42501'; end if;
  select * into a from task_assignments where id = p_assignment and user_id = auth.uid();
  if not found then raise exception 'This task is not assigned to you'; end if;
  select * into t from tasks where id = a.task_id;
  if a.status in ('accepted','under_review') then raise exception 'This submission is locked (status: %)', a.status; end if;
  if t.deadline is not null and t.deadline < now() and a.status <> 'revision_required' then raise exception 'The deadline has passed'; end if;
  if coalesce(trim(p_content),'') = '' and p_file is null then raise exception 'Provide text or a file'; end if;
  if p_file is not null and p_file not like auth.uid()::text || '/%' then raise exception 'Invalid file path'; end if;
  insert into task_submissions(assignment_id, content, file_path) values (p_assignment, nullif(trim(p_content),''), p_file);
  update task_assignments set status = 'submitted' where id = p_assignment;
  if t.created_by is not null then
    insert into notifications(user_id, type, title, body, link, dedupe_key)
    values (t.created_by, 'task_submission', 'New submission', t.title, '/tasks/manage.html',
            'sub:' || p_assignment || ':' || extract(epoch from clock_timestamp())::bigint) on conflict do nothing;
  end if;
end $$;

-- p_decision: 'review' | 'accept' (needs score 1-10) | 'revise' (needs feedback)
create or replace function review_submission(p_assignment uuid, p_decision text, p_score smallint, p_feedback text) returns void
language plpgsql security definer set search_path = public as $$
declare a task_assignments; v_title text; v_name text;
begin
  if not has_permission('tasks.review') then raise exception 'Not authorized' using errcode = '42501'; end if;
  select * into a from task_assignments where id = p_assignment;
  if not found then raise exception 'Assignment not found'; end if;
  if a.user_id = auth.uid() then raise exception 'You cannot review your own submission'; end if;
  if not exists (select 1 from task_submissions where assignment_id = p_assignment) then raise exception 'Nothing has been submitted yet'; end if;
  if p_decision = 'accept' then
    if p_score is null or p_score not between 1 and 10 then raise exception 'A score from 1 to 10 is required'; end if;
    update task_assignments set status = 'accepted', score = p_score, feedback = p_feedback, reviewed_by = auth.uid(), reviewed_at = now() where id = p_assignment;
  elsif p_decision = 'revise' then
    if coalesce(trim(p_feedback),'') = '' then raise exception 'Feedback is required when requesting a revision'; end if;
    update task_assignments set status = 'revision_required', score = p_score, feedback = p_feedback, reviewed_by = auth.uid(), reviewed_at = now() where id = p_assignment;
  elsif p_decision = 'review' then
    update task_assignments set status = 'under_review' where id = p_assignment;
  else raise exception 'Invalid decision'; end if;
  select t.title into v_title from tasks t where t.id = a.task_id;
  if p_decision <> 'review' then
    insert into notifications(user_id, type, title, body, link, dedupe_key)
    values (a.user_id, 'task_review', case when p_decision = 'accept' then 'Task accepted: ' else 'Revision requested: ' end || v_title,
            p_feedback, '/tasks/my-tasks.html', 'review:' || p_assignment || ':' || extract(epoch from clock_timestamp())::bigint) on conflict do nothing;
  end if;
  if p_decision = 'accept' then
    select full_name into v_name from profiles where id = a.user_id;
    insert into activity_feed(type, message, actor_id) values ('task_done', v_name || ' completed: ' || v_title, auth.uid());
  end if;
end $$;