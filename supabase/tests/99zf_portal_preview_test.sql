-- Portal preview (0053): «معاينة كموظف» needs hr.view, respects the branch scope and the company, shows salaries
-- (payslips, salary letters, a requested IBAN) only with hr.salaries, follows the service switches, works before
-- activation and writes nothing; the employee role gets nothing. The letter preview before issuing equals the
-- issued letter (same draft), has hr_issue_letter's checks, and for a pending request hides the salary without
-- hr.salaries and says whether approving issues it. All names and numbers are fictitious.
\set QUIET on
set client_min_messages = warning;

\set png 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='

reset role;
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000053a1', 'pv-owner@pv.test',  '{"full_name":"مالك المعاينة"}'),
  ('00000000-0000-0000-0000-0000000053a2', 'pv-hr@pv.test',     '{"full_name":"موارد المعاينة"}'),
  ('00000000-0000-0000-0000-0000000053a3', 'pv-view@pv.test',   '{"full_name":"مطّلع بلا رواتب"}'),
  ('00000000-0000-0000-0000-0000000053a4', 'pv-hrb@pv.test',    '{"full_name":"موارد الفرع"}'),
  ('00000000-0000-0000-0000-0000000053a5', 'pv-fin@pv.test',    '{"full_name":"مالية المعاينة"}'),
  ('00000000-0000-0000-0000-0000000053a6', 'pv-owner2@pv.test', '{"full_name":"مالك آخر"}'),
  ('00000000-0000-0000-0000-0000000053a7', 'pv-sales@pv.test',  '{"full_name":"مبيعات"}');
update auth.users set invited_at = now() where id in ('00000000-0000-0000-0000-0000000053a1', '00000000-0000-0000-0000-0000000053a6');

create or replace function t.pv_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-0000000053a' || p)::uuid, (select id from t.v where k = 'pv_org'))
$$;
create or replace function t.pv_seen(p_emp uuid) returns timestamptz language sql security definer set search_path = public as $$
  select last_seen_at from employee_portal_accounts where employee_id = p_emp
$$;
grant execute on all functions in schema t to authenticated, service_role, anon;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. company, roles, two employees (HQ and a branch) ──────────────────
select t.act('00000000-0000-0000-0000-0000000053a1', null);
insert into t.v select 'pv_org', create_organization('شركة المعاينة التجريبية', 'Preview Demo Co', '309990000188303');
select id as org from t.v where k = 'pv_org' \gset
select t.pv_as('1');
select add_member('pv-hr@pv.test', 'hr', 'موارد المعاينة');
select add_member('pv-fin@pv.test', 'finance_manager', 'مالية المعاينة');
select add_member('pv-sales@pv.test', 'sales', 'مبيعات');
select id as hq from branches where is_default \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('PVB', 'فرع المعاينة', 'Preview branch', 'PVB') returning id as bb \gset
-- HR viewer without salaries
insert into roles (org_id, key, name_ar, name_en) values (:'org', 'pv_viewer', 'مطّلع', 'HR viewer');
insert into role_permissions (org_id, role_key, perm_key) values (:'org', 'pv_viewer', 'hr.view');
select add_member('pv-view@pv.test', 'pv_viewer', 'مطّلع بلا رواتب');
-- branch HR (all hr.* permissions, the branch only)
insert into roles (org_id, key, name_ar, name_en) values (:'org', 'pv_branch_hr', 'موارد فرع', 'Branch HR');
insert into role_permissions (org_id, role_key, perm_key) select :'org', 'pv_branch_hr', key from permissions where key like 'hr.%';
select add_member('pv-hrb@pv.test', 'pv_branch_hr', 'موارد الفرع');
select set_member_branches('00000000-0000-0000-0000-0000000053a4', array[:'bb']::uuid[]);
select save_employees(jsonb_build_array(
  jsonb_build_object('code', 'PV-01', 'first_name_ar', 'ريم', 'last_name_ar', 'التجريبية', 'first_name_en', 'Reem', 'last_name_en', 'Demo',
                     'hire_date', '2022-03-01', 'email', 'pv-e1@pv.test', 'job_title', 'أخصائية', 'national_id', '1999999953',
                     'basic_salary', 8000, 'housing_allowance', 2000, 'iban', 'SA0380000000608010167519'),
  jsonb_build_object('code', 'PV-02', 'first_name_ar', 'فهد', 'last_name_ar', 'الفرع', 'hire_date', '2023-01-01',
                     'email', 'pv-e2@pv.test', 'job_title', 'فني', 'basic_salary', 5000, 'branch_id', :'bb'),
  jsonb_build_object('code', 'PV-03', 'first_name_ar', 'بلا', 'last_name_ar', 'تفعيل', 'hire_date', '2024-01-01', 'basic_salary', 4000)));
