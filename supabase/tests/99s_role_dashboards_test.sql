-- A dashboard per role: finance (cash, forecast, aging, months, VAT, overdue customers), projects, HR;
-- per-role visibility, tenant isolation, forecast arithmetic
\set QUIET on
set client_min_messages = warning;
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000004d1', 'roles-owner@s.test',   '{"full_name":"Owner"}'),
  ('00000000-0000-0000-0000-0000000004d2', 'roles-acct@s.test',    '{"full_name":"Accountant"}'),
  ('00000000-0000-0000-0000-0000000004d3', 'roles-fm@s.test',      '{"full_name":"Finance manager"}'),
  ('00000000-0000-0000-0000-0000000004d4', 'roles-pm@s.test',      '{"full_name":"Project manager"}'),
  ('00000000-0000-0000-0000-0000000004d5', 'roles-hr@s.test',      '{"full_name":"HR"}'),
  ('00000000-0000-0000-0000-0000000004d6', 'roles-sales@s.test',   '{"full_name":"Sales"}');

create or replace function t.as_role(p_user text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-0000000004' || p_user)::uuid, (select id from t.v where k = 'orgRoles'))
$$;
-- one invoice: simplified, one line at 15% VAT, issued (and its ZATCA hash attached so the next can follow)
create or replace function t.sale(p_customer uuid, p_issue date, p_due date, p_net numeric, p_project uuid default null)
returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into invoices (invoice_kind, customer_id, project_id, issue_date, due_date)
  values ('simplified', p_customer, p_project, p_issue, p_due) returning id into v;
  insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
  values (v, 'خدمات', 1, p_net, (select id from tax_codes where code = 'VAT15'));
  perform issue_invoice(v);
  perform zatca_attach(v, 'HASH-S-' || v, 'QR', '<Invoice/>');
  return v;
end $$;
create or replace function t.purchase(p_vendor uuid, p_date date, p_due date, p_net numeric, p_project uuid default null)
returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into bills (vendor_id, vendor_ref, bill_date, due_date, project_id) values (p_vendor, 'S-' || p_net, p_date, p_due, p_project) returning id into v;
  insert into bill_lines (bill_id, description, account_id, project_id, quantity, unit_price, tax_code_id)
  values (v, 'مواد', (select id from accounts where system_key = case when p_project is null then 'rent' else 'cost_materials' end),
          p_project, 1, p_net, (select id from tax_codes where code = 'VAT15'));
  perform post_bill(v);
  return v;
end $$;
create or replace function t.fc(p_week int, p_key text) returns numeric language sql as $$
  select (w ->> p_key)::numeric from jsonb_array_elements(dashboard_finance() -> 'forecast') w where (w ->> 'week')::int = p_week
$$;
create or replace function t.fc_sum(p_key text) returns numeric language sql as $$
  select coalesce(sum((w ->> p_key)::numeric), 0) from jsonb_array_elements(dashboard_finance() -> 'forecast') w
$$;
create or replace function t.prj(p_project uuid) returns jsonb language sql as $$
  select x from jsonb_array_elements(dashboard_projects() -> 'projects') x where (x ->> 'project_id')::uuid = p_project
$$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

select t.act('00000000-0000-0000-0000-0000000004d1', null);
insert into t.v select 'orgRoles', create_organization('شركة الأدوار التجريبية', 'Roles Demo Co', '312345678900003');
select t.as_role('d1');
select add_member('roles-acct@s.test', 'accountant', 'المحاسب');
select add_member('roles-fm@s.test', 'finance_manager', 'المدير المالي');
select add_member('roles-pm@s.test', 'project_manager', 'مدير المشروع');
select add_member('roles-hr@s.test', 'hr', 'الموارد البشرية');
select add_member('roles-sales@s.test', 'sales', 'المبيعات');
select local_today() as today \gset

-- ── a fresh company: empty but well-formed ──────────────────────────────
select t.ok((dashboard_finance() ->> 'cash')::numeric = 0 and jsonb_array_length(dashboard_finance() -> 'forecast') = 13
            and jsonb_array_length(dashboard_finance() -> 'months') = 12 and (dashboard_finance() -> 'ar' ->> 'total')::numeric = 0
            and dashboard_finance() -> 'top_overdue' = '[]'::jsonb and t.fc_sum('in') = 0 and t.fc_sum('out') = 0,
            'fresh company: zero cash, 13 empty weeks, 12 months, no receivables');
select t.ok(dashboard_projects() -> 'projects' = '[]'::jsonb and (dashboard_hr() ->> 'headcount')::int = 0
            and dashboard_hr() ->> 'saudi_pct' is null, 'fresh company: no projects, no employees');
select t.ok(jsonb_array_length(dashboard_finance(4) -> 'forecast') = 4 and jsonb_array_length(dashboard_finance(500) -> 'forecast') = 26,
            'the horizon follows the argument, capped at 26 weeks');

-- ── finance fixtures ────────────────────────────────────────────────────
insert into customers (name_ar, name_en) values ('عميل الواحة', 'Oasis Client') returning id as c1 \gset
insert into customers (name_ar) values ('عميل النخيل') returning id as c2 \gset
insert into vendors (name_ar) values ('مورد الأدوار') returning id as ven \gset
insert into projects (name_ar, customer_id, contract_value, start_date, status) values ('مشروع الأدوار', :'c1', 100000, :'today'::date - 70, 'active')
returning id as p1 \gset
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price) values (:'p1', '1', 'أعمال عامة', 'م2', 100, 1000);

