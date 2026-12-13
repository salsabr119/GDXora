-- Quotation revisions: QUO-…-R01 numbering (company and branch series), the replaced quotation is
-- superseded and read-only, only the latest revision is accepted / becomes a project, no duplicate
-- numbers, history order, deleting a draft revision restores the previous one; document language
-- (company default + per-document override); tenant isolation and permissions
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data, invited_at) values
  ('00000000-0000-0000-0000-0000000007a1', 'owner@qrev.test',  '{"full_name":"مالك المراجعات"}', now()),
  ('00000000-0000-0000-0000-0000000007a2', 'sales@qrev.test',  '{"full_name":"مندوب المراجعات"}', null),
  ('00000000-0000-0000-0000-0000000007a3', 'viewer@qrev.test', '{"full_name":"مطلع المراجعات"}', null),
  ('00000000-0000-0000-0000-0000000007a4', 'owner@qrev2.test', '{"full_name":"مالك شركة أخرى"}', now());

-- a sent quotation with two lines (prospect, optional branch)
create or replace function t.qrev_sent(p_title text, p_branch uuid default null) returns uuid language plpgsql as $$
declare v uuid;
begin
  v := save_quotation(jsonb_build_object('title', p_title, 'prospect_name', 'جهة المراجعات', 'branch_id', p_branch,
         'issue_date', local_today() - 40, 'valid_until', local_today() - 10, 'terms', 'دفعة مقدمة 30%',
         'lines', jsonb_build_array(jsonb_build_object('item_no', '1', 'description', 'أعمال حفر', 'unit', 'م3', 'quantity', 100, 'unit_price', 50),
                                    jsonb_build_object('item_no', '2', 'description', 'خرسانة', 'unit', 'م3', 'quantity', 20, 'unit_price', 400))));
  perform set_quotation_status(v, 'sent');
  return v;
end $$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

select t.act('00000000-0000-0000-0000-0000000007a1', null);
insert into t.v select 'qrev_org', create_organization('شركة المراجعات التجريبية', 'Revisions Test Co', '312222222200003', '1010777777');
select t.act('00000000-0000-0000-0000-0000000007a4', null);
insert into t.v select 'qrev_org2', create_organization('شركة أخرى للمراجعات', 'Other Revisions Co');

select t.act('00000000-0000-0000-0000-0000000007a1', (select id from t.v where k = 'qrev_org'));
select t.ok((select doc_language = 'bi' from organizations where id = (select id from t.v where k = 'qrev_org')), 'company document language defaults to bilingual');

-- ── 1. numbering: QUO-00001 → -R01 → -R02 ───────────────────────────────
select t.qrev_sent('عرض أعمال الهيكل') as q0 \gset
insert into t.v (k, id) values ('qrev_q0', :'q0');
select t.ok((select number = 'QUO-00001' and revision_no = 0 and root_id is null and revision_of is null from quotations where id = :'q0'), 'original QUO-00001, revision 0');
select t.fails(format('select revise_quotation(%L)', (select id from t.v where k = 'qrev_org')), 'quotation not found');

select revise_quotation(:'q0') as q1 \gset
select t.ok((select number = 'QUO-00001-R01' and revision_no = 1 and revision_of = :'q0' and root_id = :'q0' and status = 'draft'
                    and issue_date = local_today() and valid_until = local_today() + 30 and terms = 'دفعة مقدمة 30%'
                    and prospect_name = 'جهة المراجعات' and subtotal = 13000 and total = 14950
               from quotations where id = :'q1'), 'R01: same base number, linked, draft, copied terms / party / totals, validity from today');
select t.ok((select count(*) = 2 and sum(quantity * unit_price) = 13000 and min(description) = 'أعمال حفر' from quotation_lines where quotation_id = :'q1'),
            'lines copied');
select t.ok((select status = 'superseded' and superseded_status = 'sent' from quotations where id = :'q0'), 'the original is superseded');
select t.qrev_sent('عرض آخر') as qx \gset
select t.ok((select number = 'QUO-00002' from quotations where id = :'qx'), 'the company series is not consumed by revisions');

-- ── 2. superseded is read-only ──────────────────────────────────────────
select t.fails(format($$select save_quotation('{"id":"%s","title":"x","prospect_name":"p","lines":[{"description":"a","quantity":1,"unit_price":1}]}')$$, :'q0'), 'draft quotation not found');
select t.fails(format('select set_quotation_status(%L, ''accepted'')', :'q0'), 'only the latest revision can change');
select t.fails(format('select set_quotation_status(%L, ''draft'')', :'q0'), 'only the latest revision can change');
select t.fails(format('select revise_quotation(%L)', :'q0'), 'only the latest revision can be revised');
select t.fails(format('select set_document_language(''quotation'', %L, ''en'')', :'q0'), 'superseded quotation is read-only');
select t.fails(format('delete from quotations where id = %L', :'q0'), 'cannot be deleted once superseded');
select t.fails(format($$update quotations set status = 'sent' where id = '%s'$$, :'q0'), 'permission denied');
select t.fails(format($$update quotations set number = 'QUO-00001-R01' where id = '%s'$$, :'q0'), 'permission denied');
-- a draft revision cannot be revised again, and a draft has no "accepted"
select t.fails(format('select revise_quotation(%L)', :'q1'), 'only a sent, rejected or expired quotation');