select id as e1 from employees where code = 'PV-01' \gset
select id as e2 from employees where code = 'PV-02' \gset
select id as e3 from employees where code = 'PV-03' \gset
select save_ess_settings('{"signer_name": "مدير الموارد التجريبي", "signer_title": "مدير الموارد البشرية"}');
select ess_seal_upload('stamp', :'png');
insert into announcements (title, body, audience, publish_on) values ('إعلان تجريبي', 'نص', 'all', local_today());

-- ── 2. preview before activation ────────────────────────────────────────
select t.pv_as('2');
select t.ok((select p ->> 'preview' = 'true' and p -> 'account' ->> 'status' = 'inactive' and p ->> 'enabled' = 'true'
                and p -> 'employee' ->> 'code' = 'PV-03' and (p -> 'employee' ->> 'has_email')::boolean = false
                and jsonb_typeof(p -> 'home' -> 'leave') = 'object' and jsonb_array_length(p -> 'announcements') = 1
             from (select portal_preview(:'e3') as p) x), 'HR previews an employee whose account is not activated');

-- the employee: activate e1 (the service path), give them a leave request, a letter request, a data change with an IBAN
reset role;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000053b1', 'pv-e1@pv.test');
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false), t.act(null, :'org');
select portal_activate_account(:'e1', '00000000-0000-0000-0000-0000000053a2');
reset role; set role authenticated; select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000053b1', :'org');
select my_leave_request('annual', local_today() + 30, local_today() + 32, 'إجازة تجريبية');
select my_request_create('letter', 'salary', '{"lang": "ar", "include_salary": true, "attestation": "chamber"}') as rq_sal \gset
select my_request_create('data_change', null, '{"iban": "SA4420000001234567891234"}') as rq_iban \gset
select t.pv_as('1');                      -- the owner issues an employment letter and a salary letter directly
select hr_issue_letter(:'e1', 'employment', 'ar') as l_emp \gset
select hr_issue_letter(:'e1', 'salary', 'ar', true) as l_sal \gset
select t.pv_as('2');                      -- a posted payroll run (HR generates, finance approves and posts)
select generate_payroll(to_char(local_today(), 'YYYY-MM')) as run \gset
select t.pv_as('5');
select approve_payroll(:'run');
select post_payroll(:'run');

-- ── 3. HR with salaries sees what the employee sees ─────────────────────
select t.pv_as('2');
insert into t.v (k, txt) values ('pv_seen', coalesce(t.pv_seen(:'e1')::text, '-'));
select t.ok((select jsonb_array_length(p -> 'payslips') = 1 and (p -> 'home' -> 'last_payslip' ->> 'net')::numeric > 0
                and jsonb_array_length(p -> 'letters') = 2 and (p ->> 'letters_hidden')::int = 0
                and (p ->> 'salaries_visible')::boolean
                and exists (select 1 from jsonb_array_elements(p -> 'requests') r where r -> 'payload' ->> 'iban' = 'SA4420000001234567891234')
                and jsonb_array_length(p -> 'home' -> 'pending') = 3
                and (p -> 'leave' -> 'annual' ->> 'pending')::numeric = 3
                and p -> 'account' ->> 'status' = 'active'
             from (select portal_preview(:'e1') as p) x), 'HR (hr.salaries): payslips, all letters, the IBAN in full, pending requests and leave');
select t.ok(coalesce(t.pv_seen(:'e1')::text, '-') = (select txt from t.v where k = 'pv_seen'), 'the preview does not touch the employee''s last visit');
select t.ok((select provolatile = 's' from pg_proc where proname = 'portal_preview'), 'portal_preview is STABLE: it cannot write');

