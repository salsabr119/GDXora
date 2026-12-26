-- QA 2026-12-26 — permissions before the SaaS launch (0057): per built-in role (accountant, hr, project_manager,
-- sales, viewer, employee, finance_manager) the server refuses purchasing (create, approve, receive, override) and
-- fixed-asset (depreciation run, capitalise, dispose) actions outside the role, the holders pass the permission
-- check, branch isolation holds for receipts and disposals, the old «manage» is mapped to the new permissions
-- (backfill), the role matrix catalogue lists every module, and purchase requests are not approved by a preparer
-- without purchasing.approve when the company has no workflow.
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-000000012261', 'qj-owner@qj.test',  '{"full_name":"مالك الصلاحيات"}'),
  ('00000000-0000-0000-0000-000000012262', 'qj-acc@qj.test',    '{"full_name":"محاسب"}'),
  ('00000000-0000-0000-0000-000000012263', 'qj-hr@qj.test',     '{"full_name":"موارد بشرية"}'),
  ('00000000-0000-0000-0000-000000012264', 'qj-pm@qj.test',     '{"full_name":"مدير مشروع"}'),
  ('00000000-0000-0000-0000-000000012265', 'qj-sales@qj.test',  '{"full_name":"مبيعات"}'),
  ('00000000-0000-0000-0000-000000012266', 'qj-viewer@qj.test', '{"full_name":"اطلاع"}'),
  ('00000000-0000-0000-0000-000000012267', 'qj-emp@qj.test',    '{"full_name":"موظف"}'),
  ('00000000-0000-0000-0000-000000012268', 'qj-fin@qj.test',    '{"full_name":"مدير مالي"}'),
  ('00000000-0000-0000-0000-000000012269', 'qj-buyb@qj.test',   '{"full_name":"مشتريات الفرع ب"}'),
  ('00000000-0000-0000-0000-00000001226a', 'qj-astb@qj.test',   '{"full_name":"أصول الفرع ب"}'),
  ('00000000-0000-0000-0000-00000001226b', 'qj-old@qj.test',    '{"full_name":"دور قديم"}');
update auth.users set invited_at = now() where id = '00000000-0000-0000-0000-000000012261';

create or replace function t.qj_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-00000001226' || p)::uuid, (select id from t.v where k = 'qj_org'))
$$;
-- the statement must pass the permission check: any other error (not found, nothing to do) is fine
create or replace function t.qj_allowed(p_sql text, p_perm text) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlerrm ~* 'permission denied' then
      raise exception 'ASSERTION FAILED: expected % to pass the % check, got "%"', p_sql, p_perm, sqlerrm;
    end if;
  end;
end $$;
-- each of the roles (user suffixes) is refused with an error matching the pattern
create or replace function t.qj_denied(p_users text[], p_sql text, p_pattern text) returns void language plpgsql as $$
declare u text;
begin
  foreach u in array p_users loop
    perform t.qj_as(u);
    begin
      execute p_sql;
    exception when others then
      if sqlerrm !~* p_pattern then
        raise exception 'ASSERTION FAILED: user % expected error ~ "%" but got "%" for: %', u, p_pattern, sqlerrm, p_sql;
      end if;
      continue;
    end;
    raise exception 'ASSERTION FAILED: user % was not refused: %', u, p_sql;
  end loop;
end $$;
create or replace function t.qj_step(p_doc uuid) returns uuid language sql security definer set search_path = public as $$
  select s.id from approval_steps s join approval_requests r on r.id = s.request_id
   where r.doc_id = p_doc and r.status = 'pending' and s.status = 'pending' limit 1
$$;
create or replace function t.qj_line(p_po uuid) returns uuid language sql security definer set search_path = public as $$
  select id from purchase_order_lines where order_id = p_po order by line_no limit 1
$$;
create or replace function t.qj_has(p_role text, p_perm text) returns boolean language sql security definer set search_path = public as $$
  select exists (select 1 from role_permissions where org_id = (select id from t.v where k = 'qj_org') and role_key = p_role and perm_key = p_perm)