-- 11,500 · 40 days late
select t.sale(:'c1', :'today'::date - 50, :'today'::date - 40, 10000) as i1 \gset
--  1,150 · 1 day late
select t.sale(:'c2', :'today'::date - 20, :'today'::date - 1, 1000) as i4 \gset
--  2,300 · due in 10 days → week 1
select t.sale(:'c2', :'today'::date - 5, :'today'::date + 10, 2000) as i2 \gset
--  4,600 · due in 30 days → week 4
select t.sale(:'c1', :'today'::date, :'today'::date + 30, 4000, :'p1') as i3 \gset
--  1,150 · due in 3 days  → week 0
select t.purchase(:'ven', :'today'::date - 10, :'today'::date + 3, 1000) as b1 \gset
--  3,450 · due in 20 days → week 2
select t.purchase(:'ven', :'today'::date, :'today'::date + 20, 3000, :'p1') as b2 \gset
--    575 · 95 days late   → week 0
select t.purchase(:'ven', :'today'::date - 100, :'today'::date - 95, 500) as b3 \gset
-- opening capital and a cash sale in the bank
select create_journal(:'today'::date - 40, 'رأس المال', jsonb_build_array(
  jsonb_build_object('account_id', (select id from accounts where system_key = 'bank'), 'debit', 50000),
  jsonb_build_object('account_id', (select id from accounts where system_key = 'capital'), 'credit', 50000)), true);
select create_journal(:'today'::date - 35, 'إيراد نقدي', jsonb_build_array(
  jsonb_build_object('account_id', (select id from accounts where system_key = 'bank'), 'debit', 7000),
  jsonb_build_object('account_id', (select id from accounts where system_key = 'revenue_other'), 'credit', 7000)), true);

select t.ok((dashboard_finance() ->> 'cash')::numeric = 57000, 'cash = bank balance from the ledger (57,000)');
select t.ok(dashboard_finance() -> 'ar' = '{"current": 6900, "d30": 1150, "d60": 11500, "d90": 0, "over90": 0, "total": 19550}'::jsonb,
            'AR aging buckets');
select t.ok((select sum(total) from ar_aging()) = 19550, 'AR total agrees with ar_aging()');
select t.ok(dashboard_finance() -> 'ap' = '{"current": 4600, "d30": 0, "d60": 0, "d90": 0, "over90": 575, "total": 5175}'::jsonb,
            'AP aging buckets');