-- ── 4. hr.view without hr.salaries: no payslips, no salary letter, IBAN masked ─
select t.pv_as('3');
select t.ok((select p -> 'payslips' = 'null'::jsonb and p -> 'home' -> 'last_payslip' = 'null'::jsonb
                and jsonb_array_length(p -> 'letters') = 1 and (p ->> 'letters_hidden')::int = 1
                and not (p ->> 'salaries_visible')::boolean
                and p::text not like '%SA4420000001234567891234%' and p::text like '%SA44%1234%'
             from (select portal_preview(:'e1') as p) x), 'hr.view only: no payslips, the salary letter hidden, the IBAN masked');

-- ── 5. permissions, branch scope, companies ─────────────────────────────
select t.pv_as('7');
select t.fails(format('select portal_preview(%L)', :'e1'), 'permission denied: hr.view');
select t.act('00000000-0000-0000-0000-0000000053b1', :'org');
select t.fails(format('select portal_preview(%L)', :'e1'), 'permission denied: hr.view');
select t.fails(format('select portal_preview(%L)', :'e2'), 'permission denied: hr.view');
select t.fails(format('select hr_letter_preview(%L, %L)', :'e1', 'employment'), 'permission denied: hr.manage');
select t.fails(format('select ess_request_letter_preview(%L)', :'rq_sal'), 'request not found');
select t.pv_as('4');
select t.ok((select portal_preview(:'e2') -> 'employee' ->> 'code' = 'PV-02'), 'branch HR previews an employee of their branch');
select t.fails(format('select portal_preview(%L)', :'e1'), 'employee not found');
select t.fails(format('select hr_letter_preview(%L, %L)', :'e1', 'employment'), 'employee not found');
select t.fails(format('select ess_request_letter_preview(%L)', :'rq_sal'), 'request not found');
select t.act('00000000-0000-0000-0000-0000000053a6', null);
insert into t.v select 'pv_org2', create_organization('شركة أخرى للمعاينة', 'Other Preview Co', '309990000199303');
select t.act('00000000-0000-0000-0000-0000000053a6', (select id from t.v where k = 'pv_org2'));
select t.fails(format('select portal_preview(%L)', :'e1'), 'employee not found');
select t.fails(format('select hr_letter_preview(%L, %L)', :'e1', 'employment'), 'employee not found');
select t.fails(format('select ess_request_letter_preview(%L)', :'rq_sal'), 'request not found');
reset role; set role anon;
select t.fails(format('select portal_preview(%L)', :'e1'), 'permission denied');
select t.fails(format('select _ess_letter_draft(%L, %L, %L, false, null, null)', :'e1', 'employment', 'ar'), 'permission denied');
reset role; set role authenticated;
select t.pv_as('2');
select t.fails(format('select _ess_letter_draft(%L, %L, %L, false, null, null)', :'e1', 'employment', 'ar'), 'permission denied');

-- ── 6. service switches ─────────────────────────────────────────────────
select save_ess_settings('{"services": {"payslips": false, "letters": false, "leave": false, "advances": false, "announcements": false}}');
select t.ok((select p -> 'payslips' = 'null'::jsonb and p -> 'letters' = 'null'::jsonb and p -> 'leave' = 'null'::jsonb
                and p -> 'home' -> 'leave' = 'null'::jsonb and p -> 'home' -> 'last_payslip' = 'null'::jsonb
                and p -> 'advances' = 'null'::jsonb and p -> 'announcements' = 'null'::jsonb
                and jsonb_array_length(p -> 'requests') = 3
             from (select portal_preview(:'e1') as p) x), 'switched-off services are not in the preview; requests stay listed');
select t.act('00000000-0000-0000-0000-0000000053b1', :'org');
select t.fails('select * from my_letters()', 'turned off');
select t.ok(jsonb_array_length(my_requests()) = 3, 'the employee still sees their requests with letters off (as in the preview)');
select t.pv_as('2');
select save_ess_settings('{"enabled": false, "services": {"payslips": true, "letters": true, "leave": true, "advances": true, "announcements": true}}');
select t.ok((select portal_preview(:'e1') ->> 'enabled' = 'false'), 'the preview says when the portal is off for the company');
select save_ess_settings('{"enabled": true}');

