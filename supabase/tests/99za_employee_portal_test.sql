-- Employee portal (0048): automatic inactive accounts, activation (service path) with the employee role and
-- branch scope, a management user keeps their role, self-only access (tables, RPCs), payslips, leave rules and
-- the manager → HR approval, letters (numbering, public verification without salary, revoke, rate limit),
-- data change applied (audited), advances (manager + finance, payroll installments), other requests,
-- announcements by audience, the manager's team only, suspension / termination / branch / e-mail sync,
-- portal and service switches, HR inbox and attention, e-mail on decisions, branch scope, tenants, permissions
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-000000000ea1', 'ess-owner@ess.test',  '{"full_name":"مالك البوابة"}'),
  ('00000000-0000-0000-0000-000000000ea2', 'ess-hr@ess.test',     '{"full_name":"موارد بشرية البوابة"}'),
  ('00000000-0000-0000-0000-000000000ea3', 'ess-fin@ess.test',    '{"full_name":"مالية البوابة"}'),
  ('00000000-0000-0000-0000-000000000ea5', 'ess-acc@ess.test',    '{"full_name":"محاسب وموظف"}'),
  ('00000000-0000-0000-0000-000000000ea6', 'ess-hrb@ess.test',    '{"full_name":"موارد فرع"}'),
  ('00000000-0000-0000-0000-000000000ea7', 'ess-owner2@ess.test', '{"full_name":"مالك شركة أخرى"}');
-- invited by the platform operator (sign-up is by invitation)
update auth.users set invited_at = now() where id in ('00000000-0000-0000-0000-000000000ea1', '00000000-0000-0000-0000-000000000ea7');

create or replace function t.ess_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-000000000ea' || p)::uuid, (select id from t.v where k = 'ess_org'))
$$;
-- service context (the API) in the given company
create or replace function t.ess_svc(p_org uuid) returns void language sql as $$
  select set_config('request.jwt.claim.role', 'service_role', false), t.act(null, p_org)
$$;
create or replace function t.ess_member(p_org uuid, p_user uuid) returns org_members language sql security definer set search_path = public as $$
  select * from org_members where org_id = p_org and user_id = p_user
$$;
create or replace function t.ess_account(p_emp uuid) returns employee_portal_accounts language sql security definer set search_path = public as $$
  select * from employee_portal_accounts where employee_id = p_emp
$$;
grant execute on all functions in schema t to authenticated, service_role, anon;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. company, members, branches, employees ────────────────────────────
select t.act('00000000-0000-0000-0000-000000000ea1', null);
insert into t.v select 'ess_org', create_organization('شركة البوابة التجريبية', 'Portal Demo Co', '309990000155303');
select id as org from t.v where k = 'ess_org' \gset
select t.ess_as('1');
select add_member('ess-hr@ess.test', 'hr', 'موارد بشرية البوابة');
select add_member('ess-fin@ess.test', 'finance_manager', 'مالية البوابة');
select add_member('ess-acc@ess.test', 'accountant', 'محاسب وموظف');
select id as hq from branches where is_default \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('ESB', 'فرع البوابة', 'Portal branch', 'ESB') returning id as bb \gset
insert into roles (org_id, key, name_ar, name_en) values (:'org', 'ess_branch_hr', 'موارد فرع', 'Branch HR');
insert into role_permissions (org_id, role_key, perm_key) select :'org', 'ess_branch_hr', key from permissions where key like 'hr.%';
select add_member('ess-hrb@ess.test', 'ess_branch_hr', 'موارد فرع');
select set_member_branches('00000000-0000-0000-0000-000000000ea6', array[:'bb']::uuid[]);
select save_notification_settings('{"enabled": true}');

select t.ok((select array_agg(perm_key) = array['ess.self'] from role_permissions where org_id = :'org' and role_key = 'employee'),
            'built-in role employee holds ess.self only');
select t.ok(exists (select 1 from role_permissions where org_id = :'org' and role_key = 'hr' and perm_key = 'hr.portal')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'admin' and perm_key = 'hr.portal')
        and not exists (select 1 from role_permissions where org_id = :'org' and role_key = 'project_manager' and perm_key not like 'projects.%'),
            'hr.portal for HR and admin; other default roles unchanged');

