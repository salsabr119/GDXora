-- Approvals follow the branch of their document (0054): branch_id set at submit for every document type,
-- backfill, restrictive reads on requests / steps / events, my_approvals / bell / attention confined,
-- decisions (step, request, details, withdraw) and submits refused outside the scope with a bilingual error,
-- a named approver (direct manager) unchanged, company-wide (NULL) requests for unrestricted users only,
-- e-mails only to approvers inside the branch, tenants, performance
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-000000000db1', 'zg-owner@zg.test', '{"full_name":"مالك الاعتمادات"}'),
  ('00000000-0000-0000-0000-000000000db2', 'zg-hra@zg.test',   '{"full_name":"موارد الفرع أ"}'),
  ('00000000-0000-0000-0000-000000000db3', 'zg-hrb@zg.test',   '{"full_name":"موارد الفرع ب"}'),
  ('00000000-0000-0000-0000-000000000db4', 'zg-fina@zg.test',  '{"full_name":"مالية الفرع أ"}'),
  ('00000000-0000-0000-0000-000000000db5', 'zg-finb@zg.test',  '{"full_name":"مالية الفرع ب"}'),
  ('00000000-0000-0000-0000-000000000db6', 'zg-all@zg.test',   '{"full_name":"معتمد كل الفروع"}'),
  ('00000000-0000-0000-0000-000000000db7', 'zg-mgrb@zg.test',  '{"full_name":"مدير في الفرع ب"}'),
  ('00000000-0000-0000-0000-000000000db8', 'zg-other@zg.test', '{"full_name":"مالك شركة أخرى"}');
update auth.users set invited_at = now() where id in ('00000000-0000-0000-0000-000000000db1', '00000000-0000-0000-0000-000000000db8');

create or replace function t.zg_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-000000000db' || p)::uuid, (select id from t.v where k = 'zg_org'))
$$;
-- the requests / steps a user sees in my_approvals(), by doc type (sorted, distinct)
create or replace function t.zg_inbox() returns text language sql as $$
  select coalesce(string_agg(distinct doc_type || ':' || coalesce(branch_code, '*'), ',' order by doc_type || ':' || coalesce(branch_code, '*')), '')
    from my_approvals()
$$;
-- who an approval step was e-mailed to (outbox, any status)
create or replace function t.zg_mailed(p_step uuid) returns text language sql security definer set search_path = public as $$
  select coalesce(string_agg(distinct to_address, ',' order by to_address), '') from notification_outbox
   where related_type = 'approval_step' and related_id = p_step
$$;
create or replace function t.zg_step(p_request uuid, p_no int default 1) returns uuid language sql security definer set search_path = public as $$
  select id from approval_steps where request_id = p_request and step_no = p_no order by approver_perm nulls first, name_ar limit 1
$$;
-- the payroll step of a request for one approver (NULL = no manager: on behalf)
create or replace function t.zg_pstep(p_request uuid, p_emp uuid) returns uuid language sql security definer set search_path = public as $$
  select id from approval_steps where request_id = p_request and approver_employee_id is not distinct from p_emp
$$;
create or replace function t.zg_req(p_id uuid) returns approval_requests language sql security definer set search_path = public as $$
  select * from approval_requests where id = p_id
$$;
-- the reference: the per-row rules (_approval_can_decide / _approval_self) that my_approvals() evaluates set-based
create or replace function t.zg_ref() returns text language sql security definer set search_path = public as $$
  select coalesce(string_agg(s.id::text || ':' || (_approval_can_decide(s) = 'behalf')::text, ',' order by s.id), '')
    from approval_steps s join approval_requests r on r.id = s.request_id
   where r.org_id = current_org_id() and r.status = 'pending' and s.status = 'pending'
     and not exists (select 1 from approval_steps p where p.request_id = r.id and p.step_no < s.step_no and p.status <> 'approved')
     and _approval_can_decide(s) is not null and _approval_self(r) is distinct from 'blocked'
$$;
create or replace function t.zg_mine() returns text language sql as $$
  select coalesce(string_agg(step_id::text || ':' || on_behalf::text, ',' order by step_id), '') from my_approvals()
$$;
-- average milliseconds of a query run p_n times as the current user
create or replace function t.zg_ms(p_sql text, p_n int default 3) returns numeric language plpgsql as $$
declare t0 timestamptz := clock_timestamp(); i int; x bigint;
begin
  for i in 1..p_n loop execute 'select count(*) from (' || p_sql || ') q' into x; end loop;
  return round(extract(epoch from clock_timestamp() - t0) * 1000 / p_n, 2);
