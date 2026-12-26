-- Purchasing (0044): purchase request → approval → RFQ to three vendors → comparison and award per line →
-- purchase orders → approval (threshold) → partial receipt, over-receipt refused → vendor bill from the order →
-- three-way match pass / fail (quantity, price) / override by purchasing.override; tolerances; numbering per
-- branch; committed cost and the health warning; attention items; branch-restricted user; tenants; permissions;
-- a bill without a purchase order posts as before
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-000000000ae1', 'pur-owner@pur.test',   '{"full_name":"مالك المشتريات"}'),
  ('00000000-0000-0000-0000-000000000ae2', 'pur-pm@pur.test',      '{"full_name":"مدير المشروع"}'),
  ('00000000-0000-0000-0000-000000000ae3', 'pur-fin@pur.test',     '{"full_name":"المدير المالي"}'),
  ('00000000-0000-0000-0000-000000000ae4', 'pur-buyer@pur.test',   '{"full_name":"مسؤول المشتريات"}'),
  ('00000000-0000-0000-0000-000000000ae5', 'pur-acc@pur.test',     '{"full_name":"المحاسب"}'),
  ('00000000-0000-0000-0000-000000000ae6', 'pur-branch@pur.test',  '{"full_name":"مشتريات الفرع"}'),
  ('00000000-0000-0000-0000-000000000ae7', 'pur-other@pur.test',   '{"full_name":"مالك شركة أخرى"}'),
  ('00000000-0000-0000-0000-000000000ae8', 'pur-viewer@pur.test',  '{"full_name":"اطلاع"}');

create or replace function t.pur_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-000000000ae' || p)::uuid, (select id from t.v where k = 'pur_org'))
$$;
-- the first draft bill line of a bill (to change it in a test)
create or replace function t.pur_bill_line(p_bill uuid) returns uuid language sql security definer set search_path = public as $$
  select id from bill_lines where bill_id = p_bill order by line_no limit 1
$$;
-- the (single) line of an order, whatever the caller may read
create or replace function t.pur_po_line(p_po uuid) returns uuid language sql security definer set search_path = public as $$
  select id from purchase_order_lines where order_id = p_po order by line_no limit 1
$$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. company, members, branches, master data ──────────────────────────
select t.act('00000000-0000-0000-0000-000000000ae1', null);
insert into t.v select 'pur_org', create_organization('شركة المشتريات التجريبية', 'Purchasing Demo Co', '309990000144303');
select t.pur_as('1');
select id as org from organizations where id = (select id from t.v where k = 'pur_org') \gset
select add_member('pur-pm@pur.test', 'project_manager', 'مدير المشروع');
select add_member('pur-fin@pur.test', 'finance_manager', 'المدير المالي');
select add_member('pur-acc@pur.test', 'accountant', 'المحاسب');
select add_member('pur-viewer@pur.test', 'viewer', 'اطلاع');
insert into roles (org_id, key, name_ar, name_en) values (:'org', 'custom_pur_buyer', 'مسؤول مشتريات', 'Buyer');
insert into role_permissions (org_id, role_key, perm_key) values (:'org', 'custom_pur_buyer', 'purchasing.view'), (:'org', 'custom_pur_buyer', 'purchasing.manage'),
  (:'org', 'custom_pur_buyer', 'purchasing.receive');   -- 0057: receiving is its own permission
select add_member('pur-buyer@pur.test', 'custom_pur_buyer', 'مسؤول المشتريات');
insert into roles (org_id, key, name_ar, name_en) values (:'org', 'custom_pur_branch', 'مشتريات فرع', 'Branch buyer');
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'custom_pur_branch', key from permissions where key like 'purchasing.%' or key in ('projects.view', 'projects.manage', 'finance.view', 'finance.manage', 'finance.approve');
select add_member('pur-branch@pur.test', 'custom_pur_branch', 'مشتريات الفرع');

select t.ok((select count(*) = 5 from permissions where module = 'purchasing'), 'five purchasing permissions (0057: + receive)');
select t.ok(exists (select 1 from role_permissions where org_id = :'org' and role_key = 'finance_manager' and perm_key = 'purchasing.approve')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'finance_manager' and perm_key = 'purchasing.override')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'admin' and perm_key = 'purchasing.manage')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'viewer' and perm_key = 'purchasing.view')
        and not exists (select 1 from role_permissions where org_id = :'org' and role_key = 'finance_manager' and perm_key = 'purchasing.manage')
        and not exists (select 1 from role_permissions where org_id = :'org' and role_key = 'project_manager' and perm_key like 'purchasing.%'),
            'default roles: finance approves and overrides, admin everything, viewer views, project manager through projects.*');

