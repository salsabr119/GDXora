-- Letters (0055): every employee field a letter's template uses is required to issue it. HR's direct issue and the
-- final approval of an employee's letter request are refused with a bilingual list of the missing fields; the approval
-- is atomic (the step, the request and the employee's request stay pending, nothing is issued or audited); the
-- previews list the missing fields; the employee is warned at request time but may submit; after the file is
-- completed the letter issues; a company template that does not state the ID does not need it. Fictitious data only.
\set QUIET on
set client_min_messages = warning;

reset role;
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000055a1', 'lr-owner@lr.test', '{"full_name":"مالك الخطابات"}'),
  ('00000000-0000-0000-0000-0000000055a2', 'lr-hr@lr.test',    '{"full_name":"موارد الخطابات"}');
update auth.users set invited_at = now() where id = '00000000-0000-0000-0000-0000000055a1';

create or replace function t.lr_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-0000000055a' || p)::uuid, (select id from t.v where k = 'lr_org'))
$$;
grant execute on all functions in schema t to authenticated, service_role, anon;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. company, HR, employees with gaps in their files ──────────────────
select t.act('00000000-0000-0000-0000-0000000055a1', null);
insert into t.v select 'lr_org', create_organization('شركة الخطابات التجريبية', 'Letters Demo Co', '309990000550003');
select id as org from t.v where k = 'lr_org' \gset
select t.lr_as('1');
select add_member('lr-hr@lr.test', 'hr', 'موارد الخطابات');
select save_employees(jsonb_build_array(
  -- no national ID
  jsonb_build_object('code', 'LR-01', 'first_name_ar', 'هند', 'last_name_ar', 'التجريبية', 'first_name_en', 'Hind', 'last_name_en', 'Demo',
                     'hire_date', '2021-05-01', 'email', 'lr-e1@lr.test', 'job_title', 'محللة', 'basic_salary', 7000),
  -- no English name, no job title, no pay
  jsonb_build_object('code', 'LR-02', 'first_name_ar', 'ماجد', 'last_name_ar', 'التجريبي', 'hire_date', '2022-01-01',
                     'national_id', '1999999552', 'basic_salary', 0),
  -- no national ID (custom template case)
  jsonb_build_object('code', 'LR-03', 'first_name_ar', 'سعاد', 'last_name_ar', 'التجريبية', 'hire_date', '2023-01-01',
                     'job_title', 'منسقة', 'basic_salary', 5000)));
select id as e1 from employees where code = 'LR-01' \gset
select id as e2 from employees where code = 'LR-02' \gset
select id as e3 from employees where code = 'LR-03' \gset

-- ── 2. HR direct issue: preview lists, issue refuses ────────────────────
select t.lr_as('2');
select t.ok((select p -> 'missing' = '["national_id"]'::jsonb and (p ->> 'preview')::boolean and p ->> 'employee_id' = :'e1'
             from (select hr_letter_preview(:'e1', 'employment', 'ar') as p) x), 'preview: the missing ID is listed, the preview still opens');
select t.fails(format('select hr_issue_letter(%L, %L, %L)', :'e1', 'employment', 'ar'),
               '^لا يمكن إصدار الخطاب — بيانات ناقصة في ملف الموظف: رقم الهوية / Cannot issue the letter — missing in the employee file: ID number$');
select t.ok((select count(*) = 0 from ess_letters where employee_id = :'e1'), 'nothing issued');
select t.ok((select p -> 'missing' = '["name_en", "job_title", "salary"]'::jsonb
             from (select hr_letter_preview(:'e2', 'salary', 'en', true) as p) x), 'English salary letter: English name, job title, salary');
select t.ok((select p -> 'missing' = '["job_title"]'::jsonb
             from (select hr_letter_preview(:'e2', 'salary', 'ar', false) as p) x), 'salary not stated → the pay is not required');
select t.fails(format('select hr_issue_letter(%L, %L, %L, true)', :'e2', 'to_whom', 'ar'),
               'المسمى الوظيفي، بيانات الراتب / .*Job title, Salary details');
reset role;
select t.ok((select _ess_letter_missing(jsonb_build_object('letter_type', 'experience', 'lang', 'ar',
               'employee', jsonb_build_object('name_ar', 'س', 'nationality', 'SA', 'national_id', '1', 'job_title', 'ف', 'hire_date', '2020-01-01'))))
            = array['end_date'], 'experience letter needs the end date');
set role authenticated;

-- ── 3. the employee asks: warned, may still submit ──────────────────────
reset role;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000055b1', 'lr-e1@lr.test');
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false), t.act(null, :'org');
select portal_activate_account(:'e1', '00000000-0000-0000-0000-0000000055a2');
reset role; set role authenticated; select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000055b1', :'org');
select t.ok(my_letter_missing('employment', 'ar') = '["national_id"]'::jsonb, 'the employee sees their missing ID at request time');
select t.ok(my_letter_missing('salary', 'en', true) = '["national_id"]'::jsonb, 'English name and pay present');
select my_request_create('letter', 'employment', '{"lang": "ar"}') as rq \gset

