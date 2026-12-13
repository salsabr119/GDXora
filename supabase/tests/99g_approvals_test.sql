-- Approval workflow: billings approved by finance, payroll by each department's manager (owner on behalf)
\set QUIET on
set client_min_messages = warning;
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000000a1', 'apr-owner@d.test',   '{"full_name":"Owner"}'),
  ('00000000-0000-0000-0000-0000000000a2', 'apr-pm@d.test',      '{"full_name":"PM"}'),
  ('00000000-0000-0000-0000-0000000000a3', 'apr-finance@d.test', '{"full_name":"Finance"}'),
  ('00000000-0000-0000-0000-0000000000a4', 'apr-eng@d.test',     '{"full_name":"Eng head"}'),
  ('00000000-0000-0000-0000-0000000000a5', 'apr-ops@d.test',     '{"full_name":"Ops head"}'),
  ('00000000-0000-0000-0000-0000000000a6', 'apr-admin@d.test',   '{"full_name":"Admin"}');
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);

-- a fresh company: the workflow is off until the company turns it on
select t.act('00000000-0000-0000-0000-0000000000a1', null);
insert into t.v select 'orgD', create_organization('شركة دال التجريبية', 'Dal Demo Co');
select t.act('00000000-0000-0000-0000-0000000000a1', (select id from t.v where k = 'orgD'));
select add_member('apr-pm@d.test', 'project_manager', 'مدير المشروع');
select add_member('apr-finance@d.test', 'finance_manager', 'المدير المالي');
select add_member('apr-eng@d.test', 'sales', 'رئيس الهندسة');     -- no payroll or projects permission at all
select add_member('apr-ops@d.test', 'sales', 'رئيس التشغيل');
select add_member('apr-admin@d.test', 'admin', 'مدير النظام');
select t.ok(not approval_enabled((select id from t.v where k = 'orgD'), 'progress_billing')
            and not approval_enabled((select id from t.v where k = 'orgA'), 'payroll_run'), 'workflow off by default');

insert into customers (name_ar) values ('عميل تجريبي') returning id as cust \gset
insert into projects (name_ar, customer_id) values ('مشروع الاعتمادات', :'cust') returning id as prj \gset
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price) values
  (:'prj', '1', 'أعمال خرسانة', 'م3', 100, 500), (:'prj', '2', 'أعمال بلوك', 'م2', 400, 60);

select t.act('00000000-0000-0000-0000-0000000000a2', (select id from t.v where k = 'orgD'));
select prepare_progress_billing(:'prj') as pb \gset
update progress_billing_lines set cumulative_qty = 40 where billing_id = :'pb';
select t.fails(format($$select submit_for_approval('progress_billing', '%s')$$, :'pb'), 'workflow is off');
select t.fails($$select set_approval_workflow('progress_billing', true)$$, 'permission denied: settings.manage');

select t.act('00000000-0000-0000-0000-0000000000a1', (select id from t.v where k = 'orgD'));
select set_approval_workflow('progress_billing', true);
select set_approval_workflow('payroll_run', true);
select t.fails($$insert into approval_settings (org_id, doc_type, enabled) values (current_org_id(), 'payroll_run', false)$$, 'permission denied');

-- ── progress billing: PM prepares and submits, finance decides ──────────
select t.act('00000000-0000-0000-0000-0000000000a2', (select id from t.v where k = 'orgD'));
select t.fails(format($$select invoice_progress_billing('%s')$$, :'pb'), 'needs approval before it can be invoiced');
select submit_for_approval('progress_billing', :'pb', 'مستخلص شهر أكتوبر') as rq1 \gset
select t.ok((select status = 'pending' and doc_amount = 40 * 500 + 40 * 60 and submitted_name = 'مدير المشروع' from approval_requests where id = :'rq1'), 'submitted with amount and preparer');
select t.fails(format($$select submit_for_approval('progress_billing', '%s')$$, :'pb'), 'already submitted');
select t.fails(format($$update progress_billing_lines set cumulative_qty = 50 where billing_id = '%s'$$, :'pb'), 'withdraw the approval request');
select t.fails(format($$update progress_billings set notes = 'x' where id = '%s'$$, :'pb'), 'withdraw the approval request');
select t.fails(format($$delete from progress_billings where id = '%s'$$, :'pb'), 'withdraw the approval request');
select t.fails(format($$select invoice_progress_billing('%s')$$, :'pb'), 'needs approval before it can be invoiced');
select t.fails(format($$select decide_approval('%s', true)$$, :'rq1'), 'cannot approve your own request');
select t.ok((select count(*) = 0 from my_approvals()), 'the preparer has nothing to approve');
select t.fails($$insert into approval_requests (org_id, doc_type, doc_id) values (current_org_id(), 'progress_billing', gen_random_uuid())$$, 'permission denied');

