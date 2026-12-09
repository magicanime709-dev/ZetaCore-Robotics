-- PHASE 3: Run once in Supabase > SQL Editor (after 01_schema_and_security.sql).
-- Public bucket for blog cover images. Anyone can VIEW; only blog managers can upload/replace/delete.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('blog-images', 'blog-images', true, 3145728, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

create policy blog_img_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'blog-images' and has_permission('blog.manage'));
create policy blog_img_update on storage.objects for update to authenticated
  using (bucket_id = 'blog-images' and has_permission('blog.manage'));
create policy blog_img_delete on storage.objects for delete to authenticated
  using (bucket_id = 'blog-images' and has_permission('blog.manage'));