end $$;
grant execute on all functions in schema t to authenticated, service_role;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. a company with branches A and B, restricted HR / finance, an all-branch approver ─
select t.act('00000000-0000-0000-0000-000000000db1', null);
insert into t.v select 'zg_org', create_organization('شركة اعتمادات الفروع التجريبية', 'Branch Approvals Demo Co', '309990000211303');
select id as org from t.v where k = 'zg_org' \gset
select t.zg_as('1');
insert into roles (org_id, key, name_ar, name_en) values
  (:'org', 'zg_hr',  'موارد فرع', 'Branch HR'),
  (:'org', 'zg_fin', 'مالية فرع', 'Branch finance'),
  (:'org', 'zg_all', 'معتمد عام', 'Company approver');
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'zg_hr', key from permissions where key like 'hr.%';
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'zg_fin', key from permissions
 where key in ('approvals.billing', 'approvals.override', 'approvals.view', 'purchasing.approve', 'purchasing.view', 'purchasing.manage',
               'finance.approve', 'finance.view', 'timesheets.approve', 'payroll.view', 'projects.view', 'projects.manage', 'attendance.view');
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'zg_all', perm_key from role_permissions where org_id = :'org' and role_key in ('zg_hr', 'zg_fin')
on conflict do nothing;
select add_member('zg-hra@zg.test',  'viewer', 'موارد الفرع أ');
select add_member('zg-hrb@zg.test',  'viewer', 'موارد الفرع ب');
select add_member('zg-fina@zg.test', 'viewer', 'مالية الفرع أ');
select add_member('zg-finb@zg.test', 'viewer', 'مالية الفرع ب');
select add_member('zg-all@zg.test',  'viewer', 'معتمد كل الفروع');
select add_member('zg-mgrb@zg.test', 'viewer', 'مدير في الفرع ب');
update org_members set role_key = 'zg_hr'  where org_id = :'org' and user_id in ('00000000-0000-0000-0000-000000000db2', '00000000-0000-0000-0000-000000000db3');
update org_members set role_key = 'zg_fin' where org_id = :'org' and user_id in ('00000000-0000-0000-0000-000000000db4', '00000000-0000-0000-0000-000000000db5');
update org_members set role_key = 'zg_all' where org_id = :'org' and user_id = '00000000-0000-0000-0000-000000000db6';

select id as hq from branches where is_default \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('ZGA', 'فرع الاعتماد أ', 'Approval branch A', 'ZGA') returning id as ba \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('ZGB', 'فرع الاعتماد ب', 'Approval branch B', 'ZGB') returning id as bb \gset
select set_member_branches('00000000-0000-0000-0000-000000000db2', array[:'ba']::uuid[]);
select set_member_branches('00000000-0000-0000-0000-000000000db3', array[:'bb']::uuid[]);
select set_member_branches('00000000-0000-0000-0000-000000000db4', array[:'ba']::uuid[]);
select set_member_branches('00000000-0000-0000-0000-000000000db5', array[:'bb']::uuid[]);
select set_member_branches('00000000-0000-0000-0000-000000000db7', array[:'bb']::uuid[]);
select save_notification_settings('{"enabled": true}');
select set_approval_workflow(k, true) from unnest(array['progress_billing', 'payroll_run', 'purchase_request', 'purchase_order', 'timesheet']) k;

-- employees: two in A (one managed by a manager in B), two in B (the manager logs in as zg-mgrb)
select save_employees(jsonb_build_array(
  jsonb_build_object('code', 'ZG-A1', 'first_name_ar', 'موظف', 'last_name_ar', 'أ واحد', 'hire_date', '2022-01-01', 'basic_salary', 5000, 'branch_id', :'ba'),
  jsonb_build_object('code', 'ZG-A2', 'first_name_ar', 'موظف', 'last_name_ar', 'أ اثنان', 'hire_date', '2022-01-01', 'basic_salary', 6000, 'branch_id', :'ba'),
  jsonb_build_object('code', 'ZG-B1', 'first_name_ar', 'موظف', 'last_name_ar', 'ب واحد', 'hire_date', '2022-01-01', 'basic_salary', 7000, 'branch_id', :'bb'),
  jsonb_build_object('code', 'ZG-MB', 'first_name_ar', 'مدير', 'last_name_ar', 'الفرع ب', 'hire_date', '2022-01-01', 'basic_salary', 9000,
                     'branch_id', :'bb', 'email', 'zg-mgrb@zg.test')));