select id as hq from branches where is_default \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('PUB', 'فرع المشتريات', 'Purchasing branch', 'PUB') returning id as bb \gset
select set_member_branches('00000000-0000-0000-0000-000000000ae6', array[:'bb']::uuid[]);

insert into vendors (name_ar, name_en) values ('مورد الحديد الأول', 'First Steel Supplier') returning id as v1 \gset
insert into vendors (name_ar) values ('مورد الحديد الثاني') returning id as v2 \gset
insert into vendors (name_ar) values ('مورد الحديد الثالث') returning id as v3 \gset
insert into projects (name_ar, code, contract_value, status) values ('مشروع برج المشتريات', 'PUR-P1', 500000, 'active') returning id as p1 \gset
insert into projects (name_ar, code, branch_id, status) values ('مشروع الفرع', 'PUR-P2', :'bb', 'active') returning id as p2 \gset
insert into project_budget_lines (project_id, category, description, amount) values (:'p1', 'materials', 'حديد وخرسانة', 20000);
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price, is_group) values (:'p1', '1', 'الهيكل الخرساني', null, 0, 0, true) returning id as boq_g \gset
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price, parent_id) values (:'p1', '1.1', 'حديد تسليح', 'طن', 120, 3500, :'boq_g') returning id as boq1 \gset

-- ── 2. settings: approvals on, a purchase-order threshold, tolerances ───
select set_approval_workflow('purchase_request', true);
select set_approval_workflow('purchase_order', true);
select set_purchase_settings(0, 0, 1000);
select t.ok((select receipt_tolerance_pct = 0 and price_tolerance_pct = 0 and po_approval_threshold = 1000 from purchase_settings), 'settings saved');
select t.fails($$select set_purchase_settings(120, 0, null)$$, 'percentage between 0 and 100');

-- ── 3. purchase request by the project manager → rejected → resubmitted → approved ─
select t.pur_as('2');
select t.fails(format($$select save_purchase_request(jsonb_build_object('project_id', %L, 'lines', jsonb_build_array(
                 jsonb_build_object('description', 'بند', 'quantity', 1, 'boq_item_id', %L))))$$, :'p1', :'boq_g'), 'BOQ item not found');
select t.fails(format($$select save_purchase_request(jsonb_build_object('project_id', %L, 'lines', jsonb_build_array(
                 jsonb_build_object('description', 'بند', 'quantity', 0))))$$, :'p1'), 'quantity must be above zero');
select save_purchase_request(jsonb_build_object('project_id', :'p1', 'needed_by', local_today() + 10, 'notes', 'توريد للهيكل',
  'lines', jsonb_build_array(
    jsonb_build_object('description', 'حديد تسليح 16 مم', 'unit', 'طن', 'quantity', 100, 'boq_item_id', :'boq1', 'est_unit_price', 95),
    jsonb_build_object('description', 'أسلاك ربط', 'unit', 'لفة', 'quantity', 10, 'budget_category', 'materials', 'est_unit_price', 55)))) as pr1 \gset
select t.ok((select status = 'draft' and number is null and branch_id = :'hq' and requester_name = 'مدير المشروع' from purchase_requests where id = :'pr1')
        and (select count(*) = 2 and bool_and(project_id = :'p1') from purchase_request_lines where request_id = :'pr1'),
            'the project manager saves a draft request (lines take the project; the BOQ line its item)');
select t.ok((select status = 'submitted' from (select submit_purchase_request(:'pr1') as status) x), 'submitted into the approval workflow');
select t.ok((select status = 'submitted' and number = 'PR-00001' from purchase_requests where id = :'pr1'), 'numbered PR-00001 when submitted');
select t.fails(format($$select save_purchase_request(jsonb_build_object('id', %L, 'lines', '[]'::jsonb))$$, :'pr1'), 'only a draft purchase request');

select t.pur_as('3');
select t.ok((select count = 1 and amount = 10050 and link = '/purchasing/requests?status=submitted' from attention_items() where kind = 'purchase_requests_pending'),
            'attention: the approver sees one request waiting (9,500 + 550)');
select step_id as pr1_step from my_approvals() where doc_type = 'purchase_request' and doc_id = :'pr1' \gset
select t.ok((select jsonb_array_length(approval_step_details(:'pr1_step')) = 2), 'the approver sees the request lines');
select t.ok(decide_approval_step(:'pr1_step', false, 'الكمية أكبر من الحاجة') = 'rejected', 'finance rejects with a reason');
select t.ok((select status = 'rejected' and decision_note = 'الكمية أكبر من الحاجة' from purchase_requests where id = :'pr1'), 'the request is rejected with the reason');
select t.pur_as('2');
select save_purchase_request(jsonb_build_object('id', :'pr1', 'project_id', :'p1', 'needed_by', local_today() + 10,
  'lines', jsonb_build_array(
    jsonb_build_object('description', 'حديد تسليح 16 مم', 'unit', 'طن', 'quantity', 100, 'boq_item_id', :'boq1', 'est_unit_price', 95),
    jsonb_build_object('description', 'أسلاك ربط', 'unit', 'لفة', 'quantity', 10, 'est_unit_price', 55))));
