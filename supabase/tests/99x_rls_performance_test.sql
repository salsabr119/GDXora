-- RLS performance (0045): every row-independent check in a policy is a once-per-statement sub-select, with the
-- same semantics as before. (a) behaviour per role (owner, accountant, sales, hr, project manager, viewer, a
-- branch-restricted user, a non-member, a forged header, no user, anon, the service role); (b) no bare
-- has_perm / current_org_id / auth.uid / branch_scope left in any policy, and apply_org_policies writes the
-- wrapped form; (c) BEFORE vs AFTER in one run: the policies are put back to their pre-0045 text inside a
-- transaction that is rolled back, and every identity sees the same rows of every RLS table and gets the same
-- outcome for an insert / update / delete on each; (d) timings on the 2,000-invoice company of 99v.
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-000000000bf1', 'perf-owner@perf.test',  '{"full_name":"مالك الأداء"}'),
  ('00000000-0000-0000-0000-000000000bf2', 'perf-acc@perf.test',    '{"full_name":"محاسب الأداء"}'),
  ('00000000-0000-0000-0000-000000000bf3', 'perf-sales@perf.test',  '{"full_name":"مبيعات الأداء"}'),
  ('00000000-0000-0000-0000-000000000bf4', 'perf-hr@perf.test',     '{"full_name":"موارد الأداء"}'),
  ('00000000-0000-0000-0000-000000000bf5', 'perf-pm@perf.test',     '{"full_name":"مدير مشروع الأداء"}'),
  ('00000000-0000-0000-0000-000000000bf6', 'perf-viewer@perf.test', '{"full_name":"اطلاع الأداء"}'),
  ('00000000-0000-0000-0000-000000000bf7', 'perf-branch@perf.test', '{"full_name":"مبيعات فرع الأداء"}'),
  ('00000000-0000-0000-0000-000000000bf8', 'perf-fm@perf.test',     '{"full_name":"مالي الأداء"}'),
  ('00000000-0000-0000-0000-000000000bf9', 'perf-out@perf.test',    '{"full_name":"غريب الأداء"}');

create or replace function t.perf_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-000000000bf' || p)::uuid, (select id from t.v where k = 'perf_org'))
$$;
-- rows of a table the caller sees (-1 when the role may not read it at all)
create or replace function t.perf_n(p_table text) returns bigint language plpgsql as $$
declare n bigint;
begin
  execute format('select count(*) from public.%I', p_table) into n;
  return n;
exception when insufficient_privilege then
  return -1;
end $$;
-- does the statement succeed? (rolled back either way)
create or replace function t.perf_can(p_sql text) returns boolean language plpgsql as $$
begin
  begin
    execute p_sql;
    raise exception using errcode = 'P0999', message = 'perf rollback';
  exception when others then
    return sqlstate = 'P0999';
  end;
end $$;

-- rows a write touches (rolled back); other errors propagate
create or replace function t.perf_rows(p_sql text) returns bigint language plpgsql as $$
declare n bigint;
begin
  begin
    execute p_sql;
    get diagnostics n = row_count;
    raise exception using errcode = 'P0999', message = n::text;
  exception when sqlstate 'P0999' then
    return sqlerrm::bigint;
  end;
end $$;