select save_employees(jsonb_build_array(
  jsonb_build_object('code', 'ESS-01', 'first_name_ar', 'مدير', 'last_name_ar', 'الفريق', 'first_name_en', 'Team', 'last_name_en', 'Lead',
                     'hire_date', '2022-01-01', 'email', 'ess-mgr@ess.test', 'job_title', 'مدير العمليات', 'basic_salary', 12000),
  jsonb_build_object('code', 'ESS-02', 'first_name_ar', 'سالم', 'last_name_ar', 'التجريبي', 'first_name_en', 'Salem', 'last_name_en', 'Test',
                     'hire_date', (local_today() - 100)::text, 'email', 'ess-emp@ess.test', 'job_title', 'فني', 'national_id', '1999999901',
                     'basic_salary', 6000, 'housing_allowance', 1500, 'transport_allowance', 500, 'iban', 'SA0380000000608010167519'),
  jsonb_build_object('code', 'ESS-03', 'first_name_ar', 'بلا', 'last_name_ar', 'بريد', 'hire_date', '2023-01-01', 'basic_salary', 4000),
  jsonb_build_object('code', 'ESS-04', 'first_name_ar', 'محاسب', 'last_name_ar', 'وموظف', 'hire_date', '2023-01-01', 'email', 'ess-acc@ess.test', 'basic_salary', 8000),
  jsonb_build_object('code', 'ESS-06', 'first_name_ar', 'موظف', 'last_name_ar', 'الفرع', 'hire_date', '2023-01-01', 'email', 'ess-br@ess.test', 'job_title', 'فني', 'national_id', '1999999906',
                     'basic_salary', 5000, 'branch_id', :'bb'),
  jsonb_build_object('code', 'ESS-07', 'first_name_ar', 'مغادر', 'last_name_ar', 'بتاريخ', 'hire_date', '2023-01-01', 'email', 'ess-left@ess.test', 'basic_salary', 3000),
  jsonb_build_object('code', 'ESS-08', 'first_name_ar', 'مغادر', 'last_name_ar', 'لاحقاً', 'hire_date', '2023-01-01', 'email', 'ess-later@ess.test', 'basic_salary', 3000),
  jsonb_build_object('code', 'ESS-09', 'first_name_ar', 'سجل', 'last_name_ar', 'محذوف', 'hire_date', (local_today() + 60)::text, 'email', 'ess-del@ess.test', 'basic_salary', 3000)));
select id as e1 from employees where code = 'ESS-01' \gset
select id as e2 from employees where code = 'ESS-02' \gset
select id as e3 from employees where code = 'ESS-03' \gset
select id as e4 from employees where code = 'ESS-04' \gset
select id as e6 from employees where code = 'ESS-06' \gset
select id as e7 from employees where code = 'ESS-07' \gset
select id as e8 from employees where code = 'ESS-08' \gset
select id as e9 from employees where code = 'ESS-09' \gset
insert into departments (name_ar, head_employee_id) values ('وحدة البوابة', :'e1') returning id as unit \gset
update employees set department_id = :'unit', manager_id = :'e1' where id = :'e2';
update employees set department_id = :'unit' where id = :'e1';

-- ── 2. automatic inactive accounts ──────────────────────────────────────
select t.ok((select count(*) = 8 and bool_and(status = 'inactive' and user_id is null) from employee_portal_accounts
              where org_id = :'org'), 'every new employee got an inactive portal account');
select t.ok((select branch_id = :'bb' from employee_portal_accounts where employee_id = :'e6')
        and (select branch_id = :'hq' from employee_portal_accounts where employee_id = :'e2'), 'the account carries the employee branch');
select t.ok(not exists (select 1 from employees e where not exists (select 1 from employee_portal_accounts a where a.employee_id = e.id)),
            'no employee in the database is without an account (backfill + trigger)');
select t.fails($$insert into employee_portal_accounts (employee_id, org_id) values (gen_random_uuid(), gen_random_uuid())$$, 'permission denied');

-- ── 3. no access before activation; activation through the service path only ─
reset role;      -- the invitation creates the login (GoTrue)
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000ea9', 'ess-emp@ess.test');
set role authenticated;
select t.ess_as('9');
select t.fails($$select my_profile()$$, 'not linked to an active employee portal account');
select t.ok((select not (my_portal_status() ->> 'linked')::boolean), 'not linked before activation');
select t.ess_as('2');
select t.fails(format('select portal_activate_account(%L)', :'e2'), 'permission denied for function');
select t.fails(format('update employees set user_id = %L where id = %L', '00000000-0000-0000-0000-000000000ea9', :'e2'), 'تفعيل حساب البوابة');

reset role; set role service_role;
select t.ess_svc(:'org');
select t.fails(format('select portal_activate_account(%L, %L)', :'e3', '00000000-0000-0000-0000-000000000ea2'), 'no valid e-mail');
select t.fails(format('select portal_activate_account(%L, %L)', :'e1', '00000000-0000-0000-0000-000000000ea2'), 'send the invitation first');
select portal_activate_account(:'e2', '00000000-0000-0000-0000-000000000ea2') ->> 'role' as r2 \gset
reset role;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000ea4', 'ess-mgr@ess.test'),
  ('00000000-0000-0000-0000-000000000eaa', 'ess-br@ess.test'), ('00000000-0000-0000-0000-000000000eab', 'ess-left@ess.test'),
  ('00000000-0000-0000-0000-000000000eac', 'ess-later@ess.test'), ('00000000-0000-0000-0000-000000000ead', 'ess-del@ess.test');
set role service_role;
select portal_activate_account(:'e1', '00000000-0000-0000-0000-000000000ea2');
select t.fails(format('select portal_activate_account(%L, %L)', :'e4', '00000000-0000-0000-0000-000000000ea2'), 'only the company owner');
select portal_activate_account(:'e4', '00000000-0000-0000-0000-000000000ea1') as acc4 \gset
select portal_activate_account(id, '00000000-0000-0000-0000-000000000ea2') from employees where id in (:'e6', :'e7', :'e8', :'e9');
reset role; set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);