select submit_purchase_request(:'pr1');
select t.pur_as('3');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'pr1'), true, null) = 'approved', 'resubmitted and approved');
select t.ok((select status = 'approved' and number = 'PR-00001' and approved_name = 'المدير المالي' from purchase_requests where id = :'pr1'),
            'the request is approved (same number)');
select t.ok(not exists (select 1 from attention_items() where kind = 'purchase_requests_pending'), 'nothing waiting any more');

-- ── 4. RFQ to three vendors, quotes, comparison, award per line ─────────
select t.pur_as('2');
select t.fails(format('select create_rfq(%L, array[%L]::uuid[])', :'pr1', :'v1'), 'permission denied: purchasing.manage');
select t.pur_as('4');
select create_rfq(:'pr1', array[:'v1', :'v2', :'v3']::uuid[], local_today() + 3) as rfq \gset
select t.ok((select number = 'RFQ-00001' and status = 'open' from purchase_rfqs where id = :'rfq')
        and (select count(*) = 2 from purchase_rfq_lines where rfq_id = :'rfq') and (select count(*) = 3 from purchase_quotes where rfq_id = :'rfq'),
            'RFQ-00001: two lines to three vendors');
select id as rl1 from purchase_rfq_lines where rfq_id = :'rfq' and line_no = 1 \gset
select id as rl2 from purchase_rfq_lines where rfq_id = :'rfq' and line_no = 2 \gset
select save_rfq_quote(jsonb_build_object('rfq_id', :'rfq', 'vendor_id', :'v1', 'quote_ref', 'Q-V1-7', 'delivery_days', 7, 'vat_rate', 15,
  'lines', jsonb_build_array(jsonb_build_object('rfq_line_id', :'rl1', 'unit_price', 100), jsonb_build_object('rfq_line_id', :'rl2', 'unit_price', 50)))) as q1 \gset
select save_rfq_quote(jsonb_build_object('rfq_id', :'rfq', 'vendor_id', :'v2', 'quote_ref', 'Q-V2-3', 'delivery_days', 14, 'payment_terms', '30 يوماً',
  'lines', jsonb_build_array(jsonb_build_object('rfq_line_id', :'rl1', 'unit_price', 90), jsonb_build_object('rfq_line_id', :'rl2', 'unit_price', 60)))) as q2 \gset
select save_rfq_quote(jsonb_build_object('rfq_id', :'rfq', 'vendor_id', :'v3', 'delivery_days', 10,
  'lines', jsonb_build_array(jsonb_build_object('rfq_line_id', :'rl1', 'unit_price', 95), jsonb_build_object('rfq_line_id', :'rl2', 'available', false)))) as q3 \gset
select t.ok((select count(*) = 3 from purchase_quotes where rfq_id = :'rfq' and status = 'received')
        and not exists (select 1 from purchase_quote_lines where quote_id = :'q3' and rfq_line_id = :'rl2' and available),
            'three quotes received; the third vendor does not quote line 2');
-- the cheapest per line (what the comparison grid highlights): line 1 → vendor 2 (90), line 2 → vendor 1 (50)
select t.ok((select array_agg(q.vendor_id order by l.line_no) from purchase_rfq_lines l
              cross join lateral (select qq.vendor_id from purchase_quote_lines ql join purchase_quotes qq on qq.id = ql.quote_id
                                   where ql.rfq_line_id = l.id and ql.available order by ql.unit_price limit 1) q
             where l.rfq_id = :'rfq') = array[:'v2', :'v1']::uuid[], 'cheapest per line: vendor 2 then vendor 1');
select t.fails(format($$select award_rfq(%L, jsonb_build_array(jsonb_build_object('rfq_line_id', %L, 'quote_id', %L)))$$, :'rfq', :'rl2', :'q3'),
               'did not quote an awarded line');
select t.fails(format($$select award_rfq(%L, jsonb_build_array(jsonb_build_object('rfq_line_id', %L, 'quote_id', %L), jsonb_build_object('rfq_line_id', %L, 'quote_id', %L)))$$,
                      :'rfq', :'rl1', :'q1', :'rl1', :'q2'), 'one vendor only');
