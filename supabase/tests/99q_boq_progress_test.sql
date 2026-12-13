-- Hierarchical BOQ (codes → parents, headings, computed totals), Excel import (add / replace, all or nothing, 5,000 rows),
-- progress per item and the next billing from progress (never negative, BOQ cap, approvals), health warning, tenants, permissions
\set QUIET on
set client_min_messages = warning;
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000006b1', 'boq-owner@q.test',   '{"full_name":"Owner"}'),
  ('00000000-0000-0000-0000-0000000006b2', 'boq-pm@q.test',      '{"full_name":"PM"}'),
  ('00000000-0000-0000-0000-0000000006b3', 'boq-finance@q.test', '{"full_name":"Finance"}'),
  ('00000000-0000-0000-0000-0000000006b4', 'boq-viewer@q.test',  '{"full_name":"Viewer"}');
-- flat BOQs from before (earlier tests): every item level 1, no headings
select t.ok((select count(*) > 0 and bool_and(level = 1 and not is_group and parent_id is null) from project_boq_items),
            'existing flat BOQs: all level 1, no headings');
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);

select t.act('00000000-0000-0000-0000-0000000006b1', null);
insert into t.v select 'boq_orgQ', create_organization('شركة قاف التجريبية', 'Qaf Demo Co');
select t.act('00000000-0000-0000-0000-0000000006b1', (select id from t.v where k = 'boq_orgQ'));
select add_member('boq-pm@q.test', 'project_manager', 'مدير المشروع');
select add_member('boq-finance@q.test', 'finance_manager', 'المدير المالي');
select add_member('boq-viewer@q.test', 'viewer', 'مطّلع');
insert into customers (name_ar) values ('مالك تجريبي') returning id as cust \gset
insert into projects (name_ar, customer_id, contract_value) values ('مجمع سكني (هرمي)', :'cust', 12000) returning id as p1 \gset


-- ── codes → parents, levels, headings, totals ───────────────────────────
select t.act('00000000-0000-0000-0000-0000000006b2', (select id from t.v where k = 'boq_orgQ'));
select import_boq(:'p1', $j$[
  {"line": 2, "code": "01", "description": "أعمال الموقع"},
  {"line": 3, "code": "01.01", "bill_ref": "BILL-1", "description": "الحفر"},
  {"line": 4, "code": "01.01.0001", "bill_ref": "B1/1", "description": "حفر عادي", "unit": "م3", "quantity": 100, "unit_price": 50},
  {"line": 5, "code": "01.01.0002", "description": "حفر صخري", "unit": "م3", "quantity": 10, "unit_price": 200, "amount": 2000},
  {"line": 6, "code": "01.02.0001", "description": "ردم (العنوان 01.02 غير موجود)", "unit": "م3", "quantity": 5, "unit_price": 100},
  {"line": 7, "code": "03", "description": "عنوان بلا بنود"}
]$j$::jsonb, 'add') as res \gset
select t.ok((:'res'::jsonb ->> 'inserted')::int = 6 and (:'res'::jsonb ->> 'groups')::int = 3 and (:'res'::jsonb ->> 'leaves')::int = 3
            and (:'res'::jsonb ->> 'total')::numeric = 7500, 'import: 6 rows, 3 headings, 3 items, 7,500');
select t.ok((select level = 1 and is_group and parent_id is null from project_boq_items where project_id = :'p1' and wbs_code = '01'), '01 → level 1 heading');
select t.ok((select level = 2 and is_group and bill_ref = 'BILL-1' and parent_id = (select id from project_boq_items where project_id = :'p1' and wbs_code = '01')
               from project_boq_items where project_id = :'p1' and wbs_code = '01.01'), '01.01 → under 01, level 2, Bill/Ref kept');
select t.ok((select level = 3 and not is_group and item_no = '01.01.0001' and parent_id = (select id from project_boq_items where project_id = :'p1' and wbs_code = '01.01')
               from project_boq_items where project_id = :'p1' and wbs_code = '01.01.0001'), 'leaf under 01.01, level 3, item number = code');
select t.ok((select level = 2 and parent_id = (select id from project_boq_items where project_id = :'p1' and wbs_code = '01')
               from project_boq_items where project_id = :'p1' and wbs_code = '01.02.0001'), 'missing 01.02 → nearest existing prefix 01');
