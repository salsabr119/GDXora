-- Attendance (0046): status computation (late, early leave, overtime, weekend, holiday, Ramadan hours, leave,
-- absent, incomplete), idempotent import, the API punch function, timesheet cap and approval (project managers,
-- never the submitter), payroll (absence → unpaid days, overtime pay, optional late deduction, cost allocation by
-- timesheet hours with identical totals and the % fallback), attention items, signed mobile punches (single
-- device, revoke / re-register, approval mode, nonce single use / expiry, geofence, accuracy, mock location,
-- impossible travel, clock skew, review), branch-restricted user, tenant isolation, permissions
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-000000000ca1', 'att-owner@att.test',  '{"full_name":"مالك الحضور"}'),
  ('00000000-0000-0000-0000-000000000ca2', 'att-hr@att.test',     '{"full_name":"موارد الحضور"}'),
  ('00000000-0000-0000-0000-000000000ca3', 'att-pm1@att.test',    '{"full_name":"مدير المشروع الأول"}'),
  ('00000000-0000-0000-0000-000000000ca4', 'att-field@att.test',  '{"full_name":"فني الموقع"}'),
  ('00000000-0000-0000-0000-000000000ca5', 'att-branch@att.test', '{"full_name":"موارد الفرع"}'),
  ('00000000-0000-0000-0000-000000000ca6', 'att-other@att.test',  '{"full_name":"مالك شركة أخرى"}'),
  ('00000000-0000-0000-0000-000000000ca7', 'att-pm2@att.test',    '{"full_name":"مدير المشروع الثاني"}'),
  ('00000000-0000-0000-0000-000000000ca8', 'att-sales@att.test',  '{"full_name":"مبيعات الحضور"}');

create or replace function t.att_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-000000000ca' || p)::uuid, (select id from t.v where k = 'att_org'))
$$;
-- the API server (service role) in a company
create or replace function t.att_svc(p_org uuid) returns void language sql as $$
  select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claim.role', 'service_role', false),
         set_config('request.headers', json_build_object('x-org-id', p_org)::text, false)
$$;
-- one computed day (whatever the caller may read)
create or replace function t.att_day(p_emp uuid, p_day date) returns jsonb language sql security definer set search_path = public as $$
  select to_jsonb(a) from _attendance_days((select org_id from employees where id = p_emp), p_day, p_day, array[p_emp]) a
$$;
-- the computed day contains these values
create or replace function t.att_is(p_emp uuid, p_day date, p jsonb) returns boolean language plpgsql as $$
declare d jsonb := t.att_day(p_emp, p_day);
begin
  if d @> p then return true; end if;
  raise exception 'day % of %: expected % but got %', p_day, p_emp, p, d;
end $$;
grant execute on all functions in schema t to authenticated, service_role;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. company, roles, master data ──────────────────────────────────────
select t.act('00000000-0000-0000-0000-000000000ca1', null);
insert into t.v select 'att_org', create_organization('شركة الحضور التجريبية', 'Attendance Demo Co');
select t.att_as('1');
select id as org from organizations where id = (select id from t.v where k = 'att_org') \gset
select add_member('att-hr@att.test', 'hr', 'موارد الحضور');
select add_member('att-pm1@att.test', 'project_manager', 'مدير المشروع الأول');
select add_member('att-pm2@att.test', 'project_manager', 'مدير المشروع الثاني');
select add_member('att-field@att.test', 'viewer', 'فني الموقع');
select add_member('att-sales@att.test', 'sales', 'مبيعات الحضور');
insert into roles (org_id, key, name_ar, name_en) values (:'org', 'custom_att_branch', 'موارد فرع', 'Branch HR');
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'custom_att_branch', key from permissions where key like 'attendance.%' or key in ('hr.view', 'hr.manage', 'projects.view');
select add_member('att-branch@att.test', 'custom_att_branch', 'موارد الفرع');

select t.ok((select count(*) = 4 from permissions where module = 'attendance'), 'four attendance permissions');
select t.ok(exists (select 1 from role_permissions where org_id = :'org' and role_key = 'hr' and perm_key = 'attendance.manage')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'admin' and perm_key = 'attendance.devices')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'admin' and perm_key = 'timesheets.approve')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'viewer' and perm_key = 'attendance.view')
        and not exists (select 1 from role_permissions where org_id = :'org' and role_key = 'hr' and perm_key = 'attendance.devices')
        and not exists (select 1 from role_permissions where org_id = :'org' and role_key = 'project_manager' and perm_key not like 'projects.%'),
            'default roles: HR views and manages attendance, admin everything, viewer views, project manager projects.* only');
select t.ok((select count(*) = 2 from public_holidays where org_id = :'org'
               and to_char(start_date, 'MM-DD') in ('02-22', '09-23')), 'a new company gets Founding Day and National Day of the current year');
select t.ok((select not payroll_enabled and overtime_rate = 1.5 and not late_deduction and geo_max_accuracy_m = 100
               from attendance_settings where org_id = :'org'), 'default settings: attendance not in payroll, 1.5 overtime, no late deduction');

select id as hq from branches where is_default \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('ATB', 'فرع الحضور', 'Attendance branch', 'ATB') returning id as bb \gset
select set_member_branches('00000000-0000-0000-0000-000000000ca5', array[:'bb']::uuid[]);

insert into work_shifts (code, name_ar, start_time, end_time, break_minutes, grace_minutes)
values ('att_S1', 'الوردية الصباحية', '07:00', '16:00', 60, 15) returning id as s1 \gset
insert into work_shifts (code, name_ar, start_time, end_time, break_minutes, grace_minutes)
values ('att_N1', 'الوردية الليلية', '22:00', '06:00', 0, 10) returning id as n1 \gset
insert into work_calendars (week_days, daily_hours, default_shift_id) values ('{0,1,2,3,4}', 8, :'s1');
insert into public_holidays (start_date, end_date, name_ar) values ('2026-10-15', '2026-10-15', 'عطلة اختبار الحضور');
insert into ramadan_periods (start_date, end_date, hours) values ('2026-02-18', '2026-03-19', 6);
select t.fails($$insert into ramadan_periods (start_date, end_date) values ('2026-03-01', '2026-03-05')$$, 'cannot overlap');