-- deleting the draft revision gives the original its status back
delete from quotations where id = :'q1';
select t.ok((select status = 'sent' and superseded_status is null from quotations where id = :'q0'), 'draft revision deleted → original sent again');
select revise_quotation(:'q0') as q1 \gset
select t.ok((select number = 'QUO-00001-R01' from quotations where id = :'q1'), 'the revision is issued again as R01');
insert into t.v (k, id) values ('qrev_q1', :'q1');

-- edit the revision: qty change, price change, a removed and an added line
select save_quotation(jsonb_build_object('id', :'q1', 'title', 'عرض أعمال الهيكل', 'prospect_name', 'جهة المراجعات', 'doc_language', 'en',
  'lines', jsonb_build_array(jsonb_build_object('item_no', '1', 'description', 'أعمال حفر', 'unit', 'م3', 'quantity', 120, 'unit_price', 45),
                             jsonb_build_object('item_no', '3', 'description', 'عزل مائي', 'unit', 'م2', 'quantity', 300, 'unit_price', 25))));
select t.ok((select subtotal = 12900 and doc_language = 'en' from quotations where id = :'q1'), 'revision edited; its print language saved');
select set_quotation_status(:'q1', 'sent');
select set_quotation_status(:'q1', 'rejected', 'السعر مرتفع');
select revise_quotation(:'q1') as q2 \gset
insert into t.v (k, id) values ('qrev_q2', :'q2');
select t.ok((select number = 'QUO-00001-R02' and revision_no = 2 and revision_of = :'q1' and root_id = :'q0' and doc_language = 'en'
               from quotations where id = :'q2'), 'R02 from a rejected R01 keeps the root, links to R01, copies the language');
select t.ok((select status = 'superseded' and superseded_status = 'rejected' and reject_reason = 'السعر مرتفع' from quotations where id = :'q1'),
            'rejected R01 superseded, reason kept');

-- ── 3. only the latest revision is accepted / becomes a project ─────────
select t.fails(format('select set_quotation_status(%L, ''accepted'')', :'q1'), 'only the latest revision can change');
select t.fails(format('select quotation_to_project(%L)', :'q1'), 'only the latest revision becomes a project');
select set_quotation_status(:'q2', 'sent');
select set_quotation_status(:'q2', 'accepted');
select t.fails(format('select revise_quotation(%L)', :'q2'), 'only a sent, rejected or expired quotation');
select quotation_to_project(:'q2') as prj \gset
select t.ok((select contract_no = 'QUO-00001-R02' and contract_value = 12900 from projects where id = :'prj'), 'the accepted R02 becomes the project (contract no. R02)');

-- ── 4. history order and unique numbers ─────────────────────────────────
select t.ok((select array_agg(number) from quotation_history(:'q1')) = array['QUO-00001', 'QUO-00001-R01', 'QUO-00001-R02'],
            'history from any revision: original, R01, R02 in order');
select t.ok((select array_agg(status) from quotation_history(:'q0')) = array['superseded', 'superseded', 'accepted'], 'only the latest is live');
select t.ok((select count(*) = count(distinct number) from quotations), 'no duplicate quotation numbers');
select t.ok((select count(*) = 1 from quotations q where q.root_id = :'q0' and not exists (select 1 from quotations s where s.revision_of = q.id)
               and q.status <> 'superseded'), 'one latest revision per chain');
select t.ok((select quotation_revision_number('QUO-RYD-00012', 3) = 'QUO-RYD-00012-R03' and quotation_revision_number('QUO-00001', 120) = 'QUO-00001-R120'),
            'suffix: two digits, more when needed');
select t.ok((select count(*) = 1 from audit_log where action = 'quotation.revise' and entity_id = :'q2'), 'revision audited');

-- ── 5. branch series: QUO-RYD-00001-R01, the branch is kept ─────────────
insert into branches (code, name_ar, name_en, doc_prefix) values ('RYD', 'فرع الرياض', 'Riyadh branch', 'RYD') returning id as ryd \gset
insert into branches (code, name_ar) values ('JED', 'مكتب جدة') returning id as jed \gset
select t.qrev_sent('عرض الفرع', :'ryd') as b0 \gset
select revise_quotation(:'b0') as b1 \gset
select t.ok((select number = 'QUO-RYD-00001' from quotations where id = :'b0')
        and (select number = 'QUO-RYD-00001-R01' and branch_id = :'ryd' from quotations where id = :'b1'), 'branch series: QUO-RYD-00001-R01 in the same branch');
select t.fails(format($$select save_quotation(jsonb_build_object('id', %L, 'title', 'x', 'prospect_name', 'p', 'branch_id', %L,
                 'lines', '[{"description":"a","quantity":1,"unit_price":1}]'::jsonb))$$, :'b1', :'jed'), 'a revision keeps the branch');