select award_rfq(:'rfq', jsonb_build_array(jsonb_build_object('rfq_line_id', :'rl1', 'quote_id', :'q2'),
                                           jsonb_build_object('rfq_line_id', :'rl2', 'quote_id', :'q1'))) as pos \gset
select id as po1 from purchase_orders where rfq_id = :'rfq' and vendor_id = :'v2' \gset
select id as po2 from purchase_orders where rfq_id = :'rfq' and vendor_id = :'v1' \gset
select t.ok((select status = 'draft' and number is null and total = 10350 and subtotal = 9000 and project_id = :'p1' and branch_id = :'hq'
                    and payment_terms = '30 يوماً' and delivery_date = local_today() + 14 from purchase_orders where id = :'po1')
        and (select total = 575 from purchase_orders where id = :'po2'),
            'award per line: a draft order per vendor (vendor 2: 100 × 90 + VAT; vendor 1: 10 × 50 + VAT)');
select t.ok((select status = 'awarded' from purchase_rfqs where id = :'rfq')
        and (select array_agg(status order by vendor_id = :'v1' desc, vendor_id = :'v2' desc) from purchase_quotes where rfq_id = :'rfq')
              = array['awarded', 'awarded', 'not_awarded'],
            'the RFQ is awarded; vendors 1 and 2 awarded, vendor 3 not');
select t.ok((select status = 'ordered' from purchase_requests where id = :'pr1')
        and (select bool_and(ordered_qty = quantity) from purchase_request_lines where request_id = :'pr1'), 'the request is fully ordered');
select t.ok((select boq_item_id = :'boq1' and request_line_id is not null and quote_line_id is not null from purchase_order_lines where order_id = :'po1'),
            'order lines keep the BOQ item, the request line and the quote line');
select t.fails(format('select po_from_request(%L, %L)', :'pr1', :'v3'), 'not approved');

-- ── 5. purchase-order approval: workflow above the threshold, direct below ─
select t.ok(submit_purchase_order(:'po1') = 'submitted', 'order 1 (10,350) goes through the workflow');
select t.fails(format($$select save_purchase_order(jsonb_build_object('id', %L, 'vendor_id', %L))$$, :'po1', :'v2'), 'only a draft purchase order');
select t.ok(submit_purchase_order(:'po2') = 'approved', 'order 2 (575) is below the threshold: approved at once');
select t.ok((select number = 'PO-00001' and status = 'approved' from purchase_orders where id = :'po2'), 'PO-00001 (numbered on approval)');
select t.pur_as('3');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'po1'), true, null) = 'approved', 'finance approves order 1');
select t.ok((select number = 'PO-00002' and status = 'approved' and approved_name = 'المدير المالي' from purchase_orders where id = :'po1'), 'PO-00002 approved');
select t.pur_as('1');
select t.ok((project_commitments(:'p1') ->> 'committed')::numeric = 9500, 'committed cost: 9,000 + 500 (net of VAT)');
select t.pur_as('4');
select mark_purchase_order_sent(:'po1');
select t.ok((select status = 'sent' and sent_at is not null from purchase_orders where id = :'po1'), 'order 1 sent to the vendor');

-- ── 6. receipts: partial, over-receipt refused, tolerance ──────────────
select create_purchase_receipt(jsonb_build_object('order_id', :'po1', 'notes', 'دفعة أولى',
  'lines', jsonb_build_array(jsonb_build_object('order_line_id', (select id from purchase_order_lines where order_id = :'po1'), 'quantity', 60)))) as grn1 \gset
select t.ok((select number = 'GRN-00001' and branch_id = :'hq' from purchase_receipts where id = :'grn1')
        and (select status = 'partially_received' from purchase_orders where id = :'po1')
        and (select received_qty = 60 from purchase_order_lines where order_id = :'po1'), 'partial receipt GRN-00001: 60 of 100');
select t.fails(format($$select create_purchase_receipt(jsonb_build_object('order_id', %L, 'lines', jsonb_build_array(jsonb_build_object('order_line_id', %L, 'quantity', 41))))$$,
                      :'po1', (select id from purchase_order_lines where order_id = :'po1')), 'over-receipt');
select t.pur_as('1');
select set_purchase_settings(5, 0, 1000);
select t.pur_as('4');
select t.fails(format($$select create_purchase_receipt(jsonb_build_object('order_id', %L, 'lines', jsonb_build_array(jsonb_build_object('order_line_id', %L, 'quantity', 46))))$$,
                      :'po1', (select id from purchase_order_lines where order_id = :'po1')), 'over-receipt');
