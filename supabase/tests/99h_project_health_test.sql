-- Project health: cross-module warnings (contract, BOQ, billings, invoices, cost, budget, retention) fire and clear
\set QUIET on
set client_min_messages = warning;
insert into auth.users (id, email, raw_user_meta_data) values ('00000000-0000-0000-0000-0000000000a7', 'health-hr@a.test', '{"full_name":"HR"}');
create or replace function t.has_warn(p_project uuid, p_code text) returns boolean language sql as $$
  select exists (select 1 from project_health(p_project) where code = p_code)
$$;
grant execute on function t.has_warn(uuid, text) to authenticated;
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-00000000000a', (select id from t.v where k = 'orgA'));
select add_member('health-hr@a.test', 'hr', 'موظف الموارد البشرية');

insert into projects (name_ar, customer_id, contract_value, retention_pct)
select 'مشروع فحص السلامة', id, 100000, 10 from customers where name_ar = 'شركة الرياض القابضة'
returning id as prj \gset

-- ── contract vs BOQ ─────────────────────────────────────────────────────
select t.ok(t.has_warn(:'prj', 'boq_missing'), 'contract without BOQ → boq_missing');
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price) values
  (:'prj', '1', 'أعمال حفر', 'م3', 100, 600), (:'prj', '2', 'أعمال ردم', 'م3', 400, 100);
select t.ok(not exists (select 1 from project_health(:'prj')), 'BOQ equal to the contract: healthy');
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price) values (:'prj', '3', 'سياج مؤقت', 'م', 200, 100) returning id as extra \gset
select t.ok((select severity = 'warning' and amount = 120000 and reference = 100000 and difference = 20000 and action = 'review_boq'
               and message_ar like '%20,000%' and message_en like '%variation order%'
               from project_health(:'prj') where code = 'boq_over_contract'), 'BOQ over the contract by 20,000 → warning, suggests a change order');
-- the extra work recorded as a variation order instead: contract and BOQ rise together
delete from project_boq_items where id = :'extra';
select add_variation_order(:'prj', '{"variation_no":"VO-H1","items":[{"description":"سياج مؤقت","unit":"م","quantity":200,"unit_price":100}]}');
select t.ok(not t.has_warn(:'prj', 'boq_over_contract'), 'variation order clears the BOQ warning');
update project_boq_items set quantity = 300 where project_id = :'prj' and item_no = '2';
select t.ok((select severity = 'info' and difference = -10000 from project_health(:'prj') where code = 'boq_under_contract'), 'BOQ below the contract → info');
update project_boq_items set quantity = 400 where project_id = :'prj' and item_no = '2';
select t.ok(not t.has_warn(:'prj', 'boq_under_contract'), 'BOQ back to the contract value');

-- ── a progress billing, invoiced late ───────────────────────────────────
-- an earlier test may leave the last invoice waiting for its ZATCA hash
select zatca_attach(id, 'HASH-H0-' || number, 'QR', '<Invoice/>') from invoices where status = 'issued' and zatca_hash is null;
select prepare_progress_billing(:'prj', local_today()) as pb \gset
update progress_billing_lines set cumulative_qty = 50 where billing_id = :'pb'
   and boq_item_id = (select id from project_boq_items where project_id = :'prj' and item_no = '1');   -- 30,000
update progress_billing_lines set cumulative_qty = 200 where billing_id = :'pb'
   and boq_item_id = (select id from project_boq_items where project_id = :'prj' and item_no = '2');  -- 20,000
select invoice_progress_billing(:'pb') as pinv \gset
update invoices set issue_date = local_today() - 75, due_date = local_today() - 45 where id = :'pinv';
select issue_invoice(:'pinv');
select zatca_attach(:'pinv', 'HASH-H1', 'QR-H1', '<Invoice/>');
select t.ok((select net_payable = 52500 from invoices where id = :'pinv'), 'billing invoice: 50,000 + VAT − 5,000 retention');