select t.ok(:'r2' = 'employee', 'activation returns the employee role');
select t.ok((select role_key = 'employee' and active and default_branch_id = :'hq' and branch_ids = array[:'hq']::uuid[] and not is_owner
               from t.ess_member(:'org', '00000000-0000-0000-0000-000000000ea9')),
            'membership: role employee, scoped to the employee branch');
select t.ok((select status = 'active' and user_id = '00000000-0000-0000-0000-000000000ea9' and activated_by = '00000000-0000-0000-0000-000000000ea2'
               from t.ess_account(:'e2')), 'account active, activated by HR');
select t.ok((select branch_ids = array[:'bb']::uuid[] and default_branch_id = :'bb' from t.ess_member(:'org', '00000000-0000-0000-0000-000000000eaa')),
            'a branch employee is scoped to that branch');
select t.ok((:'acc4'::jsonb ->> 'kept_role')::boolean and (select role_key = 'accountant' and branch_ids is null from t.ess_member(:'org', '00000000-0000-0000-0000-000000000ea5')),
            'a management user who is an employee keeps role and branch access');
select t.ess_as('1');
select t.ok(exists (select 1 from audit_log where org_id = :'org' and action = 'portal.activate' and entity_id = :'e2'
                       and actor_id = '00000000-0000-0000-0000-000000000ea2'), 'activation audited with the HR actor');

-- ── 3b. sign-up stays invite-only for a self-service login ─────────────
reset role;
select signup_open as was_open from platform_settings \gset
update platform_settings set signup_open = false;
update auth.users set invited_at = now() where id = '00000000-0000-0000-0000-000000000ea9';   -- GoTrue marks the portal invitation
set role authenticated;
select t.ess_as('9');
select t.ok(not can_create_organization(), 'a portal-only employee may not create a company');
select t.fails($$select create_organization('شركة موظف', null, null, null, null)$$, 'invitation only');
select t.ess_as('5');
select t.ok(can_create_organization(), 'a management user who is also an employee: unchanged');
reset role;
update platform_settings set signup_open = :'was_open';
set role authenticated;
select t.ess_as('1');
select t.ok(exists (select 1 from audit_log where action = 'portal.activate' and entity_id = :'e4'
                       and actor_id = '00000000-0000-0000-0000-000000000ea1'), 'linking the accountant login: by the owner');

-- ── 4. self-only access ─────────────────────────────────────────────────
select t.ess_as('9');
select t.ok((my_portal_status() ->> 'linked')::boolean and (my_portal_status() ->> 'portal_only')::boolean, 'the employee is linked, portal only');
select t.ok((my_profile() ->> 'code') = 'ESS-02' and (my_profile() ->> 'iban_masked') like 'SA03%7519' and (my_profile() ->> 'iban_masked') not like '%80000000608%',
            'my profile: own record, IBAN masked');
select t.ok((select count(*) = 0 from employees), 'employees table: nothing');
select t.ok((select count(*) = 0 from employee_pay), 'employee_pay: nothing');
select t.ok((select count(*) = 0 from payroll_lines) and (select count(*) = 0 from payroll_runs), 'payroll: nothing');
select t.ok((select count(*) = 0 from invoices) and (select count(*) = 0 from journal_entries) and (select count(*) = 0 from projects), 'invoices, journals, projects: nothing');
select t.ok((select count(*) = 0 from leave_requests) and (select count(*) = 0 from departments) and (select count(*) = 0 from audit_log), 'leave, units, audit: nothing');
select t.ok((select count(*) = 0 from ess_requests) and (select count(*) = 0 from ess_letters) and (select count(*) = 0 from employee_portal_accounts)
        and (select count(*) = 0 from employee_advances) and (select count(*) = 0 from announcements), 'portal tables: nothing directly');
select t.ok((select count(*) = 1 from org_members), 'members: only my own membership');
select t.ok((select count(*) = 0 from lookup_employees()) and (select count(*) = 0 from global_search('سالم')), 'lookups and search: nothing');
select t.ok((select count(*) = 0 from attention_items()), 'attention: nothing');
select t.fails('select ess_inbox()', 'permission denied: hr.view');
select t.fails(format('select employee_eosb(%L)', :'e1'), 'employee not found');
select t.ok(leave_balance(:'e1') is null, 'another employee leave balance: nothing');
select t.ess_as('5');
select t.ok((my_portal_status() ->> 'linked')::boolean and not (my_portal_status() ->> 'portal_only')::boolean and (my_profile() ->> 'code') = 'ESS-04',
            'the accountant is linked and keeps the management shell');

-- ── 5. guarded changes on the employee record ───────────────────────────
select t.ess_as('2');
select t.fails(format('update employees set email = %L where id = %L', 'ess-new@ess.test', :'e2'), 'portal login');
update employees set phone = '0500000001' where id = :'e3';      -- other edits unaffected
reset role; set role service_role; select t.ess_svc(:'org');
select portal_change_email(:'e2', 'ess-emp2@ess.test', '00000000-0000-0000-0000-000000000ea2');
reset role; set role authenticated; select set_config('request.jwt.claim.role', 'authenticated', false);
select t.ess_as('1');
select t.ok((select email = 'ess-emp2@ess.test' from employees where id = :'e2')
        and (select email = 'ess-emp2@ess.test' from t.ess_member(:'org', '00000000-0000-0000-0000-000000000ea9')), 'e-mail changed through the service path');