select save_employees(jsonb_build_array(
  jsonb_build_object('code', 'att_E1', 'first_name_ar', 'سالم', 'last_name_ar', 'الحضور', 'nationality', 'SA', 'hire_date', '2024-01-01',
                     'basic_salary', 6000, 'housing_allowance', 1500, 'gosi_registered', false),
  jsonb_build_object('code', 'att_E2', 'first_name_ar', 'كمال', 'last_name_ar', 'المكتب', 'nationality', 'EG', 'hire_date', '2024-01-01',
                     'basic_salary', 4000, 'gosi_registered', false, 'attendance_exempt', true),
  jsonb_build_object('code', 'att_E3', 'first_name_ar', 'فهد', 'last_name_ar', 'الفرع', 'nationality', 'SA', 'hire_date', '2024-01-01',
                     'basic_salary', 5000, 'branch_id', :'bb', 'gosi_registered', false),
  jsonb_build_object('code', 'att_E4', 'first_name_ar', 'ماجد', 'last_name_ar', 'الميداني', 'nationality', 'SA', 'hire_date', '2024-01-01',
                     'basic_salary', 5000, 'gosi_registered', false, 'email', 'att-field@att.test'),
  jsonb_build_object('code', 'att_PM1', 'first_name_ar', 'مدير', 'last_name_ar', 'أول', 'nationality', 'SA', 'hire_date', '2024-01-01',
                     'basic_salary', 9000, 'gosi_registered', false, 'email', 'att-pm1@att.test', 'attendance_exempt', true),
  jsonb_build_object('code', 'att_PM2', 'first_name_ar', 'مدير', 'last_name_ar', 'ثان', 'nationality', 'SA', 'hire_date', '2024-01-01',
                     'basic_salary', 9000, 'gosi_registered', false, 'email', 'att-pm2@att.test', 'attendance_exempt', true)));
select id as e1 from employees where code = 'att_E1' \gset
select id as e2 from employees where code = 'att_E2' \gset
select id as e3 from employees where code = 'att_E3' \gset
select id as e4 from employees where code = 'att_E4' \gset
select id as epm1 from employees where code = 'att_PM1' \gset
select id as epm2 from employees where code = 'att_PM2' \gset
insert into projects (name_ar, code, status, manager_employee_id) values ('برج الحضور', 'ATT-P1', 'active', :'epm1') returning id as p1 \gset
insert into projects (name_ar, code, status, manager_employee_id) values ('جسر الحضور', 'ATT-P2', 'active', :'epm2') returning id as p2 \gset
update employees set project_id = :'p1' where id in (:'e1', :'e2');
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price) values (:'p1', '1', 'أعمال خرسانة', 'م3', 100, 500) returning id as boq1 \gset
select t.fails(format($$update projects set manager_employee_id = %L where id = %L$$, '00000000-0000-0000-0000-000000000ca9', :'p1'), 'manager employee not found');

-- ── 2. status computation ───────────────────────────────────────────────
select t.att_as('2');
select save_attendance_day(jsonb_build_array(
  jsonb_build_object('employee_id', :'e1', 'work_date', '2026-10-04', 'check_in', '07:05', 'check_out', '16:00'),
  jsonb_build_object('employee_id', :'e1', 'work_date', '2026-10-05', 'check_in', '07:20', 'check_out', '16:00'),
  jsonb_build_object('employee_id', :'e1', 'work_date', '2026-10-06', 'check_in', '07:00', 'check_out', '15:30'),
  jsonb_build_object('employee_id', :'e1', 'work_date', '2026-10-07', 'check_in', '07:00', 'check_out', '18:30'),
  jsonb_build_object('employee_id', :'e1', 'work_date', '2026-10-09', 'check_in', '08:00', 'check_out', '12:00'),
  jsonb_build_object('employee_id', :'e1', 'work_date', '2026-10-13', 'check_in', '07:00'),
  jsonb_build_object('employee_id', :'e1', 'work_date', '2026-10-15', 'check_in', '08:00', 'check_out', '11:00'),
  jsonb_build_object('employee_id', :'e1', 'work_date', '2026-02-18', 'check_in', '07:00', 'check_out', '14:00'),
  jsonb_build_object('employee_id', :'e2', 'work_date', '2026-02-18', 'check_in', '07:00', 'check_out', '14:00')));
update employees set ramadan_reduced_hours = false where id = :'e2';
insert into leave_requests (employee_id, leave_type, start_date, end_date) values (:'e1', 'annual', '2026-10-11', '2026-10-12') returning id as lv1 \gset
select decide_leave(:'lv1', true);


select t.ok(t.att_is(:'e1', '2026-10-04', '{"status":"present","code":"P","late_minutes":0,"worked_minutes":475,"expected_minutes":480,"overtime_minutes":0,"early_minutes":0}'),
            'present: in within the 15-minute grace, out at the shift end (break deducted)');
select t.ok(t.att_is(:'e1', '2026-10-05', '{"status":"late","code":"L","late_minutes":20}'), 'late: 07:20 → 20 minutes from the shift start');
select t.ok(t.att_is(:'e1', '2026-10-06', '{"status":"early_leave","code":"E","early_minutes":30,"worked_minutes":450}'), 'early leave: out 15:30 → 30 minutes');
select t.ok(t.att_is(:'e1', '2026-10-07', '{"status":"present","worked_minutes":630,"overtime_minutes":150,"ot_approved_minutes":0}'),
            'overtime: 07:00–18:30 → 150 minutes over the 480 expected, not approved yet');