select t.act('00000000-0000-0000-0000-0000000000a3', (select id from t.v where k = 'orgD'));
select t.ok(has_perm('approvals.billing') and not has_perm('projects.view'), 'finance approves billings without the projects module');
select t.ok((select count(*) = 1 and bool_and(doc_id = :'pb' and not on_behalf) from my_approvals()) and my_approvals_count() = 1, 'billing in the finance inbox');
select step_id as bstep from my_approvals() \gset
select t.ok((select jsonb_array_length(approval_step_details(:'bstep')) = 2), 'finance sees the billed items');
select t.fails(format($$select decide_approval_step('%s', false)$$, :'bstep'), 'rejection needs a reason');
select t.fails(format($$select decide_approval_step('%s', false, '   ')$$, :'bstep'), 'rejection needs a reason');
select decide_approval_step(:'bstep', false, 'كمية البلوك تتجاوز المنفذ فعلياً');
select t.fails(format($$select decide_approval_step('%s', true)$$, :'bstep'), 'no longer pending');

-- back to draft: the PM corrects and resubmits; finance approves; now it can be invoiced
select t.act('00000000-0000-0000-0000-0000000000a2', (select id from t.v where k = 'orgD'));
select t.ok((select status = 'draft' from progress_billings where id = :'pb'), 'billing still a draft after rejection');
select t.ok((select status = 'rejected' and decision_note = 'كمية البلوك تتجاوز المنفذ فعلياً' from approval_requests where id = :'rq1'), 'the preparer sees the rejection reason');
update progress_billing_lines l set cumulative_qty = 25 from project_boq_items b where b.id = l.boq_item_id and l.billing_id = :'pb' and b.item_no = '2';
select submit_for_approval('progress_billing', :'pb') as rq2 \gset
select t.act('00000000-0000-0000-0000-0000000000a3', (select id from t.v where k = 'orgD'));
select t.ok(decide_approval(:'rq2', true, 'موافق') = 'approved', 'finance approves');
select t.act('00000000-0000-0000-0000-0000000000a2', (select id from t.v where k = 'orgD'));
select t.fails(format($$update progress_billing_lines set cumulative_qty = 60 where billing_id = '%s'$$, :'pb'), 'withdraw the approval request');
select invoice_progress_billing(:'pb') as inv \gset
select t.ok((select status = 'invoiced' and invoice_id = :'inv' and current_gross = 40 * 500 + 25 * 60 from progress_billings where id = :'pb'), 'approved billing invoiced');
select t.fails(format($$select cancel_approval('%s')$$, :'rq2'), 'already carried out');
select t.ok((select count(*) = 2 from approval_requests where doc_id = :'pb')
            and (select string_agg(action, ',' order by at, id) = 'submit,reject,submit,approve' from approval_events where request_id in (:'rq1', :'rq2')),
            'billing approval history kept');
select t.act('00000000-0000-0000-0000-0000000000a1', (select id from t.v where k = 'orgD'));
select t.ok((select count(*) = 4 from audit_log where entity = 'progress_billing' and entity_id = :'pb' and action like 'approval.%'), 'decisions in the audit log');

-- no self-approval: an administrator who prepares a billing cannot approve it, even holding approvals.billing
select t.act('00000000-0000-0000-0000-0000000000a6', (select id from t.v where k = 'orgD'));
select t.ok(has_perm('approvals.billing') and has_perm('projects.manage'), 'administrator both prepares and approves billings');
select prepare_progress_billing(:'prj') as pb2 \gset
update progress_billing_lines l set cumulative_qty = 60 from project_boq_items b where b.id = l.boq_item_id and l.billing_id = :'pb2' and b.item_no = '1';
select submit_for_approval('progress_billing', :'pb2') as rq3 \gset
select t.ok((select count(*) = 0 from my_approvals()), 'own submission not in the inbox');
select (select id from approval_steps where request_id = :'rq3') as rq3_step \gset
select t.fails(format($$select decide_approval('%s', true)$$, :'rq3'), 'cannot approve your own request');
select t.fails(format($$select decide_approval_step('%s', true)$$, :'rq3_step'), 'cannot approve your own request');
select t.fails(format($$select decide_approval_step('%s', false, 'x')$$, :'rq3_step'), 'cannot approve your own request');
select t.act('00000000-0000-0000-0000-0000000000a3', (select id from t.v where k = 'orgD'));
select t.ok(decide_approval(:'rq3', true) = 'approved', 'another approver decides it');
select t.act('00000000-0000-0000-0000-0000000000a1', (select id from t.v where k = 'orgD'));
select t.ok((select not self_approval and decided_by = '00000000-0000-0000-0000-0000000000a3' from approval_steps where id = :'rq3_step'), 'decided by finance, not self');