select id as ea1 from employees where code = 'ZG-A1' \gset
select id as ea2 from employees where code = 'ZG-A2' \gset
select id as eb1 from employees where code = 'ZG-B1' \gset
select id as emb from employees where code = 'ZG-MB' \gset
update employees set manager_id = :'emb' where id = :'ea2';

insert into customers (name_ar) values ('عميل الاعتمادات') returning id as cust \gset
insert into projects (name_ar, code, customer_id, branch_id, status) values ('مشروع الفرع أ', 'ZG-PA', :'cust', :'ba', 'active') returning id as pa \gset
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price) values (:'pa', '1', 'أعمال خرسانة', 'م3', 100, 500);
insert into vendors (name_ar) values ('مورد الاعتمادات') returning id as ven \gset

-- ── 2. branch_id at submit, one document type at a time ─────────────────
-- progress billing (project in A); a B-restricted user with projects.manage cannot submit it
select prepare_progress_billing(:'pa') as pb \gset
update progress_billing_lines set cumulative_qty = 10 where billing_id = :'pb';
select t.zg_as('5');
select t.fails(format($$select submit_for_approval('progress_billing', %L)$$, :'pb'), 'branch access denied.*خارج الفروع المسموحة');
select t.zg_as('1');
select submit_for_approval('progress_billing', :'pb') as rq_pb \gset
select t.ok((t.zg_req(:'rq_pb')).branch_id = :'ba', 'progress_billing: the project''s branch (A)');

-- payroll run: employees in A and B → company-wide (NULL); a run of branch-A employees only → A
select generate_payroll('2026-10') as run1 \gset
select submit_for_approval('payroll_run', :'run1') as rq_pay \gset
select t.ok((t.zg_req(:'rq_pay')).branch_id is null, 'payroll_run spanning branches: company-wide (NULL)');
select generate_payroll('2026-11') as run2 \gset
reset role;
delete from payroll_lines where run_id = :'run2' and employee_id not in (:'ea1', :'ea2');
set role authenticated;
select submit_for_approval('payroll_run', :'run2') as rq_pay_a \gset
select t.ok((t.zg_req(:'rq_pay_a')).branch_id = :'ba', 'payroll_run of one branch: that branch (A)');

-- purchase request (project in A) and purchase order (branch B)
select save_purchase_request(jsonb_build_object('project_id', :'pa', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'حديد', 'unit', 'طن', 'quantity', 2, 'est_unit_price', 3000)))) as pr \gset
select submit_for_approval('purchase_request', :'pr') as rq_pr \gset
select t.ok((t.zg_req(:'rq_pr')).branch_id = :'ba', 'purchase_request: its branch (A)');
select save_purchase_order(jsonb_build_object('vendor_id', :'ven', 'branch_id', :'bb', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'رمل', 'quantity', 5, 'unit_price', 100)))) as po \gset
select submit_for_approval('purchase_order', :'po') as rq_po \gset
select t.ok((t.zg_req(:'rq_po')).branch_id = :'bb', 'purchase_order: its branch (B)');

-- timesheet of a B employee on an A project → the employee's branch (B)
reset role;
insert into timesheets (org_id, employee_id, week_start, total_hours) values (:'org', :'eb1', '2026-10-04', 8) returning id as ts \gset
insert into timesheet_entries (org_id, timesheet_id, employee_id, work_date, project_id, hours) values (:'org', :'ts', :'eb1', '2026-10-05', :'pa', 8);
set role authenticated;
select submit_for_approval('timesheet', :'ts') as rq_ts \gset
select t.ok((t.zg_req(:'rq_ts')).branch_id = :'bb', 'timesheet: the employee''s branch (B), not the project''s');

