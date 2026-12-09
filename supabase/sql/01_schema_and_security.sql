-- =====================================================================
-- PHASE 1: Schema + Security.  Run ONCE in Supabase > SQL Editor.
-- =====================================================================
create extension if not exists pgcrypto;

-- ---------- Types ----------
create type account_status as enum ('pending','approved','rejected','suspended');
create type content_status as enum ('draft','published','archived');
create type task_status as enum ('assigned','in_progress','submitted','under_review','accepted','revision_required','overdue');
create type attendance_status as enum ('present','absent');

create sequence member_code_seq;

-- ---------- Core identity ----------
create table profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  email text,
  phone text,
  avatar_url text,
  bio text,
  status account_status not null default 'pending',
  member_code text unique not null default ('M-' || lpad(nextval('member_code_seq')::text, 4, '0')),
  public_qr_id text unique not null default encode(gen_random_bytes(16), 'hex'), -- permanent, unguessable
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table roles (
  id serial primary key,
  key text unique not null,
  name text not null,
  description text
);
create table permissions (
  key text primary key,
  description text
);
create table role_permissions (
  role_id int references roles(id) on delete cascade,
  permission_key text references permissions(key) on delete cascade,
  primary key (role_id, permission_key)
);
create table user_roles (
  user_id uuid references profiles(id) on delete cascade,
  role_id int references roles(id) on delete cascade,
  assigned_by uuid references profiles(id),
  assigned_at timestamptz not null default now(),
  primary key (user_id, role_id)
);
-- granted=true adds a permission; granted=false revokes one the role would give
create table user_permissions (
  user_id uuid references profiles(id) on delete cascade,
  permission_key text references permissions(key) on delete cascade,
  granted boolean not null default true,
  granted_by uuid references profiles(id),
  created_at timestamptz not null default now(),
  primary key (user_id, permission_key)
);
create table registration_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique not null references profiles(id) on delete cascade,
  status account_status not null default 'pending',
  reviewed_by uuid references profiles(id),
  reviewed_at timestamptz,
  reject_reason text,
  email_sent_at timestamptz,
  created_at timestamptz not null default now()
);

-- ---------- Settings ----------
create table organization_settings (
  key text primary key,
  value jsonb not null,
  is_public boolean not null default false,
  updated_by uuid references profiles(id),
  updated_at timestamptz not null default now()
);