-- ── 6. advances (before payroll, so the run deducts the installment) ────
select t.ess_as('9');
select t.fails($$select my_request_create('advance', null, '{"amount": 100000, "months": 3}')$$, 'exceeds');
select t.fails($$select my_request_create('advance', null, '{"amount": 3000, "months": 99}')$$, 'months');
select my_request_create('advance', null, '{"amount": 3000, "months": 3, "reason": "ظرف عائلي"}') as adv_req \gset
select t.fails($$select my_request_create('advance', null, '{"amount": 500, "months": 1}')$$, 'open advance');
select t.ess_as('4');
select t.ok((select count(*) = 1 from my_approvals() where doc_type = 'ess_request' and doc_id = :'adv_req'), 'the manager has the advance step');
select step_id as adv_s1 from my_approvals() where doc_id = :'adv_req' \gset
select t.ok((select jsonb_path_exists(approval_step_details(:'adv_s1'), '$[*] ? (@.key == "amount")')), 'the manager sees the request details');
select t.ok(decide_approval_step(:'adv_s1', true) = 'pending', 'manager approves → finance next');
select t.ess_as('3');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'adv_req'), true) = 'approved', 'finance approves');
select t.ess_as('2');
select id as adv from employee_advances where request_id = :'adv_req' \gset
select t.ok((select status = 'approved' and amount = 3000 and installment = 1000 and months = 3 from employee_advances where id = :'adv'), 'the advance is recorded');
select t.ok((select status = 'approved' and result_id = :'adv' from ess_requests where id = :'adv_req'), 'request approved, linked to the advance');
select record_advance(:'adv', local_today(), to_char(local_today(), 'YYYY-MM'));
select t.ok((select status = 'active' from employee_advances where id = :'adv'), 'payroll recorded the payment');

-- ── 7. payslips ─────────────────────────────────────────────────────────
select t.ess_as('2');
select generate_payroll(to_char(local_today(), 'YYYY-MM')) as run \gset
select t.ok(apply_advance_installments(:'run') = 1, 'one employee with an installment');
select t.ok((select advance_deduction = 1000 from payroll_lines where run_id = :'run' and employee_id = :'e2'), 'the installment is in the run');
select t.ess_as('9');
select t.ok((select count(*) = 0 from my_payslips()), 'a draft run is not a payslip');
select t.ess_as('3');
select approve_payroll(:'run');
select post_payroll(:'run');
select t.ok((select status = 'settled' from employee_advances where id = :'adv') is false, 'not settled after one installment');
select t.ess_as('9');
select line_id as my_line from my_payslips() \gset
select t.ok((select count(*) = 1 from my_payslips()), 'one payslip');
select t.ok((select (payslip_document(:'my_line') -> 'line' ->> 'advance_deduction')::numeric = 1000
                and (payslip_document(:'my_line') -> 'employee' ->> 'code') = 'ESS-02'), 'payslip detail with the advance deduction');
select t.ok((select (x ->> 'recovered')::numeric = 1000 and (x ->> 'remaining')::numeric = 2000 from jsonb_array_elements(my_advances()) x), 'advance: 1,000 recovered');
select t.ess_as('1');
select id as other_line from payroll_lines where run_id = :'run' and employee_id = :'e1' \gset
select t.ess_as('9');
select t.fails(format('select payslip_document(%L)', :'other_line'), 'payslip not found');
select t.ess_as('2');
select t.ok((payslip_document(:'my_line') -> 'employee' ->> 'code') = 'ESS-02', 'HR with hr.salaries reads the payslip');
select t.ess_as('5');
select t.fails(format('select payslip_document(%L)', :'my_line'), 'payslip not found');

-- ── 8. leave ────────────────────────────────────────────────────────────
select t.ess_as('9');
select t.fails(format($$select my_leave_request('annual', %L, %L)$$, local_today() + 10, local_today() + 25), 'not enough annual leave balance');
select t.fails(format($$select my_leave_request('sick', %L, %L)$$, local_today() + 5, local_today() + 3), 'end date is before');
select t.fails(format($$select my_leave_request('vacation', %L, %L)$$, local_today() + 5, local_today() + 6), 'unknown leave type');
select my_leave_request('sick', local_today() + 5, local_today() + 6, 'مراجعة طبية') as lv1 \gset
select t.fails(format($$select my_leave_request('unpaid', %L, %L)$$, local_today() + 6, local_today() + 8), 'overlap');
select my_leave_request('annual', local_today() + 20, local_today() + 21) as lv2 \gset
select my_leave_request('unpaid', local_today() + 40, local_today() + 40) as lv3 \gset
select t.ok((select (x ->> 'step_name_ar') = 'المدير المباشر' from jsonb_array_elements(my_leave_overview() -> 'history') x where (x ->> 'id')::uuid = :'lv1'),
            'the leave waits for the direct manager');