select t.pur_as('1');
select set_purchase_settings(0, 0, 1000);
select t.pur_as('4');
select t.fails(format('select cancel_purchase_order(%L, %L)', :'po1', 'خطأ'), 'received or billed');
-- order 2 received 40 days ago (received, not billed)
select create_purchase_receipt(jsonb_build_object('order_id', :'po2', 'receipt_date', local_today() - 40,
  'lines', jsonb_build_array(jsonb_build_object('order_line_id', (select id from purchase_order_lines where order_id = :'po2'), 'quantity', 10)))) as grn2 \gset
select t.ok((select status = 'received' from purchase_orders where id = :'po2'), 'order 2 fully received');

-- ── 7. vendor bill from the order, three-way match ─────────────────────
select t.pur_as('4');
select t.fails(format('select bill_from_po(%L)', :'po1'), 'permission denied: finance.manage');
select t.pur_as('5');
select bill_from_po(:'po1') as bl1 \gset
select t.ok((select vendor_id = :'v2' and branch_id = :'hq' and project_id = :'p1' and purchase_order_id = :'po1' and status = 'draft'
                    and subtotal = 5400 and vat_amount = 810 from bills where id = :'bl1')
        and (select quantity = 60 and unit_price = 90 and project_id = :'p1' and po_line_id is not null
                    and account_id = (select id from accounts where system_key = 'cost_materials') from bill_lines where bill_id = :'bl1'),
            'bill from the order: the received 60 at the order price, cost of materials, project and branch from the order');
select t.fails(format('select bill_from_po(%L)', :'po1'), 'nothing was received');
select t.ok((select jsonb_array_length(bill_match_check(:'bl1') -> 'variances') = 0 and (bill_match_check(:'bl1') ->> 'linked')::int = 1),
            'match check: no variance');
select t.pur_as('3');
select post_bill(:'bl1') as bl1_no \gset
select t.ok((select billed_qty = 60 and billed_amount = 5400 from purchase_order_lines where order_id = :'po1'), 'three-way match passes; 60 billed on the order line');
select t.ok((project_commitments(:'p1') ->> 'committed')::numeric = 4100, 'committed: 40 × 90 + 500 left');
-- (a) billing more than was received: refused
select t.pur_as('5');
insert into bills (vendor_id, branch_id, vendor_ref) values (:'v2', :'hq', 'V2-EXTRA') returning id as bl2 \gset
insert into bill_lines (bill_id, description, account_id, quantity, unit_price, tax_code_id, po_line_id)
values (:'bl2', 'حديد إضافي', (select id from accounts where system_key = 'cost_materials'), 10, 90, (select id from tax_codes where code = 'VAT15'),
        t.pur_po_line(:'po1'));
select t.ok((select project_id = :'p1' from bill_lines where bill_id = :'bl2'), 'a PO-linked line takes the order line project');
select t.ok((select (v ->> 'kind') = 'qty' and (v ->> 'bill_qty')::numeric = 10 and (v ->> 'received_qty')::numeric = 60 and (v ->> 'billed_before')::numeric = 60
               from jsonb_array_elements(bill_match_check(:'bl2') -> 'variances') v), 'match check: billing 10 more than received');
select t.pur_as('3');
select t.fails(format('select post_bill(%L)', :'bl2'), 'three-way match failed.*exceeds the 60 received');
select t.pur_as('5');
delete from bills where id = :'bl2';
-- (b) a price above the order price: refused, then approved by purchasing.override
select t.pur_as('4');
select create_purchase_receipt(jsonb_build_object('order_id', :'po1',
  'lines', jsonb_build_array(jsonb_build_object('order_line_id', (select id from purchase_order_lines where order_id = :'po1'), 'quantity', 20)))) as grn3 \gset
select t.pur_as('5');
select bill_from_po(:'po1') as bl3 \gset
update bill_lines set unit_price = 95 where id = t.pur_bill_line(:'bl3');
select t.pur_as('3');
select t.fails(format('select post_bill(%L)', :'bl3'), 'three-way match failed.*unit price 95 differs from the order price 90');
select t.pur_as('5');
select t.fails(format($$select approve_bill_variance(%L, 'سعر')$$, :'bl3'), 'permission denied: purchasing.override');
select t.pur_as('3');
select t.fails(format($$select approve_bill_variance(%L, '  ')$$, :'bl3'), 'reason');
select t.ok(approve_bill_variance(:'bl3', 'ارتفاع سعر الحديد المعتمد من الإدارة') = 1, 'the finance manager approves the price variance with a reason');
select t.ok((select bool_and((v ->> 'approved')::boolean) from jsonb_array_elements(bill_match_check(:'bl3') -> 'variances') v)
        and bill_match_check(:'bl3') -> 'override' ->> 'reason' = 'ارتفاع سعر الحديد المعتمد من الإدارة', 'match check: the variance is approved');