select t.ok((select severity = 'warning' and amount = 52500 and days = 45 and action = 'collect' and message_ar like '%52,500%'
               from project_health(:'prj') where code = 'invoices_overdue'), 'invoice 45 days past due → overdue warning with amount and days');
select t.ok((select severity = 'warning' and amount = 50000 and action = 'record_cost' from project_health(:'prj') where code = 'no_cost_recorded'),
            'revenue with no cost → no_cost_recorded');
select t.ok((select severity = 'info' and amount = 5000 from project_health(:'prj') where code = 'retention_held'), 'retention held → info');
select t.ok(not t.has_warn(:'prj', 'billed_over_completed') and not t.has_warn(:'prj', 'billed_over_contract'), 'billing within the certified work and contract');

-- ── invoices outside the billings ───────────────────────────────────────
insert into invoices (invoice_kind, project_id) values ('simplified', :'prj') returning id as d1 \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
values (:'d1', 'أعمال إضافية', 1, 10000, (select id from tax_codes where code = 'VAT15'));
select issue_invoice(:'d1'); select zatca_attach(:'d1', 'HASH-H2', 'QR-H2', '<Invoice/>');
select t.ok((select severity = 'warning' and amount = 60000 and reference = 50000 and difference = 10000
               from project_health(:'prj') where code = 'billed_over_completed'), 'billed above the certified work → warning');

insert into invoices (invoice_kind, project_id) values ('simplified', :'prj') returning id as d2 \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
values (:'d2', 'دفعة', 1, 70000, (select id from tax_codes where code = 'VAT15'));
select issue_invoice(:'d2'); select zatca_attach(:'d2', 'HASH-H3', 'QR-H3', '<Invoice/>');
-- billed 130,000; BOQ 120,000; contract 100,000 + VO 20,000 = 120,000
select t.ok((select severity = 'danger' and difference = 10000 from project_health(:'prj') where code = 'billed_over_boq'), 'billed beyond the BOQ → danger');
select t.ok((select severity = 'danger' and reference = 120000 and difference = 10000 and message_ar like '%أوامر التغيير%'
               from project_health(:'prj') where code = 'billed_over_contract'), 'billed beyond the revised contract → danger');
select t.ok(not t.has_warn(:'prj', 'billed_over_completed'), 'over-BOQ replaces the certified-work warning');

-- credit notes bring the billed amount back
insert into invoices (doc_type, invoice_kind, project_id, ref_invoice_id, reason) values ('credit_note', 'simplified', :'prj', :'d2', 'إلغاء الدفعة') returning id as cn \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
values (:'cn', 'إلغاء الدفعة', 1, 70000, (select id from tax_codes where code = 'VAT15'));
select issue_invoice(:'cn'); select zatca_attach(:'cn', 'HASH-H4', 'QR-H4', '<Invoice/>');
select t.ok(not t.has_warn(:'prj', 'billed_over_boq') and not t.has_warn(:'prj', 'billed_over_contract'), 'credit note clears the over-billing');
insert into invoices (doc_type, invoice_kind, project_id, ref_invoice_id, reason) values ('credit_note', 'simplified', :'prj', :'d1', 'إلغاء') returning id as cn2 \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
values (:'cn2', 'إلغاء', 1, 10000, (select id from tax_codes where code = 'VAT15'));
select issue_invoice(:'cn2'); select zatca_attach(:'cn2', 'HASH-H5', 'QR-H5', '<Invoice/>');
select t.ok(not t.has_warn(:'prj', 'billed_over_completed'), 'billed back to the certified work');

-- ── collection clears the overdue warning ───────────────────────────────
insert into payments (direction, purpose, account_id, amount, invoice_id)
values ('receipt', 'invoice', (select id from accounts where system_key = 'bank'), 52500, :'pinv') returning id as pay \gset
select post_payment(:'pay');
select t.ok(not t.has_warn(:'prj', 'invoices_overdue'), 'paid invoice is no longer overdue');