select save_quotation(jsonb_build_object('id', :'b1', 'title', 'عرض الفرع', 'prospect_name', 'جهة', 'branch_id', :'ryd',
                      'lines', '[{"description":"a","quantity":1,"unit_price":1}]'::jsonb));
select t.ok((select number = 'QUO-RYD-00001-R01' and doc_language is null from quotations where id = :'b1'), 'saving in the same branch keeps the number');

-- ── 6. document language ────────────────────────────────────────────────
update organizations set doc_language = 'en' where id = (select id from t.v where k = 'qrev_org');
select t.ok((select doc_language = 'en' from organizations where id = (select id from t.v where k = 'qrev_org')), 'company default changed by settings.manage');
select t.fails($$update organizations set doc_language = 'fr' where id = (select id from t.v where k = 'qrev_org')$$, 'org_doc_language');
select set_document_language('quotation', :'b1', 'ar');
select set_document_language('quotation', :'b1', null);
select t.ok((select doc_language is null from quotations where id = :'b1'), 'override cleared (back to the company default)');
select t.fails(format('select set_document_language(''quotation'', %L, ''fr'')', :'b1'), 'unknown document language');
select t.fails(format('select set_document_language(''memo'', %L, ''en'')', :'b1'), 'unknown document type');
-- an issued invoice: the print language may change, nothing else
insert into invoices (invoice_kind) values ('simplified') returning id as inv \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id) values (:'inv', 'خدمة', 1, 100, (select id from tax_codes where code = 'VAT15'));
select issue_invoice(:'inv');
select set_document_language('invoice', :'inv', 'en');
select t.ok((select doc_language = 'en' and status = 'issued' from invoices where id = :'inv'), 'issued invoice prints in English');
select t.fails(format($$update invoices set notes = 'x' where id = '%s'$$, :'inv'), 'immutable');
select t.fails(format($$update invoices set doc_language = 'ar' where id = '%s'$$, :'inv'), 'permission denied');
select t.fails(format('select set_document_language(''progress_billing'', %L, ''en'')', :'inv'), 'progress billing not found');

-- ── 7. permissions ──────────────────────────────────────────────────────
select add_member('sales@qrev.test', 'sales', 'مندوب المراجعات');
select add_member('viewer@qrev.test', 'viewer', 'مطلع المراجعات');
select t.act('00000000-0000-0000-0000-0000000007a2', (select id from t.v where k = 'qrev_org'));
select t.qrev_sent('عرض المندوب') as s0 \gset
select revise_quotation(:'s0') as s1 \gset
select t.ok((select number like 'QUO-%-R01' from quotations where id = :'s1'), 'sales.manage issues revisions');
select t.fails(format('select set_document_language(''progress_billing'', %L, ''en'')', :'inv'), 'permission denied: projects.manage');
update organizations set doc_language = 'ar' where id = (select id from t.v where k = 'qrev_org');
reset role;
select t.ok((select doc_language = 'en' from organizations where id = (select id from t.v where k = 'qrev_org')), 'sales cannot change the company language (RLS)');
set role authenticated;
select t.act('00000000-0000-0000-0000-0000000007a3', (select id from t.v where k = 'qrev_org'));
select t.ok((select count(*) = 3 from quotation_history((select id from t.v where k = 'qrev_q1'))), 'a viewer reads the history');
select t.fails(format('select revise_quotation(%L)', :'s1'), 'permission denied: sales.manage');
select t.fails(format('select set_document_language(''quotation'', %L, ''en'')', :'s1'), 'permission denied: sales.manage');

-- ── 8. tenant isolation ─────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000007a4', (select id from t.v where k = 'qrev_org2'));
select t.ok(not exists (select 1 from quotation_history((select id from t.v where k = 'qrev_q1'))), 'another company sees no history');
select t.fails(format('select revise_quotation(%L)', (select id from t.v where k = 'qrev_q2')), 'quotation not found');
select t.fails(format('select set_document_language(''quotation'', %L, ''en'')', (select id from t.v where k = 'qrev_q2')), 'quotation not found');
select t.qrev_sent('عرض الشركة الأخرى') as o0 \gset
select t.ok((select number = 'QUO-00001' from quotations where id = :'o0'), 'company 2 numbers from its own series');
-- a non-member naming the company in the header gets nothing
select t.act('00000000-0000-0000-0000-0000000007a4', (select id from t.v where k = 'qrev_org'));
select t.ok(not exists (select 1 from quotation_history((select id from t.v where k = 'qrev_q1'))), 'forged header: no history');
select t.fails(format('select revise_quotation(%L)', (select id from t.v where k = 'qrev_q2')), 'permission denied|not a member|organization');
reset role;
select set_config('request.jwt.claim.sub', '', false);
\echo '  ✓ quotation revisions: -R01 numbering (company + branch series), superseded read-only, latest only accepted / to project, history, document language, permissions, tenants'