select t.ok(t.att_is(:'e1', '2026-10-08', '{"status":"absent","code":"A","punches":0}'), 'absent: a past working day without punches');
select t.ok(t.att_is(:'e1', '2026-10-09', '{"status":"weekend","code":"W","day_type":"weekend","overtime_minutes":180}'),
            'weekend: Friday work is all overtime (240 − 60 break)');
select t.ok(t.att_is(:'e1', '2026-10-10', '{"status":"weekend","overtime_minutes":0}'), 'Saturday off');
select t.ok(t.att_is(:'e1', '2026-10-11', '{"status":"on_leave","code":"V","leave_type":"annual"}')
        and t.att_is(:'e1', '2026-10-12', '{"status":"on_leave"}'), 'approved leave');
select t.ok(t.att_is(:'e1', '2026-10-13', '{"status":"incomplete","code":"I","punches":1,"worked_minutes":0}'), 'one punch: incomplete');
select t.ok(t.att_is(:'e1', '2026-10-15', '{"status":"holiday","code":"H","holiday_name":"عطلة اختبار الحضور","overtime_minutes":120}'),
            'holiday: worked hours are overtime');
select t.ok(t.att_is(:'e1', '2026-02-18', '{"status":"present","ramadan":true,"expected_minutes":360,"worked_minutes":360,"early_minutes":0}'),
            'Ramadan: 6 hours expected (art. 98), 07:00–14:00 less the break is a full day');
select t.ok(t.att_is(:'e2', '2026-02-18', '{"status":"early_leave","ramadan":false,"expected_minutes":480,"early_minutes":120}'),
            'an employee without the Ramadan reduction keeps the 8 hours');
select save_attendance_day(jsonb_build_array(jsonb_build_object('employee_id', :'e1', 'work_date', '2026-10-08', 'excused', true, 'note', 'مراجعة مستشفى')));
select t.ok(t.att_is(:'e1', '2026-10-08', '{"status":"excused","code":"X","excused":true}'), 'excused absence');
select t.fails(format($$select save_attendance_day(jsonb_build_array(jsonb_build_object('employee_id', %L, 'work_date', %L, 'check_in', '07:00')))$$,
                      :'e1', (local_today() + 1)::text), 'today or earlier');

-- overtime approval: at most the recorded overtime
select t.fails(format($$select approve_overtime(jsonb_build_array(jsonb_build_object('employee_id', %L, 'work_date', '2026-10-07', 'minutes', 200)))$$, :'e1'),
               'exceeds the recorded overtime');
select approve_overtime(jsonb_build_array(jsonb_build_object('employee_id', :'e1', 'work_date', '2026-10-07', 'minutes', 90),
                                          jsonb_build_object('employee_id', :'e1', 'work_date', '2026-10-09')));
select t.ok(t.att_is(:'e1', '2026-10-07', '{"ot_approved_minutes":90}') and t.att_is(:'e1', '2026-10-09', '{"ot_approved_minutes":180}'),
            'overtime approved: 90 of 150 minutes; the whole Friday (minutes not given = the recorded overtime)');
select t.ok((select absent_days > 0 and excused_days = 1 and late_days = 1 and late_minutes = 20 and early_minutes = 30
                    and overtime_minutes = 450 and ot_approved_minutes = 270 and leave_days = 2 and incomplete_days = 1
               from attendance_summary('2026-10-01', '2026-10-31') where employee_id = :'e1'),
            'monthly summary: lateness, early leave, overtime, leave, excused');
select t.ok((select count(*) = 31 and count(*) filter (where code = 'P') = 2 from attendance_sheet('2026-10-01', '2026-10-31', array[:'e1']::uuid[])),
            'the monthly sheet has every day of the month');
select t.fails($$select * from attendance_sheet('2026-01-01', '2026-06-30')$$, 'at most 62 days');

-- ── 3. import (idempotent) and the API ──────────────────────────────────
select t.ok((select r @> '{"inserted":4,"duplicates":0,"errors":[]}' from (select record_punches(jsonb_build_array(
    jsonb_build_object('employee_code', 'ATT_e4', 'date', '2026-10-04', 'time', '06:58'),
    jsonb_build_object('employee_code', 'att_E4', 'date', '2026-10-04', 'time', '15:59'),
    jsonb_build_object('employee_code', 'att_E4', 'date', '2026-10-05', 'time', '07:00'),
    jsonb_build_object('employee_code', 'att_E4', 'date', '2026-10-05', 'time', '17:00')), 'import', true) as r) x), 'Excel rows imported');
select t.ok((select r @> '{"inserted":0,"duplicates":4}' from (select record_punches(jsonb_build_array(
    jsonb_build_object('employee_code', 'att_E4', 'date', '2026-10-04', 'time', '06:58'),
    jsonb_build_object('employee_code', 'att_E4', 'date', '2026-10-04', 'time', '15:59'),
    jsonb_build_object('employee_code', 'att_E4', 'date', '2026-10-05', 'time', '07:00'),
    jsonb_build_object('employee_code', 'att_E4', 'date', '2026-10-05', 'time', '17:00')), 'import', true) as r) x), 'the same file again changes nothing');