-- ── cost vs budget ──────────────────────────────────────────────────────
select create_journal(current_date, 'تكلفة مقاول باطن', jsonb_build_array(
  jsonb_build_object('account_id', (select id from accounts where system_key = 'cost_subcontract'), 'debit', 30000, 'project_id', :'prj'),
  jsonb_build_object('account_id', (select id from accounts where system_key = 'bank'), 'credit', 30000)), true);
select t.ok(not t.has_warn(:'prj', 'no_cost_recorded'), 'recorded cost clears no_cost_recorded');
insert into project_budget_lines (project_id, category, description, amount) values (:'prj', 'subcontract', 'مقاول الحفر', 32000);
select t.ok((select severity = 'warning' and amount = 30000 and reference = 32000 from project_health(:'prj') where code = 'budget_near_limit'), 'cost at 93% of budget → near limit');
select create_journal(current_date, 'تكلفة إضافية', jsonb_build_array(
  jsonb_build_object('account_id', (select id from accounts where system_key = 'cost_subcontract'), 'debit', 5000, 'project_id', :'prj'),
  jsonb_build_object('account_id', (select id from accounts where system_key = 'bank'), 'credit', 5000)), true);
select t.ok((select severity = 'danger' and difference = 3000 and action = 'review_budget' from project_health(:'prj') where code = 'budget_exceeded'),
            'cost over budget → danger');
select t.ok(not t.has_warn(:'prj', 'budget_near_limit'), 'exceeded replaces near-limit');
insert into project_budget_lines (project_id, category, description, amount) values (:'prj', 'materials', 'مواد', 20000);
select t.ok(not t.has_warn(:'prj', 'budget_exceeded') and not t.has_warn(:'prj', 'budget_near_limit'), 'larger budget clears the warning');

-- ── retention: warning once the project is finished, cleared when received ──
update projects set status = 'completed' where id = :'prj';
select t.ok((select severity = 'warning' and reference = 5000 and message_en like '%claim the retention release%'
               from project_health(:'prj') where code = 'retention_held'), 'finished project with retention → warning');
insert into payments (direction, purpose, account_id, amount, counter_account_id, project_id, memo)
values ('receipt', 'other', (select id from accounts where system_key = 'bank'), 5000, (select id from accounts where system_key = 'retention_receivable'), :'prj', 'محتجزات')
returning id as rpay \gset
select post_payment(:'rpay');
select t.ok(not exists (select 1 from project_health(:'prj')), 'all warnings cleared');

-- ── summary for the list ────────────────────────────────────────────────
update project_boq_items set quantity = 500 where project_id = :'prj' and item_no = '2';   -- BOQ 110,000 vs contract 100,000
select t.ok((select warning = 1 and danger = 0 and info = 0 and items -> 0 ->> 'code' = 'boq_over_contract'
               from projects_health_summary() where project_id = :'prj'), 'summary counts the project''s warnings');
select t.ok((select count(*) = (select count(*) from projects) from projects_health_summary()), 'one summary row per project');
select t.ok((select danger + warning + info >= 1 from projects_health_summary() where project_id = (select id from projects where name_ar = 'مشروع برج الأعمال')),
            'the ERP-flow project shows its warnings too');

-- ── permissions and tenant isolation ────────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000000a7', (select id from t.v where k = 'orgA'));
select t.ok(not has_perm('projects.view'), 'HR user: no project view');
select t.ok(not exists (select 1 from project_health(:'prj')) and not exists (select 1 from projects_health_summary()), 'no project view → no warnings');
select t.act('00000000-0000-0000-0000-0000000000f1', (select id from t.v where k = 'orgA'));   -- the project manager from the budget test
select t.ok(t.has_warn(:'prj', 'boq_over_contract'), 'project manager sees the warnings');
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgB'));
select t.ok(not exists (select 1 from project_health(:'prj')), 'org B gets nothing for an org A project');
select t.ok(not exists (select 1 from projects_health_summary() where project_id = :'prj'), 'org B summary excludes org A projects');
reset role;
\echo '  ✓ project health: contract/BOQ, billing, overdue, cost/budget and retention warnings fire and clear; tenant-safe'
