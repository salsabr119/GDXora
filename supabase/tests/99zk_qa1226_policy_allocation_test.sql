-- QA 2026-12-26 (0057): «منع اعتماد المنشئ لمستنده» (off / on, the owner, on behalf, the inbox), the payroll cost
-- split by timesheet hours (the analyst's case: 8 attended hours, 4 approved on a project) — the rule by default and
-- with «الساعات غير المسجّلة على المصروفات العامة» — with its formula, and the timesheet week's in / out / workflow.
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-000000022261', 'qk-owner@qk.test', '{"full_name":"مالك السياسة"}'),
  ('00000000-0000-0000-0000-000000022262', 'qk-fin@qk.test',   '{"full_name":"معتمد مالي"}'),
  ('00000000-0000-0000-0000-000000022263', 'qk-buyer@qk.test', '{"full_name":"مشتريات"}'),
  ('00000000-0000-0000-0000-000000022264', 'qk-att@qk.test',   '{"full_name":"مسؤول حضور"}');
update auth.users set invited_at = now() where id = '00000000-0000-0000-0000-000000022261';

create or replace function t.qk_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-00000002226' || p)::uuid, (select id from t.v where k = 'qk_org'))
$$;
create or replace function t.qk_step(p_doc uuid) returns approval_steps language sql security definer set search_path = public as $$
  select s.* from approval_steps s join approval_requests r on r.id = s.request_id
   where r.doc_id = p_doc order by r.submitted_at desc, s.step_no limit 1
$$;
create or replace function t.qk_req(p_doc uuid) returns approval_requests language sql security definer set search_path = public as $$
  select * from approval_requests where doc_id = p_doc order by submitted_at desc limit 1
$$;
create or replace function t.qk_inbox(p_doc uuid) returns boolean language sql as $$
  select exists (select 1 from my_approvals() where doc_id = p_doc)
$$;
create or replace function t.qk_audit(p_action text) returns jsonb language sql security definer set search_path = public as $$
  select details from audit_log where org_id = (select id from t.v where k = 'qk_org') and action = p_action order by id desc limit 1
$$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

select t.act('00000000-0000-0000-0000-000000022261', null);
insert into t.v select 'qk_org', create_organization('شركة سياسة الاعتماد التجريبية', 'Approval Policy Demo Co', '309990000226403');
select t.qk_as('1');
select id as org from t.v where k = 'qk_org' \gset
insert into roles (org_id, key, name_ar, name_en) values
  (:'org', 'custom_qk_fin', 'معتمد', 'Approver'), (:'org', 'custom_qk_buy', 'مشتريات', 'Buyer'), (:'org', 'custom_qk_att', 'حضور', 'Attendance');
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'custom_qk_fin', key from permissions
 where key in ('purchasing.view', 'purchasing.manage', 'purchasing.approve', 'approvals.view', 'approvals.override', 'payroll.view', 'payroll.manage', 'hr.view');
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'custom_qk_buy', key from permissions where key in ('purchasing.view', 'purchasing.manage');
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'custom_qk_att', key from permissions where key like 'attendance.%' or key in ('hr.view');
select add_member('qk-fin@qk.test',   'custom_qk_fin', 'معتمد مالي');
select add_member('qk-buyer@qk.test', 'custom_qk_buy', 'مشتريات');
select add_member('qk-att@qk.test',   'custom_qk_att', 'مسؤول حضور');

insert into projects (name_ar, code, status) values ('مشروع التوزيع', 'QK-P1', 'active') returning id as p1 \gset
select save_employees(jsonb_build_array(
  jsonb_build_object('code', 'QK-E1', 'first_name_ar', 'عامل', 'last_name_ar', 'الموقع', 'nationality', 'EG', 'hire_date', '2025-01-01',
                     'basic_salary', 3000, 'gosi_registered', false)));
select id as e1 from employees where code = 'QK-E1' \gset

-- ── 1. the policy: off by default (0028 rule), on (owner blocked too), on behalf ─
select t.ok(not exists (select 1 from approval_policies where org_id = :'org'), 'no policy row: off');
select t.qk_as('2');
select t.fails($$select set_approval_policy(true)$$, 'permission denied: settings.manage');
select t.qk_as('1');
select set_approval_workflow(k, true) from unnest(array['purchase_request', 'payroll_run']) k;

-- off: the owner decides their own request (flagged); the approver cannot decide their own
select save_purchase_request(jsonb_build_object('project_id', :'p1', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'كابلات', 'unit', 'م', 'quantity', 10, 'est_unit_price', 30)))) as pr_own \gset
select submit_purchase_request(:'pr_own');
select t.ok(t.qk_inbox(:'pr_own'), 'policy off: the owner''s own request is in their inbox');
select t.ok(decide_approval_step((t.qk_step(:'pr_own')).id, true, null) = 'approved', 'policy off: the owner approves their own request');
select t.ok((t.qk_step(:'pr_own')).self_approval, '… flagged as a self-approval');
select t.qk_as('2');
select save_purchase_request(jsonb_build_object('project_id', :'p1', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'مواسير', 'unit', 'م', 'quantity', 5, 'est_unit_price', 40)))) as pr_fin \gset
select submit_purchase_request(:'pr_fin');
select t.ok(not t.qk_inbox(:'pr_fin'), 'policy off: an approver''s own request is not in their inbox');
select t.fails(format('select decide_approval_step(%L, true, null)', (t.qk_step(:'pr_fin')).id), 'cannot approve your own request');
select t.fails(format('select decide_approval(%L, true, null)', (t.qk_req(:'pr_fin')).id), 'cannot approve your own request');
select t.qk_as('1');
select t.ok(decide_approval((t.qk_req(:'pr_fin')).id, true, null) = 'approved', 'another approver (the owner) decides it');

