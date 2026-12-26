-- QA retest 2026-12-26 — finance (0056): bill_match_check returns the order lines behind a bill (ordered / received /
-- billed before / order price) to a finance user without purchasing.view, so the bill screen recomputes the match
-- live; the server's variances and refusal text stay what the screen mirrors (src/lib/purchasing.js); cash/bank
-- accounts carry cash_kind; the users list (org_members) of the active company holds only its members. Fictitious data.
\set QUIET on
set client_min_messages = warning;

reset role;
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000056a1', 'qf-owner@qf.test', '{"full_name":"مالك المالية"}'),
  ('00000000-0000-0000-0000-0000000056a2', 'qf-acc@qf.test',   '{"full_name":"محاسب المالية"}'),
  ('00000000-0000-0000-0000-0000000056a3', 'qf-b2@qf.test',    '{"full_name":"عضو الشركة الثانية"}');

create or replace function t.qf_as(p text, k text default 'qf_org') returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-0000000056a' || p)::uuid, (select id from t.v where t.v.k = qf_as.k))
$$;
create or replace function t.qf_bill_line(p_bill uuid) returns uuid language sql security definer set search_path = public as $$
  select id from bill_lines where bill_id = p_bill order by line_no limit 1
$$;
grant execute on all functions in schema t to authenticated, service_role, anon;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. two companies of the same owner ──────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000056a1', null);
insert into t.v select 'qf_org', create_organization('شركة المالية التجريبية', 'Finance Demo Co', '309990000560003');
insert into t.v select 'qf_org2', create_organization('شركة المالية الثانية', 'Finance Demo Two', '309990000560013');
select id as org from t.v where k = 'qf_org' \gset
select id as org2 from t.v where k = 'qf_org2' \gset
select t.qf_as('1', 'qf_org2');
select add_member('qf-b2@qf.test', 'viewer', 'عضو الشركة الثانية');
select t.qf_as('1');
select add_member('qf-acc@qf.test', 'accountant', 'محاسب المالية');

-- ── 2. users list: only the active company's members ───────────────────
-- the owner's own membership of the second company is readable (the company switcher), its other members are not
select t.ok((select count(*) = 3 from org_members), 'RLS: 2 members here + the owner''s own membership of the other company');
select t.ok((select count(*) = 0 from org_members where org_id = :'org2' and user_id <> '00000000-0000-0000-0000-0000000056a1'),
            'no other member of the other company is visible');
select t.ok((select count(*) = 2 and bool_and(org_id = :'org') from org_members where org_id = current_org_id()),
            'the users screen (filtered on the active company) lists each member once');

-- ── 3. an order of 2, 1 received, billed from the order ────────────────
select set_purchase_settings(0, 0, null);
insert into vendors (name_ar) values ('مورد الأسمنت التجريبي') returning id as v1 \gset
select save_purchase_order(jsonb_build_object('vendor_id', :'v1',
  'lines', jsonb_build_array(jsonb_build_object('description', 'أسمنت مقاوم', 'unit', 'كيس', 'quantity', 2, 'unit_price', 125, 'vat_rate', 15)))) as po \gset
select t.ok(submit_purchase_order(:'po') = 'approved', 'order approved (no workflow)');
select id as pol from purchase_order_lines where order_id = :'po' \gset
select number as po_no from purchase_orders where id = :'po' \gset
select create_purchase_receipt(jsonb_build_object('order_id', :'po', 'lines', jsonb_build_array(jsonb_build_object('order_line_id', :'pol', 'quantity', 1))));
select bill_from_po(:'po') as bl \gset

-- ── 4. the order lines for the live match, to a finance-only user ───────
select t.qf_as('2');
select t.ok(not has_perm('purchasing.view') and has_perm('finance.view'), 'the accountant has finance.view, not purchasing.view');
select t.ok((select count(*) = 0 from purchase_order_lines), 'the accountant cannot read order lines directly');
select t.ok((select jsonb_array_length(m -> 'po_lines') = 1
                    and m -> 'po_lines' -> 0 ->> 'po_line_id' = :'pol' and m -> 'po_lines' -> 0 ->> 'order_number' = :'po_no'
                    and (m -> 'po_lines' -> 0 ->> 'ordered_qty')::numeric = 2 and (m -> 'po_lines' -> 0 ->> 'received_qty')::numeric = 1
                    and (m -> 'po_lines' -> 0 ->> 'billed_qty')::numeric = 0 and (m -> 'po_lines' -> 0 ->> 'unit_price')::numeric = 125
                    and (m -> 'po_lines' -> 0 ->> 'line_no')::int = 1 and (m ->> 'price_tolerance_pct')::numeric = 0
                    and jsonb_array_length(m -> 'variances') = 0
               from (select bill_match_check(:'bl') as m) x), 'bill_match_check: the order line (2 ordered, 1 received, 0 billed, 125) and no variance');