$$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. a company with every built-in role, two branches, restricted buyers ─
select t.act('00000000-0000-0000-0000-000000012261', null);
insert into t.v select 'qj_org', create_organization('شركة الصلاحيات التجريبية', 'Permissions Demo Co', '309990000226303');
select t.qj_as('1');
select id as org from t.v where k = 'qj_org' \gset
select add_member('qj-acc@qj.test',    'accountant',      'محاسب');
select add_member('qj-hr@qj.test',     'hr',              'موارد بشرية');
select add_member('qj-pm@qj.test',     'project_manager', 'مدير مشروع');
select add_member('qj-sales@qj.test',  'sales',           'مبيعات');
select add_member('qj-viewer@qj.test', 'viewer',          'اطلاع');
select add_member('qj-emp@qj.test',    'employee',        'موظف');
select add_member('qj-fin@qj.test',    'finance_manager', 'مدير مالي');
insert into roles (org_id, key, name_ar, name_en) values
  (:'org', 'custom_qj_buyer',  'مشتريات فرع', 'Branch buyer'),
  (:'org', 'custom_qj_assets', 'أصول فرع',    'Branch assets'),
  (:'org', 'custom_qj_old',    'دور قديم',     'Pre-0057 role');
insert into role_permissions (org_id, role_key, perm_key) values
  (:'org', 'custom_qj_buyer', 'purchasing.view'), (:'org', 'custom_qj_buyer', 'purchasing.manage'), (:'org', 'custom_qj_buyer', 'purchasing.receive'),
  (:'org', 'custom_qj_old', 'purchasing.view'), (:'org', 'custom_qj_old', 'purchasing.manage'),
  (:'org', 'custom_qj_old', 'assets.view'), (:'org', 'custom_qj_old', 'assets.manage');
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'custom_qj_assets', key from permissions where key like 'assets.%' or key in ('finance.view', 'accounting.view');
select add_member('qj-buyb@qj.test', 'custom_qj_buyer',  'مشتريات الفرع ب');
select add_member('qj-astb@qj.test', 'custom_qj_assets', 'أصول الفرع ب');
select add_member('qj-old@qj.test',  'custom_qj_old',    'دور قديم');

select id as hq from branches where is_default \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('QJB', 'فرع الصلاحيات ب', 'Permissions branch B', 'QJB') returning id as bb \gset
select set_member_branches('00000000-0000-0000-0000-000000012269', array[:'bb']::uuid[]);
select set_member_branches('00000000-0000-0000-0000-00000001226a', array[:'bb']::uuid[]);

-- ── 2. the catalogue and the defaults ───────────────────────────────────
select t.ok((select count(*) = 5 from permissions where module = 'purchasing')
        and (select count(*) = 5 from permissions where module = 'assets')
        and exists (select 1 from permissions where key = 'purchasing.receive' and name_ar like 'استلام%')
        and exists (select 1 from permissions where key = 'assets.capitalize' and name_ar like 'رسملة%')
        and exists (select 1 from permissions where key = 'assets.dispose' and name_ar like '%شطب%'),
            'purchasing: view / manage (create) / approve / receive / override; assets: view / manage / depreciate / capitalize / dispose');
select t.ok((select string_agg(distinct module, ',' order by module) from permissions)
            = 'accounting,approvals,assets,attendance,commissions,core,ess,finance,hr,integrations,payroll,projects,purchasing,sales',
            'the modules the role matrix lists (src/screens/settings.jsx MODULES has every one of them)');
select t.ok(t.qj_has('admin', 'purchasing.receive') and t.qj_has('admin', 'assets.capitalize') and t.qj_has('admin', 'assets.dispose')
        and t.qj_has('finance_manager', 'assets.dispose') and t.qj_has('finance_manager', 'assets.capitalize')
        and t.qj_has('finance_manager', 'purchasing.approve') and t.qj_has('finance_manager', 'purchasing.override')
        and not t.qj_has('finance_manager', 'purchasing.manage') and not t.qj_has('finance_manager', 'purchasing.receive')
        and t.qj_has('accountant', 'assets.capitalize') and t.qj_has('accountant', 'assets.depreciate') and not t.qj_has('accountant', 'assets.dispose')
        and not t.qj_has('viewer', 'purchasing.receive') and t.qj_has('viewer', 'purchasing.view') and t.qj_has('viewer', 'assets.view')
        and not exists (select 1 from role_permissions where org_id = :'org' and role_key in ('hr', 'sales', 'project_manager', 'employee')
                          and (perm_key like 'purchasing.%' or perm_key like 'assets.%')),
            'defaults: finance approves / overrides / all assets, accountant capitalises but does not dispose, viewer views, the rest none');