select t.ok((select is_group and quantity = 0 and amount = 0 from project_boq_items where project_id = :'p1' and wbs_code = '03'), 'row with no qty or rate → empty heading');
select t.ok((select sort from project_boq_items where project_id = :'p1' and wbs_code = '01.01.0002') = 4, 'file order kept');
select t.ok((select total_amount = 7500 and leaf_count = 3 from project_boq_totals(:'p1') g join project_boq_items b using (id) where b.wbs_code = '01')
            and (select total_amount = 7000 and leaf_count = 2 from project_boq_totals(:'p1') g join project_boq_items b using (id) where b.wbs_code = '01.01')
            and (select total_amount = 0 from project_boq_totals(:'p1') g join project_boq_items b using (id) where b.wbs_code = '03')
            and (select total_amount = 2000 from project_boq_totals(:'p1') g join project_boq_items b using (id) where b.wbs_code = '01.01.0002'),
            'group totals: 01 = 7,500, 01.01 = 7,000, empty heading 0, leaf its own amount');
select t.ok((select jsonb_array_length(project_boq(:'p1')) = 6)
            and (select (e ->> 'total')::numeric = 7500 from jsonb_array_elements(project_boq(:'p1')) e where e ->> 'wbs_code' = '01'),
            'project_boq: all items with totals in one call');

