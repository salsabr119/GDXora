-- «يحتاج انتباهك»: each item appears when its condition holds and goes when fixed; permissions; tenant isolation
\set QUIET on
set client_min_messages = warning;
insert into auth.users (id, email, raw_user_meta_data, invited_at) values
  ('00000000-0000-0000-0000-0000000003a1', 'attn-owner@n.test',   '{"full_name":"Owner"}', now()),
  ('00000000-0000-0000-0000-0000000003a2', 'attn-hr@n.test',      '{"full_name":"HR"}', null),
  ('00000000-0000-0000-0000-0000000003a3', 'attn-finance@n.test', '{"full_name":"Finance"}', null);

create or replace function t.attn(p_kind text) returns boolean language sql as $$
  select exists (select 1 from attention_items() where kind = p_kind)
$$;
create or replace function t.attn_ok() returns boolean language sql as $$
  select attention_count() = (select count(*) from attention_items())
$$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── a fresh company: nothing needs attention ────────────────────────────
select t.act('00000000-0000-0000-0000-0000000003a1', null);
insert into t.v select 'orgAttn', create_organization('شركة نون التجريبية', 'Noon Demo Co', '312345678900003');
select t.act('00000000-0000-0000-0000-0000000003a1', (select id from t.v where k = 'orgAttn'));
select add_member('attn-hr@n.test', 'hr', 'الموارد البشرية');
select add_member('attn-finance@n.test', 'finance_manager', 'المدير المالي');
select t.ok(attention_count() = 0 and not exists (select 1 from attention_items()), 'fresh company: nothing needs attention');

select (save_employees('[{"first_name_ar": "سالم", "last_name_ar": "المدير", "nationality": "SA", "hire_date": "2020-01-01", "basic_salary": 9000, "housing_allowance": 2000}]'))[1] as e1 \gset
select t.ok(attention_count() = 0, 'an employee with complete data and no units: still nothing');

-- ── 1. overdue customer invoices ────────────────────────────────────────
insert into invoices (invoice_kind, issue_date, due_date) values ('simplified', local_today() - 75, local_today() - 45) returning id as i1 \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
values (:'i1', 'خدمات استشارية', 1, 10000, (select id from tax_codes where code = 'VAT15'));
select issue_invoice(:'i1'); select zatca_attach(:'i1', 'HASH-N1', 'QR-N1', '<Invoice/>');
select t.ok((select severity = 'warning' and count = 1 and amount = 11500 and link = '/reports/overdue' and title_ar like '%45%' and action_ar = 'تحصيل'
               from attention_items() where kind = 'ar_overdue'), 'invoice 45 days late → warning with amount, count and link');
insert into invoices (invoice_kind, issue_date, due_date) values ('simplified', local_today() - 100, local_today() - 70) returning id as i2 \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
values (:'i2', 'خدمات صيانة', 1, 2000, (select id from tax_codes where code = 'VAT15'));
select issue_invoice(:'i2'); select zatca_attach(:'i2', 'HASH-N2', 'QR-N2', '<Invoice/>');
select t.ok((select severity = 'danger' and count = 2 and amount = 13800 and title_en like '%70 days%' from attention_items() where kind = 'ar_overdue'),
            'oldest more than 60 days late → danger');

-- ── 2. expiring documents (on the same employee) ────────────────────────
update employees set id_expiry = local_today() + 10 where id = :'e1';
select t.ok((select severity = 'warning' and count = 1 and link = '/reports/expiry?days=30&docs=ids&from=documents_expiring' from attention_items() where kind = 'documents_expiring'),
            'iqama expiring in 10 days → warning');
update employees set passport_expiry = local_today() - 3 where id = :'e1';
select t.ok((select severity = 'danger' and count = 2 and title_ar like '%منتهية%' from attention_items() where kind = 'documents_expiring'),
            'an expired passport → danger');
select t.ok(t.attn_ok(), 'count = rows (owner)');