select t.pur_as('5');
update bill_lines set unit_price = 97 where id = t.pur_bill_line(:'bl3');
select t.pur_as('3');
select t.fails(format('select post_bill(%L)', :'bl3'), 'unit price 97 differs');
select t.pur_as('5');
update bill_lines set unit_price = 95 where id = t.pur_bill_line(:'bl3');
select t.pur_as('3');
select post_bill(:'bl3');
select t.ok((select billed_qty = 80 and billed_amount = 7300 from purchase_order_lines where order_id = :'po1')
        and exists (select 1 from bill_match_overrides where bill_id = :'bl3' and approved_name = 'المدير المالي'),
            'posted with the approved variance (kept with the bill)');
select t.ok(exists (select 1 from audit_log where entity = 'bill' and entity_id = :'bl3' and action = 'bill.match_override'), 'the override is audited');
-- (c) a price within the tolerance passes
select t.pur_as('1');
select set_purchase_settings(0, 5, 1000);
select t.pur_as('4');
select create_purchase_receipt(jsonb_build_object('order_id', :'po1',
  'lines', jsonb_build_array(jsonb_build_object('order_line_id', (select id from purchase_order_lines where order_id = :'po1'), 'quantity', 5)))) as grn4 \gset
select t.pur_as('5');
select bill_from_po(:'po1') as bl4 \gset
update bill_lines set unit_price = 94 where id = t.pur_bill_line(:'bl4');
select t.pur_as('3');
select post_bill(:'bl4');
select t.ok((select billed_qty = 85 from purchase_order_lines where order_id = :'po1'), 'a price 4.4% above the order passes a 5% tolerance');
select t.pur_as('1');
select set_purchase_settings(0, 0, 1000);

-- ── 8. a bill without a purchase order posts exactly as before ──────────
select t.pur_as('5');
insert into bills (vendor_id, branch_id, vendor_ref) values (:'v3', :'hq', 'V3-RENT') returning id as bl5 \gset
insert into bill_lines (bill_id, description, account_id, quantity, unit_price, tax_code_id)
values (:'bl5', 'إيجار معدات', (select id from accounts where system_key = 'cost_equipment'), 1, 1000, (select id from tax_codes where code = 'VAT15'));
select t.ok((select jsonb_array_length(bill_match_check(:'bl5') -> 'variances') = 0 and (bill_match_check(:'bl5') ->> 'linked')::int = 0), 'no PO lines: nothing to match');
select t.pur_as('3');
select post_bill(:'bl5') as bl5_no \gset
select t.ok((select status = 'posted' and total = 1150 and number like 'BIL-%' and journal_entry_id is not null from bills where id = :'bl5')
        and not exists (select 1 from bill_match_overrides where bill_id = :'bl5'), 'a bill without a purchase order posts unchanged');

-- ── 9. committed cost and the project health warning ────────────────────
select t.pur_as('4');
select save_purchase_order(jsonb_build_object('vendor_id', :'v1', 'project_id', :'p1', 'delivery_date', local_today() - 5,
  'lines', jsonb_build_array(jsonb_build_object('description', 'خرسانة جاهزة', 'unit', 'م3', 'quantity', 100, 'unit_price', 120, 'vat_rate', 15)))) as po3 \gset
select submit_purchase_order(:'po3');
select t.pur_as('3');
select decide_approval((select request_id from my_approvals() where doc_id = :'po3'), true, null);
select t.pur_as('1');
-- actual 5,400 + 1,900 + 470 = 7,770; committed (100 − 85) × 90 + 500 + 12,000 = 13,850
select t.ok((select (j ->> 'actual')::numeric = 7770 and (j ->> 'committed')::numeric = 13850 and (j ->> 'budget')::numeric = 20000
                    and (j ->> 'remaining')::numeric = -1620 and (j -> 'by_category' ->> 'materials')::numeric = 13850
                    and jsonb_array_length(j -> 'orders') = 3 from project_commitments(:'p1') j),
            'budget 20,000 = actual 7,770 + committed 13,850 + remaining −1,620');
select t.ok((select severity = 'warning' and amount = 21620 and reference = 20000 and difference = 1620 and message_en like '%purchase-order commitments%'
               from project_health(:'p1') where code = 'committed_over_budget'), 'health: actual + committed exceed the budget → warning');