select t.fails($$select record_punches('[{"employee_code":"att_NOPE","date":"2026-10-04","time":"07:00"}]', 'import', true)$$, 'row 1: employee not found');
select t.ok(t.att_is(:'e4', '2026-10-05', '{"status":"present","overtime_minutes":60}'), 'imported punches compute like the others');
reset role;
update employees set shift_id = :'n1' where id = :'e3';
select t.att_svc(:'org');
set role service_role;
select t.ok((select r @> '{"inserted":2,"duplicates":0}' and jsonb_array_length(r -> 'errors') = 2 from (select record_punches(jsonb_build_array(
    jsonb_build_object('employee_code', 'att_E3', 'at', '2026-10-20T22:02:00+03:00', 'device', 'gate-1'),
    jsonb_build_object('employee_code', 'att_E3', 'at', '2026-10-21T03:05:00Z', 'device', 'gate-1'),
    jsonb_build_object('employee_code', 'att_E3', 'at', '2099-01-01T08:00:00+03:00'),
    jsonb_build_object('employee_code', 'nobody', 'at', '2026-10-21T08:00:00+03:00')), 'api') as r) x),
            'API (service role, as the endpoint calls it): good rows in, bad rows reported');
select t.ok((select count(*) = 2 and bool_and(work_date = '2026-10-20') from attendance_punches where employee_id = :'e3'),
            'night shift: the 06:05 punch belongs to the previous day');
select t.ok(t.att_is(:'e3', '2026-10-20', '{"status":"present","worked_minutes":483,"late_minutes":0,"overtime_minutes":3}'),
            'overnight shift 22:00–06:00 computed across midnight');
reset role;
select set_config('request.jwt.claim.role', 'authenticated', false);

-- ── 4. timesheets: cap, project manager scope, approval ─────────────────
set role authenticated;
select t.att_as('3');      -- project manager of P1
select t.ok((select array_agg(code order by code) = array['att_E1', 'att_E2'] from timesheet_employees()), 'the project manager sees the employees of their project');
select t.fails(format($$select save_timesheet(%L, '2026-10-05', '[]')$$, :'e1'), 'starts on Sunday');
select t.fails(format($$select save_timesheet(%L, '2026-10-04', jsonb_build_array(jsonb_build_object('work_date', '2026-10-04', 'project_id', %L, 'hours', 9)))$$, :'e1', :'p1'),
               'exceed the worked hours recorded by attendance');
select t.fails(format($$select save_timesheet(%L, '2026-10-04', jsonb_build_array(jsonb_build_object('work_date', '2026-10-07', 'project_id', %L, 'hours', 2)))$$, :'e1', :'p2'),
               'only on the projects you manage');
select t.fails(format($$select save_timesheet(%L, '2026-10-04', '[]')$$, :'e3'), 'permission denied');
select save_timesheet(:'e1', '2026-10-04', jsonb_build_array(
  jsonb_build_object('work_date', '2026-10-04', 'project_id', :'p1', 'boq_item_id', :'boq1', 'hours', 7.5),
  jsonb_build_object('work_date', '2026-10-07', 'project_id', :'p1', 'hours', 8))) as ts1 \gset
select t.fails($$select * from attendance_sheet('2026-10-01', '2026-10-31')$$, 'permission denied: attendance.view');
select t.att_as('2');      -- HR adds the hours on P2 (the PM's entries stay)
select save_timesheet(:'e1', '2026-10-04', jsonb_build_array(
  jsonb_build_object('work_date', '2026-10-04', 'project_id', :'p1', 'boq_item_id', :'boq1', 'hours', 7.5),
  jsonb_build_object('work_date', '2026-10-07', 'project_id', :'p1', 'hours', 8),
  jsonb_build_object('work_date', '2026-10-07', 'project_id', :'p2', 'hours', 2.5, 'cost_code', 'C-17')));
select t.ok((select total_hours = 18 and status = 'draft' from timesheets where id = :'ts1'), 'the week totals 18 hours');
select t.att_as('1');
select set_approval_workflow('timesheet', true);
select t.att_as('2');
select t.ok(submit_timesheet(:'ts1', 'أسبوع الموقع') = 'submitted', 'HR submits into the approval workflow');
select t.ok((select count(*) = 2 and bool_and(st.approver_employee_id is not null) and bool_and(st.approver_perm is null)
               and array_agg(st.approver_employee_id order by st.name_ar) @> array[:'epm1', :'epm2']::uuid[]
               from approval_steps st join approval_requests r on r.id = st.request_id where r.doc_type = 'timesheet' and r.doc_id = :'ts1'),
            'one step per project manager');
select t.fails(format($$select save_timesheet(%L, '2026-10-04', '[]')$$, :'e1'), 'only a draft or rejected timesheet');
select t.att_as('3');
select t.ok((select count(*) = 1 from my_approvals() where doc_type = 'timesheet'), 'the PM of P1 has one step waiting');
select t.ok((select jsonb_array_length(approval_step_details(step_id)) = 2 from my_approvals() where doc_type = 'timesheet'), 'they see the P1 hours only');
select t.ok(decide_approval_step((select step_id from my_approvals() where doc_type = 'timesheet'), true, null) = 'pending', 'P1 approved, P2 still pending');
select t.att_as('7');
select t.ok(decide_approval((select request_id from my_approvals() where doc_type = 'timesheet'), true, null) = 'approved', 'P2 approved');
select t.ok((timesheet_week(:'e1', '2026-10-04') -> 'timesheet' ->> 'status') = 'approved'
            and (timesheet_week(:'e1', '2026-10-04') -> 'timesheet' ->> 'approved_name') = 'مدير المشروع الثاني', 'the timesheet is approved');
select t.ok((select count(*) = 0 from timesheets), 'the project manager reads timesheets only through the functions (no attendance.view)');

-- the submitter is never an approver: a week the PM submits goes to holders of timesheets.approve
select t.att_as('2');
select save_attendance_day(jsonb_build_array(jsonb_build_object('employee_id', :'e2', 'work_date', '2026-10-18', 'check_in', '07:00', 'check_out', '16:00')));
select t.att_as('3');
select save_timesheet(:'e2', '2026-10-18', jsonb_build_array(jsonb_build_object('work_date', '2026-10-18', 'project_id', :'p1', 'hours', 8))) as ts2 \gset
select submit_timesheet(:'ts2');
select t.ok(not exists (select 1 from my_approvals() where doc_id = :'ts2'), 'not by the PM who submitted it');
select t.att_as('1');
select t.ok((select approver_perm = 'timesheets.approve' and approver_employee_id is null from approval_steps st join approval_requests r on r.id = st.request_id
              where r.doc_id = :'ts2'), 'submitted by the project manager → approved by a holder of timesheets.approve');
-- attention: waiting more than 7 days
reset role;
update approval_requests set submitted_at = now() - interval '8 days' where doc_id = :'ts2';
set role authenticated;
select t.att_as('1');
select t.ok((select count = 1 and amount = 8 and link = '/approvals?type=timesheet' from attention_items() where kind = 'timesheets_waiting'),
            'attention: a timesheet waiting more than 7 days (approver)');
select t.att_as('2');
select t.ok(not exists (select 1 from attention_items() where kind = 'timesheets_waiting'), 'not for someone who cannot approve it');
select t.att_as('1');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'ts2'), false, 'الساعات أكثر من المطلوب') = 'rejected', 'rejected with a reason');
select t.ok((select status = 'rejected' and decision_note = 'الساعات أكثر من المطلوب' from timesheets where id = :'ts2'), 'back to the preparer with the reason');