-- portal: a leave of A2 (manager in B → HR) and an «other» request of B1 (HR), through _ess_submit
reset role;
insert into leave_requests (org_id, employee_id, leave_type, start_date, end_date) values (:'org', :'ea2', 'annual', '2026-12-27', '2026-12-29') returning id as lv \gset
select _ess_submit('leave_request', :'lv', null) as rq_lv \gset
insert into ess_requests (org_id, employee_id, kind, subtype, note) values (:'org', :'eb1', 'other', 'general', 'طلب عام') returning id as esq \gset
select _ess_submit('ess_request', :'esq', null) as rq_es \gset
set role authenticated;
select t.ok((t.zg_req(:'rq_lv')).branch_id = :'ba', 'leave_request: the employee''s branch (A)');
select t.ok((t.zg_req(:'rq_es')).branch_id = :'bb', 'ess_request: the employee''s branch (B)');
select t.ok((select approver_employee_id = :'emb' from approval_steps where request_id = :'rq_lv' and step_no = 1)
        and (select approver_perm = 'hr.manage' from approval_steps where request_id = :'rq_lv' and step_no = 2),
            'the leave goes to the named manager (in B), then HR');
select t.ok((select count(*) = 0 from approval_requests where org_id = :'org' and doc_type not in ('payroll_run') and branch_id is null),
            'every branch-bearing document type got a branch at submit');

-- ── 3. reads: tables, inbox, bell, attention ────────────────────────────
-- finance A (holds approvals.override): the billing, the request, the A payroll and A leave on behalf; not B's order /
-- timesheet / request, not the company-wide run
select t.zg_as('4');
select t.ok(t.zg_inbox() = 'leave_request:ZGA,payroll_run:ZGA,progress_billing:ZGA,purchase_request:ZGA', 'finance A inbox: A only — ' || t.zg_inbox());
select t.ok(my_approvals_count() = 5, 'finance A bell: 5 (billing, request, both A payroll steps and the A leave on behalf)');
select t.ok((select count = 5 from attention_items() where kind = 'approvals_pending'), 'finance A attention: 5 approvals');
select t.ok((select count(*) = 1 from approval_requests where id = :'rq_pb') and (select count(*) = 0 from approval_requests where id in (:'rq_po', :'rq_ts', :'rq_pay')),
            'finance A reads A requests, not B or company-wide');
select t.ok((select count(*) > 0 from approval_steps where request_id = :'rq_pb') and (select count(*) > 0 from approval_events where request_id = :'rq_pb')
        and (select count(*) = 0 from approval_steps where request_id in (:'rq_po', :'rq_pay')) and (select count(*) = 0 from approval_events where request_id in (:'rq_po', :'rq_pay')),
            'finance A: steps / events of A only (through their request)');
-- finance B: the mirror image
select t.zg_as('5');
select t.ok(t.zg_inbox() = 'purchase_order:ZGB,timesheet:ZGB', 'finance B inbox: B only — ' || t.zg_inbox());
select t.ok(my_approvals_count() = 2 and (select count = 2 from attention_items() where kind = 'approvals_pending'), 'finance B bell / attention: 2');
select t.ok((select count(*) = 0 from approval_requests where id in (:'rq_pb', :'rq_pr', :'rq_pay', :'rq_pay_a')), 'finance B cannot read A or company-wide requests');
select t.ok((select count(*) = 0 from approval_steps where request_id = :'rq_pb') and (select count(*) = 0 from approval_events where request_id = :'rq_pb'),
            'finance B cannot read A steps / events');
-- HR A / HR B: the B «other» request is HR B's only; the A leave waits for its manager first
select t.zg_as('2');
select t.ok(t.zg_inbox() = '' and my_approvals_count() = 0, 'HR A: nothing yet (leave at the manager, the request is B''s)');
select t.ok((select count(*) = 1 from approval_requests where id = :'rq_lv') and (select count(*) = 0 from approval_requests where id = :'rq_es'), 'HR A reads the A leave, not the B request');
select t.zg_as('3');
select t.ok(t.zg_inbox() = 'ess_request:ZGB', 'HR B: the B request');
-- the named manager (restricted to B) still has the leave of A2 — and their payroll lines
select t.zg_as('7');
select t.ok(t.zg_inbox() = 'leave_request:ZGA,payroll_run:*,payroll_run:ZGA', 'the named manager keeps their steps across branches — ' || t.zg_inbox());
select t.ok((select count(*) = 0 from approval_requests where id in (:'rq_lv', :'rq_pay', :'rq_pay_a')),
            'the manager (viewer, restricted to B) still reads no A / company-wide request rows — only through the inbox');