-- ---------- Content ----------
create table announcements (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  body text not null,
  image_url text,
  attachments jsonb not null default '[]',
  status content_status not null default 'draft',
  audience text not null default 'all' check (audience in ('all','selected')),
  created_by uuid references profiles(id),
  published_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table announcement_recipients (
  announcement_id uuid references announcements(id) on delete cascade,
  user_id uuid references profiles(id) on delete cascade,
  primary key (announcement_id, user_id)
);
create table blog_posts (
  id uuid primary key default gen_random_uuid(),
  slug text unique not null,
  title text not null,
  cover_image_url text,
  content text not null default '',
  author_id uuid references profiles(id),
  author_name text,
  status content_status not null default 'draft',
  published_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles(id) on delete cascade,
  type text not null,
  title text not null,
  body text,
  link text,
  dedupe_key text,
  read_at timestamptz,
  created_at timestamptz not null default now(),
  unique (user_id, dedupe_key)            -- prevents duplicate notifications per event
);
create table activity_feed (
  id bigserial primary key,
  type text not null,
  message text not null,
  actor_id uuid references profiles(id),
  created_at timestamptz not null default now()
);

-- ---------- Attendance ----------
create table attendance_sessions (
  id uuid primary key default gen_random_uuid(),
  activity_date date unique not null,
  title text,
  created_by uuid references profiles(id),
  created_at timestamptz not null default now()
);
create table attendance_records (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references attendance_sessions(id) on delete cascade,
  user_id uuid not null references profiles(id) on delete cascade,
  status attendance_status not null,
  notes text,
  recorded_by uuid references profiles(id),
  recorded_at timestamptz not null default now(),
  unique (session_id, user_id)            -- no duplicate record per member per activity
);

-- ---------- Finance (append-only ledger) ----------
create table financial_transactions (
  id uuid primary key default gen_random_uuid(),
  reference text unique not null default ('TXN-' || to_char(now(),'YYMMDD') || '-' || upper(encode(gen_random_bytes(3),'hex'))),
  member_id uuid not null references profiles(id),
  activity_date date not null,
  amount_bdt numeric(12,2) not null,
  kind text not null default 'payment' check (kind in ('payment','correction')),
  corrects_id uuid unique references financial_transactions(id),  -- one reversal per original
  notes text,
  created_by uuid not null references profiles(id),
  created_at timestamptz not null default now(),
  check ((kind='payment' and amount_bdt > 0 and corrects_id is null)
      or (kind='correction' and amount_bdt <> 0 and corrects_id is not null))
);

-- ---------- Tasks ----------
create table tasks (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  description text,
  attachments jsonb not null default '[]',
  deadline timestamptz,
  created_by uuid references profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table task_assignments (
  id uuid primary key default gen_random_uuid(),
  task_id uuid not null references tasks(id) on delete cascade,
  user_id uuid not null references profiles(id) on delete cascade,
  status task_status not null default 'assigned',
  score smallint check (score between 1 and 10),
  feedback text,
  reviewed_by uuid references profiles(id),
  reviewed_at timestamptz,
  unique (task_id, user_id)
);
create table task_submissions (
  id uuid primary key default gen_random_uuid(),
  assignment_id uuid not null references task_assignments(id) on delete cascade,
  content text,
  file_path text,
  submitted_at timestamptz not null default now()
);

-- ---------- QR login + audit ----------
create table qr_tokens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles(id) on delete cascade,
  token_hash text unique not null,        -- only a hash is stored
  status text not null default 'pending' check (status in ('pending','approved','used','expired','revoked')),
  approved_by uuid references profiles(id),
  expires_at timestamptz not null,
  used_at timestamptz,
  created_at timestamptz not null default now()
);
create table audit_logs (
  id bigserial primary key,
  actor_id uuid,
  action text not null,
  entity text,
  entity_id text,
  details jsonb,
  created_at timestamptz not null default now()
);

-- ---------- Indexes ----------
create index on user_roles(user_id);
create index on user_permissions(user_id);
create index on notifications(user_id, read_at);
create index on attendance_records(user_id);
create index on attendance_records(session_id);
create index on financial_transactions(member_id);
create index on financial_transactions(activity_date);
create index on task_assignments(user_id);
create index on task_submissions(assignment_id);
create index on qr_tokens(user_id);
create index on audit_logs(created_at desc);
create index on blog_posts(status, published_at desc);
create index on announcements(status, published_at desc);

-- =====================================================================
-- HELPER FUNCTIONS (the single source of truth for authorization)
-- =====================================================================
create function is_approved() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and status = 'approved');
$$;

create function is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select is_approved() and exists (
    select 1 from user_roles ur join roles r on r.id = ur.role_id
    where ur.user_id = auth.uid() and r.key = 'admin');
$$;