-- ── 5. payroll: absence → unpaid days, overtime pay, allocation by hours ─
select t.att_as('2');
-- November 2026: every working day 07:00–16:00, except the 10th and 11th (absent) and the 12th (excused);
-- the 2nd and 3rd until 21:00 (5 h overtime each), the 4th from 07:30 (30 min late)
select save_attendance_day((select jsonb_agg(jsonb_build_object('employee_id', :'e1', 'work_date', d::date,
          'check_in', case when d::date = '2026-11-04' then '07:30' else '07:00' end,
          'check_out', case when d::date in ('2026-11-02', '2026-11-03') then '21:00' else '16:00' end))
  from generate_series('2026-11-01'::date, '2026-11-30'::date, interval '1 day') d
 where extract(dow from d) between 0 and 4 and d::date not in ('2026-11-10', '2026-11-11', '2026-11-12')));
select save_attendance_day(jsonb_build_array(jsonb_build_object('employee_id', :'e1', 'work_date', '2026-11-12', 'excused', true)));
select approve_overtime(jsonb_build_array(jsonb_build_object('employee_id', :'e1', 'work_date', '2026-11-02'),
                                          jsonb_build_object('employee_id', :'e1', 'work_date', '2026-11-03')));
-- the static split: E1 100% on P1 (timesheets override it), E2 60% on P1 (fallback)
select t.att_as('1');
select set_employee_allocations(:'e1', jsonb_build_array(jsonb_build_object('project_id', :'p1', 'pct', 100, 'valid_from', '2026-01-01')));
select set_employee_allocations(:'e2', jsonb_build_array(jsonb_build_object('project_id', :'p1', 'pct', 60, 'valid_from', '2026-01-01')));
select t.att_as('2');
select save_timesheet(:'e1', '2026-11-01', jsonb_build_array(
  jsonb_build_object('work_date', '2026-11-01', 'project_id', :'p1', 'hours', 5),
  jsonb_build_object('work_date', '2026-11-02', 'project_id', :'p2', 'hours', 10))) as ts3 \gset
select t.att_as('1');
select set_approval_workflow('timesheet', false);
select set_attendance_settings('{"payroll_enabled": true}');
select t.att_as('2');
select t.ok(submit_timesheet(:'ts3') = 'approved', 'workflow off: submitting approves');
select t.att_as('3');
select t.fails($$select set_attendance_settings('{"overtime_rate": 2}')$$, 'permission denied: attendance.manage');
select t.att_as('2');
select generate_payroll('2026-11') as run1 \gset
select t.ok((select unpaid_days = 2 and absence_days = 2 and worked_days = 28 and basic = 5600 and housing = 1400
                    and overtime_minutes = 600 and overtime = 375.00 and late_minutes = 30 and other_deductions = 0 and gross = 7375 and net = 7375
               from payroll_lines where run_id = :'run1' and employee_id = :'e1'),
            'payroll: 2 unexcused absences unpaid (the excused day paid), 10 h approved overtime = 10 × 6000 ÷ 30 ÷ 8 × 1.5 = 375, lateness not deducted by default');
select t.ok((select unpaid_days = 0 and basic = 4000 and overtime = 0 from payroll_lines where run_id = :'run1' and employee_id = :'e2'),
            'an exempt employee is paid in full');
select t.ok((select jsonb_object_agg(basis, employees) @> '{"timesheet":1,"allocation":1}' from payroll_run_basis(:'run1')),
            'preview: E1 by timesheet hours, E2 by the % table');
-- optional late deduction
select t.att_as('1');
select set_attendance_settings('{"late_deduction": true}');
select t.att_as('2');
delete from payroll_runs where id = :'run1';
select generate_payroll('2026-11') as run1 \gset
select t.ok((select other_deductions = 12.50 and net = 7362.50 from payroll_lines where run_id = :'run1' and employee_id = :'e1'),
            'late deduction on: 30 min × 6000 ÷ 30 ÷ 8 ÷ 60 = 12.50');