select t.ok((select jsonb_array_length(approval_step_details(t.zg_step(:'rq_lv'))) > 0), 'the named manager reads the leave details');
-- the all-branch approver and the owner see everything (the company-wide run included)
select t.zg_as('6');
select t.ok(t.zg_inbox() = 'ess_request:ZGB,leave_request:ZGA,payroll_run:*,payroll_run:ZGA,progress_billing:ZGA,purchase_order:ZGB,purchase_request:ZGA,timesheet:ZGB',
            'all-branch approver: every branch + company-wide — ' || t.zg_inbox());
select t.ok((select count(*) = 8 from approval_requests where org_id = :'org'), 'all-branch approver reads every request');
select t.ok((select bool_and(branch_name_ar is not null) and bool_and(branch_code is not null) from my_approvals() where branch_id is not null)
        and (select bool_and(branch_name_ar is null) from my_approvals() where branch_id is null), 'my_approvals carries the branch name (null = company-wide)');
select t.zg_as('1');
select t.ok((select count(*) = 8 from approval_requests) and my_approvals_count() >= 8, 'owner: every request');
-- my_approvals() (set-based) = the per-row rules, for every user
do $$
declare u text;
begin
  foreach u in array array['1', '2', '3', '4', '5', '6', '7'] loop
    perform t.zg_as(u);
    perform t.ok(t.zg_mine() = t.zg_ref(), 'my_approvals = _approval_can_decide / _approval_self for user db' || u);
  end loop;
end $$;
select t.zg_as('1');

-- ── 4. decisions outside the scope are refused ──────────────────────────
select t.zg_as('5');
select t.fails(format($$select decide_approval(%L, true)$$, :'rq_pb'), 'branch access denied.*خارج الفروع المسموحة');
select t.fails(format($$select decide_approval_step(%L, true)$$, t.zg_step(:'rq_pb')), 'branch access denied');
select t.fails(format($$select decide_approval_step(%L, false, 'لا')$$, t.zg_step(:'rq_pb')), 'branch access denied');
select t.fails(format($$select approval_step_details(%L)$$, t.zg_step(:'rq_pb')), 'branch access denied');
select t.fails(format($$select cancel_approval(%L)$$, :'rq_pb'), 'branch access denied');
select t.fails(format($$select decide_approval(%L, true)$$, :'rq_pay'), 'branch access denied');   -- company-wide
select t.zg_as('4');
select t.fails(format($$select decide_approval(%L, true)$$, :'rq_po'), 'branch access denied');
select t.fails(format($$select decide_approval(%L, true)$$, :'rq_pay'), 'branch access denied');   -- company-wide
select t.fails(format($$select approval_step_details(%L)$$, t.zg_step(:'rq_ts')), 'branch access denied');
select t.zg_as('2');
select t.fails(format($$select decide_approval(%L, true)$$, :'rq_es'), 'branch access denied');
select t.ok((select status = 'pending' from t.zg_req(:'rq_pb')) and (select status = 'pending' from t.zg_req(:'rq_es')), 'nothing was decided');
-- submitting a document of another branch is refused (also by the document's own guard)
select t.zg_as('1');
select save_purchase_request(jsonb_build_object('project_id', :'pa', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'أسمنت', 'unit', 'كيس', 'quantity', 10, 'est_unit_price', 20)))) as pr2 \gset
select t.zg_as('5');
select t.fails(format($$select submit_for_approval('purchase_request', %L)$$, :'pr2'), 'branch access denied');
select t.fails(format($$select submit_purchase_request(%L)$$, :'pr2'), 'branch access denied');