-- ── 3. permissions: each user sees only their modules ───────────────────
select t.act('00000000-0000-0000-0000-0000000003a2', (select id from t.v where k = 'orgAttn'));
select t.ok(t.attn('documents_expiring') and not t.attn('ar_overdue'), 'HR: documents, no receivables');
select t.ok(t.attn_ok(), 'count = rows (HR)');
select t.act('00000000-0000-0000-0000-0000000003a3', (select id from t.v where k = 'orgAttn'));
select t.ok(t.attn('ar_overdue') and not t.attn('documents_expiring'), 'finance: receivables, no HR documents');
select t.ok(t.attn_ok(), 'count = rows (finance)');
-- other company, forged header, no company
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgB'));
select t.ok(not t.attn('ar_overdue') and not t.attn('documents_expiring') and t.attn_ok(), 'org B does not see this company''s items');
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgAttn'));
select t.ok(attention_count() = 0 and not exists (select 1 from attention_items()), 'forged company header → nothing');
select t.act('00000000-0000-0000-0000-0000000003a1', null);
select t.ok(attention_count() = 0, 'no active company → nothing');

-- ── fixing clears them ──────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000003a1', (select id from t.v where k = 'orgAttn'));
insert into payments (direction, purpose, account_id, amount, invoice_id)
values ('receipt', 'invoice', (select id from accounts where system_key = 'bank'), 11500, :'i1') returning id as p1 \gset
select post_payment(:'p1');
select t.ok((select count = 1 and amount = 2300 from attention_items() where kind = 'ar_overdue'), 'one invoice collected → one left');
insert into payments (direction, purpose, account_id, amount, invoice_id)
values ('receipt', 'invoice', (select id from accounts where system_key = 'bank'), 2300, :'i2') returning id as p2 \gset
select post_payment(:'p2');
select t.ok(not t.attn('ar_overdue'), 'all collected → no overdue item');
update employees set id_expiry = local_today() + 400, passport_expiry = local_today() + 900 where id = :'e1';
select t.ok(not t.attn('documents_expiring'), 'renewed documents → item gone');

-- ── 4. employment contracts ─────────────────────────────────────────────
update employees set contract_type = 'limited', contract_end_date = local_today() + 20 where id = :'e1';
select t.ok((select severity = 'warning' and count = 1 and link = '/reports/expiry?days=30&docs=contracts&from=contracts_expiring' from attention_items() where kind = 'contracts_expiring'), 'fixed-term contract ending in 20 days');
update employees set contract_end_date = local_today() - 1 where id = :'e1';
select t.ok((select severity = 'danger' from attention_items() where kind = 'contracts_expiring'), 'contract already ended → danger');
update employees set contract_end_date = local_today() + 365 where id = :'e1';
select t.ok(not t.attn('contracts_expiring'), 'contract renewed → gone');

-- ── 5. vendor bills due within 7 days / overdue ─────────────────────────
insert into vendors (name_ar) values ('مورد نون') returning id as ven \gset
insert into bills (vendor_id, vendor_ref, bill_date, due_date) values (:'ven', 'N-1', local_today(), local_today() + 5) returning id as b1 \gset
insert into bill_lines (bill_id, description, account_id, quantity, unit_price, tax_code_id)
values (:'b1', 'لوازم مكتبية', (select id from accounts where system_key = 'rent'), 1, 1000, (select id from tax_codes where code = 'VAT15'));
select post_bill(:'b1');
select t.ok((select severity = 'info' and count = 1 and amount = 1150 and link = '/finance/bills?status=due7' from attention_items() where kind = 'bills_due'),
            'bill due in 5 days → info');
insert into bills (vendor_id, vendor_ref, bill_date, due_date) values (:'ven', 'N-2', local_today() - 60, local_today() - 35) returning id as b2 \gset
insert into bill_lines (bill_id, description, account_id, quantity, unit_price, tax_code_id)
values (:'b2', 'إيجار', (select id from accounts where system_key = 'rent'), 1, 2000, (select id from tax_codes where code = 'VAT15'));
select post_bill(:'b2');
select t.ok((select severity = 'danger' and count = 2 and amount = 3450 and title_ar like '%متأخرة%' from attention_items() where kind = 'bills_due'),
            'bill 35 days overdue → danger');