select t.ok((select sum(total) from ap_aging()) = 5175, 'AP total agrees with ap_aging()');
select t.ok((select jsonb_agg(jsonb_build_array(x ->> 'name_ar', (x ->> 'amount')::numeric, (x ->> 'oldest_days')::int, (x ->> 'invoices')::int))
               from jsonb_array_elements(dashboard_finance() -> 'top_overdue') x)
            = '[["عميل الواحة", 11500, 40, 1], ["عميل النخيل", 1150, 1, 1]]'::jsonb,
            'top overdue customers: largest first, only past-due invoices, oldest days');

-- the months: 12 of them ending with this month; totals = the ledger over the window
select t.ok((select jsonb_array_elements(dashboard_finance() -> 'months') ->> 'month' offset 11 limit 1) = to_char(:'today'::date, 'YYYY-MM')
            and (select jsonb_array_elements(dashboard_finance() -> 'months') ->> 'month' limit 1)
                = to_char(date_trunc('month', :'today'::date) - interval '11 months', 'YYYY-MM'), 'months run from 11 months ago to this month');
select t.ok((select sum((m ->> 'revenue')::numeric) from jsonb_array_elements(dashboard_finance() -> 'months') m) = 24000
            and (select sum((m ->> 'expenses')::numeric) from jsonb_array_elements(dashboard_finance() -> 'months') m) = 4500,
            'revenue 17,000 invoiced + 7,000 cash; expenses 4,500 of bills');
select t.ok((select (m ->> 'revenue')::numeric >= 4000 and (m ->> 'expenses')::numeric >= 3000
               from jsonb_array_elements(dashboard_finance() -> 'months') m where m ->> 'month' = to_char(:'today'::date, 'YYYY-MM')),
            'today''s invoice and bill land in this month');

-- VAT for the current quarter: output on this quarter's invoices − input on this quarter's bills
select date_trunc('quarter', :'today'::date)::date as qfrom \gset
select t.ok((dashboard_finance() -> 'vat' ->> 'from')::date = :'qfrom'::date
            and (dashboard_finance() -> 'vat' ->> 'output')::numeric = (select sum(vat_amount) from invoices where id in (:'i1', :'i2', :'i3', :'i4') and issue_date >= :'qfrom'::date)
            and (dashboard_finance() -> 'vat' ->> 'input')::numeric = (select sum(vat_amount) from bills where id in (:'b1', :'b2', :'b3') and bill_date >= :'qfrom'::date)
            and (dashboard_finance() -> 'vat' ->> 'payable')::numeric
                = (dashboard_finance() -> 'vat' ->> 'output')::numeric - (dashboard_finance() -> 'vat' ->> 'input')::numeric,
            'VAT estimate: output − input for the quarter to date');

-- ── forecast arithmetic ─────────────────────────────────────────────────
select t.ok(t.fc(0, 'in') = 12650 and t.fc(1, 'in') = 2300 and t.fc(4, 'in') = 4600 and t.fc(2, 'in') = 0 and t.fc_sum('in') = 19550,
            'inflows by due week: overdue (11,500 + 1,150) in week 0, then weeks 1 and 4; sum = AR total');
select t.ok(t.fc(0, 'out') = 1725 and t.fc(2, 'out') = 3450 and t.fc_sum('out') = 5175,
            'outflows by due week: due-soon and overdue bills in week 0, the 20-day bill in week 2; sum = AP total');
select t.ok((select (w ->> 'start')::date = :'today'::date + 21 and (w ->> 'end')::date = :'today'::date + 27
               from jsonb_array_elements(dashboard_finance() -> 'forecast') w where (w ->> 'week')::int = 3), 'week 3 = today+21 … today+27');
select t.ok(t.fc_sum('payroll') = 0 and (dashboard_finance() -> 'payroll' ->> 'amount')::numeric = 0, 'no payroll run yet → no payroll outflow');

-- an approved payroll: its net is paid at every month end inside the 13 weeks
select (save_employees('[{"first_name_ar": "سالم", "last_name_ar": "الحربي", "nationality": "SA", "hire_date": "2020-01-01", "basic_salary": 9000, "housing_allowance": 2000}]'))[1] as e1 \gset
select generate_payroll(to_char(:'today'::date - interval '1 month', 'YYYY-MM')) as run \gset
select approve_payroll(:'run');
select total_net as net from payroll_runs where id = :'run' \gset
select count(*) as month_ends from generate_series(:'today'::date, :'today'::date + 90, interval '1 day') d
 where (d + interval '1 day')::date = date_trunc('month', d + interval '1 day')::date \gset