-- ── import validation: all or nothing, every problem with its row ───────
select t.fails(format($f$select import_boq(%L, '[{"line": 9, "code": "04", "description": "عنوان", "quantity": 1, "unit_price": 5},
                                              {"line": 10, "code": "04.01", "description": "بند", "quantity": 1, "unit_price": 5}]')$f$, :'p1'),
               'row 9: heading «04» has sub-items, so it takes no quantity or rate');
select t.fails(format($f$select import_boq(%L, '[{"line": 4, "code": "05", "description": "بند", "quantity": 10, "unit_price": 3.5, "amount": 40}]')$f$, :'p1'),
               'row 4: the amount 40 differs from quantity × rate \(35');
select t.fails(format($f$select import_boq(%L, '[{"code": "06", "description": "أ", "quantity": 1, "unit_price": 1}, {"code": "06", "description": "ب", "quantity": 1, "unit_price": 1}]')$f$, :'p1'),
               'appears more than once');
select t.fails(format($f$select import_boq(%L, '[{"code": "01.01.0001", "description": "مكرر", "quantity": 1, "unit_price": 1}]')$f$, :'p1'),
               'already exists in this project');
select t.fails(format($f$select import_boq(%L, '[{"code": "01.01.0001.1", "description": "تحت بند مسعّر", "quantity": 1, "unit_price": 1}]')$f$, :'p1'),
               'its parent in the project is an item with a quantity and rate');
select t.fails(format($f$select import_boq(%L, '[{"code": "07", "description": "", "quantity": 0, "unit_price": -1}, {"code": "x..1", "description": "x", "unit_price": 1}]')$f$, :'p1'),
               'description is required.*quantity must be above zero.*rate cannot be negative.*not a valid code');
select t.fails(format($f$select import_boq(%L, '[{"code": "08", "description": "بند", "quantity": 1, "unit_price": 1}]', 'merge')$f$, :'p1'), 'mode must be add or replace');
select t.ok((select count(*) = 6 from project_boq_items where project_id = :'p1'), 'failed imports left the BOQ untouched');

-- add mode: new items under an existing heading; amount within tolerance (rate rounding) accepted
select import_boq(:'p1', '[{"code": "01.01.0003", "description": "حفر يدوي", "unit": "م3", "quantity": 20, "unit_price": 10, "amount": 200.40}]', 'add');
select t.ok((select level = 3 and sort = 7 and parent_id = (select id from project_boq_items where project_id = :'p1' and wbs_code = '01.01')
               from project_boq_items where project_id = :'p1' and wbs_code = '01.01.0003'), 'add mode: under the existing heading, appended');

-- ── the tree stays consistent for direct edits too ──────────────────────
select t.fails(format($f$insert into project_boq_items (project_id, parent_id, description, quantity, unit_price)
                         values (%L, (select id from project_boq_items where wbs_code = '01.01.0001' and project_id = %L), 'x', 1, 1)$f$, :'p1', :'p1'),
               'cannot have sub-items');
insert into project_boq_items (project_id, parent_id, wbs_code, description, unit, quantity, unit_price, level)
values (:'p1', (select id from project_boq_items where project_id = :'p1' and wbs_code = '03'), '03.0001', 'بند يدوي', 'عدد', 2, 100, 9)
returning id as manual \gset
select t.ok((select level = 2 from project_boq_items where id = :'manual'), 'level derived from the parent, not taken from the client');
select t.fails(format($f$update project_boq_items set is_group = false where project_id = %L and wbs_code = '03'$f$, :'p1'), 'must stay a heading');
select t.fails(format($f$update project_boq_items set parent_id = null where project_id = %L and wbs_code = '01.01'$f$, :'p1'), 'cannot move under another heading');
select t.fails(format($f$update project_boq_items set quantity = 5 where project_id = %L and wbs_code = '01'$f$, :'p1'), 'boq_group_has_no_qty');
select t.fails(format($f$delete from project_boq_items where project_id = %L and wbs_code = '01.01'$f$, :'p1'), 'foreign key');
delete from project_boq_items where id = :'manual';

-- ── billing works on leaf items only ────────────────────────────────────
select prepare_progress_billing(:'p1', local_today()) as pb0 \gset
select t.ok((select count(*) = 4 and bool_and(not b.is_group) from progress_billing_lines l join project_boq_items b on b.id = l.boq_item_id where l.billing_id = :'pb0'),
            'prepare_progress_billing: lines for the 4 items, none for headings');
select t.fails(format($f$insert into progress_billing_lines (billing_id, boq_item_id) values (%L, (select id from project_boq_items where project_id = %L and wbs_code = '01'))$f$, :'pb0', :'p1'),
               'group headings are not billed');
select t.fails(format($f$update project_boq_items set is_group = true, quantity = 0, unit_price = 0 where project_id = %L and wbs_code = '01.01.0003'$f$, :'p1'),
               'billed or has recorded progress');
delete from progress_billings where id = :'pb0';

-- ── progress per item ───────────────────────────────────────────────────
select t.fails(format($f$select record_boq_progress(%L, local_today(), '[{"code": "01", "cumulative_qty": 1}]')$f$, :'p1'), 'not on group headings');
select t.fails(format($f$select record_boq_progress(%L, local_today(), '[{"code": "99", "cumulative_qty": 1}]')$f$, :'p1'), 'not found in this project: 99');
select t.fails(format($f$select record_boq_progress(%L, local_today(), '[{"code": "01.01.0003", "cumulative_qty": 21}]')$f$, :'p1'), 'exceeds the BOQ quantity');
select t.fails(format($f$select record_boq_progress(%L, local_today() + 1, '[{"code": "01.01.0003", "cumulative_qty": 1}]')$f$, :'p1'), 'cannot be in the future');
select t.fails(format($f$select record_boq_progress(%L, local_today(), '[{"code": "01.01.0003", "pct": 10}, {"code": "01.01.0003", "pct": 20}]')$f$, :'p1'), 'more than once');
select t.ok(record_boq_progress(:'p1', local_today() - 10, $j$[
  {"code": "01.01.0001", "cumulative_qty": 40, "note": "حسب محضر الاستلام"},
  {"code": "01.01.0002", "pct": 50},
  {"code": "01.02.0001", "cumulative_qty": 5},
  {"code": "01.01.0003", "pct": 100}]$j$) = 4, 'progress recorded for 4 items (quantity or %)');
select t.ok((select cumulative_qty = 5 and pct = 50 from boq_progress p join project_boq_items b on b.id = p.boq_item_id where b.wbs_code = '01.01.0002' and b.project_id = :'p1')
            and (select pct = 40 and recorded_by = '00000000-0000-0000-0000-0000000006b2' and note = 'حسب محضر الاستلام'
                   from boq_progress p join project_boq_items b on b.id = p.boq_item_id where b.wbs_code = '01.01.0001' and b.project_id = :'p1'),
            '% → quantity and quantity → %; recorded by the caller');
-- the same item and date again replaces the record
select record_boq_progress(:'p1', local_today() - 10, '[{"code": "01.01.0003", "cumulative_qty": 20}]');
select t.ok((select count(*) = 1 from boq_progress p join project_boq_items b on b.id = p.boq_item_id where b.wbs_code = '01.01.0003' and b.project_id = :'p1'),
            'one record per item and date');
-- the BOQ quantity of 01.01.0003 is cut to 15 after the progress was recorded
update project_boq_items set quantity = 15 where project_id = :'p1' and wbs_code = '01.01.0003';

-- ── the next billing from progress (approval workflow off) ──────────────
select prepare_billing_from_progress(:'p1', local_today()) as pb1 \gset
select t.ok((select string_agg(b.wbs_code || '=' || l.previous_qty::numeric(18,0) || '→' || l.cumulative_qty::numeric(18,0), ',' order by b.sort)
               from progress_billing_lines l join project_boq_items b on b.id = l.boq_item_id where l.billing_id = :'pb1')
            = '01.01.0001=0→40,01.01.0002=0→5,01.02.0001=0→5,01.01.0003=0→15', 'billing from progress: latest progress, capped at the BOQ quantity (20 → 15)');
select t.ok((select status = 'draft' and notes like 'من الإنجاز المسجّل%' from progress_billings where id = :'pb1'), 'a draft billing, noted as from progress');
select invoice_progress_billing(:'pb1') as inv1 \gset
select t.ok((select current_gross = 40 * 50 + 5 * 200 + 5 * 100 + 15 * 10 from progress_billings where id = :'pb1'), 'invoiced: 3,650 this period');

-- corrected (lower) progress never bills negative; nothing new → refused, no draft left
select record_boq_progress(:'p1', local_today() - 3, '[{"code": "01.01.0001", "cumulative_qty": 30}]');
select t.fails(format($f$select prepare_billing_from_progress(%L)$f$, :'p1'), 'not ahead of the billed quantities');
select t.ok(not exists (select 1 from progress_billings where project_id = :'p1' and status = 'draft'), 'refused: no empty draft left behind');
select record_boq_progress(:'p1', local_today() - 3, '[{"code": "01.01.0002", "cumulative_qty": 8}]');
-- progress after the billing date is not used
select record_boq_progress(:'p1', local_today(), '[{"code": "01.02.0001", "cumulative_qty": 5}, {"code": "01.01.0001", "cumulative_qty": 90}]');
select prepare_billing_from_progress(:'p1', local_today() - 1) as pb2 \gset
select t.ok((select string_agg(b.wbs_code || '=' || l.previous_qty::numeric(18,0) || '→' || l.cumulative_qty::numeric(18,0), ',' order by b.sort)
               from progress_billing_lines l join project_boq_items b on b.id = l.boq_item_id where l.billing_id = :'pb2')
            = '01.01.0001=40→40,01.01.0002=5→8,01.02.0001=5→5,01.01.0003=15→15', 'lower progress keeps the billed 40 (never negative); later progress ignored');
select invoice_progress_billing(:'pb2');
select t.ok((select current_gross = 600 and previous_gross = 3650 from progress_billings where id = :'pb2'), 'second billing: 3 × 200 = 600');

-- ── with the approval workflow on ───────────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000006b1', (select id from t.v where k = 'boq_orgQ'));
select set_approval_workflow('progress_billing', true);
select t.act('00000000-0000-0000-0000-0000000006b2', (select id from t.v where k = 'boq_orgQ'));
select prepare_billing_from_progress(:'p1') as pb3 \gset
select t.ok((select l.cumulative_qty = 90 from progress_billing_lines l join project_boq_items b on b.id = l.boq_item_id
              where l.billing_id = :'pb3' and b.wbs_code = '01.01.0001'), 'today''s progress used by today''s billing');
select t.fails(format($$select invoice_progress_billing('%s')$$, :'pb3'), 'needs approval before it can be invoiced');
select submit_for_approval('progress_billing', :'pb3') as rq \gset
select t.ok((select doc_amount = 50 * 50 from approval_requests where id = :'rq'), 'submitted for approval with this period''s amount');
select t.act('00000000-0000-0000-0000-0000000006b3', (select id from t.v where k = 'boq_orgQ'));
select t.ok(decide_approval(:'rq', true) = 'approved', 'finance approves');
select t.act('00000000-0000-0000-0000-0000000006b2', (select id from t.v where k = 'boq_orgQ'));
select invoice_progress_billing(:'pb3');
select t.ok((select status = 'invoiced' and current_gross = 2500 from progress_billings where id = :'pb3'), 'approved billing from progress invoiced');
select t.act('00000000-0000-0000-0000-0000000006b1', (select id from t.v where k = 'boq_orgQ'));
select set_approval_workflow('progress_billing', false);
select t.act('00000000-0000-0000-0000-0000000006b2', (select id from t.v where k = 'boq_orgQ'));

-- ── replace: allowed until progress or a billing refers to the BOQ ──────
insert into projects (name_ar, customer_id) values ('مشروع الاستبدال', :'cust') returning id as p2 \gset
select import_boq(:'p2', '[{"code": "A", "description": "قسم"}, {"code": "A.1", "description": "بند", "quantity": 1, "unit_price": 10}]');
select import_boq(:'p2', '[{"code": "B", "description": "قسم جديد"}, {"code": "B.1", "description": "بند", "quantity": 2, "unit_price": 10},
                           {"code": "B.2", "description": "بند", "quantity": 3, "unit_price": 10}]', 'replace') as rep \gset
select t.ok((:'rep'::jsonb ->> 'removed')::int = 2 and (select string_agg(wbs_code, ',' order by sort) = 'B,B.1,B.2' from project_boq_items where project_id = :'p2'),
            'replace while unused: old BOQ removed, new one loaded');
select record_boq_progress(:'p2', local_today(), '[{"code": "B.1", "cumulative_qty": 1}]');
select t.fails(format($f$select import_boq(%L, '[{"code": "C", "description": "x", "quantity": 1, "unit_price": 1}]', 'replace')$f$, :'p2'), 'progress is recorded');
delete from boq_progress where project_id = :'p2';
select prepare_progress_billing(:'p2') as pbr \gset
select t.fails(format($f$select import_boq(%L, '[{"code": "C", "description": "x", "quantity": 1, "unit_price": 1}]', 'replace')$f$, :'p2'), 'already used in progress billings');
select t.ok((select string_agg(wbs_code, ',' order by sort) = 'B,B.1,B.2' from project_boq_items where project_id = :'p2'), 'blocked replace changed nothing');
select t.ok((import_boq(:'p2', '[{"code": "B.3", "description": "إضافي", "quantity": 1, "unit_price": 10}]', 'add') ->> 'inserted')::int = 1, 'add still allowed after billing');

-- ── 5,000+ rows in one call ─────────────────────────────────────────────
insert into projects (name_ar, customer_id) values ('مشروع كبير', :'cust') returning id as p3 \gset
select jsonb_agg(r order by o) as big from (
  select g * 100000 as o, jsonb_build_object('code', lpad(g::text, 2, '0'), 'description', 'قسم ' || g) as r from generate_series(1, 10) g
  union all
  select g * 100000 + s * 1000, jsonb_build_object('code', lpad(g::text, 2, '0') || '.' || lpad(s::text, 2, '0'), 'bill_ref', 'BILL ' || g,
                                                   'description', 'قسم فرعي ' || g || '.' || s)
    from generate_series(1, 10) g, generate_series(1, 10) s
  union all
  select g * 100000 + s * 1000 + i, jsonb_build_object('code', lpad(g::text, 2, '0') || '.' || lpad(s::text, 2, '0') || '.' || lpad(i::text, 5, '0'),
                                                       'description', 'بند ' || i, 'unit', 'م2', 'quantity', i, 'unit_price', 10, 'amount', i * 10)
    from generate_series(1, 10) g, generate_series(1, 10) s, generate_series(1, 49) i) x \gset
select clock_timestamp() as t0 \gset
select (import_boq(:'p3', :'big'::jsonb) ->> 'inserted')::int as big_n \gset
select round(extract(epoch from clock_timestamp() - :'t0'::timestamptz) * 1000) as import_ms \gset
select clock_timestamp() as t1 \gset
select jsonb_array_length(project_boq(:'p3')) as big_read \gset
select round(extract(epoch from clock_timestamp() - :'t1'::timestamptz) * 1000) as read_ms \gset
select t.ok(:big_n = 5010 and :big_read = 5010, '5,010 rows imported and read back');
select t.ok(:import_ms < 20000 and :read_ms < 10000, 'import and read well within the time limit');
select t.ok((select count(*) = 4900 and bool_and(level = 3) from project_boq_items where project_id = :'p3' and not is_group)
            and (select total_amount = 10 * 12250 and leaf_count = 490 from project_boq_totals(:'p3') g join project_boq_items b using (id) where b.wbs_code = '07')
            and (select total_amount = 12250 from project_boq_totals(:'p3') g join project_boq_items b using (id) where b.wbs_code = '07.03'),
            'large BOQ: 4,900 items at level 3; totals per section (12,250) and per part (122,500)');
\echo '  · 5,010-row BOQ: import' :import_ms 'ms, read' :read_ms 'ms'

-- ── health: recorded progress ahead of billing ──────────────────────────
insert into projects (name_ar, customer_id, contract_value) values ('مشروع الإنجاز', :'cust', 100000) returning id as p4 \gset
select import_boq(:'p4', '[{"code": "1", "description": "أعمال", "unit": "م2", "quantity": 100, "unit_price": 1000}]');
select record_boq_progress(:'p4', local_today() - 2, '[{"code": "1", "cumulative_qty": 8}]');
select t.ok(not exists (select 1 from project_health(:'p4') where code = 'unbilled_progress'), '8% unbilled: no warning');
select record_boq_progress(:'p4', local_today(), '[{"code": "1", "pct": 25}]');
select t.ok((select severity = 'warning' and amount = 25000 and reference = 100000 and action = 'bill_progress' and message_ar like '%25,000%'
               from project_health(:'p4') where code = 'unbilled_progress'), '25% of the contract unbilled → warning');
select t.ok((select items @> '[{"code": "unbilled_progress"}]' from projects_health_summary() where project_id = :'p4'), 'in the projects summary');
select prepare_billing_from_progress(:'p4') as pb4 \gset
select t.ok(exists (select 1 from project_health(:'p4') where code = 'unbilled_progress'), 'a draft billing is not billing yet');
select invoice_progress_billing(:'pb4');
select t.ok(not exists (select 1 from project_health(:'p4') where code = 'unbilled_progress'), 'invoiced billing clears the warning');

-- ── permissions ─────────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000006b4', (select id from t.v where k = 'boq_orgQ'));
select t.ok(has_perm('projects.view') and not has_perm('projects.manage'), 'viewer: view only');
select t.ok(jsonb_array_length(project_boq(:'p1')) = 7 and (select count(*) = 4 from project_boq_totals(:'p2')), 'viewer reads the BOQ and its totals');
select t.ok((select count(*) > 0 from boq_progress where project_id = :'p1'), 'viewer reads progress');
select t.fails(format($f$select import_boq(%L, '[{"code": "Z", "description": "x", "quantity": 1, "unit_price": 1}]')$f$, :'p2'), 'permission denied: projects.manage');
select t.fails(format($f$select record_boq_progress(%L, local_today(), '[{"code": "B.2", "cumulative_qty": 1}]')$f$, :'p2'), 'permission denied: projects.manage');
select t.fails(format($f$select prepare_billing_from_progress(%L)$f$, :'p4'), 'permission denied: projects.manage');
select t.fails(format($f$insert into boq_progress (boq_item_id, cumulative_qty) values ((select id from project_boq_items where project_id = %L and wbs_code = 'B.2'), 1)$f$, :'p2'),
               'row-level security');
select t.act('00000000-0000-0000-0000-0000000000a7', (select id from t.v where k = 'orgA'));   -- HR user in org A (no projects)
select t.fails(format($$select project_boq('%s')$$, :'p1'), 'permission denied|project not found');

-- ── tenant isolation ────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgB'));
select t.fails(format($$select project_boq('%s')$$, :'p1'), 'project not found');
select t.fails(format($f$select import_boq(%L, '[{"code": "X", "description": "x", "quantity": 1, "unit_price": 1}]')$f$, :'p1'), 'project not found');
select t.fails(format($f$select record_boq_progress(%L, local_today(), '[{"code": "01.01.0001", "cumulative_qty": 1}]')$f$, :'p1'), 'project not found');
select t.fails(format($$select prepare_billing_from_progress('%s')$$, :'p1'), 'project not found');
select t.ok(not exists (select 1 from project_boq_totals(:'p1')) and not exists (select 1 from boq_progress_latest(:'p1'))
            and not exists (select 1 from boq_progress where project_id = :'p1'), 'org B sees no totals or progress of org A''s project');
select t.fails(format($f$insert into boq_progress (boq_item_id, cumulative_qty) values ((select id from project_boq_items where project_id = %L limit 1), 1)$f$, :'p1'),
               'boq_item_id|BOQ item not found|row-level security');
select t.fails(format($f$insert into project_boq_items (project_id, parent_id, description) values (%L, (select id from project_boq_items where project_id = %L limit 1), 'x')$f$, :'p1', :'p1'),
               'project not found');
select t.fails(format($f$insert into project_boq_items (project_id, description, quantity, unit_price) values (%L, 'بند دخيل', 1, 1)$f$, :'p1'), 'project not found');
reset role;
\echo '  ✓ BOQ hierarchy & progress: codes → parents, headings and totals, import add/replace (all or nothing, 5,000+ rows), leaf-only billing, billing from progress (no negatives, BOQ cap, approvals), health, permissions, tenants'