-- ── 3. fixtures (owner) ─────────────────────────────────────────────────
select t.qj_as('1');
insert into vendors (name_ar) values ('مورد الصلاحيات') returning id as ven \gset
insert into projects (name_ar, code, status) values ('مشروع المقر', 'QJ-P1', 'active') returning id as p1 \gset
insert into projects (name_ar, code, branch_id, status) values ('مشروع الفرع ب', 'QJ-PB', :'bb', 'active') returning id as pb \gset
select set_approval_workflow('purchase_request', true);
select save_purchase_request(jsonb_build_object('project_id', :'p1', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'إسمنت', 'unit', 'كيس', 'quantity', 100, 'est_unit_price', 20)))) as pr1 \gset
select t.ok(submit_purchase_request(:'pr1') = 'submitted', 'a request in the workflow (step: purchasing.approve)');
select t.qj_step(:'pr1') as pr1_step \gset
select save_purchase_order(jsonb_build_object('vendor_id', :'ven', 'project_id', :'p1', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'إسمنت', 'quantity', 100, 'unit_price', 20)))) as po_hq \gset
select t.ok(submit_purchase_order(:'po_hq') = 'approved', 'an order at the head office, approved (no workflow, the owner)');
select save_purchase_order(jsonb_build_object('vendor_id', :'ven', 'project_id', :'pb', 'branch_id', :'bb', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'رمل', 'quantity', 10, 'unit_price', 50)))) as po_b \gset
select t.ok(submit_purchase_order(:'po_b') = 'approved', 'an order in branch B, approved');

select id as c_cmp from asset_categories where code = 'CMP' \gset
select save_fixed_asset(jsonb_build_object('name_ar', 'حاسب المقر', 'category_id', :'c_cmp', 'cost', 6000, 'life_months', 24,
  'acquisition_date', '2026-01-10', 'in_service_date', '2026-01-10')) as a_hq \gset
select place_asset_in_service(:'a_hq');
select save_fixed_asset(jsonb_build_object('name_ar', 'حاسب الفرع', 'category_id', :'c_cmp', 'cost', 4800, 'life_months', 24, 'branch_id', :'bb',
  'acquisition_date', '2026-01-10', 'in_service_date', '2026-01-10')) as a_b \gset
select place_asset_in_service(:'a_b');

-- ── 4. purchasing, role by role ─────────────────────────────────────────
-- create (orders / RFQs: purchasing.manage — none of the seven built-in roles)
select t.qj_denied(array['2', '3', '4', '5', '6', '7', '8'], format($$select save_purchase_order(jsonb_build_object('vendor_id', %L, 'lines', jsonb_build_array(
         jsonb_build_object('description', 'x', 'quantity', 1, 'unit_price', 1))))$$, :'ven'), 'permission denied: purchasing.manage');
select t.qj_denied(array['2', '3', '4', '5', '6', '7', '8'], format($$select create_rfq(%L, array[%L]::uuid[])$$, :'pr1', :'ven'), 'permission denied: purchasing.manage');
-- purchase requests: purchasing.manage or projects.manage (the project manager prepares them)
select t.qj_denied(array['2', '3', '5', '6', '7', '8'], format($$select save_purchase_request(jsonb_build_object('project_id', %L, 'lines', jsonb_build_array(
         jsonb_build_object('description', 'x', 'quantity', 1))))$$, :'p1'), 'permission denied: purchasing.manage');
select t.qj_as('4');
select save_purchase_request(jsonb_build_object('project_id', :'p1', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'حديد', 'unit', 'طن', 'quantity', 1, 'est_unit_price', 3000)))) as pr_pm \gset
select t.ok((select status = 'draft' from purchase_requests where id = :'pr_pm'), 'the project manager prepares a request');

-- approve: the purchasing.approve step — only the finance manager among the built-in roles
select t.qj_denied(array['2', '3', '4', '5', '6', '7'], format($$select decide_approval_step(%L, true, null)$$, :'pr1_step'), 'not the approver|permission denied');
select t.qj_as('8');
select t.ok(decide_approval_step(:'pr1_step', true, null) = 'approved', 'the finance manager approves the request');
-- without a workflow, submitting approves at once: the preparer needs purchasing.approve (0057)
select t.qj_as('1');
select set_approval_workflow('purchase_request', false);
select t.qj_as('4');
select t.fails(format($$select submit_purchase_request(%L)$$, :'pr_pm'), 'no approval workflow for purchase requests.*لا يوجد مسار اعتماد');
select t.ok((select status = 'draft' from purchase_requests where id = :'pr_pm'), 'the request stays a draft');
select t.qj_as('1');
select t.ok(submit_purchase_request(:'pr_pm') = 'approved', 'a holder of purchasing.approve (the owner) approves it on submit');
-- orders without a workflow: purchasing.manage then purchasing.approve (0044, unchanged)
select t.qj_as('9');
select save_purchase_order(jsonb_build_object('vendor_id', :'ven', 'project_id', :'pb', 'branch_id', :'bb', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'بلوك', 'quantity', 5, 'unit_price', 10)))) as po_buy \gset
select t.fails(format($$select submit_purchase_order(%L)$$, :'po_buy'), 'permission denied: purchasing.approve');