-- ── 5. the QA case: quantity 2 and price 130 — what the screen mirrors ─
update bill_lines set quantity = 2, unit_price = 130 where id = t.qf_bill_line(:'bl');
select t.ok((select array_agg(v ->> 'kind' order by v ->> 'kind') = array['price', 'qty']
               from jsonb_array_elements(bill_match_check(:'bl') -> 'variances') v), 'two variances: price and quantity');
select t.ok((select (v ->> 'bill_qty')::numeric = 2 and (v ->> 'received_qty')::numeric = 1 and (v ->> 'billed_before')::numeric = 0
               from jsonb_array_elements(bill_match_check(:'bl') -> 'variances') v where v ->> 'kind' = 'qty'), 'quantity: 2 billed, 1 received');
select t.ok((select (v ->> 'bill_price')::numeric = 130 and (v ->> 'po_price')::numeric = 125
               from jsonb_array_elements(bill_match_check(:'bl') -> 'variances') v where v ->> 'kind' = 'price'), 'price: 130 against 125');
-- the refusal text the screen words in Arabic (matchErrorText) — keep the two in step
select t.qf_as('1');
select t.fails(format('select post_bill(%L)', :'bl'),
  '^three-way match failed — ' || :'po_no' || ' line 1: unit price 130 differs from the order price 125; ' || :'po_no' || ' line 1: billing 2 \(\+0 billed before\) exceeds the 1 received$');
-- the override approves exactly these variances; the bill posts; a later change needs a new approval
select approve_bill_variance(:'bl', 'سعر السوق ارتفع — تجريبي');
select t.ok((select bool_and((v ->> 'approved')::boolean) from jsonb_array_elements(bill_match_check(:'bl') -> 'variances') v), 'both variances approved');
update bill_lines set unit_price = 131 where id = t.qf_bill_line(:'bl');
select t.fails(format('select post_bill(%L)', :'bl'), 'unit price 131 differs');
update bill_lines set unit_price = 130 where id = t.qf_bill_line(:'bl');
select post_bill(:'bl') as bl_no \gset
select t.ok((select status = 'posted' and number = :'bl_no' and journal_entry_id is not null from bills where id = :'bl'), 'posted with a number and a journal');
select t.ok((select jsonb_array_length(m -> 'variances') = 0 and jsonb_array_length(m -> 'po_lines') = 1
                    and (m -> 'po_lines' -> 0 ->> 'billed_qty')::numeric = 2 from (select bill_match_check(:'bl') as m) x),
            'after posting: no variances listed, the order line shows 2 billed');

-- ── 6. cash or bank ─────────────────────────────────────────────────────
select t.ok((select cash_kind = 'cash' from accounts where system_key = 'cash') and (select cash_kind = 'bank' from accounts where system_key = 'bank'),
            'the seeded cash box and bank are typed');
select t.ok((select count(*) = 0 from accounts where not is_cash and cash_kind is not null), 'only cash/bank accounts carry a kind');
insert into accounts (code, name_ar, type, is_cash, parent_id) values ('110201', 'بنك الراجحي — جاري', 'asset', true, (select parent_id from accounts where system_key = 'bank'));
insert into accounts (code, name_ar, type, is_cash, parent_id) values ('110102', 'عهدة الموقع', 'asset', true, (select parent_id from accounts where system_key = 'cash'));
insert into accounts (code, name_ar, type, is_cash, cash_kind, parent_id) values ('110103', 'حساب وسيط', 'asset', true, 'bank', (select parent_id from accounts where system_key = 'cash'));
insert into accounts (code, name_ar, type, is_cash, parent_id) values ('110104', 'حساب آخر', 'asset', true, (select parent_id from accounts where system_key = 'cash'));
select t.ok((select array_agg(cash_kind order by code) from accounts where code in ('110201', '110102', '110103', '110104')) = array['cash', 'bank', null, 'bank'],
            'from the name (bank / custody box), kept when given, unknown otherwise');
update accounts set is_cash = false where code = '110103';
select t.ok((select cash_kind is null from accounts where code = '110103'), 'no longer cash/bank → no kind');
select t.fails($$update accounts set cash_kind = 'card' where code = '110201'$$, 'accounts_cash_kind');

reset role;

\echo '  ✓ qa 2026-12-26 finance: order lines for the live three-way match (finance-only user), the variances and refusal text the screen mirrors, override then post, cash/bank kind of accounts, users list of the active company only'