select t.ok(((my_leave_overview() -> 'annual' ->> 'pending')::numeric = 2), 'pending annual days counted');
select my_leave_cancel(:'lv2');
select t.ok((select x ->> 'status' = 'cancelled' from jsonb_array_elements(my_leave_overview() -> 'history') x where (x ->> 'id')::uuid = :'lv2'), 'withdrawn');
select t.fails(format('select my_leave_cancel(%L)', :'lv2'), 'pending leave request not found');
-- the manager decides first, then HR
select t.ess_as('4');
select t.ok((select count(*) = 1 from my_team()) and (select name_ar = 'سالم التجريبي' from my_team()), 'the manager team: one employee');
select t.ok((select count(*) >= 2 from jsonb_array_elements(my_team_requests()))
        and (select bool_and(x ->> 'employee_code' = 'ESS-02') from jsonb_array_elements(my_team_requests()) x), 'the manager sees only the team requests');
select step_id as lv1_s1 from my_approvals() where doc_type = 'leave_request' and doc_id = :'lv1' \gset
select t.ok(decide_approval_step(:'lv1_s1', true) = 'pending', 'manager approves the leave');
select t.ess_as('2');
select t.ok((select status = 'pending' from leave_requests where id = :'lv1'), 'still pending for HR');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'lv1'), true) = 'approved', 'HR approves');
select t.ok((select status = 'approved' and decided_by = '00000000-0000-0000-0000-000000000ea2' from leave_requests where id = :'lv1'), 'leave approved');
-- HR decides a portal leave from the leave screen: the approval request closes too
select decide_leave(:'lv3', false);
select t.ok((select status = 'rejected' from approval_requests where doc_type = 'leave_request' and doc_id = :'lv3')
        and not exists (select 1 from approval_steps s join approval_requests r on r.id = s.request_id where r.doc_id = :'lv3' and s.status = 'pending'),
            'decide_leave closes the approval request');
select t.ess_as('4');
select t.ok(not exists (select 1 from my_approvals() where doc_id = :'lv3'), 'nothing left for the manager');
-- the employee of another unit does not reach this manager
select t.ess_as('5');
select my_leave_request('annual', local_today() + 50, local_today() + 51) as lv4 \gset
select t.ess_as('4');
select t.ok(not exists (select 1 from jsonb_array_elements(my_team_requests()) x where (x ->> 'id')::uuid = :'lv4')
        and not exists (select 1 from my_approvals() where doc_id = :'lv4'), 'not the manager of the accountant');

-- ── 9. letters ──────────────────────────────────────────────────────────
select t.ess_as('2');
select save_ess_settings('{"signer_name": "مسؤول الموارد", "signer_title": "مدير الموارد البشرية", "max_pending_letters": 2}');
select t.ess_as('9');
select t.fails($$select my_request_create('letter', 'experience', '{}')$$, 'service has ended');
select my_request_create('letter', 'salary', '{"lang": "ar", "include_salary": true, "addressee": "البنك التجريبي"}') as ltr_req1 \gset
select my_request_create('letter', 'employment', '{"lang": "en"}') as ltr_req2 \gset
select t.fails($$select my_request_create('letter', 'to_whom', '{}')$$, 'pending letter requests');
select t.ess_as('2');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'ltr_req1'), true) = 'approved', 'HR approves the salary letter');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'ltr_req2'), true) = 'approved', 'HR approves the employment letter');
select id as ltr1, token as tok1 from ess_letters where request_id = :'ltr_req1' \gset
select t.ok((select number = 'LTR-00001' and include_salary and (salary ->> 'total')::numeric = 8000 and signer_name = 'مسؤول الموارد'
               and length(token) = 32 and status = 'valid' from ess_letters where id = :'ltr1'), 'letter LTR-00001 with the salary snapshot and signer');
select t.ok((select number = 'LTR-00002' and not include_salary and salary is null and lang = 'en' from ess_letters where request_id = :'ltr_req2'),
            'LTR-00002 without salary');
select t.ess_as('1');
select t.ok(exists (select 1 from audit_log where org_id = :'org' and action = 'ess.letter.issue' and entity_id = :'ltr1'), 'issue audited');
select t.ess_as('9');
select t.ok((select count(*) = 2 from my_letters()), 'my letters');
select t.ok((letter_document(:'ltr1') ->> 'number') = 'LTR-00001', 'the employee prints their letter');
select t.ess_as('4');
select t.fails(format('select letter_document(%L)', :'ltr1'), 'letter not found');
select t.ess_as('6');
select t.fails(format('select letter_document(%L)', :'ltr1'), 'letter not found');
-- public verification: no sign-in, no salary
reset role;
grant usage on schema t to anon;
set role anon;
select set_config('request.jwt.claim.role', 'anon', false); select t.act(null, null);
select t.ok((select (v ->> 'found')::boolean and (v ->> 'valid')::boolean and v ->> 'number' = 'LTR-00001' and v ->> 'employee_name_ar' = 'سالم التجريبي'
                    and v ->> 'company_name_ar' = 'شركة البوابة التجريبية' and v ->> 'letter_type' = 'salary'
                    and not (v ? 'salary') and v::text not like '%8000%' and v::text not like '%1999999901%'
               from (select verify_letter(:'tok1') as v) x), 'verification: valid, names only, no salary or ID');