-- every identity, every RLS table of schema public: the visible rows (count + checksum of their ctids) and,
-- with p_writes, the outcome of «insert … default values», «update … set <first updatable column> = itself»
-- and «delete from …», each rolled back. Called by the superuser; switches role per identity.
create or replace function t.perf_probe(p_ids jsonb, p_writes boolean) returns jsonb language plpgsql as $$
declare i jsonb; r record; res jsonb := '{}'; k text; v text; n bigint; c text; s text; op text;
begin
  for i in select * from jsonb_array_elements(p_ids) loop
    perform set_config('request.jwt.claim.sub', coalesce(i ->> 'user', ''), false);
    perform set_config('request.jwt.claim.role', coalesce(i ->> 'claim', ''), false);
    perform set_config('request.headers', json_build_object('x-org-id', i ->> 'org')::text, false);
    execute format('set role %I', i ->> 'role');
    for r in select c.oid, c.relname from pg_class c join pg_namespace ns on ns.oid = c.relnamespace
              where ns.nspname = 'public' and c.relkind = 'r' and c.relrowsecurity order by c.relname loop
      k := (i ->> 'name') || '|' || r.relname || '|';
      begin
        execute format('select count(*)::text || %L || md5(coalesce(string_agg(ctid::text, %L order by ctid), %L)) from public.%I',
                       ' ', ',', '', r.relname) into v;
      exception when others then v := 'err ' || sqlstate || ' ' || sqlerrm;
      end;
      res := res || jsonb_build_object(k || 'read', v);
      continue when not p_writes;
      select a.attname into c from pg_attribute a
       where a.attrelid = r.oid and a.attnum > 0 and not a.attisdropped and a.attgenerated = '' and a.attidentity <> 'a'
         and has_column_privilege(a.attrelid, a.attnum, 'UPDATE')
       order by a.attnum limit 1;
      foreach op in array array['insert', 'update', 'delete'] loop
        s := case op when 'insert' then format('insert into public.%I default values', r.relname)
                     when 'update' then case when c is not null then format('update public.%1$I set %2$I = %2$I', r.relname, c) end
                     else format('delete from public.%I', r.relname) end;
        continue when s is null;
        begin
          execute s;
          get diagnostics n = row_count;
          raise exception using errcode = 'P0999', message = 'ok ' || n;
        exception when others then
          v := case when sqlstate = 'P0999' then sqlerrm else 'err ' || sqlstate || ' ' || sqlerrm end;
        end;
        res := res || jsonb_build_object(k || op, v);
      end loop;
    end loop;
    reset role;
  end loop;
  perform set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claim.role', '', false),
          set_config('request.headers', '', false);
  return res;
end $$;
-- the keys whose values differ (with both values), for a readable failure
create or replace function t.perf_diff(a jsonb, b jsonb) returns text language sql as $$
  select string_agg(format('%s: %s ≠ %s', coalesce(x.key, y.key), x.value, y.value), '; ' order by coalesce(x.key, y.key))
    from jsonb_each_text(a) x full join jsonb_each_text(b) y on x.key = y.key
   where x.value is distinct from y.value
$$;
create table t.perf_snap (k text primary key, v jsonb);
grant execute on all functions in schema t to authenticated, service_role;
grant usage on schema t to anon;

-- ── 1. a company with one member per role ───────────────────────────────
set role authenticated;
select t.act('00000000-0000-0000-0000-000000000bf1', null);
insert into t.v select 'perf_org', create_organization('شركة قياس الأداء', 'Perf Measure Co');
select t.perf_as('1');
select add_member('perf-acc@perf.test', 'accountant');
select add_member('perf-sales@perf.test', 'sales');
select add_member('perf-hr@perf.test', 'hr');
select add_member('perf-pm@perf.test', 'project_manager');
select add_member('perf-viewer@perf.test', 'viewer');
select add_member('perf-branch@perf.test', 'sales');
select add_member('perf-fm@perf.test', 'finance_manager');
select id as hq from branches where is_default \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('PFB', 'فرع الأداء ب', 'Perf branch B', 'PFB') returning id as pb \gset
insert into t.v (k, id) values ('perf_hq', :'hq'), ('perf_bb', :'pb');
select set_member_branches('00000000-0000-0000-0000-000000000bf7', array[:'pb']::uuid[]);