-- ── payroll: each department's manager approves their own people ───────
select t.act('00000000-0000-0000-0000-0000000000a1', (select id from t.v where k = 'orgD'));
select save_employees('[
  {"code": "D-01", "first_name_ar": "رئيس", "last_name_ar": "الهندسة", "hire_date": "2025-01-01", "basic_salary": 15000},
  {"code": "D-02", "first_name_ar": "مهندس", "last_name_ar": "موقع", "hire_date": "2025-01-01", "basic_salary": 9000},
  {"code": "D-03", "first_name_ar": "رئيس", "last_name_ar": "التشغيل", "hire_date": "2025-01-01", "basic_salary": 14000, "email": "APR-ops@d.test"},
  {"code": "D-04", "first_name_ar": "مشرف", "last_name_ar": "تشغيل", "hire_date": "2025-01-01", "basic_salary": 7000},
  {"code": "D-05", "first_name_ar": "أمين", "last_name_ar": "مستودع", "hire_date": "2025-01-01", "basic_salary": 5000}]');
update employees set user_id = '00000000-0000-0000-0000-0000000000a4' where code = 'D-01';   -- linked login
select save_departments('[
  {"code": "ENG", "name_ar": "الهندسة", "head_ref": "D-01"},
  {"code": "SITE", "name_ar": "المواقع", "parent_ref": "ENG"},
  {"code": "OPS", "name_ar": "التشغيل", "head_ref": "D-03"},
  {"code": "STR", "name_ar": "المستودع"}]');
update employees e set department_id = d.id from departments d
 where d.org_id = e.org_id and (e.code, d.code) in (('D-01','ENG'), ('D-02','SITE'), ('D-03','OPS'), ('D-04','OPS'), ('D-05','STR'));
select generate_payroll('2026-10') as run \gset
select t.fails(format($$select approve_payroll('%s')$$, :'run'), 'every department must approve');
select submit_for_approval('payroll_run', :'run') as prq1 \gset
-- steps: the site engineer → engineering head (unit without a head goes up); ops supervisor → ops head;
-- each head's own line and the store (no head) → nobody below the owner
select t.ok((select count(*) = 5 from approval_steps where request_id = :'prq1'), 'one step per department and approver');
select t.ok((select approver_name = 'رئيس الهندسة' from approval_steps s join departments d on d.id = s.department_id
              where s.request_id = :'prq1' and d.code = 'SITE'), 'sub-unit without a head goes to the head above');
select t.ok((select approver_employee_id is null from approval_steps s join departments d on d.id = s.department_id
              where s.request_id = :'prq1' and d.code = 'ENG'), 'a head never approves their own salary');
select t.fails(format($$update payroll_lines set additions = 100 where run_id = '%s'$$, :'run'), 'withdraw the approval request');
select t.fails(format($$delete from payroll_runs where id = '%s'$$, :'run'), 'withdraw the approval request');

-- withdraw and resubmit (the preparer or payroll.manage may withdraw; a manager may not)
select t.act('00000000-0000-0000-0000-0000000000a4', (select id from t.v where k = 'orgD'));
select t.fails(format($$select cancel_approval('%s')$$, :'prq1'), 'permission denied');
select t.act('00000000-0000-0000-0000-0000000000a1', (select id from t.v where k = 'orgD'));
select cancel_approval(:'prq1', 'نسيت بدل الإضافي');
update payroll_lines set additions = 500 where run_id = :'run' and employee_id = (select id from employees where code = 'D-04');
select submit_for_approval('payroll_run', :'run') as prq2 \gset

-- the engineering head (linked login) sees and approves only the site engineer's line
select t.act('00000000-0000-0000-0000-0000000000a4', (select id from t.v where k = 'orgD'));
select t.ok(not has_perm('payroll.view') and (select count(*) from payroll_runs) = 0, 'manager has no payroll access');
select t.ok((select count(*) = 1 from my_approvals()), 'one step waits for the engineering head');
select step_id as eng_step from my_approvals() \gset
select t.ok((select jsonb_array_length(d) = 1 and d -> 0 ->> 'code' = 'D-02' from approval_step_details(:'eng_step') d), 'manager sees only their department''s lines');
select t.act('00000000-0000-0000-0000-0000000000a1', (select id from t.v where k = 'orgD'));
select s.id as ops_step from approval_steps s join departments d on d.id = s.department_id
 where s.request_id = :'prq2' and d.code = 'OPS' and s.approver_employee_id is not null \gset