insert into bills (vendor_id, vendor_ref, bill_date, due_date) values (:'ven', 'N-3', local_today(), local_today() + 30) returning id as b3 \gset
insert into bill_lines (bill_id, description, account_id, quantity, unit_price, tax_code_id)
values (:'b3', 'صيانة', (select id from accounts where system_key = 'rent'), 1, 500, (select id from tax_codes where code = 'VAT15'));
select post_bill(:'b3');
select t.ok((select count = 2 from attention_items() where kind = 'bills_due'), 'a bill due in 30 days is not counted');
select t.act('00000000-0000-0000-0000-0000000003a2', (select id from t.v where k = 'orgAttn'));
select t.ok(not t.attn('bills_due'), 'HR sees no vendor bills');
select t.act('00000000-0000-0000-0000-0000000003a1', (select id from t.v where k = 'orgAttn'));
insert into payments (direction, purpose, account_id, amount, bill_id)
values ('payment', 'bill', (select id from accounts where system_key = 'bank'), 1150, :'b1') returning id as pv1 \gset
select post_payment(:'pv1');
insert into payments (direction, purpose, account_id, amount, bill_id)
values ('payment', 'bill', (select id from accounts where system_key = 'bank'), 2300, :'b2') returning id as pv2 \gset
select post_payment(:'pv2');
select t.ok(not t.attn('bills_due'), 'bills paid → gone');

-- ── 6. project health ───────────────────────────────────────────────────
insert into projects (name_ar, contract_value) values ('مشروع نون الأول', 100000) returning id as prj, code as prj_code \gset
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price) values (:'prj', '1', 'أعمال خرسانة', 'م3', 100, 1200);
select t.ok((select severity = 'warning' and count = 1 and amount = 20000 and link = '/projects/' || :'prj'
                    and title_ar = 'جدول كميات ' || :'prj_code' || ' يتجاوز العقد' and title_en like :'prj_code' || ' BOQ exceeds%'
               from attention_items() where kind = 'project_health'), 'one project: BOQ over the contract → a row for that project');
insert into projects (name_ar, contract_value) values ('مشروع نون الثاني', 50000) returning id as prj2 \gset
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price) values (:'prj2', '1', 'أعمال تشطيب', 'م2', 100, 600);
select t.ok((select severity = 'warning' and count = 2 and link = '/projects' and title_ar = 'مشاريع فيها تنبيهات: 2' from attention_items() where kind = 'projects_health')
            and not t.attn('project_health'), 'two projects → one summary row');
select t.act('00000000-0000-0000-0000-0000000003a2', (select id from t.v where k = 'orgAttn'));
select t.ok(not t.attn('projects_health'), 'HR sees no project warnings');
select t.act('00000000-0000-0000-0000-0000000003a1', (select id from t.v where k = 'orgAttn'));
update project_boq_items set unit_price = 500 where project_id = :'prj2';
update project_boq_items set unit_price = 1000 where project_id = :'prj';
select t.ok(not t.attn('projects_health') and not t.attn('project_health'), 'BOQs corrected → gone (info-only health is not shown)');

-- ── 7. payroll charged to general expense although projects exist ──────
select generate_payroll(to_char(local_today(), 'YYYY-MM')) as run \gset
select approve_payroll(:'run');
select post_payroll(:'run');
select t.ok((select severity = 'warning' and count = 1 and link = '/payroll/' || :'run' and amount = 11000 and action_ar = 'توزيع'
               from attention_items() where kind = 'payroll_unallocated'), 'posted payroll all on general expense → allocate it');
select t.act('00000000-0000-0000-0000-0000000003a3', (select id from t.v where k = 'orgAttn'));
select t.ok(t.attn('payroll_unallocated'), 'finance manager (payroll.view) sees it');
select t.act('00000000-0000-0000-0000-0000000003a1', (select id from t.v where k = 'orgAttn'));
select set_employee_allocations(:'e1', jsonb_build_array(jsonb_build_object('project_id', :'prj', 'pct', 100,
                                 'valid_from', date_trunc('month', local_today())::date)));