insert into customers (name_ar) values ('عميل الأداء') returning id as cus \gset
insert into vendors (name_ar) values ('مورد الأداء') returning id as ven \gset
insert into projects (name_ar, branch_id, customer_id, contract_value, status) values ('مشروع الأداء الرئيسي', :'hq', :'cus', 1000, 'active');
insert into projects (name_ar, branch_id, customer_id, contract_value, status) values ('مشروع الأداء ب', :'pb', :'cus', 2000, 'active');
select t.bsc_sale(:'hq', :'cus', 1000);
select t.bsc_sale(:'pb', :'cus', 500);
insert into invoices (invoice_kind, branch_id, customer_id) values ('simplified', :'pb', :'cus');
select t.bsc_purchase(:'hq', :'ven', 300);
select save_employees(jsonb_build_array(jsonb_build_object('first_name_ar', 'موظف', 'last_name_ar', 'الأداء', 'nationality', 'SA',
       'hire_date', '2024-01-01', 'basic_salary', 5000, 'branch_id', :'hq')));
reset role;

-- ── (a) behaviour per role ──────────────────────────────────────────────
set role authenticated;
select t.perf_as('1');   -- owner: everything
select t.ok(t.perf_n('invoices') = 3 and t.perf_n('bills') = 1 and t.perf_n('employees') = 1 and t.perf_n('employee_pay') = 1
            and t.perf_n('projects') = 2 and t.perf_n('journal_entries') = 3 and t.perf_n('org_members') = 8, 'owner sees every record');
select t.ok(t.perf_can('update organizations set name_en = name_en') and t.perf_can($$insert into customers (name_ar) values ('عميل مؤقت')$$),
            'owner writes settings and master data');
select t.perf_as('2');   -- accountant: ledger, sales, finance; no HR
select t.ok(t.perf_n('invoices') = 3 and t.perf_n('bills') = 1 and t.perf_n('journal_entries') = 3 and t.perf_n('employees') = 0
            and t.perf_n('employee_pay') = 0 and t.perf_n('projects') = 0, 'accountant: ledger, invoices and bills, no employees / projects');
select t.ok(t.perf_can($$insert into accounts (code, name_ar, type) values ('9901', 'حساب الأداء', 'expense')$$)
            and not t.perf_can($$insert into departments (name_ar) values ('قسم')$$), 'accountant writes accounts, not departments');
select t.perf_as('3');   -- sales
select t.ok(t.perf_n('invoices') = 3 and t.perf_n('customers') = 1 and t.perf_n('bills') = 0 and t.perf_n('journal_entries') = 0
            and t.perf_n('employees') = 0, 'sales: invoices and customers only');
select t.ok(t.perf_can($$insert into customers (name_ar) values ('عميل مبيعات')$$)
            and not t.perf_can($$insert into vendors (name_ar) values ('مورد مبيعات')$$), 'sales writes customers, not vendors');
select t.ok(t.perf_rows('update organizations set name_en = name_en') = 0, 'sales cannot update the company');
select t.perf_as('4');   -- hr
select t.ok(t.perf_n('employees') = 1 and t.perf_n('employee_pay') = 1 and t.perf_n('invoices') = 0 and t.perf_n('journal_entries') = 0
            and t.perf_n('customers') = 0, 'hr: employees and salaries, no sales or ledger');
select t.ok(t.perf_can($$insert into departments (name_ar) values ('قسم الأداء')$$)
            and not t.perf_can($$insert into customers (name_ar) values ('عميل')$$), 'hr writes departments, not customers');
select t.perf_as('5');   -- project manager
select t.ok(t.perf_n('projects') = 2 and t.perf_n('invoices') = 0 and t.perf_n('employees') = 0 and t.perf_n('journal_entries') = 0,
            'project manager: projects only');
select t.ok(t.perf_can($$insert into projects (name_ar, contract_value) values ('مشروع مدير', 1)$$)
            and not t.perf_can($$insert into invoices (invoice_kind) values ('simplified')$$), 'project manager writes projects, not invoices');
select t.perf_as('6');   -- viewer: reads, never writes
select t.ok(t.perf_n('invoices') = 3 and t.perf_n('bills') = 1 and t.perf_n('employees') = 1 and t.perf_n('employee_pay') = 1
            and t.perf_n('projects') = 2 and t.perf_n('journal_entries') = 3 and t.perf_n('audit_log') > 0, 'viewer reads every module (salaries through payroll.view)');