create function has_permission(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select is_approved() and (
    is_admin()
    or exists (select 1 from user_permissions up
               where up.user_id = auth.uid() and up.permission_key = p and up.granted)
    or (exists (select 1 from user_roles ur join role_permissions rp on rp.role_id = ur.role_id
                where ur.user_id = auth.uid() and rp.permission_key = p)
        and not exists (select 1 from user_permissions up
                where up.user_id = auth.uid() and up.permission_key = p and not up.granted))
  );
$$;

create function log_audit(p_action text, p_entity text, p_entity_id text, p_details jsonb default '{}')
returns void language sql security definer set search_path = public as $$
  insert into audit_logs(actor_id, action, entity, entity_id, details)
  values (auth.uid(), p_action, p_entity, p_entity_id, p_details);
$$;
revoke execute on function log_audit(text,text,text,jsonb) from public, anon, authenticated;

-- ---------- Generic triggers ----------
create function touch_updated_at() returns trigger language plpgsql as $$
begin new.updated_at = now(); return new; end $$;
create trigger t_profiles_upd before update on profiles for each row execute function touch_updated_at();
create trigger t_ann_upd before update on announcements for each row execute function touch_updated_at();
create trigger t_blog_upd before update on blog_posts for each row execute function touch_updated_at();
create trigger t_tasks_upd before update on tasks for each row execute function touch_updated_at();

create function block_mutation() returns trigger language plpgsql as $$
begin raise exception '% is append-only; use a correction entry instead', tg_table_name; end $$;
create trigger t_audit_immutable before update or delete on audit_logs
  for each row execute function block_mutation();
create trigger t_fin_immutable before update or delete on financial_transactions
  for each row execute function block_mutation();

create function audit_trigger() returns trigger language plpgsql security definer set search_path = public as $$
declare r jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
begin
  insert into audit_logs(actor_id, action, entity, entity_id, details)
  values (auth.uid(), tg_op || ' ' || tg_table_name, tg_table_name, r->>'id',
    jsonb_build_object('new', case when tg_op <> 'DELETE' then to_jsonb(new) end,
                       'old', case when tg_op <> 'INSERT' then to_jsonb(old) end));
  return null;
end $$;
create trigger a_user_roles after insert or delete on user_roles for each row execute function audit_trigger();
create trigger a_user_perms after insert or update or delete on user_permissions for each row execute function audit_trigger();
create trigger a_attendance after insert or update or delete on attendance_records for each row execute function audit_trigger();
create trigger a_finance after insert on financial_transactions for each row execute function audit_trigger();
create trigger a_scores after update of score, feedback, status on task_assignments for each row execute function audit_trigger();

-- Blog: fill author name + published_at automatically
create function blog_defaults() returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.author_id := coalesce(new.author_id, auth.uid());
  if new.author_name is null then
    select full_name into new.author_name from profiles where id = new.author_id;
  end if;
  if new.status = 'published' and new.published_at is null then new.published_at := now(); end if;
  return new;
end $$;
create trigger t_blog_defaults before insert or update on blog_posts for each row execute function blog_defaults();

-- Announcement publish -> activity feed (notifications are sent in Phase 6)
create function announcement_published() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'published' and (tg_op = 'INSERT' or old.status <> 'published') then
    new.published_at := coalesce(new.published_at, now());
    insert into activity_feed(type, message, actor_id) values ('announcement', 'New announcement: ' || new.title, new.created_by);
  end if;
  return new;
end $$;
create trigger t_ann_pub before insert or update on announcements for each row execute function announcement_published();

-- ---------- Protect sensitive profile columns ----------
create function guard_profile() returns trigger language plpgsql as $$
begin
  if auth.uid() is not null and coalesce(current_setting('app.bypass_guard', true), '') <> '1' then
    if new.status <> old.status or new.public_qr_id <> old.public_qr_id
       or new.member_code <> old.member_code or new.id <> old.id then
      raise exception 'You cannot change status, member code or QR identity directly' using errcode = '42501';
    end if;
  end if;
  return new;
end $$;
create trigger t_guard_profile before update on profiles for each row execute function guard_profile();

-- ---------- New signup -> pending profile + request ----------
create function handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into profiles(id, full_name, email)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name', ''), new.email);
  insert into registration_requests(user_id) values (new.id);
  -- notify every admin (dedupe prevents repeats)
  insert into notifications(user_id, type, title, body, link, dedupe_key)
  select ur.user_id, 'registration', 'New registration pending',
         coalesce(new.raw_user_meta_data->>'full_name', new.email) || ' is awaiting approval.',
         '/admin/registrations.html', 'reg:' || new.id
  from user_roles ur join roles r on r.id = ur.role_id and r.key = 'admin'
  on conflict do nothing;
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

-- =====================================================================
-- SERVER-SIDE ACTIONS (call from JS with supabase.rpc(...))
-- =====================================================================
create function review_registration(p_user uuid, p_approve boolean, p_reason text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not has_permission('users.approve') then raise exception 'Not authorized' using errcode = '42501'; end if;
  perform set_config('app.bypass_guard', '1', true);
  update profiles set status = case when p_approve then 'approved'::account_status else 'rejected'::account_status end
   where id = p_user and status = 'pending';
  if not found then raise exception 'No pending registration for this user'; end if;
  update registration_requests
     set status = case when p_approve then 'approved'::account_status else 'rejected'::account_status end,
         reviewed_by = auth.uid(), reviewed_at = now(), reject_reason = p_reason
   where user_id = p_user;
  if p_approve then
    insert into user_roles(user_id, role_id, assigned_by)
    select p_user, id, auth.uid() from roles where key = 'member' on conflict do nothing;
    insert into activity_feed(type, message, actor_id)
    select 'member_approved', 'Welcome new member ' || full_name, auth.uid() from profiles where id = p_user;
  end if;
  insert into notifications(user_id, type, title, body, dedupe_key)
  values (p_user, 'registration_review',
          case when p_approve then 'Registration approved' else 'Registration rejected' end,
          case when p_approve then 'You can now access your dashboard.' else coalesce(p_reason, 'Your registration was not approved.') end,
          'review:' || p_user) on conflict do nothing;
  perform log_audit(case when p_approve then 'registration.approved' else 'registration.rejected' end,
                    'profiles', p_user::text, jsonb_build_object('reason', p_reason));
end $$;

create function set_account_status(p_user uuid, p_status account_status)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not has_permission('users.suspend') then raise exception 'Not authorized' using errcode = '42501'; end if;
  if p_status not in ('approved','suspended') then raise exception 'Only approved/suspended allowed here'; end if;
  if p_user = auth.uid() then raise exception 'You cannot change your own status'; end if;
  perform set_config('app.bypass_guard', '1', true);
  update profiles set status = p_status where id = p_user;
  perform log_audit('account.' || p_status, 'profiles', p_user::text);
end $$;

-- Create attendance sessions from the admin-configured schedule (ISO weekday 1=Mon..7=Sun)
create function generate_attendance_sessions(p_from date, p_to date)
returns int language plpgsql security definer set search_path = public as $$
declare days int[]; n int;
begin
  if not has_permission('attendance.manage') then raise exception 'Not authorized' using errcode = '42501'; end if;
  if p_to - p_from > 366 then raise exception 'Range too large'; end if;
  select array(select jsonb_array_elements_text(value)::int) into days from organization_settings where key = 'activity_days';
  insert into attendance_sessions(activity_date, created_by)
  select d::date, auth.uid() from generate_series(p_from, p_to, interval '1 day') d
  where extract(isodow from d)::int = any(days) on conflict (activity_date) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- Correct a payment: adds a reversing entry (original is never changed)
create function correct_transaction(p_id uuid, p_notes text)
returns void language plpgsql security definer set search_path = public as $$
declare t financial_transactions;
begin
  if not has_permission('finance.manage') then raise exception 'Not authorized' using errcode = '42501'; end if;
  select * into t from financial_transactions where id = p_id and kind = 'payment';
  if not found then raise exception 'Original payment not found'; end if;
  insert into financial_transactions(member_id, activity_date, amount_bdt, kind, corrects_id, notes, created_by)
  values (t.member_id, t.activity_date, -t.amount_bdt, 'correction', t.id, p_notes, auth.uid());
end $$;

-- Read-only transparency feed: no names/emails, scope controlled by setting 'finance_visibility'
create function get_financial_transparency()
returns table(activity_date date, member_code text, amount_bdt numeric, reference text, kind text, created_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare vis text;
begin
  if not is_approved() then raise exception 'Not authorized' using errcode = '42501'; end if;
  select value #>> '{}' into vis from organization_settings where key = 'finance_visibility';
  if has_permission('finance.manage') or has_permission('finance.view_all') or vis = 'members_full' then
    return query select f.activity_date, p.member_code, f.amount_bdt, f.reference, f.kind, f.created_at
      from financial_transactions f join profiles p on p.id = f.member_id order by f.created_at desc;
  elsif vis = 'members_own' then
    return query select f.activity_date, p.member_code, f.amount_bdt, f.reference, f.kind, f.created_at
      from financial_transactions f join profiles p on p.id = f.member_id
      where f.member_id = auth.uid() order by f.created_at desc;
  end if;
end $$;

-- Public QR verification: ONLY safe fields, always current, works for anon
create function get_public_profile(p_qr_id text)
returns table(full_name text, member_code text, avatar_url text, is_active boolean, roles text[], member_since date)
language sql stable security definer set search_path = public as $$
  select p.full_name, p.member_code, p.avatar_url, (p.status = 'approved'),
         coalesce((select array_agg(r.name order by r.name) from user_roles ur join roles r on r.id = ur.role_id
                   where ur.user_id = p.id and p.status = 'approved'), '{}'),
         p.created_at::date
  from profiles p where p.public_qr_id = p_qr_id and p.status in ('approved','suspended');
$$;
grant execute on function get_public_profile(text) to anon, authenticated;

-- =====================================================================
-- ROW LEVEL SECURITY
-- =====================================================================
alter table profiles enable row level security;
alter table roles enable row level security;
alter table permissions enable row level security;
alter table role_permissions enable row level security;
alter table user_roles enable row level security;
alter table user_permissions enable row level security;
alter table registration_requests enable row level security;
alter table organization_settings enable row level security;
alter table announcements enable row level security;
alter table announcement_recipients enable row level security;
alter table blog_posts enable row level security;
alter table notifications enable row level security;
alter table activity_feed enable row level security;
alter table attendance_sessions enable row level security;
alter table attendance_records enable row level security;
alter table financial_transactions enable row level security;
alter table tasks enable row level security;
alter table task_assignments enable row level security;
alter table task_submissions enable row level security;
alter table qr_tokens enable row level security;
alter table audit_logs enable row level security;

-- profiles: everyone sees own row (even pending, so the app can show status)
create policy profiles_select on profiles for select to authenticated
  using (id = auth.uid() or has_permission('users.view'));
create policy profiles_update_own on profiles for update to authenticated
  using (id = auth.uid() and status in ('approved','pending')) with check (id = auth.uid());
create policy profiles_update_admin on profiles for update to authenticated
  using (has_permission('users.edit')) with check (has_permission('users.edit'));

-- roles/permissions: readable by approved members; changed only by admins
create policy roles_read on roles for select to authenticated using (is_approved());
create policy perms_read on permissions for select to authenticated using (is_approved());
create policy rp_read on role_permissions for select to authenticated using (is_approved());
create policy roles_admin on roles for all to authenticated using (is_admin()) with check (is_admin());
create policy rp_admin on role_permissions for all to authenticated using (is_admin()) with check (is_admin());
create policy perms_admin on permissions for all to authenticated using (is_admin()) with check (is_admin());

-- user_roles / user_permissions: users may read their own; only admins write; nobody edits themselves
create policy ur_select on user_roles for select to authenticated
  using (user_id = auth.uid() or has_permission('users.view'));
create policy ur_write on user_roles for all to authenticated
  using (is_admin() and user_id <> auth.uid()) with check (is_admin() and user_id <> auth.uid());
create policy up_select on user_permissions for select to authenticated
  using (user_id = auth.uid() or has_permission('users.view'));
create policy up_write on user_permissions for all to authenticated
  using (is_admin() and user_id <> auth.uid()) with check (is_admin() and user_id <> auth.uid());

-- registration requests: admin/approver only (applicant sees own)
create policy rr_select on registration_requests for select to authenticated
  using (user_id = auth.uid() or has_permission('users.approve'));

-- settings
create policy settings_read on organization_settings for select to anon, authenticated
  using (is_public or is_approved());
create policy settings_write on organization_settings for all to authenticated
  using (has_permission('settings.manage')) with check (has_permission('settings.manage'));

-- announcements
create policy ann_read on announcements for select to authenticated using (
  has_permission('announcements.manage')
  or (is_approved() and status = 'published' and (audience = 'all'
      or exists (select 1 from announcement_recipients ar where ar.announcement_id = id and ar.user_id = auth.uid()))));
create policy ann_write on announcements for all to authenticated
  using (has_permission('announcements.manage')) with check (has_permission('announcements.manage'));
create policy annr_read on announcement_recipients for select to authenticated
  using (user_id = auth.uid() or has_permission('announcements.manage'));
create policy annr_write on announcement_recipients for all to authenticated
  using (has_permission('announcements.manage')) with check (has_permission('announcements.manage'));

-- blog: public can read published; blog managers do everything
create policy blog_public on blog_posts for select to anon, authenticated using (status = 'published');
create policy blog_manage on blog_posts for all to authenticated
  using (has_permission('blog.manage')) with check (has_permission('blog.manage'));

-- notifications: own only; can only change read_at (column grant below)
create policy notif_select on notifications for select to authenticated using (user_id = auth.uid() and is_approved());
create policy notif_update on notifications for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
revoke update on notifications from authenticated;
grant update (read_at) on notifications to authenticated;

-- activity feed
create policy feed_read on activity_feed for select to authenticated using (is_approved());

-- attendance
create policy sess_read on attendance_sessions for select to authenticated using (is_approved());
create policy sess_write on attendance_sessions for all to authenticated
  using (has_permission('attendance.manage')) with check (has_permission('attendance.manage'));
create policy att_read on attendance_records for select to authenticated
  using (is_approved() and (user_id = auth.uid() or has_permission('attendance.manage') or has_permission('attendance.view_all')));
create policy att_write on attendance_records for all to authenticated
  using (has_permission('attendance.manage'))
  with check (has_permission('attendance.manage') and recorded_by = auth.uid());

-- financial: insert only (cashier/admin); reads go through get_financial_transparency() for members
create policy fin_read on financial_transactions for select to authenticated
  using (has_permission('finance.manage') or has_permission('finance.view_all')
         or (is_approved() and member_id = auth.uid()));
create policy fin_insert on financial_transactions for insert to authenticated
  with check (has_permission('finance.manage') and created_by = auth.uid());
-- (no update/delete policies; triggers block them too)

-- tasks (full workflow functions come in Phase 9)
create policy tasks_read on tasks for select to authenticated using (
  has_permission('tasks.manage') or (is_approved() and exists (
    select 1 from task_assignments ta where ta.task_id = id and ta.user_id = auth.uid())));
create policy tasks_write on tasks for all to authenticated
  using (has_permission('tasks.manage')) with check (has_permission('tasks.manage'));
create policy ta_read on task_assignments for select to authenticated
  using (is_approved() and (user_id = auth.uid() or has_permission('tasks.manage') or has_permission('tasks.review')));
create policy ta_write on task_assignments for all to authenticated
  using (has_permission('tasks.manage') or has_permission('tasks.review'))
  with check (has_permission('tasks.manage') or has_permission('tasks.review'));
create policy ts_read on task_submissions for select to authenticated using (
  has_permission('tasks.manage') or has_permission('tasks.review') or exists (
    select 1 from task_assignments ta where ta.id = assignment_id and ta.user_id = auth.uid()));
create policy ts_insert on task_submissions for insert to authenticated with check (
  is_approved() and exists (
    select 1 from task_assignments ta join tasks t on t.id = ta.task_id
    where ta.id = assignment_id and ta.user_id = auth.uid()
      and ta.status in ('assigned','in_progress','revision_required','submitted')
      and (t.deadline is null or t.deadline > now())));

-- qr_tokens: users can only see their own; all writes happen in Edge Functions (service role)
create policy qr_select on qr_tokens for select to authenticated using (user_id = auth.uid());

-- audit logs: readable by audit.view only; nobody can write via the API
create policy audit_read on audit_logs for select to authenticated using (has_permission('audit.view'));

-- =====================================================================
-- SEED DATA
-- =====================================================================
insert into roles(key, name, description) values
  ('admin','Administrator','Full access'),
  ('announcer','Announcer','Publishes announcements'),
  ('cashier','Cashier','Attendance and payments'),
  ('task_provider','Task Provider','Creates and reviews tasks'),
  ('member','Member','Standard approved member');

insert into permissions(key, description) values
  ('users.view','View all users'), ('users.approve','Approve/reject registrations'),
  ('users.edit','Edit user profiles'), ('users.suspend','Suspend/reactivate accounts'),
  ('attendance.manage','Record attendance'), ('attendance.view_all','View all attendance'),
  ('finance.manage','Create/correct transactions'), ('finance.view_all','View all financial records'),
  ('tasks.manage','Create/assign tasks'), ('tasks.review','Score and review submissions'),
  ('announcements.manage','Publish announcements'), ('blog.manage','Manage blog posts'),
  ('settings.manage','Change organization settings'), ('audit.view','View audit log');

insert into role_permissions(role_id, permission_key)
  select r.id, p.key from roles r, permissions p where r.key = 'admin';
insert into role_permissions(role_id, permission_key)
  select r.id, x.k from roles r join (values
    ('announcer','announcements.manage'),
    ('cashier','attendance.manage'), ('cashier','finance.manage'),
    ('task_provider','tasks.manage'), ('task_provider','tasks.review')) as x(role_key, k)
  on x.role_key = r.key;

insert into organization_settings(key, value, is_public) values
  ('org_name', '"My Organization"', true),
  ('org_description', '"Welcome to our organization."', true),
  ('activity_days', '[1,3]', false),               -- ISO weekdays: 1=Mon ... 7=Sun (Mon & Wed)
  ('finance_visibility', '"members_full"', false), -- members_full | members_own | staff_only
  ('currency', '"BDT"', false);