select s.id as str_step from approval_steps s join departments d on d.id = s.department_id where s.request_id = :'prq2' and d.code = 'STR' \gset
select t.act('00000000-0000-0000-0000-0000000000a4', (select id from t.v where k = 'orgD'));
select t.fails(format($$select decide_approval_step('%s', true)$$, :'ops_step'), 'not the approver');
select t.fails(format($$select approval_step_details('%s')$$, :'ops_step'), 'permission denied');
select t.fails(format($$select decide_approval_step('%s', true)$$, :'str_step'), 'not the approver');
select t.ok(decide_approval_step(:'eng_step', true) = 'pending', 'engineering approved, run still pending');

-- the ops head is found by e-mail (no linked login) and rejects with a reason
select t.act('00000000-0000-0000-0000-0000000000a5', (select id from t.v where k = 'orgD'));
select t.ok((select count(*) = 1 and bool_and(step_id = :'ops_step') from my_approvals()), 'ops head found by the employee e-mail');
select decide_approval_step(:'ops_step', false, 'بدل الإضافي غير معتمد');
select t.act('00000000-0000-0000-0000-0000000000a1', (select id from t.v where k = 'orgD'));
select t.ok((select status = 'rejected' and decision_note = 'بدل الإضافي غير معتمد' from approval_requests where id = :'prq2')
            and (select count(*) = 3 from approval_steps where request_id = :'prq2' and status = 'skipped'), 'one rejection returns the whole run');

-- corrected and resubmitted; managers approve their own, the owner approves the rest on their behalf
select t.ok((select status = 'draft' from payroll_runs where id = :'run'), 'run back to draft');
update payroll_lines set additions = 0 where run_id = :'run';
select submit_for_approval('payroll_run', :'run') as prq3 \gset
select t.act('00000000-0000-0000-0000-0000000000a5', (select id from t.v where k = 'orgD'));
select decide_approval(:'prq3', true);
select t.act('00000000-0000-0000-0000-0000000000a1', (select id from t.v where k = 'orgD'));
select t.ok((select count(*) = 4 and bool_and(on_behalf) from my_approvals()), 'owner may approve every remaining department on behalf');
select t.fails(format($$select approve_payroll('%s')$$, :'run'), 'every department must approve');
select t.ok(decide_approval(:'prq3', true, 'اعتماد عن الأقسام') = 'approved', 'all departments approved');
select t.ok((select count(*) = 4 from approval_steps where request_id = :'prq3' and on_behalf and decided_by = '00000000-0000-0000-0000-0000000000a1')
            and (select not on_behalf from approval_steps s join departments d on d.id = s.department_id
                  where s.request_id = :'prq3' and d.code = 'OPS' and s.approver_employee_id is not null), 'on-behalf decisions marked');
select t.ok((select count(*) = 4 from approval_events where request_id = :'prq3' and action = 'approve' and self_approval)
            and (select count(*) = 4 from approval_steps where request_id = :'prq3' and self_approval), 'owner approving their own submission is flagged');
select t.ok((select count(*) = 1 from approval_steps where request_id = :'prq3' and not self_approval), 'the ops head''s approval is not a self-approval');
select approve_payroll(:'run');
select post_payroll(:'run');
select t.ok((select status = 'posted' from payroll_runs where id = :'run'), 'approved run posted as before');
select t.ok((select string_agg(status, ',' order by submitted_at) = 'cancelled,rejected,approved' from approval_requests where doc_id = :'run'), 'payroll history kept');
select t.ok((select count(*) from approval_events where request_id in (:'prq1', :'prq2', :'prq3')) = 1 + 1 + 1 + 1 + 1 + 1 + 5, 'every action recorded');

-- ── isolation ───────────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgB'));
select t.ok((select count(*) from approval_requests) = 0 and (select count(*) from approval_steps) = 0
            and (select count(*) from approval_events) = 0 and (select count(*) from my_approvals()) = 0, 'other company sees nothing');
select t.fails(format($$select decide_approval_step('%s', true)$$, :'bstep'), 'approval step not found');
select t.fails(format($$select approval_step_details('%s')$$, :'eng_step'), 'approval step not found');
select t.fails(format($$select cancel_approval('%s')$$, :'rq2'), 'live approval request not found');
select t.fails(format($$select submit_for_approval('payroll_run', '%s')$$, :'run'), 'document not found');
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgD'));
select t.fails(format($$select decide_approval('%s', true)$$, :'rq2'), 'no active organization|not found');
reset role;
\echo '  ✓ approvals: billings by finance, payroll by department managers (owner on behalf), rejections with reasons, history, isolation'
