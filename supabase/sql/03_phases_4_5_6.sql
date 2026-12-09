-- PHASES 4-6. Run once in Supabase > SQL Editor (after 01 and 02).

-- Effective permissions of the logged-in user (used to build the navigation menu)
create or replace function my_permissions() returns text[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(k.key), '{}') from permissions k where has_permission(k.key);
$$;

-- Names-only member list for staff who need to pick people (no emails/phones)
create or replace function list_members() returns table(id uuid, full_name text, member_code text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not (has_permission('announcements.manage') or has_permission('tasks.manage') or has_permission('attendance.manage')
          or has_permission('finance.manage') or has_permission('users.view')) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  return query select p.id, p.full_name, p.member_code from profiles p where p.status = 'approved' order by p.full_name;
end $$;

-- Admin-only role assignment. 'member' is always kept. Admins cannot edit their own roles.
create or replace function set_user_roles(p_user uuid, p_role_keys text[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Only administrators can assign roles' using errcode = '42501'; end if;
  if p_user = auth.uid() then raise exception 'You cannot change your own roles'; end if;
  if not exists (select 1 from profiles where id = p_user and status in ('approved','suspended')) then
    raise exception 'User must be an approved member'; end if;
  delete from user_roles where user_id = p_user
    and role_id not in (select id from roles where key = any(p_role_keys) or key = 'member');
  insert into user_roles(user_id, role_id, assigned_by)
    select p_user, id, auth.uid() from roles where key = any(p_role_keys) or key = 'member'
    on conflict do nothing;
  insert into notifications(user_id, type, title, body, link, dedupe_key)
    values (p_user, 'roles', 'Your roles were updated', 'Check your dashboard for new workspaces.', '/dashboard.html',
            'roles:' || p_user || ':' || extract(epoch from clock_timestamp())::bigint) on conflict do nothing;
end $$;

-- mode: 'default' (remove override) | 'grant' | 'revoke'
create or replace function set_user_permission(p_user uuid, p_key text, p_mode text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Only administrators can change permissions' using errcode = '42501'; end if;
  if p_user = auth.uid() then raise exception 'You cannot change your own permissions'; end if;
  if p_mode = 'default' then
    delete from user_permissions where user_id = p_user and permission_key = p_key;
  elsif p_mode in ('grant','revoke') then
    insert into user_permissions(user_id, permission_key, granted, granted_by)
    values (p_user, p_key, p_mode = 'grant', auth.uid())
    on conflict (user_id, permission_key) do update set granted = excluded.granted, granted_by = excluded.granted_by;
  else raise exception 'Invalid mode'; end if;
end $$;

-- Create/update an announcement, set recipients, and fan out notifications (deduplicated)
create or replace function save_announcement(p_id uuid, p_title text, p_body text, p_image text, p_attachments jsonb,
  p_audience text, p_recipients uuid[], p_status content_status) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid := p_id;
begin
  if not has_permission('announcements.manage') then raise exception 'Not authorized' using errcode = '42501'; end if;
  if p_audience not in ('all','selected') then raise exception 'Invalid audience'; end if;
  if coalesce(trim(p_title),'') = '' or coalesce(trim(p_body),'') = '' then raise exception 'Title and description are required'; end if;
  if v_id is null then
    insert into announcements(title, body, image_url, attachments, audience, status, created_by)
    values (trim(p_title), p_body, p_image, coalesce(p_attachments,'[]'), p_audience, p_status, auth.uid()) returning id into v_id;
  else
    update announcements set title = trim(p_title), body = p_body, image_url = p_image,
      attachments = coalesce(p_attachments,'[]'), audience = p_audience, status = p_status where id = v_id;
    if not found then raise exception 'Announcement not found'; end if;
  end if;
  delete from announcement_recipients where announcement_id = v_id;
  if p_audience = 'selected' and p_recipients is not null then
    insert into announcement_recipients(announcement_id, user_id)
      select v_id, id from profiles where id = any(p_recipients) and status = 'approved';
  end if;
  if p_status = 'published' then
    insert into notifications(user_id, type, title, body, link, dedupe_key)
    select p.id, 'announcement', trim(p_title), left(p_body, 140), '/dashboard.html', 'ann:' || v_id
    from profiles p where p.status = 'approved' and (p_audience = 'all' or exists
      (select 1 from announcement_recipients ar where ar.announcement_id = v_id and ar.user_id = p.id))
    on conflict do nothing;
  end if;
  perform log_audit('announcement.' || p_status, 'announcements', v_id::text);
  return v_id;
end $$;

-- Private bucket for announcement images/attachments (members get short-lived signed links)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('announcement-files', 'announcement-files', false, 10485760,
  array['image/jpeg','image/png','image/webp','application/pdf','text/plain',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'])
on conflict (id) do nothing;
create policy ann_files_read on storage.objects for select to authenticated
  using (bucket_id = 'announcement-files' and is_approved());
create policy ann_files_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'announcement-files' and has_permission('announcements.manage'));
create policy ann_files_delete on storage.objects for delete to authenticated
  using (bucket_id = 'announcement-files' and has_permission('announcements.manage'));

-- More audit coverage
create trigger a_settings after update on organization_settings for each row execute function audit_trigger();
create trigger a_profile_edit after update of full_name, phone, bio on profiles for each row execute function audit_trigger();