select redistribute_payroll_run(:'run');
select t.ok(not t.attn('payroll_unallocated'), 'redistributed to the project → gone');

-- ── 8. employees outside the unit structure ─────────────────────────────
insert into departments (name_ar, unit_type) values ('الإدارة العامة', 'general_department') returning id as unit \gset
select t.ok((select count = 1 and title_ar like '%بلا وحدة تنظيمية (1)%' and link = '/hr/employees' from attention_items() where kind = 'employees_structure'),
            'units in use, employee with no unit and no manager');
update employees set department_id = :'unit' where id = :'e1';
update departments set head_employee_id = :'e1' where id = :'unit';
select t.ok(not t.attn('employees_structure'), 'head of the top unit needs no manager');
select (save_employees(jsonb_build_array(jsonb_build_object('first_name_ar', 'نورة', 'last_name_ar', 'المحاسبة', 'nationality', 'SA', 'hire_date', '2022-01-01',
          'basic_salary', 7000, 'department_id', :'unit'))))[1] as e2 \gset
select t.ok((select count = 1 and title_ar = 'موظفون بلا مدير مباشر: 1' from attention_items() where kind = 'employees_structure'), 'in a unit but no manager');
select assign_managers_from_units();
select t.ok(not t.attn('employees_structure'), 'managers from the unit heads → gone');

-- ── 9. Ajeer contracts ending ───────────────────────────────────────────
select save_temp_workers(jsonb_build_array(jsonb_build_object('worker_name', 'عامل مؤقت', 'iqama_no', '2111111111', 'profession', 'نجار',
         'provider_name', 'مؤسسة الإعارة', 'start_date', local_today() - 100, 'end_date', local_today() + 20)));
select t.ok((select severity = 'info' and count = 1 and link = '/hr/ajeer' from attention_items() where kind = 'ajeer_expiring'), 'Ajeer ending in 20 days → info');
update temp_workers set end_date = local_today() + 3 where iqama_no = '2111111111';
select t.ok((select severity = 'warning' from attention_items() where kind = 'ajeer_expiring'), 'ending in 3 days → warning');
select t.act('00000000-0000-0000-0000-0000000003a3', (select id from t.v where k = 'orgAttn'));
select t.ok(not t.attn('ajeer_expiring'), 'finance sees no Ajeer contracts');
select t.act('00000000-0000-0000-0000-0000000003a1', (select id from t.v where k = 'orgAttn'));
update temp_workers set end_date = local_today() + 200 where iqama_no = '2111111111';
select t.ok(not t.attn('ajeer_expiring'), 'renewed → gone');

-- ── 10. approvals waiting for me ────────────────────────────────────────
select set_approval_workflow('progress_billing', true);
select prepare_progress_billing(:'prj', local_today()) as pb \gset
update progress_billing_lines set cumulative_qty = 10 where billing_id = :'pb';
select submit_for_approval('progress_billing', :'pb') as rq \gset
select t.act('00000000-0000-0000-0000-0000000003a3', (select id from t.v where k = 'orgAttn'));
select t.ok((select severity = 'warning' and count = 1 and amount = 10000 and link = '/approvals' from attention_items() where kind = 'approvals_pending')
            and my_approvals_count() = 1, 'finance: one billing to approve');
select t.act('00000000-0000-0000-0000-0000000003a2', (select id from t.v where k = 'orgAttn'));
select t.ok(not t.attn('approvals_pending'), 'HR has nothing to approve');
select t.act('00000000-0000-0000-0000-0000000003a3', (select id from t.v where k = 'orgAttn'));
select decide_approval(:'rq', true);
select t.ok(not t.attn('approvals_pending'), 'approved → gone');

-- ── 11. open fiscal periods older than last month ───────────────────────
select t.act('00000000-0000-0000-0000-0000000003a1', (select id from t.v where k = 'orgAttn'));
select (date_trunc('month', local_today()) - interval '3 months')::date as old_m \gset
insert into fiscal_periods (name, start_date, end_date)
select to_char(:'old_m'::date, 'YYYY-MM'), :'old_m'::date, (:'old_m'::date + interval '1 month - 1 day')::date
 where not exists (select 1 from fiscal_periods where start_date = :'old_m'::date);