-- ── 5. decisions inside the scope work; self / on-behalf rules unchanged ─
select t.zg_as('4');
select t.ok(decide_approval(:'rq_pb', true, 'موافق') = 'approved', 'finance A approves the A billing');
select t.ok(decide_approval_step(t.zg_pstep(:'rq_pay_a', null), true) = 'pending', 'finance A approves the A payroll step without a manager (on behalf)');
select t.ok((select on_behalf from approval_steps where id = t.zg_pstep(:'rq_pay_a', null)), 'recorded as on behalf');
select t.zg_as('5');
select t.ok(decide_approval(:'rq_po', true) = 'approved' and decide_approval(:'rq_ts', true) = 'approved', 'finance B approves the B order and timesheet');
select t.zg_as('7');
select t.ok(decide_approval_step(t.zg_step(:'rq_lv'), true) = 'pending', 'the named manager (B) approves the A leave');
select t.ok(decide_approval(:'rq_pay_a', true) = 'approved', 'the named manager approves their payroll line');
select t.zg_as('3');
select t.ok(t.zg_inbox() = 'ess_request:ZGB', 'the A leave never reaches HR B');
select t.zg_as('2');
select t.ok(t.zg_inbox() = 'leave_request:ZGA', 'the A leave reaches HR A after the manager');
select t.ok(decide_approval(:'rq_lv', true) = 'approved', 'HR A approves the A leave');
select t.ok((select status = 'approved' from leave_requests where id = :'lv'), 'the leave follows');
select t.zg_as('3');
select t.ok(decide_approval(:'rq_es', false, 'يرجى التوضيح') = 'rejected', 'HR B rejects the B request');
select t.zg_as('6');
select t.ok(decide_approval(:'rq_pay', true) = 'approved', 'the all-branch approver decides the company-wide run');
select t.ok((select string_agg(action, ',' order by at, id) = 'submit,approve' from approval_events where request_id = :'rq_pb'), 'history intact');

-- ── 6. e-mails only to approvers inside the branch ──────────────────────
select t.zg_as('1');
select t.ok(t.zg_mailed(t.zg_step(:'rq_pb')) = 'zg-all@zg.test,zg-fina@zg.test', 'A billing: finance A + all-branch, not finance B — ' || t.zg_mailed(t.zg_step(:'rq_pb')));
select t.ok(t.zg_mailed(t.zg_step(:'rq_po')) = 'zg-all@zg.test,zg-finb@zg.test', 'B order: finance B + all-branch, not finance A');
select t.ok(t.zg_mailed(t.zg_step(:'rq_ts')) = 'zg-all@zg.test,zg-finb@zg.test', 'B timesheet: finance B + all-branch');
select t.ok(t.zg_mailed(t.zg_step(:'rq_es')) = 'zg-all@zg.test,zg-hrb@zg.test', 'B request: HR B + all-branch, not HR A');
select t.ok(t.zg_mailed(t.zg_step(:'rq_lv', 1)) = 'zg-mgrb@zg.test', 'A leave step 1: the named manager, whatever their branch');
select t.ok(t.zg_mailed(t.zg_step(:'rq_lv', 2)) = 'zg-all@zg.test,zg-hra@zg.test', 'A leave step 2: HR A + all-branch, not HR B');
select t.ok((select string_agg(distinct to_address, ',' order by to_address) = 'zg-all@zg.test,zg-mgrb@zg.test'
               from notification_outbox where related_type = 'approval_step'
                and related_id in (select id from approval_steps where request_id = :'rq_pay')),
            'company-wide run: the all-branch override holder and the named manager — never a restricted override holder');
-- nobody inside the branch can decide → the owner is asked (as before when nobody could)
reset role;
update org_members set active = false where org_id = :'org' and user_id in ('00000000-0000-0000-0000-000000000db6');
select t.ok((select string_agg(email, ',') = 'zg-finb@zg.test' from _notif_step_recipients(t.zg_step(:'rq_po'))),
            'B step without the all-branch approver: finance B only');
select t.ok((select string_agg(email, ',') = 'zg-owner@zg.test' from _notif_step_recipients(t.zg_pstep(:'rq_pay', null))),
            'company-wide step with no unrestricted override holder: the owner');
update org_members set active = true where org_id = :'org' and user_id in ('00000000-0000-0000-0000-000000000db6');
set role authenticated;

-- ── 7. backfill: rows written before 0054 take their document's branch ──
reset role;
alter table approval_requests disable trigger user;          -- as before 0054 (and no purchasing sync)
insert into approval_requests (org_id, doc_type, doc_id, status, submitted_by) values
  (:'org', 'purchase_order', :'po', 'rejected', null), (:'org', 'leave_request', :'lv', 'rejected', null),
  (:'org', 'payroll_run', :'run1', 'rejected', null), (:'org', 'progress_billing', gen_random_uuid(), 'rejected', null);