select t.att_as('1');
select set_attendance_settings('{"late_deduction": false}');
select t.att_as('2');
delete from payroll_runs where id = :'run1';
select generate_payroll('2026-11') as run1 \gset
select t.att_as('1');
select approve_payroll(:'run1');
select post_payroll(:'run1') as je1 \gset
select t.ok((select count(*) = 2 and bool_and(basis = 'timesheet')
                    and sum(amount) = 7375 and sum(amount) filter (where project_id = :'p1') = 2458.33
                    and sum(amount) filter (where project_id = :'p2') = 4916.67
                    and min(pct) = 33.33 and max(pct) = 66.67
               from payroll_line_allocations a join payroll_allocation_snapshots s on s.id = a.snapshot_id and s.is_current
              where a.run_id = :'run1' and a.employee_id = :'e1'),
            'posted: E1 split by timesheet hours 5 : 10 (1/3 – 2/3), the shares add up to the line exactly');
select t.ok((select count(*) = 2 and bool_and(basis = 'allocation') and sum(amount) filter (where project_id = :'p1') = 2400
                    and sum(amount) filter (where project_id is null) = 1600
               from payroll_line_allocations a join payroll_allocation_snapshots s on s.id = a.snapshot_id and s.is_current
              where a.run_id = :'run1' and a.employee_id = :'e2'), 'E2 without timesheets: the % table (60% P1, 40% general)');
select t.ok((select bool_and(x.alloc = x.base) from (
               select l.id, l.gross - l.other_deductions as base,
                      (select sum(a.amount) from payroll_line_allocations a join payroll_allocation_snapshots s on s.id = a.snapshot_id and s.is_current
                        where a.line_id = l.id) as alloc
                 from payroll_lines l where l.run_id = :'run1') x), 'every line: the shares add up to the line');
select t.ok((select sum(debit) = sum(credit)
                    and sum(credit) filter (where a.system_key = 'salaries_payable') = (select total_net from payroll_runs where id = :'run1')
                    and sum(debit) filter (where a.system_key in ('cost_labour', 'salaries_expense')) = (select total_gross from payroll_runs where id = :'run1')
               from journal_lines jl join accounts a on a.id = jl.account_id where jl.entry_id = :'je1'),
            'the journal balances and its totals equal the run totals');
select t.ok(redistribute_payroll_run(:'run1') is null, 'redistribution with the same timesheets: nothing to post');

-- ── 6. attention: absent 3+ working days in a row ───────────────────────
select t.ok((select count >= 2 and link = '/attendance/reports?tab=absence' from attention_items() where kind = 'employees_absent'),
            'HR: tracked employees absent 3+ working days (exempt employees are not counted)');
select t.att_as('5');
select t.ok((select count = 1 from attention_items() where kind = 'employees_absent'), 'the branch user: only their branch');
select t.att_as('3');
select t.ok(not exists (select 1 from attention_items() where kind = 'employees_absent'), 'a project manager is not told');