select t.ok(not t.perf_can($$insert into customers (name_ar) values ('عميل')$$)
            and t.perf_rows('update customers set name_ar = name_ar') = 0
            and t.perf_rows('delete from customers') = 0, 'viewer cannot write');
select t.perf_as('7');   -- sales restricted to branch B
select t.ok(t.perf_n('invoices') = 2 and t.perf_n('invoice_lines') = 1 and t.perf_n('customers') = 1, 'branch-restricted: the invoices of branch B only');
select t.ok(t.perf_can(format($$insert into invoices (invoice_kind, branch_id) values ('simplified', %L)$$, :'pb'))
            and not t.perf_can(format($$insert into invoices (invoice_kind, branch_id) values ('simplified', %L)$$, :'hq')),
            'branch-restricted: writes in branch B only');
select t.perf_as('8');   -- finance manager
select t.ok(t.perf_n('bills') = 1 and t.perf_n('invoices') = 3 and t.perf_n('projects') = 0 and t.perf_n('departments') = 0
            and t.perf_n('employees') = 1 and t.perf_n('payroll_settings') = 1,
            'finance manager: finance, sales, payroll (employees through payroll.view), no projects / departments');
select t.perf_as('9');   -- signed in, not a member
select t.ok(current_org_id() is null and t.perf_n('invoices') = 0 and t.perf_n('customers') = 0 and t.perf_n('organizations') = 0
            and t.perf_n('org_members') = 0, 'a non-member sees nothing');
select t.ok(not t.perf_can($$insert into customers (name_ar) values ('عميل')$$), 'a non-member cannot write');
select t.act('00000000-0000-0000-0000-000000000bf3', (select id from t.v where k = 'bsc_org'));   -- a member forging another company
select t.ok(t.perf_n('invoices') = 0 and t.perf_n('customers') = 0 and t.perf_n('org_members') = 1 and t.perf_n('organizations') = 1,
            'forged company header: own membership and company only');
select t.act(null, (select id from t.v where k = 'perf_org'));   -- no user
select t.ok(t.perf_n('invoices') = 0 and t.perf_n('org_members') = 0, 'no signed-in user → nothing');
reset role;
select t.perf_as('1');
set role anon;
select t.ok(t.perf_n('invoices') <= 0 and t.perf_n('customers') <= 0 and t.perf_n('employees') <= 0, 'anon reads nothing');
reset role;
set role service_role;   -- the API server
select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claim.role', 'service_role', false),
       set_config('request.headers', json_build_object('x-org-id', (select id from t.v where k = 'perf_org'))::text, false);
select t.ok(current_org_id() = (select id from t.v where k = 'perf_org') and has_perm('sales.view')
            and (select count(*) from invoices where org_id = current_org_id()) = 3, 'service role: trusted company context');
reset role;
select set_config('request.jwt.claim.role', '', false);

-- ── (b) no bare row-independent call is left in a policy ────────────────
select t.ok(not exists (select 1 from pg_policies where schemaname = 'public'
                         and coalesce(qual, '') || ' ' || coalesce(with_check, '')
                             ~ '(?<!SELECT )(?<![A-Za-z0-9_.])(has_perm\(''|current_org_id\(\)|auth\.uid\(\)|branch_scope\(\)|current_default_branch\(\)|request_role\(\))'),
            'every has_perm(literal) / current_org_id() / auth.uid() / branch_scope() in a policy is a sub-select');
-- what stays per row takes a column of the row
select t.ok((select array_agg(policyname order by policyname) from pg_policies where schemaname = 'public'
              and coalesce(qual, '') || ' ' || coalesce(with_check, '') ~ '(?<!SELECT )has_perm\((?!'')')
            = array['approval_events_read', 'approval_requests_read', 'approval_steps_read']::name[],
            'only has_perm(<doc type of the row>) stays per row');