-- on behalf (a payroll department without a manager): off — the owner decides their own run on behalf, flagged;
-- the holder of approvals.override cannot decide a run they submitted
select generate_payroll('2026-10') as run_own \gset
select submit_for_approval('payroll_run', :'run_own') as rq_run_own \gset
select t.ok((t.qk_step(:'run_own')).approver_employee_id is null and (t.qk_step(:'run_own')).approver_perm is null,
            'the payroll step has no manager: decided on behalf');
select t.ok(decide_approval(:'rq_run_own', true, null) = 'approved', 'policy off: the owner decides their own run');
select t.ok((select bool_and(on_behalf and self_approval) from approval_steps where request_id = :'rq_run_own'),
            'policy off: the owner decides their own run on behalf (flagged on behalf + self-approval)');
select t.qk_as('2');
select generate_payroll('2026-09') as run_fin \gset
select submit_for_approval('payroll_run', :'run_fin') as rq_run_fin \gset
select t.fails(format('select decide_approval(%L, true, null)', :'rq_run_fin'), 'cannot approve your own request');
select t.qk_as('1');
select t.ok(decide_approval(:'rq_run_fin', true, null) = 'approved', 'the owner decides it on behalf');

-- on: the owner is blocked like everyone else — directly, on behalf, in the inbox
select set_approval_policy(true);
select t.ok((select block_self_approval from approval_policies where org_id = :'org'), 'policy on');
select t.ok(t.qk_audit('approval.policy') @> '{"block_self_approval": true}', 'the change is audited');
select save_purchase_request(jsonb_build_object('project_id', :'p1', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'دهان', 'unit', 'لتر', 'quantity', 20, 'est_unit_price', 15)))) as pr_on \gset
select submit_purchase_request(:'pr_on');
select t.ok(not t.qk_inbox(:'pr_on'), 'policy on: the owner''s own request leaves their inbox');
select t.fails(format('select decide_approval_step(%L, true, null)', (t.qk_step(:'pr_on')).id), 'cannot approve your own request');
select t.fails(format('select decide_approval(%L, true, null)', (t.qk_req(:'pr_on')).id), 'cannot approve your own request');
select generate_payroll('2026-08') as run_on \gset
select submit_for_approval('payroll_run', :'run_on') as rq_run_on \gset
select t.fails(format('select decide_approval(%L, true, null)', :'rq_run_on'), 'cannot approve your own request');
select t.fails(format('select decide_approval_step(%L, true, null)', (t.qk_step(:'run_on')).id), 'cannot approve your own request');
select t.qk_as('2');
select t.ok(t.qk_inbox(:'pr_on') and t.qk_inbox(:'run_on'), 'policy on: the other approver sees both');
select t.ok(decide_approval((t.qk_req(:'pr_on')).id, true, null) = 'approved', 'policy on: another approver decides the owner''s request');
select t.ok(decide_approval(:'rq_run_on', true, null) = 'approved', 'policy on: another approver decides the owner''s run');
select t.ok((select bool_and(on_behalf and not self_approval) from approval_steps where request_id = :'rq_run_on'),
            'policy on: another holder of approvals.override decides the owner''s run on behalf (no self-approval)');
-- the owner may still withdraw their own request
select t.qk_as('1');
select save_purchase_request(jsonb_build_object('project_id', :'p1', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'براغي', 'unit', 'علبة', 'quantity', 3, 'est_unit_price', 25)))) as pr_wd \gset
select submit_purchase_request(:'pr_wd');
select cancel_approval((t.qk_req(:'pr_wd')).id, 'سحب');
select t.ok((t.qk_req(:'pr_wd')).status = 'cancelled', 'policy on: the submitter withdraws instead');

-- off again: the 0028 behaviour returns
select set_approval_policy(false);
select submit_purchase_request(:'pr_wd');
select t.ok(decide_approval((t.qk_req(:'pr_wd')).id, true, null) = 'approved', 'policy off again: the owner self-approves (flagged)');
select set_approval_workflow(k, false) from unnest(array['purchase_request', 'payroll_run']) k;