select t.ok(not (verify_letter('0123456789abcdef0123456789abcdef') ->> 'found')::boolean and not (verify_letter('x') ->> 'found')::boolean, 'unknown token');
select t.ok((select count(*) = 0 from ess_letters), 'anon reads no letter rows');
select t.fails('select my_profile()', 'permission denied');
reset role; set role authenticated; select set_config('request.jwt.claim.role', 'authenticated', false);
select t.ess_as('5');
select t.fails(format('select revoke_letter(%L, %L)', :'ltr1', 'x'), 'permission denied: hr.manage');
select t.ess_as('2');
select t.fails(format('select revoke_letter(%L, %L)', :'ltr1', ''), 'needs a reason');
select revoke_letter(:'ltr1', 'صدر بالخطأ');
select t.ok((select not (v ->> 'valid')::boolean and v ->> 'status' = 'revoked' from (select verify_letter(:'tok1') as v) x), 'revoked letter verifies as revoked');

-- ── 10. data change (IBAN → hr.salaries), other request ─────────────────
select t.ess_as('9');
select t.fails($$select my_request_create('data_change', null, '{"iban": "SA12"}')$$, 'invalid IBAN');
select t.fails($$select my_request_create('data_change', null, '{}')$$, 'nothing to change');
select my_request_create('data_change', null, '{"phone": "0555000111", "address": "حي تجريبي", "emergency_contact_name": "قريب", "iban": "SA44 2000 0001 2345 6789 1234"}') as dc \gset
select t.fails($$select my_request_create('data_change', null, '{"phone": "0555000222"}')$$, 'pending data change');
select t.ok((select (x -> 'payload' ->> 'iban') like 'SA44%1234' and (x -> 'payload' ->> 'iban') not like '%200000012345%'
               from jsonb_array_elements(my_requests()) x where (x ->> 'id')::uuid = :'dc'), 'my requests show the IBAN masked');
select t.ess_as('6');
select t.ok(not exists (select 1 from ess_requests where id = :'dc'), 'branch HR: not in their branch');
select t.ess_as('2');
select t.ok((select approver_perm = 'hr.salaries' from approval_steps s join approval_requests r on r.id = s.request_id where r.doc_id = :'dc'),
            'an IBAN change needs hr.salaries');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'dc'), true) = 'approved', 'HR approves the data change');
select t.ok((select phone = '0555000111' and address = 'حي تجريبي' and emergency_contact_name = 'قريب' from employees where id = :'e2')
        and (select iban = 'SA4420000001234567891234' from employee_pay where employee_id = :'e2'), 'the change is applied');
select t.ess_as('1');
select t.ok((select details -> 'changes' -> 'iban' ->> 'to' like 'SA44%1234' and details::text not like '%200000012345%'
               from audit_log where org_id = :'org' and action = 'ess.data_change.apply'), 'audited with the IBAN masked');
select t.ess_as('9');
select my_request_create('other', 'تقنية', '{"text": "أحتاج حساب بريد"}') as oth \gset
select my_request_create('other', 'سكن', '{"text": "طلب بدل"}') as oth2 \gset
select my_request_cancel(:'oth2');
select t.ok((select x ->> 'status' = 'cancelled' from jsonb_array_elements(my_requests()) x where (x ->> 'id')::uuid = :'oth2'), 'request withdrawn');
select t.fails($$select my_request_create('other', 'x', '{}')$$, 'write what you need');

-- ── 11. HR inbox, attention, e-mail on decisions ────────────────────────
select t.ess_as('2');
select t.ok((select count(*) >= 2 from jsonb_array_elements(ess_inbox('pending'))), 'HR inbox: pending requests');
select t.ok((select count(*) = 1 from jsonb_array_elements(ess_inbox(null, 'advance'))), 'filter by kind');
select t.ok((select count = (select count(*) from jsonb_array_elements(ess_inbox('pending'))) from attention_items() where kind = 'ess_requests_pending'),
            'attention: employee requests waiting');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'oth'), false, 'يُطلب من التقنية مباشرة') = 'rejected', 'HR rejects with a reason');
select t.ok((select status = 'rejected' and decision_note = 'يُطلب من التقنية مباشرة' from ess_requests where id = :'oth'), 'request rejected with the reason');
select t.ess_as('1');
select t.ok(exists (select 1 from notification_outbox where org_id = :'org' and kind = 'ess_decision' and to_address = 'ess-emp2@ess.test'
                       and data ->> 'status' = 'rejected'), 'the employee is e-mailed the decision');
select t.ok(exists (select 1 from notification_outbox where org_id = :'org' and kind = 'approval_request'), 'approvers are e-mailed new requests');
select t.ess_as('9');
select t.ok((select x ->> 'decision_note' = 'يُطلب من التقنية مباشرة' from jsonb_array_elements(my_requests()) x where (x ->> 'id')::uuid = :'oth'), 'the employee sees the reason');