-- ── 7. letter preview = the issued letter ───────────────────────────────
select t.pv_as('2');
select hr_letter_preview(:'e1', 'salary', 'ar', true, 'بنك تجريبي') as pv \gset
select t.ok((select (:'pv'::jsonb ->> 'number') is null and (:'pv'::jsonb ->> 'preview')::boolean and :'pv'::jsonb ->> 'stamp_image' = :'png'
               and :'pv'::jsonb ->> 'signer_name' = 'مدير الموارد التجريبي' and (:'pv'::jsonb -> 'salary' ->> 'total')::numeric = 10000
               and :'pv'::jsonb ->> 'branch_id' = :'hq' and :'pv'::jsonb ->> 'addressee' = 'بنك تجريبي'),
            'the direct-issue preview: real employee data, salary, branch, signer and stamp, no number');
select count(*) as letters_before from ess_letters \gset
select t.ok((select count(*) from ess_letters) = :letters_before, 'a preview issues nothing');
select hr_issue_letter(:'e1', 'salary', 'ar', true, 'بنك تجريبي') as l_new \gset
select t.ok((select (letter_document(:'l_new') - 'id' - 'number' - 'token' - 'issue_date' - 'issued_at' - 'issued_by' - 'status' - 'revoked_at'
                     - 'revoked_by' - 'revoke_reason' - 'attest_history' - 'attest_file' - 'signature_id' - 'stamp_id' - 'attest_status_at' - 'attest_note')
               = (:'pv'::jsonb - 'id' - 'number' - 'token' - 'issue_date' - 'status' - 'preview' - 'attest_history' - 'show_seal' - 'missing')),
            'the issued letter carries exactly what the preview showed');
select t.fails(format('select hr_letter_preview(%L, %L)', :'e1', 'experience'), 'service has ended');
select t.pv_as('3');
select t.fails(format('select hr_letter_preview(%L, %L)', :'e1', 'employment'), 'permission denied: hr.manage');

-- a pending request: HR with salaries sees the salary, final step; the viewer gets it without the salary
select t.pv_as('2');
select ess_request_letter_preview(:'rq_sal') as rp \gset
select t.ok((select (:'rp'::jsonb -> 'salary' ->> 'total')::numeric = 10000 and not (:'rp'::jsonb ->> 'salary_hidden')::boolean
               and (:'rp'::jsonb ->> 'final_step')::boolean and :'rp'::jsonb ->> 'attestation' = 'chamber' and :'rp'::jsonb ->> 'attest_status' = 'awaiting'),
            'request preview: the salary, the chamber attestation start, final step');
select t.pv_as('3');
select t.ok((select p -> 'salary' = 'null'::jsonb and (p ->> 'salary_hidden')::boolean from (select ess_request_letter_preview(:'rq_sal') as p) x),
            'request preview without hr.salaries: the salary is left out');
select t.pv_as('2');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'rq_sal'), true) = 'approved', 'HR approves the letter request');
select t.pv_as('1');                      -- the owner reads the audit log
select t.ok((select l.attestation = 'chamber' and l.attest_status = 'awaiting' and (l.salary ->> 'total')::numeric = 10000
               and l.signer_name = 'مدير الموارد التجريبي'
               and exists (select 1 from ess_letter_attest_events v where v.letter_id = l.id and v.status = 'awaiting')
               and exists (select 1 from audit_log a where a.action = 'ess.letter.issue' and a.entity_id = l.id::text)
             from ess_letters l where l.request_id = :'rq_sal'), 'issuing after the preview: same semantics (chamber start, history, audit)');
select t.pv_as('2');
select t.fails(format('select ess_request_letter_preview(%L)', :'rq_sal'), 'no longer pending');

\echo '  ✓ portal preview: hr.view + branch + company, salaries only with hr.salaries, service switches, before activation, writes nothing; letter preview = issued letter, its checks, request preview hides salary without hr.salaries'