select t.ok(not exists (select 1 from project_health(:'p1') where code in ('budget_exceeded', 'budget_near_limit')), 'actual alone is within the budget');
select t.ok((select title_ar like '%مع أوامر الشراء تتجاوز الميزانية%' from attention_items() where kind = 'project_health'), 'attention names the commitment warning');
select number as po3_no from purchase_orders where id = :'po3' \gset
select t.ok(:'po3_no' = 'PO-00003', 'PO-00003');

-- ── 10. attention: overdue delivery, received not billed > 30 days ──────
select t.ok((select count = 1 and amount = 13800 and link = '/purchasing/orders?status=overdue' from attention_items() where kind = 'purchase_orders_overdue'),
            'attention: one order past its delivery date');
select t.ok((select count = 1 and amount = 500 from attention_items() where kind = 'received_not_billed'), 'attention: 10 × 50 received 40 days ago, not billed');
select t.pur_as('5');
select bill_from_po(:'po2') as bl6 \gset
select t.pur_as('3');
select post_bill(:'bl6');
select t.ok(not exists (select 1 from attention_items() where kind = 'received_not_billed'), 'billed → no longer listed');
select t.pur_as('4');
select close_purchase_order(:'po3', 'إلغاء الكمية المتبقية');
select t.pur_as('1');
select t.ok((project_commitments(:'p1') ->> 'committed')::numeric = 1350
        and not exists (select 1 from project_health(:'p1') where code = 'committed_over_budget')
        and not exists (select 1 from attention_items() where kind = 'purchase_orders_overdue'),
            'closing the order releases its commitment: the warning and the overdue item clear');

-- ── 11. numbering per branch, the branch-restricted user ────────────────
select save_purchase_request(jsonb_build_object('project_id', :'p2', 'lines', jsonb_build_array(
  jsonb_build_object('description', 'بلوك أسمنتي', 'unit', 'حبة', 'quantity', 1000, 'est_unit_price', 2.5)))) as prb \gset
select t.ok((select branch_id = :'bb' from purchase_requests where id = :'prb'), 'a request on a branch project falls into its branch');
select submit_purchase_request(:'prb');
select t.pur_as('3');
select decide_approval((select request_id from my_approvals() where doc_id = :'prb'), true, null);
select t.pur_as('1');
select po_from_request(:'prb', :'v1') as pob \gset
select submit_purchase_order(:'pob');
select t.pur_as('3');
select decide_approval((select request_id from my_approvals() where doc_id = :'pob'), true, null);
select t.ok((select number = 'PR-PUB-00001' from purchase_requests where id = :'prb') and (select number = 'PO-PUB-00001' and total = 2875 from purchase_orders where id = :'pob'),
            'branch series: PR-PUB-00001, PO-PUB-00001 (the company series continues separately)');

select t.pur_as('6');
select t.ok((select array_agg(id) from purchase_requests) = array[:'prb']::uuid[]
        and (select array_agg(id) from purchase_orders) = array[:'pob']::uuid[]
        and not exists (select 1 from purchase_order_lines where order_id <> :'pob')
        and not exists (select 1 from purchase_receipts) and not exists (select 1 from purchase_rfqs)
        and not exists (select 1 from purchase_request_lines where request_id <> :'prb'),
            'restricted to the branch: only its request and order (lines too)');
select t.fails(format($$select create_purchase_receipt(jsonb_build_object('order_id', %L, 'lines', jsonb_build_array(jsonb_build_object('order_line_id', %L, 'quantity', 1))))$$,
                      :'po1', t.pur_po_line(:'po1')), 'branch access denied');
select t.fails(format('select close_purchase_order(%L)', :'po1'), 'branch access denied');
select t.fails(format('select submit_purchase_request(%L)', :'pr1'), 'branch access denied|only a draft');
select t.fails(format($$select save_purchase_order(jsonb_build_object('vendor_id', %L, 'branch_id', %L, 'lines', jsonb_build_array(jsonb_build_object('description', 'x', 'quantity', 1, 'unit_price', 1))))$$,
                      :'v1', :'hq'), 'branch access denied');
select t.fails(format('select bill_from_po(%L)', :'po1'), 'branch access denied');
select t.ok(project_commitments(:'p1') is null, 'commitments of another branch project: nothing');
select t.ok(not exists (select 1 from attention_items() where kind in ('purchase_orders_overdue', 'received_not_billed', 'purchase_requests_pending')),
            'attention: nothing from the head office');
select create_purchase_receipt(jsonb_build_object('order_id', :'pob',
  'lines', jsonb_build_array(jsonb_build_object('order_line_id', (select id from purchase_order_lines where order_id = :'pob'), 'quantity', 400)))) as grnb \gset