-- ── 12. announcements by audience ───────────────────────────────────────
select t.ess_as('2');
insert into announcements (title, body) values ('للجميع', 'نص');
insert into announcements (title, audience, branch_id) values ('لفرع البوابة', 'branch', :'bb');
insert into announcements (title, audience, unit_id) values ('لوحدة البوابة', 'unit', :'unit');
insert into announcements (title, publish_on, expire_on) values ('منتهي', local_today() - 10, local_today() - 1);
insert into announcements (title, publish_on) values ('لاحقاً', local_today() + 3);
select t.fails($$insert into announcements (title, audience) values ('x', 'branch')$$, 'violates check');
select t.ess_as('6');
select t.fails($$insert into announcements (title) values ('للكل من الفرع')$$, 'branch access denied');
insert into announcements (title, audience, branch_id) values ('من موارد الفرع', 'branch', :'bb');
select t.ess_as('9');
select t.ok((select array_agg(title order by title) = (select array_agg(x order by x) from unnest(array['لوحدة البوابة', 'للجميع']) x) from my_announcements()),
            'HQ employee in the unit: all + unit');
select t.ok(jsonb_array_length(my_portal_home() -> 'announcements') = 2, 'home shows them');
select t.act('00000000-0000-0000-0000-000000000eaa', :'org');
select t.ok((select array_agg(title order by title) = (select array_agg(x order by x) from unnest(array['لفرع البوابة', 'للجميع', 'من موارد الفرع']) x) from my_announcements()),
            'branch employee: all + branch');

-- ── 13. home ────────────────────────────────────────────────────────────
select t.ess_as('9');
select t.ok((select h -> 'employee' ->> 'code' = 'ESS-02' and (h ->> 'next_payday')::date >= local_today() and (h -> 'leave') ? 'balance'
                    and (h -> 'last_payslip' ->> 'line_id')::uuid = :'my_line' and not (h ->> 'is_manager')::boolean
               from (select my_portal_home() as h) x), 'home: greeting data, payday, leave, last payslip');
select t.ok((select last_seen_at is not null from t.ess_account(:'e2')), 'last visit recorded');
select t.ess_as('4');
select t.ok((my_portal_home() ->> 'is_manager')::boolean, 'the manager home shows «فريقي»');

-- ── 14. switches ────────────────────────────────────────────────────────
select t.ess_as('2');
select save_ess_settings('{"services": {"letters": false}}');
select t.ess_as('9');
select t.fails($$select my_request_create('letter', 'employment', '{}')$$, 'service is turned off');
select t.ok((my_profile() ->> 'code') = 'ESS-02', 'other services still on');
select t.ess_as('2');
select save_ess_settings('{"enabled": false}');
select t.ess_as('9');
select t.fails('select my_profile()', 'turned off');
select t.ess_as('2');
select save_ess_settings('{"enabled": true, "services": {"letters": true}}');

-- ── 15. suspension, termination, branch and delete sync ─────────────────
select t.ess_as('5');
select t.fails(format('select portal_set_account_status(%L, %L)', :'e2', 'suspended'), 'permission denied: hr.portal');
select t.ess_as('6');
select t.fails(format('select portal_set_account_status(%L, %L)', :'e2', 'suspended'), 'employee not found');
select t.ok((select count(*) = 1 and bool_and(employee_id = :'e6') from employee_portal_accounts), 'branch HR sees the accounts of their branch only');
select t.ess_as('2');
select t.ok(portal_set_account_status(:'e2', 'suspended', 'تحقيق إداري') = 'suspended', 'HR suspends');
select t.ok((select not active from t.ess_member(:'org', '00000000-0000-0000-0000-000000000ea9')), 'the membership is inactive');
select t.ess_as('9');
select t.fails('select my_profile()', 'not linked');
select t.ok((select count(*) = 0 from my_organizations()), 'no company for a suspended employee');
select t.ess_as('2');
select t.ok(portal_set_account_status(:'e2', 'active') = 'active', 'HR reactivates');
select t.ess_as('9');
select t.ok((my_profile() ->> 'code') = 'ESS-02', 'access back');
-- suspending a management user's portal access keeps their management access
select t.ess_as('2');
select portal_set_account_status(:'e4', 'suspended');
select t.ess_as('5');
select t.ok(not (my_portal_status() ->> 'linked')::boolean and has_perm('accounting.view'), 'the accountant keeps the management role');
-- branch change
select t.ess_as('1');
update employees set branch_id = :'bb' where id = :'e2';
select t.ok((select branch_id = :'bb' from t.ess_account(:'e2'))
        and (select default_branch_id = :'bb' and branch_ids = array[:'bb']::uuid[] from t.ess_member(:'org', '00000000-0000-0000-0000-000000000ea9')),
            'branch change: account and membership follow');
select t.ess_as('1');
update employees set branch_id = :'hq' where id = :'e2';
-- termination by status, by a past date, and by the daily job
update employees set status = 'terminated', termination_date = local_today(), termination_reason = 'resignation' where id = :'e6';
select t.ok((select status = 'suspended' and deactivation_reason = 'terminated' from t.ess_account(:'e6'))
        and (select not active from t.ess_member(:'org', '00000000-0000-0000-0000-000000000eaa')), 'terminated → suspended');