-- ── 2. timesheets: the week shows in / out / net hours; workflow off is explicit ─
select t.qk_as('1');
select save_attendance_day(jsonb_build_array(jsonb_build_object('employee_id', :'e1', 'work_date', '2026-12-06', 'check_in', '08:00', 'check_out', '16:00')));
select save_timesheet(:'e1', '2026-12-06', jsonb_build_array(jsonb_build_object('work_date', '2026-12-06', 'project_id', :'p1', 'hours', 4))) as ts \gset
select t.ok((select (w ->> 'workflow')::boolean = false
                    and (select (d ->> 'worked_minutes')::int = 480 and (d ->> 'punches')::int = 2 and d ->> 'first_in' is not null
                                and d ->> 'last_out' is not null and (d ->> 'expected_minutes')::int = 480
                           from jsonb_array_elements(w -> 'days') d where d ->> 'work_date' = '2026-12-06')
               from (select timesheet_week(:'e1', '2026-12-06') as w) x),
            'timesheet_week: workflow off, the day 08:00–16:00 = 8 net hours (480 min)');
select t.ok(submit_timesheet(:'ts') = 'approved', 'workflow off: approved on submit');
select t.ok(t.qk_audit('timesheet.approve') @> '{"workflow": false, "direct": "no approval workflow: approved on submit"}',
            'the audit entry says why: no workflow → approved on submit');

-- ── 3. payroll cost split: the analyst's case ───────────────────────────
-- December: 8 attended hours, 4 approved on QK-P1. Default rule (0046): the base is the approved hours → 100% on QK-P1
select generate_payroll('2026-12') as run \gset
select t.ok((select count(*) = 1 and bool_and(project_id = :'p1') and sum(amount) = (select gross - other_deductions from payroll_lines where run_id = :'run')
               from payroll_run_allocation(:'run')), 'default: the whole line on the project (4 of 4 approved hours)');
select t.ok((select count(*) = 1 and bool_and(basis = 'timesheet' and hours = 4 and logged_hours = 4 and attended_hours = 8 and base_hours = 4 and pct = 100)
               from payroll_run_allocation_detail(:'run')),
            'the formula: 4 h on the project ÷ base 4 approved h = 100% (8 attended h shown)');
-- opt-in: the base is the attended hours, the unlogged 4 h go to general expense
select t.qk_as('4');
select t.fails($$select set_attendance_settings('{"timesheet_unlogged_overhead": true}')$$, 'permission denied: payroll.manage');
select t.qk_as('1');
select set_attendance_settings('{"timesheet_unlogged_overhead": true}');
select t.ok((select string_agg(coalesce(p.code, 'overhead') || '=' || a.amount, ',' order by p.code nulls last)
               from payroll_run_allocation(:'run') a left join projects p on p.id = a.project_id) = 'QK-P1=1500.00,overhead=1500.00',
            'unlogged to overhead: 4 ÷ 8 = 50% on the project (1,500), 50% general expense (1,500)');
select t.ok((select string_agg(coalesce(project_code, 'overhead') || ':' || hours || '/' || base_hours || '=' || pct, ',' order by project_code nulls last)
               from payroll_run_allocation_detail(:'run')) = 'QK-P1:4.00/8.00=50.00,overhead:4.00/8.00=50.00',
            'the formula rows: hours ÷ base = share, the overhead share = unlogged ÷ base');
select approve_payroll(:'run');
select post_payroll(:'run');
select t.ok((select count(*) = 2 and bool_and(basis = 'timesheet') and sum(amount) = 3000
                    and sum(amount) filter (where project_id is null) = 1500 and sum(amount) filter (where account_key = 'cost_labour') = 1500
               from payroll_line_allocations a join payroll_allocation_snapshots s on s.id = a.snapshot_id and s.is_current where a.run_id = :'run'),
            'posted: 1,500 project labour + 1,500 general salaries, basis timesheet');
select t.ok((select bool_and(source = 'snapshot' and base_hours = 8) from payroll_run_allocation_detail(:'run')), 'the posted formula reads the snapshot (base 8 h)');
select set_attendance_settings('{"timesheet_unlogged_overhead": false}');
select t.qk_as('3');
select t.fails(format('select payroll_run_allocation_detail(%L)', :'run'), 'permission denied: payroll.view');

\echo '  ✓ approval policy and allocation (0057): self-approval policy off (owner flagged, approver blocked) / on (owner blocked directly, on behalf and in the inbox; another approver decides; withdraw allowed), audited; timesheet week in / out / net hours and workflow off explicit; payroll split by approved hours (default, 100%) or by attended hours with the unlogged share on general expense (50 / 50), the formula preview and posted'