select t.ok((select count(*) from pg_policies where schemaname = 'public' and qual ~ 'SELECT has_perm\(''sales.view''::text\) AS has_perm') >= 7,
            'the sales read policies use the once-per-statement check');
create table public.perf_probe_tbl (id uuid primary key default gen_random_uuid(), org_id uuid not null references organizations(id));
select apply_org_policies('perf_probe_tbl', 'sales.view', 'sales.manage');
select t.ok((select count(*) = 4 and bool_and(coalesce(qual, with_check) ~ '^\(\(org_id = \( SELECT current_org_id\(\) AS current_org_id\)\) AND \( SELECT has_perm\(''sales\.(view|manage)''::text\) AS has_perm\)\)$')
               from pg_policies where tablename = 'perf_probe_tbl'), 'apply_org_policies writes the wrapped checks for new tables');
drop table public.perf_probe_tbl;

-- ── (c) BEFORE vs AFTER: the same rows and the same write outcomes ──────
insert into t.v (k, txt) values ('perf_ids', jsonb_build_array(
  jsonb_build_object('name', 'owner',      'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-000000000bf1', 'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'accountant', 'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-000000000bf2', 'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'sales',      'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-000000000bf3', 'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'hr',         'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-000000000bf4', 'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'pm',         'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-000000000bf5', 'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'viewer',     'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-000000000bf6', 'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'restricted', 'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-000000000bf7', 'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'finance',    'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-000000000bf8', 'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'nonmember',  'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-000000000bf9', 'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'forged',     'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-000000000bf3', 'org', (select id from t.v where k = 'bsc_org')),
  jsonb_build_object('name', 'nouser',     'role', 'authenticated', 'claim', 'authenticated', 'user', '',                                     'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'svcclaim',   'role', 'authenticated', 'claim', 'service_role',  'user', '',                                     'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'anon',       'role', 'anon',          'claim', 'anon',          'user', '',                                     'org', (select id from t.v where k = 'perf_org')),
  jsonb_build_object('name', 'service',    'role', 'service_role',  'claim', 'service_role',  'user', '',                                     'org', (select id from t.v where k = 'perf_org'))
)::text), ('perf_ids_big', jsonb_build_array(   -- the 2,000-invoice company of 99v: reads only
  jsonb_build_object('name', 'big_owner',      'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-0000000009d1', 'org', (select id from t.v where k = 'bsc_org')),
  jsonb_build_object('name', 'big_restricted', 'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-0000000009d2', 'org', (select id from t.v where k = 'bsc_org')),
  jsonb_build_object('name', 'big_admin',      'role', 'authenticated', 'claim', 'authenticated', 'user', '00000000-0000-0000-0000-0000000009d4', 'org', (select id from t.v where k = 'bsc_org'))
)::text);
insert into t.perf_snap values ('after',     t.perf_probe((select txt::jsonb from t.v where k = 'perf_ids'), true)),
                               ('after_big', t.perf_probe((select txt::jsonb from t.v where k = 'perf_ids_big'), false));
select t.ok((select (select count(*) from jsonb_object_keys(v)) > 14 * 70 * 3 and v::text ~ '"ok [1-9]' and v::text ~ 'row-level security'
               from t.perf_snap where k = 'after'), 'the probe covers every table and sees both successes and refusals');

-- 2,000 invoices in the 99v company: the whole list as its owner with the 0045 policies
set role authenticated;
select t.bsc_as('d1');
select t.bsc_ms('select id from invoices') as after_own_ms \gset
reset role;

begin;
-- the policies exactly as before 0045: 0045 wrapped only has_perm(literal) and auth.uid() (current_org_id,
-- branch_scope and current_default_branch were already sub-selects), so unwrapping those two restores them
do $$
declare r record; q text; c text; s text; n int := 0;
begin
  for r in select * from pg_policies where schemaname = 'public' loop
    q := regexp_replace(regexp_replace(r.qual, '\( SELECT (has_perm\(''[a-z0-9_.]+''::text\)) AS has_perm\)', '\1', 'g'),
                        '\( SELECT (auth\.uid\(\)) AS uid\)', '\1', 'g');
    c := regexp_replace(regexp_replace(r.with_check, '\( SELECT (has_perm\(''[a-z0-9_.]+''::text\)) AS has_perm\)', '\1', 'g'),
                        '\( SELECT (auth\.uid\(\)) AS uid\)', '\1', 'g');
    continue when q is not distinct from r.qual and c is not distinct from r.with_check;
    s := format('alter policy %I on public.%I', r.policyname, r.tablename);
    if q is not null then s := s || format(' using (%s)', q); end if;
    if c is not null then s := s || format(' with check (%s)', c); end if;
    execute s;
    n := n + 1;
  end loop;
  if n < 200 then raise exception 'expected the 0045 rewrite on 200+ policies, found %', n; end if;
end $$;
select t.ok(exists (select 1 from pg_policies where policyname = 'invoices_read' and qual ~ '(?<!SELECT )has_perm\(''sales.view'''),
            'inside the check the policies are back to the per-row form');
select t.ok(d is null, 'every role: the same visible rows and write outcomes on every table as before 0045 ' || coalesce(left(d, 2000), ''))
  from (select t.perf_diff(t.perf_probe((select txt::jsonb from t.v where k = 'perf_ids'), true), (select v from t.perf_snap where k = 'after')) d) x;
select t.ok(d is null, '2,000-invoice company: the same visible rows as before 0045 (owner, restricted, admin) ' || coalesce(left(d, 2000), ''))
  from (select t.perf_diff(t.perf_probe((select txt::jsonb from t.v where k = 'perf_ids_big'), false), (select v from t.perf_snap where k = 'after_big')) d) x;
set role authenticated;
select t.bsc_as('d1');
select t.bsc_ms('select id from invoices') as before_own_ms \gset
reset role;
rollback;
select t.ok(not exists (select 1 from pg_policies where schemaname = 'public' and qual ~ '(?<!SELECT )has_perm\(''sales.view'''),
            'the 0045 policies are back after the check');

-- ── (d) timings: the 2,000-invoice list as owner and as a branch-restricted user ─
set role authenticated;
select t.bsc_as('d1');
select t.bsc_ms('select id, number, branch_id, total from invoices order by created_at desc limit 50') as own_ms \gset
select t.bsc_ms('select id from invoices') as own_all_ms \gset
select t.bsc_ms('select * from trial_balance()') as own_tb_ms \gset
select t.bsc_as('d2');
select t.bsc_ms('select id, number, branch_id, total from invoices order by created_at desc limit 50') as res_ms \gset
select t.bsc_ms('select id from invoices') as res_all_ms \gset
select t.bsc_ms('select * from trial_balance()') as res_tb_ms \gset
reset role;
\echo '  · 2,000+ invoices, whole list as owner: per-row policies (before 0045)' :before_own_ms 'ms → 0045' :after_own_ms 'ms'
\echo '  · 0045 — latest 50: owner' :own_ms 'ms, restricted' :res_ms 'ms; whole list: owner' :own_all_ms 'ms, restricted' :res_all_ms 'ms; trial balance: owner' :own_tb_ms 'ms, restricted' :res_tb_ms 'ms'
select t.ok(:own_ms < 250 and :own_all_ms < 250 and :res_ms < 250 and :res_all_ms < 250, 'listing 2,000 invoices no longer costs a permission check per row');
select t.ok(:after_own_ms * 5 < :before_own_ms, 'the once-per-statement checks are at least 5× faster than the per-row ones');
revoke usage on schema t from anon;
\echo '  ✓ RLS performance: once-per-statement checks in every policy, the same rows and write outcomes for every role before and after (owner, accountant, sales, hr, project manager, viewer, branch-restricted, finance, non-member, forged header, no user, anon, service), new tables wrapped, timings'