update employees set termination_date = local_today() - 1 where id = :'e7';
select t.ok((select status = 'suspended' from t.ess_account(:'e7')), 'termination date passed → suspended');
update employees set termination_date = local_today() + 5 where id = :'e8';
select t.ok((select status = 'active' from t.ess_account(:'e8')), 'a future termination date keeps the account');
select t.ess_as('2');
select t.fails(format('select portal_set_account_status(%L, %L)', :'e6', 'active'), 'terminated employee');
reset role; set role service_role; select t.ess_svc(null);
select t.ok(portal_suspend_leavers(local_today() + 10) >= 1, 'the daily job suspends leavers');
reset role; set role authenticated; select set_config('request.jwt.claim.role', 'authenticated', false);
select t.ess_as('1');
select t.ok((select status = 'suspended' from t.ess_account(:'e8')), 'the leaver of next week is suspended by the job');
select t.ess_as('2');
select hr_issue_letter(:'e6', 'experience', 'ar') as exp_letter \gset
select t.ok((select letter_type = 'experience' and number like 'LTR-%' from ess_letters where id = :'exp_letter'), 'HR issues an experience letter for a leaver');
-- delete
select t.ess_as('1');
delete from employees where id = :'e9';
select t.ok((select not active from t.ess_member(:'org', '00000000-0000-0000-0000-000000000ead'))
        and (select t.ess_account(:'e9')) is null, 'deleted employee: membership off, account removed');

-- ── 16. attendance (0046) for «حضوري», and nothing of 0046 dropped by 0048 ──
select t.ess_as('9');
select t.ok((select count(*) >= 1 from my_attendance(local_today() - 6, local_today())), 'the portal employee reads their own attendance');
select t.ok((select count(*) = 1 from my_attendance_summary(to_char(local_today(), 'YYYY-MM'))), 'and the month summary');
select t.ok((select count(*) = 0 from attendance_punches), 'but no attendance table directly');
select t.ess_as('1');
select t.ok((select count(*) = 4 from permissions where key in ('attendance.view', 'attendance.manage', 'timesheets.approve', 'attendance.devices')),
            'attendance permissions still exist');
select t.ok(exists (select 1 from role_permissions where org_id = :'org' and role_key = 'hr' and perm_key = 'attendance.manage'), 'HR keeps attendance.manage');
select t.ok((select d like '%timesheets_waiting%' and d like '%employees_absent%' and d like '%purchase_requests_pending%' and d like '%ess_requests_pending%'
               from (select pg_get_functiondef('attention_items'::regproc) as d) x), 'attention kinds of 0044 / 0046 kept, the portal kind added');
select t.ok((select count(*) = 3 from permissions where key in ('assets.view', 'assets.manage', 'assets.depreciate'))
        and (select count(*) >= 4 from permissions where module = 'purchasing'),   -- 0057 adds purchasing.receive
            'fixed-asset and purchasing permissions still exist');
select t.ok((select d like '%depreciation_not_run%' and d like '%asset_bill_lines_unregistered%' and d like '%assets_no_custodian%'
                    and d like '%purchase_orders_overdue%' and d like '%received_not_billed%'
               from (select pg_get_functiondef('attention_items'::regproc) as d) x), 'fixed-asset and purchasing attention kinds kept');
select t.ok(_approval_doc_view_perm('timesheet') = 'attendance.view' and _approval_doc_view_perm('ess_request') = 'hr.view'
        and _approval_doc_view_perm('purchase_order') = 'purchasing.view', 'approval document types of 0044 / 0046 kept');

-- ── 17. tenants ─────────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-000000000ea7', null);
insert into t.v select 'ess_org2', create_organization('شركة أخرى للبوابة', 'Other Portal Co', '309990000166303');
select id as org2 from t.v where k = 'ess_org2' \gset
select t.act('00000000-0000-0000-0000-000000000ea7', :'org2');
select t.ok((select count(*) = 1 from role_permissions where org_id = :'org2' and role_key = 'employee'), 'a new company gets the employee role');
select save_employees('[{"code": "ESS-B1", "first_name_ar": "موظف", "last_name_ar": "الشركة الثانية", "hire_date": "2023-01-01", "email": "ess-b1@ess.test"}]');
select t.ok((select count(*) = 1 and bool_and(status = 'inactive') from employee_portal_accounts), 'the other company sees only its account');
select t.ok((select count(*) = 0 from jsonb_array_elements(ess_inbox())), 'and none of the first company requests');
select t.fails(format('select letter_document(%L)', :'ltr1'), 'letter not found');
select t.fails(format('select payslip_document(%L)', :'my_line'), 'payslip not found');
select t.ess_as('9');
select t.act('00000000-0000-0000-0000-000000000ea9', :'org2');
select t.fails('select my_profile()', 'not linked');
reset role; set role service_role; select t.ess_svc(:'org2');
select t.fails(format('select portal_activate_account(%L)', :'e2'), 'employee not found');
reset role; set role authenticated; select set_config('request.jwt.claim.role', 'authenticated', false);

\echo '  ✓ employee portal: inactive accounts on every employee, activation by the server (employee role, branch scope, management role kept), self-only reads, payslips, leave rules + manager → HR, letters (LTR numbering, verification without salary, revoke, limit), data change (IBAN via hr.salaries, audited), advances (manager + finance, payroll installment), other requests, announcements, team only, suspension / termination / branch / e-mail / delete sync, switches, inbox + attention + e-mail, branch scope, tenants, permissions'