-- ── 7. mobile punches: device, challenge, signed punch (service role) ───
select t.att_as('1');
select set_attendance_settings('{"punch_dedupe_minutes": 2}');
insert into attendance_sites (name, lat, lng, radius_m, branch_id) values ('موقع برج الحضور', 24.7136, 46.6753, 150, :'hq') returning id as site1 \gset
insert into attendance_sites (name, lat, lng, radius_m, branch_id) values ('موقع الفرع', 21.4858, 39.1925, 150, :'bb') returning id as site2 \gset
select t.fails(format($$select attendance_register_device(%L, %L, 'x')$$, :'org', '00000000-0000-0000-0000-000000000ca4'), 'permission denied');
select t.fails(format($$select attendance_challenge(%L, %L, %L)$$, :'org', '00000000-0000-0000-0000-000000000ca4', :'site1'), 'permission denied');
reset role;
select t.att_svc(:'org');
set role service_role;
\set key1 'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE0g/Y3RYeJwtz4fHmw8Glnk6rVMFFnnblZZbZbHuFbW9LziQfWD1t4NhPKJW1OcgbQO7M4GIDjSgj/lfBUWOQiA=='
\set key2 'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEYkSVEe0Y526a/P7KlOuQXbCToaSxYpoOIk+RK6a2EtUEYBtA1qzd5K9QHO8eQWqQh6y5mIF55O7v4K7f9Lc8zQ=='
select t.fails(format($$select attendance_register_device(%L, %L, 'bm90IGEga2V5')$$, :'org', '00000000-0000-0000-0000-000000000ca4'), 'invalid public key');
select t.fails(format($$select attendance_register_device(%L, %L, %L)$$, :'org', '00000000-0000-0000-0000-000000000ca8', :'key1'), 'not linked to an employee');
select t.fails(format($$select attendance_register_device(%L, %L, %L, 'متصفح', 'web')$$, :'org', '00000000-0000-0000-0000-000000000ca4', :'key1'), 'not allowed — use the mobile app');
select t.fails(format($$select attendance_register_device(%L, %L, %L, 'جهاز', null)$$, :'org', '00000000-0000-0000-0000-000000000ca4', :'key1'), 'platform must be ios or android');
select (attendance_register_device(:'org', '00000000-0000-0000-0000-000000000ca4', :'key1', 'هاتف ماجد', 'android', 'test-agent') ->> 'device_id') as dev1 \gset
select t.ok((select status = 'active' and employee_id = :'e4' from attendance_devices where id = :'dev1'), 'the first device is bound to the employee');
select t.fails(format($$select attendance_register_device(%L, %L, %L, null, 'android')$$, :'org', '00000000-0000-0000-0000-000000000ca4', :'key2'), 'already bound to another device');
select t.fails(format($$select attendance_challenge(%L, %L, %L)$$, :'org', '00000000-0000-0000-0000-000000000ca3', :'dev1'), 'not registered or not active');
select (attendance_challenge(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1') ->> 'nonce') as n1 \gset
select t.ok((select ok and status = 'ok' and site = 'موقع برج الحضور' and distance_m between 40 and 70
               from jsonb_to_record(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n1', 'in',
                                                     24.7140, 46.6755, 12, now(), false))
                 as r(ok boolean, status text, site text, distance_m numeric)),
            'a punch inside the site (≈50 m from its centre) is accepted at the server time');
select t.ok(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n1', 'in', 24.7140, 46.6755, 12, now(), false)
              ->> 'error' = 'challenge already used', 'the nonce is single use (replay refused)');
select (attendance_challenge(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1') ->> 'nonce') as n2 \gset
reset role;
update attendance_challenges set expires_at = now() - interval '1 second' where nonce = :'n2';
set role service_role;
select t.ok(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n2', 'out', 24.7140, 46.6755, 12, now(), false)
              ->> 'error' = 'challenge expired', 'an expired nonce is refused');
select (attendance_challenge(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1') ->> 'nonce') as n3 \gset
select t.ok(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n3', 'out', 24.7140, 46.6755, 12, now(), false)
              ->> 'error' ~ 'duplicate punch within 2 minutes', 'a second punch within 2 minutes is refused');
select t.ok(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n3', 'out', 24.7140, 46.6755, 12, now(), false)
              ->> 'error' = 'challenge already used', 'a refused punch still consumes its nonce');
-- a punch entered for later today (e.g. a manual 16:00 check-out) does not block punches now (0050)
reset role;
update attendance_punches set punched_at = now() + interval '3 hours' where employee_id = :'e4' and source = 'mobile';
set role service_role;
select (attendance_challenge(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1') ->> 'nonce') as n3b \gset
select t.ok(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n3b', 'in', 24.7140, 46.6755, 12, now(), false)
              ->> 'ok' = 'true', 'a punch hours in the future is not a duplicate of a punch now');
reset role;
delete from attendance_punches where employee_id = :'e4' and punched_at > now() + interval '1 hour';
set role service_role;
reset role;
update attendance_settings set punch_dedupe_minutes = 0 where org_id = :'org';
set role service_role;
select (attendance_challenge(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1') ->> 'nonce') as n4 \gset
select t.ok(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n4', 'out', 24.7300, 46.6753, 20, now(), false)
              ->> 'error' ~ '^outside the allowed work sites', 'outside the geofence (≈1.8 km) refused');
select (attendance_challenge(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1') ->> 'nonce') as n5 \gset
select t.ok(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n5', 'out', 24.7151, 46.6753, 45, now(), false)
              ->> 'ok' = 'true', 'just outside the radius but within the reported accuracy (≈167 m, radius 150 + 45) is accepted');
select (attendance_challenge(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1') ->> 'nonce') as n6 \gset
select t.ok(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n6', 'out', 24.7140, 46.6755, 150, now(), false)
              ->> 'error' ~ 'accuracy too low', 'a reading less accurate than the company limit (100 m) is refused');
select (attendance_challenge(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1') ->> 'nonce') as n7 \gset
select t.ok(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n7', 'out', 24.7140, 46.6755, 10, now(), true)
              ->> 'error' = 'mock location detected', 'mock location rejected (default setting)');
select t.ok(attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', 'x', 'out', 24.7140, 46.6755, 10, now(), false)
              ->> 'error' = 'unknown challenge', 'an unknown nonce is refused');
reset role;
update attendance_settings set mock_location = 'flag' where org_id = :'org';
-- a located punch in Jeddah moments ago → Riyadh now is impossible travel
insert into attendance_punches (org_id, employee_id, punched_at, source, lat, lng, accuracy_m)
values (:'org', :'e4', clock_timestamp() - interval '1 millisecond', 'mobile', 21.4858, 39.1925, 10);
set role service_role;
select (attendance_challenge(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1') ->> 'nonce') as n8 \gset
select attendance_punch(:'org', '00000000-0000-0000-0000-000000000ca4', :'dev1', :'n8', 'out', 24.7140, 46.6755, 10, now() - interval '10 minutes', true) as p8 \gset
select t.ok((:'p8'::jsonb ->> 'status') = 'flagged' and (:'p8'::jsonb -> 'flags') @> '["mock_location","impossible_travel","clock_skew"]',
            'flagged, kept for review: mock location (flag setting), impossible travel, client clock skew > 5 min');
reset role;
select set_config('request.jwt.claim.role', 'authenticated', false);
set role authenticated;
select t.att_as('2');
select t.ok((select count(*) = 1 and bool_and(flags @> '{impossible_travel}') from attendance_review_queue()), 'HR sees the flagged punch');
select t.fails(format($$select review_attendance_punch(%L, false)$$, (:'p8'::jsonb ->> 'punch_id')), 'needs a reason');
select review_attendance_punch((:'p8'::jsonb ->> 'punch_id')::uuid, true, 'تم التحقق من المشرف');
select t.ok(not exists (select 1 from attendance_review_queue()), 'reviewed');
select t.fails(format($$select revoke_attendance_device(%L, 'x')$$, :'dev1'), 'permission denied: attendance.devices');
select t.att_as('1');
select t.fails(format($$select revoke_attendance_device(%L, '')$$, :'dev1'), 'needs a reason');
select revoke_attendance_device(:'dev1', 'تغيير الهاتف');
select t.ok((select status = 'revoked' and revoke_reason = 'تغيير الهاتف' from attendance_devices where id = :'dev1')
        and exists (select 1 from audit_log where action = 'attendance.device.revoke' and entity_id = :'dev1'), 'unbound and audited');
select set_attendance_settings('{"device_approval": true}');
reset role;
select t.att_svc(:'org');
set role service_role;
select t.fails(format($$select attendance_challenge(%L, %L, %L)$$, :'org', '00000000-0000-0000-0000-000000000ca4', :'dev1'), 'not registered or not active');
select (attendance_register_device(:'org', '00000000-0000-0000-0000-000000000ca4', :'key2', 'الهاتف الجديد', 'ios') ->> 'device_id') as dev2 \gset
select t.ok((select status = 'pending' from attendance_devices where id = :'dev2'), 'after unbinding a new device registers — pending in approval mode');
select t.fails(format($$select attendance_challenge(%L, %L, %L)$$, :'org', '00000000-0000-0000-0000-000000000ca4', :'dev2'), 'not registered or not active');
select t.fails(format($$select attendance_register_device(%L, %L, %L, null, 'android')$$, :'org', '00000000-0000-0000-0000-000000000ca4', :'key1'), 'already bound');
reset role;
select set_config('request.jwt.claim.role', 'authenticated', false);
set role authenticated;
select t.att_as('1');
select decide_attendance_device(:'dev2', true);
select t.ok((select status = 'active' from attendance_devices where id = :'dev2'), 'approved by the administrator');
select t.ok((select count(*) = 2 from attendance_devices where employee_id = :'e4'), 'the history of devices is kept');

-- the employee's own attendance (portal, read only)
reset role;
update employees set user_id = '00000000-0000-0000-0000-000000000ca4' where id = :'e4';
set role authenticated;
select t.att_as('4');
select t.ok((select count(*) = 31 and count(*) filter (where status in ('present', 'early_leave')) = 2
                    and (select jsonb_array_length(punches) from my_attendance('2026-10-01', '2026-10-31') where work_date = '2026-10-05') = 2
               from my_attendance('2026-10-01', '2026-10-31')), 'my_attendance: the caller''s own days with their punches');
select t.ok((select present_days = 2 and overtime_minutes = 61 and month = '2026-10' from my_attendance_summary('2026-10')), 'my_attendance_summary: the month in one row');
select t.att_as('8');
select t.ok(not exists (select 1 from my_attendance('2026-10-01', '2026-10-31')) and not exists (select 1 from my_attendance_summary('2026-10')),
            'a login without an employee record gets nothing');
select t.att_as('1');

-- ── 8. branch-restricted user, tenant isolation, permissions ────────────
select t.att_as('5');      -- branch B only
select t.ok((select array_agg(distinct employee_code) = array['att_E3'] from attendance_sheet('2026-10-01', '2026-10-31')), 'branch user: only branch B employees');
select t.ok((select count(*) = 0 from attendance_punches where employee_id = :'e1') and (select count(*) > 0 from attendance_punches where employee_id = :'e3'),
            'branch user: punches of their branch only');
select t.ok((select count(*) = 0 from attendance_devices), 'branch user: no devices of other branches');
select t.ok((select r -> 'errors' -> 0 ->> 'error' ~ 'branch access denied' from (select record_punches(jsonb_build_array(
    jsonb_build_object('employee_id', :'e1', 'date', '2026-10-25', 'time', '07:00')), 'manual') as r) x), 'branch user cannot punch for another branch');
select t.fails(format($$select timesheet_week(%L, '2026-10-04')$$, :'e1'), 'branch access denied');
select t.ok((select count(*) = 1 from attendance_sites), 'branch user: company-wide and own-branch sites only');
select t.fails($$insert into public_holidays (start_date, end_date, name_ar) values ('2026-12-01', '2026-12-01', 'عطلة')$$, 'branch access denied');
insert into public_holidays (branch_id, start_date, end_date, name_ar) values (:'bb', '2026-12-01', '2026-12-01', 'عطلة الفرع');

select t.act('00000000-0000-0000-0000-000000000ca6', null);
insert into t.v select 'att_org2', create_organization('شركة أخرى للحضور', 'Other Attendance Co');
select t.act('00000000-0000-0000-0000-000000000ca6', (select id from t.v where k = 'att_org2'));
select t.ok((select count(*) from attendance_punches) = 0 and (select count(*) from timesheets) = 0 and (select count(*) from attendance_devices) = 0
            and (select count(*) from attendance_sheet('2026-10-01', '2026-10-31')) = 0, 'another company sees nothing');
select t.ok((select r -> 'errors' -> 0 ->> 'error' = 'employee not found' from (select record_punches(jsonb_build_array(
    jsonb_build_object('employee_id', :'e1', 'date', '2026-10-25', 'time', '07:00')), 'manual') as r) x), 'nor punches for its employees');
select t.fails(format($$select timesheet_week(%L, '2026-10-04')$$, :'e1'), 'employee not found');
reset role;
select t.att_svc((select id from t.v where k = 'att_org2'));
set role service_role;
select t.fails(format($$select attendance_challenge(%L, %L, %L)$$, (select id from t.v where k = 'att_org2'), '00000000-0000-0000-0000-000000000ca4', :'dev2'),
               'not registered or not active');
reset role;
select set_config('request.jwt.claim.role', 'authenticated', false);
set role authenticated;

select t.att_as('8');      -- sales
select t.ok((select count(*) from attendance_punches) = 0 and (select count(*) from timesheets) = 0, 'sales reads no attendance');
select t.fails($$select * from attendance_summary('2026-10-01', '2026-10-31')$$, 'permission denied');
select t.fails($$select save_attendance_day('[]')$$, 'permission denied');
select t.ok(attendance_today() is null, 'no dashboard figures without attendance.view');
select t.att_as('4');      -- viewer
select t.ok((select count(*) > 0 from attendance_punches), 'viewer reads attendance');
select t.fails($$select approve_overtime('[]')$$, 'permission denied: attendance.manage');
select t.fails($$insert into attendance_punches (employee_id, punched_at) values ('00000000-0000-0000-0000-000000000ca1', now())$$, 'permission denied');
select t.att_as('2');
select t.ok((attendance_today() ->> 'tracked')::int >= 1, 'HR dashboard: today''s attendance');
reset role;
select set_config('request.jwt.claim.sub', '', false), set_config('request.headers', '', false);
\echo '  ✓ attendance: statuses, import and API, timesheets and approval, payroll and cost by hours, alerts, signed mobile punches, branches, tenants'