select t.ok((dashboard_finance() -> 'payroll' ->> 'amount')::numeric = :'net'::numeric and :'net'::numeric > 0
            and t.fc_sum('payroll') = :'net'::numeric * :month_ends,
            'payroll estimate = latest approved run net, once per month end in the horizon');
select t.ok((select bool_and(((w ->> 'payroll')::numeric > 0) = exists (
                select 1 from generate_series((w ->> 'start')::date, (w ->> 'end')::date, interval '1 day') d
                 where (d + interval '1 day')::date = date_trunc('month', d + interval '1 day')::date))
               from jsonb_array_elements(dashboard_finance() -> 'forecast') w), 'payroll falls in the weeks holding a month end');

-- collecting and paying move the money out of the forecast
insert into payments (direction, purpose, account_id, amount, invoice_id)
values ('receipt', 'invoice', (select id from accounts where system_key = 'bank'), 2300, :'i2') returning id as pay1 \gset
select post_payment(:'pay1');
insert into payments (direction, purpose, account_id, amount, bill_id)
values ('payment', 'bill', (select id from accounts where system_key = 'bank'), 575, :'b3') returning id as pay2 \gset
select post_payment(:'pay2');
select t.ok(t.fc(1, 'in') = 0 and t.fc(0, 'out') = 1150 and (dashboard_finance() ->> 'cash')::numeric = 57000 + 2300 - 575
            and (dashboard_finance() -> 'ar' ->> 'total')::numeric = 17250 and (dashboard_finance() -> 'ap' ->> 'total')::numeric = 4600,
            'a receipt and a payment: forecast, cash and aging follow');

-- ── projects ────────────────────────────────────────────────────────────
insert into payments (direction, purpose, account_id, amount, invoice_id)
values ('receipt', 'invoice', (select id from accounts where system_key = 'bank'), 1000, :'i3') returning id as pay3 \gset
select post_payment(:'pay3');
insert into projects (name_ar, contract_value, status) values ('مشروع مغلق', 5000, 'closed') returning id as p2 \gset
insert into projects (name_ar, contract_value, status) values ('مشروع مخطط', 20000, 'planned') returning id as p3 \gset
select t.ok((t.prj(:'p1') ->> 'contract')::numeric = 100000 and (t.prj(:'p1') ->> 'billed')::numeric = 4000
            and (t.prj(:'p1') ->> 'billed_pct')::numeric = 4.0 and (t.prj(:'p1') ->> 'collected')::numeric = 1000
            and (t.prj(:'p1') ->> 'receivable')::numeric = 3600, 'project: contract, billed (excl. VAT) and %, collected, receivable');
select t.ok((t.prj(:'p1') ->> 'revenue')::numeric = (select revenue from project_summary(:'p1'))
            and (t.prj(:'p1') ->> 'cost')::numeric = (select cost from project_summary(:'p1'))
            and (t.prj(:'p1') ->> 'cost')::numeric = 3000 and (t.prj(:'p1') ->> 'margin_pct')::numeric = 25.0,
            'project: revenue and cost as project_summary(), margin 25%');
select t.ok(t.prj(:'p2') is null and t.prj(:'p3') is not null and t.prj(:'p3') ->> 'next_billing' is null
            and t.prj(:'p3') ->> 'margin_pct' is null, 'closed projects are left out; a planned one has no billing date or margin');
select t.ok((t.prj(:'p1') ->> 'next_billing')::date = (:'today'::date - 70 + interval '1 month')::date
            and (t.prj(:'p1') ->> 'billing_overdue')::boolean, 'no billing yet: a month after the start, overdue');