-- ── 4. the final approval is atomic: refused, nothing committed ─────────
select t.lr_as('2');
select t.ok((select status = 'pending' from ess_requests where id = :'rq'), 'the request is submitted anyway');
select request_id as apr, step_id as st from my_approvals() where doc_id = :'rq' \gset
select t.ok((select p -> 'missing' = '["national_id"]'::jsonb and (p ->> 'final_step')::boolean
             from (select ess_request_letter_preview(:'rq') as p) x), 'the approver sees the missing ID in the preview');
select count(*) as audit_before from audit_log where org_id = :'org' \gset
select t.fails(format('select decide_approval_step(%L, true)', :'st'), 'لا يمكن إصدار الخطاب — بيانات ناقصة في ملف الموظف: رقم الهوية');
select t.fails(format('select decide_approval(%L, true)', :'apr'), 'Cannot issue the letter — missing in the employee file: ID number');
select t.ok((select status = 'pending' and decided_at is null from approval_steps where id = :'st'), 'the step is still pending');
select t.ok((select status = 'pending' from approval_requests where id = :'apr'), 'the approval request is still pending');
select t.ok((select status = 'pending' and result_id is null and decided_at is null from ess_requests where id = :'rq'), 'the employee''s request is still pending');
select t.ok((select count(*) = 0 from ess_letters where request_id = :'rq'), 'no letter issued');
select t.ok((select count(*) from audit_log where org_id = :'org') = :audit_before, 'no audit entry left behind');

-- ── 5. after the ID is filled the approval issues ───────────────────────
reset role;
update employees set national_id = '1999999551' where id = :'e1';
set role authenticated; select set_config('request.jwt.claim.role', 'authenticated', false);
select t.lr_as('2');
select t.ok((select p -> 'missing' = '[]'::jsonb from (select ess_request_letter_preview(:'rq') as p) x), 'nothing missing now');
select t.ok(decide_approval_step(:'st', true) = 'approved', 'approve & issue succeeds');
select t.ok((select l.employee ->> 'national_id' = '1999999551' from ess_letters l where l.request_id = :'rq'), 'the letter states the ID');
select t.ok((select status = 'approved' and result_id is not null from ess_requests where id = :'rq'), 'the request is approved with its letter');
select t.ok(hr_issue_letter(:'e1', 'salary', 'en', true) is not null, 'HR direct issue succeeds too');

-- ── 6. a company template without the ID issues fine without it ─────────
select save_ess_settings(jsonb_build_object('letter_templates', jsonb_build_object(
  'employment_ar', 'تشهد {company_name} بأن {title}/ {employee_name} يعمل لديها بوظيفة «{job_title}» منذ {hire_date}.')));
select t.ok((select p -> 'missing' = '[]'::jsonb from (select hr_letter_preview(:'e3', 'employment', 'ar') as p) x), 'custom template: the ID is not required');
select hr_issue_letter(:'e3', 'employment', 'ar') as l3 \gset
select t.ok((select template like '%{job_title}%' and employee ->> 'national_id' is null from ess_letters where id = :'l3'), 'issued without the ID');
select t.fails(format('select hr_issue_letter(%L, %L, %L)', :'e3', 'employment', 'en'), 'Name in English, ID number');   -- built-in English text

\echo '  ✓ letter required fields: issue refused with the missing fields (HR and final approval, atomic), previews list them, employee warned, issues once filled, custom template without the ID'