-- receive: purchasing.receive — none of the seven built-in roles; purchasing.manage alone is not enough
select t.qj_denied(array['2', '3', '4', '5', '6', '7', '8'], format($$select create_purchase_receipt(jsonb_build_object('order_id', %L, 'lines', jsonb_build_array(
         jsonb_build_object('order_line_id', %L, 'quantity', 1))))$$, :'po_hq', t.qj_line(:'po_hq')), 'permission denied: purchasing.receive');
reset role;
delete from role_permissions where org_id = :'org' and role_key = 'custom_qj_buyer' and perm_key = 'purchasing.receive';
set role authenticated;
select t.qj_as('9');
select t.fails(format($$select create_purchase_receipt(jsonb_build_object('order_id', %L, 'lines', jsonb_build_array(
         jsonb_build_object('order_line_id', %L, 'quantity', 1))))$$, :'po_b', t.qj_line(:'po_b')), 'permission denied: purchasing.receive');
reset role;
insert into role_permissions (org_id, role_key, perm_key) values (:'org', 'custom_qj_buyer', 'purchasing.receive');
set role authenticated;
-- branch isolation: the B buyer receives B's order, not the head office's
select t.fails(format($$select create_purchase_receipt(jsonb_build_object('order_id', %L, 'lines', jsonb_build_array(
         jsonb_build_object('order_line_id', %L, 'quantity', 1))))$$, :'po_hq', t.qj_line(:'po_hq')), 'branch|not found');
select create_purchase_receipt(jsonb_build_object('order_id', :'po_b', 'lines', jsonb_build_array(
  jsonb_build_object('order_line_id', t.qj_line(:'po_b'), 'quantity', 4)))) as grn_b \gset
select t.ok((select branch_id = :'bb' from purchase_receipts where id = :'grn_b')
        and (select status = 'partially_received' from purchase_orders where id = :'po_b'), 'the B buyer receives B''s order (partial)');
select t.ok(not exists (select 1 from purchase_orders where id = :'po_hq'), 'the B buyer cannot even read the head-office order');
-- the old role (manage only, as before 0057) is refused until the backfill maps it (section 7)
select t.qj_denied(array['b'], format($$select create_purchase_receipt(jsonb_build_object('order_id', %L, 'lines', jsonb_build_array(
         jsonb_build_object('order_line_id', %L, 'quantity', 1))))$$, :'po_hq', t.qj_line(:'po_hq')), 'permission denied: purchasing.receive');

-- override three-way-match variances: purchasing.override — the finance manager only
select t.qj_denied(array['2', '3', '4', '5', '6', '7'], format($$select approve_bill_variance(%L, 'فرق سعر')$$, gen_random_uuid()), 'permission denied: purchasing.override');
select t.qj_as('8');
select t.qj_allowed(format($$select approve_bill_variance(%L, 'فرق سعر')$$, gen_random_uuid()), 'purchasing.override');

-- ── 5. fixed assets, role by role ───────────────────────────────────────
-- depreciation run: assets.depreciate — accountant and finance manager
select t.qj_denied(array['3', '4', '5', '6', '7'], $$select run_depreciation('2026-02-01')$$, 'permission denied: assets.depreciate');
select t.qj_as('2');
select run_depreciation('2026-02-01') as run_feb \gset
select t.ok((select status = 'posted' from asset_depreciation_runs where id = :'run_feb'), 'the accountant runs February''s depreciation');
select t.qj_as('8');
select t.ok(run_depreciation('2026-02-01') = :'run_feb', 'the finance manager passes the check (the posted run comes back)');
-- a branch-restricted holder cannot run the company-wide depreciation
select t.qj_as('a');
select t.fails($$select run_depreciation('2026-03-01')$$, 'whole company.*every branch');

-- capitalise: assets.capitalize — accountant and finance manager
select t.qj_denied(array['3', '4', '5', '6', '7'], format($$select capitalize_bill_line(jsonb_build_object('bill_line_id', %L, 'category_id', %L, 'name_ar', 'x'))$$,
                                  gen_random_uuid(), :'c_cmp'), 'permission denied: assets.capitalize');