select prepare_progress_billing(:'p1', :'today'::date) as pb \gset
update progress_billing_lines set cumulative_qty = 10 where billing_id = :'pb';
select t.ok((t.prj(:'p1') ->> 'next_billing')::date = :'today'::date and (t.prj(:'p1') ->> 'drafts')::int = 1
            and (select x ->> 'approval' = 'not_submitted' and (x ->> 'billing_no')::int = 1 and (x ->> 'project_id')::uuid = :'p1'
                   from jsonb_array_elements(dashboard_projects() -> 'drafts') x), 'a draft billing: next billing = its date, listed as not submitted');
select set_approval_workflow('progress_billing', true);
select submit_for_approval('progress_billing', :'pb');
select t.ok((select x ->> 'approval' = 'pending' and (x ->> 'amount')::numeric = (select current_gross from progress_billings where id = :'pb')
               from jsonb_array_elements(dashboard_projects() -> 'drafts') x), 'submitted → awaiting approval, with its amount');

-- ── HR ──────────────────────────────────────────────────────────────────
select (save_employees(jsonb_build_array(
  jsonb_build_object('first_name_ar', 'خالد', 'last_name_ar', 'المنضم', 'nationality', 'EG', 'hire_date', date_trunc('month', :'today'::date)::date,
                     'id_expiry', :'today'::date + 10),
  jsonb_build_object('first_name_ar', 'فهد', 'last_name_ar', 'المغادر', 'nationality', 'SA', 'hire_date', '2021-03-01',
                     'termination_date', :'today'::date, 'passport_expiry', :'today'::date - 2),
  jsonb_build_object('first_name_ar', 'ماجد', 'last_name_ar', 'السابق', 'nationality', 'SA', 'hire_date', '2019-01-01',
                     'status', 'terminated', 'termination_date', '2024-01-01')))) as ids \gset
select (:'ids'::uuid[])[1] as e2, (:'ids'::uuid[])[2] as e3 \gset
select t.ok((dashboard_hr() ->> 'headcount')::int = 3 and (dashboard_hr() ->> 'saudi')::int = 2 and (dashboard_hr() ->> 'saudi_pct')::numeric = 66.7,
            'headcount 3 (the terminated one left out), Saudization 66.7%');
select t.ok((dashboard_hr() ->> 'joiners')::int = 1 and (dashboard_hr() ->> 'leavers')::int = 1, 'one joiner and one leaver this month');
select t.ok((select jsonb_agg(jsonb_build_array(x ->> 'doc', (x ->> 'days_left')::int)) from jsonb_array_elements(dashboard_hr() -> 'documents') x)
            = '[["passport", -2], ["id", 10]]'::jsonb, 'documents: the expired passport first, then the iqama in 10 days');
select (dashboard_hr() ->> 'week_from')::date as wfrom, (dashboard_hr() ->> 'week_to')::date as wto \gset
select t.ok(extract(dow from :'wfrom'::date) = 0 and :'wto'::date = :'wfrom'::date + 6 and :'today'::date between :'wfrom'::date and :'wto'::date,
            'the week runs Sunday to Saturday around today');
insert into leave_requests (employee_id, leave_type, start_date, end_date) values (:'e1', 'annual', :'today'::date, :'today'::date + 2) returning id as l1 \gset
insert into leave_requests (employee_id, leave_type, start_date, end_date) values (:'e2', 'sick', :'wto'::date, :'wto'::date + 3) returning id as l2 \gset
insert into leave_requests (employee_id, leave_type, start_date, end_date) values (:'e3', 'annual', :'wfrom'::date - 7, :'wfrom'::date - 1) returning id as l3 \gset
insert into leave_requests (employee_id, leave_type, start_date, end_date) values (:'e3', 'annual', :'today'::date, :'today'::date) returning id as l4 \gset
select decide_leave(:'l1', true); select decide_leave(:'l2', true); select decide_leave(:'l3', true);
select t.ok((dashboard_hr() ->> 'leave_week')::int = 2
            and (dashboard_hr() ->> 'leave_today')::int = 1 + case when :'today'::date = :'wto'::date then 1 else 0 end
            and jsonb_array_length(dashboard_hr() -> 'on_leave') = 2,
            'leave: approved only, this week only (last week''s and the pending request are left out)');