alter table approval_requests enable trigger user;
select t.ok((select count(*) = 4 from approval_requests where org_id = :'org' and status = 'rejected' and submitted_by is null and branch_id is null), 'four old rows without a branch');
select t.ok(_approval_backfill_branches() >= 2, 'backfill fills rows');
select t.ok((select branch_id = :'bb' from approval_requests where org_id = :'org' and submitted_by is null and doc_type = 'purchase_order')
        and (select branch_id = :'ba' from approval_requests where org_id = :'org' and submitted_by is null and doc_type = 'leave_request')
        and (select branch_id is null from approval_requests where org_id = :'org' and submitted_by is null and doc_type = 'payroll_run')
        and (select branch_id is null from approval_requests where org_id = :'org' and submitted_by is null and doc_type = 'progress_billing'),
            'backfill: order → B, leave → A, multi-branch run and a missing document stay company-wide');
select t.ok(not exists (select 1 from approval_requests r where r.branch_id is null and _approval_doc_branch(r.doc_type, r.doc_id) is not null),
            'no request in the database is left without the branch its document has');
delete from approval_requests where org_id = :'org' and submitted_by is null and status = 'rejected';
set role authenticated;

-- ── 8. tenants ──────────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-000000000db8', null);
insert into t.v select 'zg_org2', create_organization('شركة أخرى للاعتمادات', 'Other Approvals Co', '309990000222303');
select t.act('00000000-0000-0000-0000-000000000db8', (select id from t.v where k = 'zg_org2'));
select t.ok((select count(*) = 0 from approval_requests) and (select count(*) = 0 from approval_steps) and t.zg_inbox() = '', 'another company sees none of it');
select t.fails(format($$select decide_approval(%L, true)$$, :'rq_pr'), 'pending approval request not found');
select t.fails(format($$select approval_step_details(%L)$$, t.zg_step(:'rq_pr')), 'approval step not found');
select t.act('00000000-0000-0000-0000-000000000db6', (select id from t.v where k = 'zg_org2'));     -- not a member there
select t.ok((select count(*) = 0 from approval_requests) and t.zg_inbox() = '', 'an all-branch user of company 1 sees nothing in company 2');

-- ── 9. performance: 2,000 pending requests, the inbox stays fast ────────
reset role;
alter table approval_requests disable trigger user;          -- no documents behind these rows
with r as (
  insert into approval_requests (org_id, doc_type, doc_id, doc_label, doc_amount, status, submitted_by)
  select :'org', 'purchase_order', gen_random_uuid(), 'أمر أداء ' || g, g, 'pending', '00000000-0000-0000-0000-000000000db1'
    from generate_series(1, 2000) g
  returning id)
insert into approval_steps (org_id, request_id, step_no, name_ar, approver_perm, amount)
select :'org', id, 1, 'اعتماد المشتريات', 'purchasing.approve', 1 from r;
alter table approval_requests enable trigger user;
update approval_requests set branch_id = case when doc_amount::int % 2 = 0 then :'ba'::uuid else :'bb'::uuid end
 where org_id = :'org' and doc_label like 'أمر أداء %';
analyze approval_requests; analyze approval_steps;
set role authenticated;
select t.zg_as('1');
select t.zg_ms('select * from my_approvals()') as own_ms \gset
select t.zg_ms('select * from approval_requests') as own_tbl_ms \gset
select t.zg_as('4');
select t.ok((select count(*) = 1000 from my_approvals() where doc_label like 'أمر أداء %'), 'finance A: half of the 2,000');
select t.zg_ms('select * from my_approvals()') as res_ms \gset
select t.zg_ms('select * from approval_requests') as res_tbl_ms \gset
select t.zg_as('6');
select t.zg_ms('select * from my_approvals()') as all_ms \gset
\echo '  · 2,000 pending requests — my_approvals(): owner' :own_ms 'ms, all-branch' :all_ms 'ms, restricted' :res_ms 'ms; approval_requests: owner' :own_tbl_ms 'ms, restricted' :res_tbl_ms 'ms'
select t.ok(:res_ms < 500 and :own_ms < 500 and :all_ms < 500 and :res_tbl_ms <= :own_tbl_ms * 1.25 + 20,
            'the inbox stays fast (2,000 pending) and the branch policy adds nothing to the request list');
reset role;
delete from approval_requests where org_id = :'org' and doc_label like 'أمر أداء %';

\echo '  ✓ approval branch scope: branch at submit for every document type (billing, payroll one / many branches, purchase request / order, timesheet, leave, portal request), backfill, restrictive reads (requests, steps, events), inbox / bell / attention confined, decide / details / withdraw / submit refused outside the scope (bilingual), named manager across branches unchanged, company-wide for unrestricted users only, e-mails inside the branch (owner fallback), tenants, performance'