select create_journal(:'old_m'::date + 14, 'مصروف قديم', jsonb_build_array(
  jsonb_build_object('account_id', (select id from accounts where system_key = 'rent'), 'debit', 100),
  jsonb_build_object('account_id', (select id from accounts where system_key = 'bank'), 'credit', 100)), true);
select t.ok((select severity = 'info' and count >= 1 and link = '/accounting/periods'
               from attention_items() where kind = 'periods_open'), 'an open period with entries, three months back');
select t.act('00000000-0000-0000-0000-0000000003a2', (select id from t.v where k = 'orgAttn'));
select t.ok(not t.attn('periods_open'), 'HR sees no fiscal periods');
select t.act('00000000-0000-0000-0000-0000000003a1', (select id from t.v where k = 'orgAttn'));
select close_period(id) from fiscal_periods
 where status = 'open' and end_date < (date_trunc('month', local_today()) - interval '1 month')::date order by start_date;
select t.ok(not t.attn('periods_open'), 'closed → gone');

-- ── 12. ZATCA phase 2: issued but not reported ──────────────────────────
reset role;
insert into zatca_egs (org_id, environment, status, unit_name, egs_name, activated_at)
values ((select id from t.v where k = 'orgAttn'), 'sandbox', 'active', 'الرياض', 'EGS-N', now());
set role authenticated;
select t.act('00000000-0000-0000-0000-0000000003a1', (select id from t.v where k = 'orgAttn'));
select t.ok(not t.attn('zatca_unreported'), 'invoices issued before phase 2 are not counted');
insert into invoices (invoice_kind, issue_date, due_date) values ('simplified', local_today(), local_today() + 30) returning id as i3 \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
values (:'i3', 'خدمات', 1, 1000, (select id from tax_codes where code = 'VAT15'));
select issue_invoice(:'i3'); select zatca_attach(:'i3', 'HASH-N3', 'QR-N3', '<Invoice/>');
select t.ok((select severity = 'warning' and count = 1 and amount = 1150 from attention_items() where kind = 'zatca_unreported'), 'issued, not reported → warning');
select zatca_set_result(:'i3', 'rejected', '{"errors": ["x"]}');
select t.ok((select severity = 'danger' from attention_items() where kind = 'zatca_unreported'), 'rejected by ZATCA → danger');
select t.act('00000000-0000-0000-0000-0000000003a2', (select id from t.v where k = 'orgAttn'));
select t.ok(not t.attn('zatca_unreported'), 'HR sees no ZATCA item');
select t.act('00000000-0000-0000-0000-0000000003a1', (select id from t.v where k = 'orgAttn'));
select zatca_set_result(:'i3', 'reported', '{}');
select t.ok(not t.attn('zatca_unreported'), 'reported → gone');

-- ── everything fixed ────────────────────────────────────────────────────
select t.ok(attention_count() = 0 and not exists (select 1 from attention_items()), 'all fixed → nothing needs attention');
-- the busy demo company: sorted by severity, count = rows
select t.act('00000000-0000-0000-0000-00000000000a', (select id from t.v where k = 'orgA'));
select t.ok(attention_count() > 0 and t.attn_ok(), 'org A: items, count = rows');
select t.ok((select bool_and(severity in ('danger','warning','info') and link like '/%' and title_ar <> '' and title_en <> '' and action_ar <> '')
               from attention_items()), 'every row is complete');
select t.ok((select array_agg(s order by n) = array_agg(s order by s) from (
               select row_number() over () n, case severity when 'danger' then 0 when 'warning' then 1 else 2 end s from attention_items()) x),
            'rows come sorted by severity');
reset role;
\echo '  ✓ attention: receivables, bills, projects, payroll, structure, documents, Ajeer, approvals, periods, ZATCA fire and clear; per permission; tenant-safe'