select t.qj_denied(array['3', '4', '5', '6', '7'], $$select import_opening_assets('2025-12-31', '[]'::jsonb, null)$$, 'permission denied: assets.capitalize');
select t.qj_as('2');
select t.qj_allowed(format($$select capitalize_bill_line(jsonb_build_object('bill_line_id', %L, 'category_id', %L, 'name_ar', 'x'))$$,
                                       gen_random_uuid(), :'c_cmp'), 'assets.capitalize');
select t.qj_as('8');
select t.qj_allowed(format($$select capitalize_bill_line(jsonb_build_object('bill_line_id', %L, 'category_id', %L, 'name_ar', 'x'))$$,
                                       gen_random_uuid(), :'c_cmp'), 'assets.capitalize');

-- dispose / write off: assets.dispose — the finance manager (not the accountant)
select t.qj_denied(array['2', '3', '4', '5', '6', '7'], format($$select dispose_asset(jsonb_build_object('asset_id', %L, 'date', '2026-02-28', 'kind', 'write_off', 'reason', 'تلف'))$$, :'a_hq'),
                   'permission denied: assets.dispose');
-- branch isolation: the B asset holder cannot dispose of the head-office asset
select t.qj_as('a');
select t.fails(format($$select dispose_asset(jsonb_build_object('asset_id', %L, 'date', '2026-02-28', 'kind', 'write_off', 'reason', 'تلف'))$$, :'a_hq'), 'asset not found');
select dispose_asset(jsonb_build_object('asset_id', :'a_b', 'date', '2026-02-28', 'kind', 'write_off', 'reason', 'تلف')) as d_b \gset
select t.ok((select status = 'written_off' from fixed_assets where id = :'a_b'), 'the B holder writes off the B asset');
select t.qj_as('8');
select dispose_asset(jsonb_build_object('asset_id', :'a_hq', 'date', '2026-02-28', 'kind', 'write_off', 'reason', 'تلف')) as d_hq \gset
select t.ok((select status = 'written_off' from fixed_assets where id = :'a_hq'), 'the finance manager writes off the head-office asset');

-- ── 6. the grants / policies line up ────────────────────────────────────
reset role;
select t.ok((select count(*) = 9 and bool_and((coalesce(p.qual, '') || coalesce(p.with_check, '')) like '%' || x.perm || '%')
               from pg_policies p join (values ('purchase_receipts', 'purchasing.receive'), ('purchase_receipt_lines', 'purchasing.receive'),
                                               ('asset_disposals', 'assets.dispose')) x(tbl, perm) on x.tbl = p.tablename
              where p.cmd in ('INSERT', 'UPDATE', 'DELETE')), 'write policies follow purchasing.receive / assets.dispose');
set role authenticated;

-- ── 7. backfill (the migration runs it once for existing companies; run last here: it also maps this company's
--    accountant, who holds assets.manage, to assets.dispose — existing companies lose nothing): a role holding the old «manage» gets the new ones
reset role;
select t.ok(_perm_split_backfill_0057() >= 3, 'backfill: grants receive / capitalize / dispose to roles holding the old manage (this company''s pre-0057 role among them)');
select t.ok(_perm_split_backfill_0057() = 0, 'backfill: idempotent');
set role authenticated;
select t.ok(t.qj_has('custom_qj_old', 'purchasing.receive') and t.qj_has('custom_qj_old', 'assets.capitalize') and t.qj_has('custom_qj_old', 'assets.dispose')
        and t.qj_has('custom_qj_old', 'purchasing.manage') and t.qj_has('custom_qj_old', 'assets.manage'),
            'backfill: manage → receive / capitalize / dispose, nothing removed');
select t.ok(t.qj_has('accountant', 'assets.dispose'), 'backfill: an existing accountant (assets.manage) keeps disposing');

-- the backfilled old role receives
select t.qj_as('b');
select t.qj_allowed(format($$select create_purchase_receipt(jsonb_build_object('order_id', %L, 'lines', jsonb_build_array(
         jsonb_build_object('order_line_id', %L, 'quantity', 1))))$$, :'po_hq', t.qj_line(:'po_hq')), 'purchasing.receive');
select t.ok((select status = 'partially_received' from purchase_orders where id = :'po_hq') is not false, 'the backfilled role keeps receiving');

\echo '  ✓ permissions (0057): purchasing create / approve / receive / override and assets depreciate / capitalise / dispose refused per built-in role (accountant, hr, project manager, sales, viewer, employee, finance manager) outside their permissions, holders pass, branch isolation (receipts, disposals, company-wide depreciation), backfill manage → receive / capitalize / dispose, defaults, catalogue, purchase requests not self-approved without a workflow'