select t.ok((select number = 'GRN-PUB-00001' from purchase_receipts where id = :'grnb'), 'inside the branch the user receives: GRN-PUB-00001');
select save_purchase_order(jsonb_build_object('vendor_id', :'v2', 'lines', jsonb_build_array(jsonb_build_object('description', 'رمل', 'quantity', 2, 'unit_price', 10)))) as pob2 \gset
select t.ok((select branch_id = :'bb' from purchase_orders where id = :'pob2'), 'a new order without a branch lands in the user''s branch');
select delete_purchase_draft('order', :'pob2');

-- ── 12. permissions and direct writes ───────────────────────────────────
select t.pur_as('2');
select t.ok((select count(*) >= 2 from purchase_requests) and not exists (select 1 from purchase_orders),
            'the project manager reads purchase requests (projects.view), not orders');
select t.fails(format($$select save_purchase_order(jsonb_build_object('vendor_id', %L))$$, :'v1'), 'permission denied: purchasing.manage');
select t.pur_as('8');
select t.ok((select count(*) >= 1 from purchase_orders), 'a viewer reads orders');
select t.fails($$select save_purchase_request('{"lines": []}'::jsonb)$$, 'permission denied');
select t.fails(format('select submit_purchase_order(%L)', :'pob'), 'permission denied: purchasing.manage');
select t.pur_as('5');
select t.ok(not exists (select 1 from purchase_orders), 'the accountant (no purchasing.view) reads no orders');
select t.pur_as('4');
select t.fails(format($$insert into purchase_orders (vendor_id, branch_id) values (%L, %L)$$, :'v1', :'hq'), 'permission denied');
select t.fails(format('update purchase_order_lines set received_qty = 1000 where order_id = %L', :'po1'), 'permission denied');
select t.fails(format('delete from purchase_receipts where id = %L', :'grn1'), 'permission denied');
-- workflow off: an order is approved by a holder of purchasing.approve only
select t.pur_as('1');
select set_approval_workflow('purchase_order', false);
select t.pur_as('4');
select save_purchase_order(jsonb_build_object('vendor_id', :'v3', 'project_id', :'p1', 'lines', jsonb_build_array(jsonb_build_object('description', 'مسامير', 'quantity', 5, 'unit_price', 10)))) as po4 \gset
select t.fails(format('select submit_purchase_order(%L)', :'po4'), 'permission denied: purchasing.approve');
select t.pur_as('3');
select t.fails(format('select submit_purchase_order(%L)', :'po4'), 'permission denied: purchasing.manage');
select t.pur_as('1');
select t.ok(submit_purchase_order(:'po4') = 'approved', 'workflow off: the owner (purchasing.approve) approves directly');
select cancel_purchase_order(:'po4', 'لم يعد مطلوباً');
select t.ok((select status = 'cancelled' and cancel_reason = 'لم يعد مطلوباً' from purchase_orders where id = :'po4'),
            'an order with nothing received is cancelled with a reason');

-- ── 13. tenants ─────────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-000000000ae7', null);
insert into t.v select 'pur_org2', create_organization('شركة أخرى للمشتريات', 'Other Purchasing Co');
select t.act('00000000-0000-0000-0000-000000000ae7', (select id from t.v where k = 'pur_org2'));
select t.ok(not exists (select 1 from purchase_requests) and not exists (select 1 from purchase_orders) and not exists (select 1 from purchase_receipts)
            and not exists (select 1 from bill_match_overrides) and not exists (select 1 from purchase_quotes), 'another company sees none of it');
select t.fails(format('select submit_purchase_order(%L)', :'po1'), 'purchase order not found');
select t.fails(format('select bill_from_po(%L)', :'po1'), 'purchase order not found');
select t.fails(format('select create_rfq(%L, array[%L]::uuid[])', :'pr1', :'v1'), 'purchase request not found');
select t.ok(project_commitments(:'p1') is null, 'nor its commitments');
reset role;
select t.ok(not exists (select 1 from role_permissions rp join t.v on v.k = 'pur_org2' and v.id = rp.org_id
                         where rp.role_key = 'project_manager' and rp.perm_key like 'purchasing.%')
        and exists (select 1 from role_permissions rp join t.v on v.k = 'pur_org2' and v.id = rp.org_id
                     where rp.role_key = 'finance_manager' and rp.perm_key = 'purchasing.override'),
            'a new company gets the purchasing grants');
set role authenticated;
\echo '  ✓ purchasing: request → approval → RFQ (3 vendors, award per line) → orders (threshold, approval, PO numbers per branch) → partial receipts (over-receipt refused) → bills from orders with three-way match (quantity / price refused, override with a reason, tolerance) → committed cost + health warning, attention items, branch scope, tenants, permissions; bills without orders unchanged'