select t.ok((dashboard_hr() ->> 'uses_units')::boolean = false, 'no units yet');
insert into departments (name_ar, unit_type) values ('الإدارة العامة', 'general_department') returning id as unit \gset
update employees set department_id = :'unit' where id = :'e1';
update departments set head_employee_id = :'e1' where id = :'unit';
select t.ok((dashboard_hr() ->> 'uses_units')::boolean and (dashboard_hr() ->> 'no_unit')::int = 2 and (dashboard_hr() ->> 'no_manager')::int = 2,
            'missing unit / manager (the head of the top unit needs no manager)');
select t.ok((select jsonb_agg(jsonb_build_array(x ->> 'period', (x ->> 'net')::numeric)) from jsonb_array_elements(dashboard_hr() -> 'payroll') x)
            = jsonb_build_array(jsonb_build_array(to_char(:'today'::date - interval '1 month', 'YYYY-MM'), :'net'::numeric)),
            'payroll trend: the regular runs, oldest first');

-- ── per-role visibility ─────────────────────────────────────────────────
select t.as_role('d2');   -- accountant: accounting + sales + finance
select t.ok((dashboard_finance() ->> 'cash')::numeric = 59725 and dashboard_finance() -> 'forecast' is not null
            and dashboard_finance() -> 'ar' is not null and dashboard_finance() -> 'ap' is not null and dashboard_finance() -> 'vat' is not null
            and t.fc_sum('payroll') = :'net'::numeric * :month_ends, 'accountant: the whole finance view (payroll totals are in the ledger)');
select t.ok(dashboard_hr() is null, 'accountant: no HR view');
select t.as_role('d3');   -- finance manager
select t.ok(t.fc_sum('in') = 16250 and dashboard_finance() -> 'months' is not null and dashboard_hr() is null
            and (t.prj(:'p1') ->> 'cost')::numeric = 3000,
            'finance manager: finance view; projects through accounting.view (as project_summary); no HR');
select t.as_role('d4');   -- project manager
select t.ok(dashboard_finance() is null and dashboard_hr() is null and (t.prj(:'p1') ->> 'collected')::numeric = 1000
            and jsonb_array_length(dashboard_projects() -> 'drafts') = 1, 'project manager: projects (with collections) only');
select t.as_role('d5');   -- HR (with payroll.view)
select t.ok(dashboard_finance() is null and dashboard_projects() is null and (dashboard_hr() ->> 'headcount')::int = 3
            and jsonb_array_length(dashboard_hr() -> 'payroll') = 1, 'HR: HR view with payroll trend; no finance, no projects');
select t.as_role('d6');   -- sales
select t.ok(dashboard_finance() is null and dashboard_projects() is null and dashboard_hr() is null, 'sales: none of the role views');

-- ── tenant isolation ────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgB'));
select t.ok(not exists (select 1 from jsonb_array_elements(dashboard_projects() -> 'projects') x where (x ->> 'project_id')::uuid = :'p1')
            and not exists (select 1 from jsonb_array_elements(dashboard_finance() -> 'top_overdue') x where (x ->> 'customer_id')::uuid in (:'c1', :'c2'))
            and not exists (select 1 from jsonb_array_elements(dashboard_hr() -> 'documents') x where (x ->> 'employee_id')::uuid in (:'e2', :'e3')),
            'org B sees none of this company''s projects, customers or employees');
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgRoles'));
select t.ok(dashboard_finance() is null and dashboard_projects() is null and dashboard_hr() is null, 'forged company header → nothing');
select t.act('00000000-0000-0000-0000-0000000004d1', null);
select t.ok(dashboard_finance() is null and dashboard_projects() is null and dashboard_hr() is null, 'no active company → nothing');
reset role;
select t.ok(not has_function_privilege('anon', 'dashboard_finance(int)', 'execute')
            and not has_function_privilege('anon', 'dashboard_hr()', 'execute'), 'anon cannot call the dashboards');
\echo '  ✓ role dashboards: finance (cash, forecast, aging, months, VAT, overdue), projects, HR; per-role views; tenants'
