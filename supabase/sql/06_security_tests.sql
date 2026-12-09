-- SECURITY TESTS. Run in Supabase > SQL Editor. Read-only: nothing here changes your data.
-- 1) Replace MEMBER_EMAIL below with the email of an APPROVED, NON-ADMIN member.
-- 2) Click Run. The final table must show passed = true for every row.
create temp table t_results(test text, passed boolean);

do $$
declare
  v_member uuid := (select id from profiles where email = 'MEMBER_EMAIL' and status = 'approved');
  v_other uuid;
  c int; failed boolean;
begin
  if v_member is null then raise exception 'Set MEMBER_EMAIL to an approved member email'; end if;
  if exists (select 1 from user_roles ur join roles r on r.id = ur.role_id where ur.user_id = v_member and r.key = 'admin') then
    raise exception 'MEMBER_EMAIL must NOT be an administrator'; end if;
  select id into v_other from profiles where id <> v_member limit 1;
  perform set_config('request.jwt.claims', json_build_object('sub', v_member, 'role', 'authenticated')::text, true);

  -- ===== acting as an ordinary member =====
  execute 'set local role authenticated';
  failed := false; begin perform set_user_roles(v_member, array['admin']); exception when others then failed := true; end;
  execute 'reset role'; insert into t_results values ('member cannot grant themselves admin', failed);

  execute 'set local role authenticated';
  failed := false; begin update profiles set status = 'suspended' where id = v_member; exception when others then failed := true; end;
  execute 'reset role'; insert into t_results values ('member cannot change own account status', failed);

  execute 'set local role authenticated';
  failed := false; begin insert into user_roles(user_id, role_id) select v_member, id from roles where key = 'admin'; exception when others then failed := true; end;
  execute 'reset role'; insert into t_results values ('member cannot insert into user_roles', failed);

  execute 'set local role authenticated';
  failed := false; begin insert into financial_transactions(member_id, activity_date, amount_bdt, created_by) values (v_member, current_date, 100, v_member); exception when others then failed := true; end;
  execute 'reset role'; insert into t_results values ('member cannot create financial records', failed);

  execute 'set local role authenticated';
  failed := false; begin perform review_registration(v_other, true, null); exception when others then failed := true; end;
  execute 'reset role'; insert into t_results values ('member cannot approve registrations', failed);

  execute 'set local role authenticated';
  failed := false; begin update notifications set title = 'x' where user_id = v_member; exception when others then failed := true; end;
  execute 'reset role'; insert into t_results values ('member cannot edit notification content', failed);

  execute 'set local role authenticated';
  begin select count(*) into c from profiles; exception when others then c := -1; end;
  execute 'reset role'; insert into t_results values ('member sees only their own profile', c = 1);

  execute 'set local role authenticated';
  begin select count(*) into c from audit_logs; exception when others then c := 0; end;
  execute 'reset role'; insert into t_results values ('member cannot read audit logs', c = 0);

  execute 'set local role authenticated';
  begin select count(*) into c from qr_tokens where user_id <> v_member; exception when others then c := 0; end;
  execute 'reset role'; insert into t_results values ('member cannot see others QR tokens', c = 0);

  execute 'set local role authenticated';
  begin update task_assignments set score = 10 where user_id = v_member; get diagnostics c = row_count; exception when others then c := 0; end;
  execute 'reset role'; insert into t_results values ('member cannot change own task score', c = 0);

  -- ===== acting as an anonymous visitor =====
  perform set_config('request.jwt.claims', '', true);
  execute 'set local role anon';
  begin select count(*) into c from blog_posts where status = 'draft'; exception when others then c := 0; end;
  execute 'reset role'; insert into t_results values ('visitor cannot read draft blog posts', c = 0);

  execute 'set local role anon';
  begin select count(*) into c from profiles; exception when others then c := 0; end;
  execute 'reset role'; insert into t_results values ('visitor cannot read profiles', c = 0);

  execute 'set local role anon';
  begin select count(*) into c from financial_transactions; exception when others then c := 0; end;
  execute 'reset role'; insert into t_results values ('visitor cannot read finances', c = 0);

  execute 'set local role anon';
  begin select count(*) into c from get_public_profile('00000000000000000000000000000000'); exception when others then c := 0; end;
  execute 'reset role'; insert into t_results values ('invalid public QR id returns nothing', c = 0);

  -- ===== append-only protection (as database owner) =====
  if exists (select 1 from audit_logs) then
    failed := false; begin update audit_logs set action = 'x' where id = (select min(id) from audit_logs); exception when others then failed := true; end;
    insert into t_results values ('audit log rejects edits', failed);
  end if;
  if exists (select 1 from financial_transactions) then
    failed := false; begin update financial_transactions set amount_bdt = 1 where id = (select id from financial_transactions limit 1); exception when others then failed := true; end;
    insert into t_results values ('financial ledger rejects edits', failed);
  end if;
end $$;

insert into t_results select 'RLS enabled on every public table', count(*) = 0 from pg_tables where schemaname = 'public' and not rowsecurity;
select * from t_results order by passed, test;