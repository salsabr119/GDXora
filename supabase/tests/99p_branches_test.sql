-- Branches (الفروع): default branch for every company, the branch dimension on documents and the ledger,
-- per-branch number series (shared company series without a prefix), one ZATCA ICV/PIH chain across
-- branches, document identity fallback, tenant isolation and permissions
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data, invited_at) values
  ('00000000-0000-0000-0000-0000000005b1', 'owner@far.test',  '{"full_name":"مالك الفروع"}', now()),
  ('00000000-0000-0000-0000-0000000005b2', 'sales@far.test',  '{"full_name":"مندوب الفروع"}', null),
  ('00000000-0000-0000-0000-0000000005b3', 'owner@other.test','{"full_name":"مالك آخر"}', now());

-- a simplified invoice of one line in a branch (null → default rules), issued and hashed
create or replace function t.br_invoice(p_branch uuid, p_amount numeric, p_project uuid default null, p_customer uuid default null) returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into invoices (invoice_kind, branch_id, project_id, customer_id) values ('simplified', p_branch, p_project, p_customer) returning id into v;
  insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
  values (v, 'خدمة فرع', 1, p_amount, (select id from tax_codes where code = 'VAT15'));
  return v;
end $$;
create or replace function t.br_issue(p_branch uuid, p_amount numeric, p_project uuid default null, p_customer uuid default null) returns uuid language plpgsql as $$
declare v uuid := t.br_invoice(p_branch, p_amount, p_project, p_customer); r jsonb;
begin
  r := issue_invoice(v);
  perform zatca_attach(v, 'HASH-BR-' || (r ->> 'number'), 'QR-' || (r ->> 'number'), '<Invoice/>');
  return v;
end $$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. a default branch for every company ───────────────────────────────
select t.act('00000000-0000-0000-0000-0000000005b1', null);
insert into t.v select 'orgP', create_organization('شركة الفروع التجريبية', 'Branches Test Co', '311111111100003', '1010999999');
select t.act('00000000-0000-0000-0000-0000000005b3', null);
insert into t.v select 'orgQ', create_organization('شركة أخرى للاختبار', 'Other Test Co');
reset role;

select t.ok(not exists (select 1 from organizations o
                         where (select count(*) from branches b where b.org_id = o.id and b.is_default) <> 1),
            'every company (earlier tests and new ones) has exactly one default branch');
select t.ok((select code = 'HQ' and name_ar = 'المركز الرئيسي' and active from branches
              where org_id = (select id from t.v where k = 'orgP') and is_default), 'new company: default branch HQ');
-- every document and ledger row written by the earlier tests landed in a branch
select t.ok((select count(*) from invoices where branch_id is null) = 0
        and (select count(*) from bills where branch_id is null) = 0
        and (select count(*) from payments where branch_id is null) = 0
        and (select count(*) from quotations where branch_id is null) = 0
        and (select count(*) from journal_entries where branch_id is null) = 0
        and (select count(*) from journal_lines where branch_id is null) = 0, 'no document or journal line without a branch');
select t.ok(not exists (select 1 from journal_lines l join branches b on b.id = l.branch_id where b.org_id <> l.org_id),
            'journal lines never point at another company''s branch');
-- a company that existed before 0037 (no trigger then): the migration's backfill gives it one, once
alter table organizations disable trigger organizations_default_branch;
insert into organizations (id, name_ar) values ('00000000-0000-0000-0000-0000000005bf', 'شركة قديمة');
alter table organizations enable trigger organizations_default_branch;
select t.ok(not exists (select 1 from branches where org_id = '00000000-0000-0000-0000-0000000005bf'), 'legacy company starts without a branch');
select _ensure_default_branch(id) from organizations;
select _ensure_default_branch(id) from organizations;
select t.ok((select count(*) = 1 and bool_and(is_default and code = 'HQ') from branches where org_id = '00000000-0000-0000-0000-0000000005bf'),
            'backfill creates exactly one default branch, idempotently');
-- deleting a company takes its branches with it (the default-branch guard allows it)
delete from organizations where id = '00000000-0000-0000-0000-0000000005bf';
select t.ok(not exists (select 1 from branches where org_id = '00000000-0000-0000-0000-0000000005bf'), 'company deleted with its branches');

-- ── 2. branches and the shared / per-branch number series ───────────────
set role authenticated;
select t.act('00000000-0000-0000-0000-0000000005b1', (select id from t.v where k = 'orgP'));
select id as hq from branches where is_default \gset
insert into t.v (k, id) values ('hq', :'hq');
insert into branches (code, name_ar, name_en, doc_prefix, city, street, building_no, district, postal_code, phone, bank_name, iban, footer_text,
                      logo_data)
values ('RYD', 'فرع الرياض', 'Riyadh branch', 'RYD', 'الرياض', 'شارع التجربة', '1234', 'حي الاختبار', '12345', '0110000000',
        'بنك الاختبار', 'SA0380000000608010167519', 'فرع الرياض — شكراً لكم', 'data:image/png;base64,QUJD')
returning id as ryd \gset
insert into branches (code, name_ar) values ('JED', 'مكتب جدة') returning id as jed \gset
insert into t.v (k, id) values ('ryd', :'ryd'), ('jed', :'jed');
select t.ok((select count(*) = 3 from branches), 'three branches');
select t.fails($$insert into branches (code, name_ar, doc_prefix) values ('X1', 'خطأ', 'ryd')$$, 'branch_doc_prefix_format');
select t.fails($$insert into branches (code, name_ar, doc_prefix) values ('X2', 'مكرر', 'RYD')$$, 'branches_doc_prefix');
select t.fails($$insert into branches (code, name_ar) values ('RYD', 'رمز مكرر')$$, 'duplicate key');
select t.fails($$insert into branches (code, name_ar, iban) values ('X3', 'آيبان', 'SA12')$$, 'branch_iban_format');

-- HQ (no prefix), RYD (prefix), JED (no prefix), RYD again, HQ
insert into customers (name_ar) values ('عميل الفروع') returning id as cus \gset
select t.br_issue(null, 100) as i1 \gset
select t.br_issue(:'ryd', 200, null, :'cus') as i2 \gset
select t.br_issue(:'jed', 300, null, :'cus') as i3 \gset
select t.br_issue(:'ryd', 400) as i4 \gset
select t.br_issue(:'hq', 500) as i5 \gset
select t.ok((select array_agg(number order by zatca_icv) from invoices where id in (:'i1', :'i2', :'i3', :'i4', :'i5'))
            = array['INV-00001', 'INV-RYD-00001', 'INV-00002', 'INV-RYD-00002', 'INV-00003'],
            'RYD has its own series; HQ and JED (no prefix) share the company series without gaps');
select t.ok((select branch_id = :'hq' from invoices where id = :'i1'), 'no branch given → the company default branch');
select t.ok((select count(*) = count(distinct number) from invoices), 'no duplicate invoice numbers');

-- ZATCA: one ICV / PIH chain for the company across all branches
select t.ok((select array_agg(zatca_icv order by zatca_icv) from invoices where status = 'issued') = array[1, 2, 3, 4, 5]::bigint[],
            'ICV 1..5 without gaps across three branches');
select t.ok((select zatca_pih = 'NWZlY2ViNjZmZmM4NmYzOGQ5NTI3ODZjNmQ2OTZjNzljMmRiYzIzOWRkNGU5MWI0NjcyOWQ3M2EyN2ZiNTdlOQ==' from invoices where zatca_icv = 1),
            'first invoice starts from the initial PIH');
select t.ok(not exists (select 1 from invoices cur join invoices prev on prev.org_id = cur.org_id and prev.zatca_icv = cur.zatca_icv - 1
                         where cur.zatca_icv > 1 and cur.zatca_pih is distinct from prev.zatca_hash)
            and (select count(*) = 4 from invoices cur join invoices prev on prev.org_id = cur.org_id and prev.zatca_icv = cur.zatca_icv - 1),
            'each PIH is the hash of the previous invoice, whatever its branch');
select t.ok((select last_icv = 5 and last_hash = 'HASH-BR-INV-00003' from zatca_state), 'one chain state for the company');
-- the chain still blocks while any branch's last invoice waits for its hash
select t.br_invoice(:'ryd', 50) as wait1 \gset
select issue_invoice(:'wait1');
select t.br_invoice(:'jed', 60) as wait2 \gset
select t.fails(format('select issue_invoice(%L)', :'wait2'), 'previous invoice is still pending ZATCA');
select zatca_attach(:'wait1', 'HASH-W1', 'QR', '<Invoice/>');
select issue_invoice(:'wait2');
select zatca_attach(:'wait2', 'HASH-W2', 'QR', '<Invoice/>');
select t.ok((select number = 'INV-RYD-00003' and zatca_icv = 6 from invoices where id = :'wait1')
        and (select number = 'INV-00004' and zatca_icv = 7 and zatca_pih = 'HASH-W1' from invoices where id = :'wait2'),
            'next invoices continue both the branch numbers and the single chain');

-- credit note: the original invoice's branch and series
insert into invoices (invoice_kind, doc_type, ref_invoice_id, reason) values ('simplified', 'credit_note', :'i2', 'خصم لاحق') returning id as cn \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id) values (:'cn', 'خصم', 1, 20, (select id from tax_codes where code = 'VAT15'));
select issue_invoice(:'cn');
select zatca_attach(:'cn', 'HASH-CN', 'QR', '<Invoice/>');
select t.ok((select branch_id = :'ryd' and number = 'CN-RYD-00001' and zatca_icv = 8 from invoices where id = :'cn'),
            'credit note follows its invoice: RYD branch, CN-RYD series, same ICV chain');

-- vouchers: a receipt takes its invoice's branch; a free payment voucher the given branch
insert into payments (direction, purpose, account_id, amount, invoice_id)
values ('receipt', 'invoice', (select id from accounts where system_key = 'bank'), 100, :'i2') returning id as rv \gset
select post_payment(:'rv');
insert into payments (direction, purpose, account_id, amount, invoice_id)
values ('receipt', 'invoice', (select id from accounts where system_key = 'bank'), 115, :'i1') returning id as rv0 \gset
select post_payment(:'rv0');
insert into payments (direction, purpose, account_id, amount, counter_account_id, branch_id, memo)
values ('payment', 'other', (select id from accounts where system_key = 'cash'), 75, (select id from accounts where system_key = 'utilities'), :'ryd', 'كهرباء الفرع')
returning id as pv \gset
select post_payment(:'pv');
select t.ok((select branch_id = :'ryd' and number = 'RV-RYD-00001' from payments where id = :'rv')
        and (select branch_id = :'hq' and number = 'RV-00001' from payments where id = :'rv0')
        and (select number = 'PV-RYD-00001' from payments where id = :'pv'), 'receipt / payment vouchers numbered per branch');

-- vendor bill in RYD
insert into vendors (name_ar) values ('مورد الفروع') returning id as ven \gset
insert into bills (vendor_id, branch_id) values (:'ven', :'ryd') returning id as bil \gset
insert into bill_lines (bill_id, description, account_id, quantity, unit_price, tax_code_id)
values (:'bil', 'إيجار مكتب الفرع', (select id from accounts where system_key = 'rent'), 1, 1000, (select id from tax_codes where code = 'VAT15'));
select post_bill(:'bil');
select t.ok((select number = 'BIL-RYD-00001' from bills where id = :'bil'), 'vendor bill numbered BIL-RYD-00001');

-- quotations: QUO-RYD-…, a draft moved to JED takes the company series
select save_quotation(jsonb_build_object('title', 'عرض الفرع', 'prospect_name', 'جهة تجريبية', 'branch_id', :'ryd',
                      'lines', jsonb_build_array(jsonb_build_object('description', 'بند', 'quantity', 1, 'unit_price', 10)))) as quo \gset
select t.ok((select number = 'QUO-RYD-00001' and branch_id = :'ryd' from quotations where id = :'quo'), 'quotation numbered in the RYD series');
select save_quotation(jsonb_build_object('id', :'quo', 'title', 'عرض الفرع', 'prospect_name', 'جهة تجريبية', 'branch_id', :'jed',
                      'lines', jsonb_build_array(jsonb_build_object('description', 'بند', 'quantity', 1, 'unit_price', 10))));
select t.ok((select number = 'QUO-00001' and branch_id = :'jed' from quotations where id = :'quo'), 'draft moved to a branch without prefix → company series');
select save_quotation(jsonb_build_object('title', 'عرض المقر', 'prospect_name', 'جهة أخرى',
                      'lines', jsonb_build_array(jsonb_build_object('description', 'بند', 'quantity', 1, 'unit_price', 10)))) as quo2 \gset
select t.ok((select number = 'QUO-00002' and branch_id = :'hq' from quotations where id = :'quo2'), 'quotation without branch → default branch, company series');

-- a prefix moves to another branch: its series continues, never a duplicate
update branches set doc_prefix = 'RUH' where id = :'ryd';
insert into branches (code, name_ar, doc_prefix) values ('RYD2', 'فرع الرياض الثاني', 'RYD') returning id as ryd2 \gset
select t.br_issue(:'ryd2', 10) as i6 \gset
select t.br_issue(:'ryd', 10) as i7 \gset
select t.ok((select number = 'INV-RYD-00004' from invoices where id = :'i6') and (select number = 'INV-RUH-00001' from invoices where id = :'i7'),
            'a reused prefix continues its own series (INV-RYD-00004); the renamed branch starts INV-RUH');
select t.ok((select count(*) = count(distinct number) from invoices) and (select count(*) = count(distinct number) from payments where number is not null),
            'still no duplicates');
-- numbering rows live in doc_sequences under '<type>:<prefix>'
select t.ok((select prefix = 'INV-RYD-' and next_value = 5 from doc_sequences where doc_type = 'INV:RYD')
        and (select next_value = 5 from doc_sequences where doc_type = 'INV'), 'branch series stored as INV:RYD next to the company INV series');

-- ── 3. the branch flows into the ledger ─────────────────────────────────
select t.ok((select bool_and(l.branch_id = :'ryd') and bool_and(e.branch_id = :'ryd') and count(*) >= 3
               from invoices i join journal_entries e on e.id = i.journal_entry_id join journal_lines l on l.entry_id = e.id where i.id = :'i2'),
            'invoice entry and all its lines carry the RYD branch');
select t.ok((select bool_and(l.branch_id = :'jed') from invoices i join journal_lines l on l.entry_id = i.journal_entry_id where i.id = :'i3'), 'JED invoice → JED lines');
select t.ok((select bool_and(l.branch_id = :'ryd') from payments p join journal_lines l on l.entry_id = p.journal_entry_id where p.id in (:'rv', :'pv')), 'voucher lines carry the voucher branch');
select t.ok((select bool_and(l.branch_id = :'ryd') from bills b join journal_lines l on l.entry_id = b.journal_entry_id where b.id = :'bil'), 'bill lines carry the bill branch');
select t.ok((select bool_and(l.branch_id = :'ryd') from invoices i join journal_lines l on l.entry_id = i.journal_entry_id where i.id = :'cn'), 'credit note lines in RYD');
-- manual journal in a branch, posted and reversed: the reversal stays in that branch
select create_journal(local_today(), 'قيد يدوي لفرع جدة', jsonb_build_array(
         jsonb_build_object('account_id', (select id from accounts where system_key = 'rent'), 'debit', 40),
         jsonb_build_object('account_id', (select id from accounts where system_key = 'cash'), 'credit', 40)), true, 'manual', :'jed') as mj \gset
select reverse_journal(:'mj', local_today()) as mjr \gset
select t.ok((select bool_and(l.branch_id = :'jed') and bool_and(e.branch_id = :'jed') from journal_entries e join journal_lines l on l.entry_id = e.id where e.id in (:'mj', :'mjr')),
            'manual entry and its reversal both in JED');
select t.fails($$select create_journal(local_today(), 'x', '[]', false, 'manual', (select id from t.v where k = 'orgQ'))$$, 'branch not found');
-- the project's branch, then the user's default branch
insert into projects (name_ar, branch_id) values ('مشروع جدة', :'jed') returning id as prj \gset
select t.br_invoice(null, 10, :'prj') as bx1 \gset
select t.ok((select branch_id = :'jed' from invoices where id = :'bx1'), 'invoice of a JED project defaults to JED');
select set_my_default_branch(:'ryd');
select t.ok((select default_branch_id = :'ryd' from org_members where user_id = auth.uid() and org_id = (select id from t.v where k = 'orgP')), 'user default branch saved');
select t.br_invoice(null, 10) as bx2 \gset
select t.ok((select branch_id = :'ryd' from invoices where id = :'bx2'), 'no project → the user''s default branch');
select t.br_invoice(null, 10, :'prj') as bx3 \gset
select t.ok((select branch_id = :'jed' from invoices where id = :'bx3'), 'the project''s branch wins over the user''s');
select set_my_default_branch(null);
select t.br_invoice(null, 10) as bx4 \gset
select t.ok((select branch_id = :'hq' from invoices where id = :'bx4'), 'default cleared → company default branch');
select t.ok((select array_agg(branch_id::text) = array[(select id from t.v where k = 'jed')::text] from lookup_projects()), 'lookup_projects returns the project branch');

-- a gl_post line may name its own branch; the others take the entry's
reset role;
select gl_post((select id from t.v where k = 'orgP'), local_today(), 'توزيع بين الفروع', 'manual_test', null, jsonb_build_array(
         jsonb_build_object('account_key', 'rent', 'debit', 30, 'branch_id', (select id from t.v where k = 'jed')),
         jsonb_build_object('account_key', 'cash', 'credit', 30))) as gl \gset
select t.ok((select branch_id = (select id from t.v where k = 'hq') from journal_entries where id = :'gl')
        and (select array_agg(l.branch_id::text order by l.line_no) from journal_lines l where entry_id = :'gl')
            = array[(select id from t.v where k = 'jed')::text, (select id from t.v where k = 'hq')::text],
            'line-level branch kept; other lines take the entry''s (default) branch');
set role authenticated;
select t.act('00000000-0000-0000-0000-0000000005b1', (select id from t.v where k = 'orgP'));

-- trial balance per branch adds up to the company
create temp table tb_all as select * from trial_balance();
create temp table tb_br as select b.id as branch_id, x.* from branches b cross join lateral trial_balance(null, null, b.id) x;
select t.ok((select count(*) > 0 from tb_br where branch_id = :'ryd') and (select count(*) > 0 from tb_br where branch_id = :'jed'), 'per-branch trial balances are not empty');
select t.ok(not exists (select a.account_id from tb_all a
                          full join (select account_id, sum(debit) d, sum(credit) c, sum(closing) cl from tb_br group by account_id) s using (account_id)
                         where coalesce(a.debit, 0) <> coalesce(s.d, 0) or coalesce(a.credit, 0) <> coalesce(s.c, 0) or coalesce(a.closing, 0) <> coalesce(s.cl, 0)),
            'Σ branch trial balances = company trial balance, account by account');
select t.ok((select sum(debit) = sum(credit) from tb_br where branch_id = :'ryd'), 'RYD trial balance balances (single-branch entries)');
select t.ok((select -closing = 200 + 400 + 50 + 10 - 20 from tb_br where branch_id = :'ryd' and code = '4102'), 'RYD service revenue = its invoices − credit note');
select t.ok((select closing from tb_br where branch_id = :'ryd' and code = '1103') = (select sum(case when doc_type = 'credit_note' then -net_payable else net_payable end) - 100
              from invoices where branch_id = :'ryd' and status = 'issued'), 'RYD receivables = RYD invoices − credit note − RYD receipt');
select t.ok((select sum(debit) from account_ledger((select id from accounts where system_key = 'rent'))) = 1000 + 40 + 30
        and (select sum(debit) from account_ledger((select id from accounts where system_key = 'rent'), null, null, :'jed')) = 40 + 30
        and (select sum(debit) from account_ledger((select id from accounts where system_key = 'rent'), null, null, :'ryd')) = 1000,
            'account ledger filtered by branch');
select t.ok((select coalesce(sum(total), 0) from ar_aging()) = (select coalesce(sum(a.total), 0) from branches b cross join lateral ar_aging(local_today(), b.id) a)
        and (select sum(total) from ar_aging(local_today(), :'ryd')) > 0, 'receivables aging per branch adds up to the company');
select t.ok((select sum(total) from ap_aging(local_today(), :'ryd')) = (select net_payable from bills where id = :'bil')
        and not exists (select 1 from ap_aging(local_today(), :'jed')), 'payables aging per branch');

-- ── 4. document identity: branch first, company as fallback; taxpayer always the company ──
update organizations set phone = '0119999999', bank_name = 'بنك الشركة', iban = 'SA4420000001234567891234', invoice_footer = 'تذييل الشركة',
                         street = 'شارع الشركة', building_no = '7777', district = 'حي الشركة', city = 'الرياض', postal_code = '11111', logo_data = 'data:image/png;base64,T1JH'
 where id = (select id from t.v where k = 'orgP');
select document_identity(:'ryd') as ryd_id \gset
select document_identity(:'jed') as jed_id \gset
select t.ok((:'ryd_id'::jsonb ->> 'vat_number') = '311111111100003' and (:'ryd_id'::jsonb ->> 'cr_number') = '1010999999'
        and (:'ryd_id'::jsonb ->> 'legal_name') = 'شركة الفروع التجريبية'
        and (:'ryd_id'::jsonb -> 'seller_address' ->> 'building_no') = '7777', 'branch document: seller name, VAT, CR and national address stay the company''s');
select t.ok((:'ryd_id'::jsonb ->> 'logo_data') = 'data:image/png;base64,QUJD' and (:'ryd_id'::jsonb ->> 'iban') = 'SA0380000000608010167519'
        and (:'ryd_id'::jsonb ->> 'bank_name') = 'بنك الاختبار' and (:'ryd_id'::jsonb ->> 'footer') = 'فرع الرياض — شكراً لكم'
        and (:'ryd_id'::jsonb ->> 'phone') = '0110000000' and (:'ryd_id'::jsonb -> 'address' ->> 'building_no') = '1234'
        and (:'ryd_id'::jsonb ->> 'branch_name_ar') = 'فرع الرياض', 'RYD prints its own logo, bank, footer, phone and address');
select t.ok((:'jed_id'::jsonb ->> 'logo_data') = 'data:image/png;base64,T1JH' and (:'jed_id'::jsonb ->> 'iban') = 'SA4420000001234567891234'
        and (:'jed_id'::jsonb ->> 'footer') = 'تذييل الشركة' and (:'jed_id'::jsonb -> 'address' ->> 'building_no') = '7777'
        and (:'jed_id'::jsonb ->> 'letterhead') is null, 'JED (nothing set) falls back to the company identity');
select t.ok((document_identity() ->> 'branch_id') = :'hq', 'no branch → the default branch');
insert into org_letterhead (image_data) values ('data:image/png;base64,TEg=');
insert into branch_letterhead (branch_id, image_data) values (:'ryd', 'data:image/png;base64,QlI=');
select t.ok(document_identity(:'ryd') ->> 'letterhead' = 'branch' and document_identity(:'jed') ->> 'letterhead' = 'org', 'letterhead: branch override, else the company''s');

-- ── 5. permissions ──────────────────────────────────────────────────────
select add_member('sales@far.test', 'sales', 'مندوب الفروع');
select t.act('00000000-0000-0000-0000-0000000005b2', (select id from t.v where k = 'orgP'));
select t.ok((select count(*) = 4 from branches) and (select count(*) = 1 from branch_letterhead), 'a member without settings.manage reads branches (forms, printing)');
select t.fails($$insert into branches (code, name_ar) values ('S1', 'فرع المندوب')$$, 'row-level security');
update branches set name_ar = 'تعديل غير مسموح' where code = 'JED';
select t.ok((select name_ar = 'مكتب جدة' from branches where code = 'JED'), 'sales user cannot rename a branch');
select t.fails(format('select set_default_branch(%L)', :'jed'), 'permission denied: settings.manage');
select t.fails($$insert into branch_letterhead (branch_id, image_data) values ((select id from branches where code = 'JED'), 'data:image/png;base64,QQ==')$$, 'row-level security');
select set_my_default_branch(:'jed');
select t.br_invoice(null, 5) as bx5 \gset
select t.ok((select branch_id = :'jed' from invoices where id = :'bx5'), 'any member picks their own default branch');
-- the owner (settings.manage) changes the default
select t.act('00000000-0000-0000-0000-0000000005b1', (select id from t.v where k = 'orgP'));
select t.fails(format('update branches set is_default = true where id = %L', :'ryd'), 'permission denied');
select t.fails(format('update branches set active = false where id = %L', :'hq'), 'branch_default_active');
select t.fails(format('delete from branches where id = %L', :'hq'), 'default branch cannot be deleted');
select t.fails(format('delete from branches where id = %L', :'ryd'), 'foreign key');
select set_default_branch(:'ryd');
select t.ok((select array_agg(code order by code) = array['RYD'] from branches where is_default), 'RYD is now the only default branch');
select t.ok((document_identity() ->> 'branch_id') = :'ryd', 'documents without a branch now print as RYD');
select set_default_branch(:'hq');
-- an inactive branch takes no new documents
update branches set active = false where id = :'ryd2';
select t.fails(format('insert into invoices (invoice_kind, branch_id) values (''simplified'', %L)', :'ryd2'), 'branch is inactive');
select t.fails(format('select set_my_default_branch(%L)', :'ryd2'), 'branch not found or inactive');
select t.ok((select count(*) = 1 from audit_log where action = 'branch.default' and entity_id = :'ryd'), 'default change audited');

-- ── 6. tenant isolation ─────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000005b3', (select id from t.v where k = 'orgQ'));
select t.ok((select count(*) = 1 and bool_and(is_default) from branches), 'company Q sees only its own default branch');
select t.ok(not exists (select 1 from branch_letterhead), 'company Q sees no letterheads of P');
select t.fails(format('insert into invoices (invoice_kind, branch_id) values (''simplified'', %L)', :'ryd'), 'foreign key');
select t.fails(format('select set_default_branch(%L)', :'ryd'), 'branch not found');
select t.fails(format('select set_my_default_branch(%L)', :'ryd'), 'branch not found');
select t.ok(document_identity(:'ryd') ->> 'branch_id' is null and document_identity(:'ryd') ->> 'name_ar' = 'شركة أخرى للاختبار',
            'another company''s branch never shows in this company''s documents');
select t.ok(not exists (select 1 from trial_balance(null, null, :'ryd')), 'no ledger rows through another company''s branch');
select t.br_issue(null, 10) as bx6 \gset
select t.ok((select number = 'INV-00001' from invoices where id = :'bx6'), 'company Q numbers from its own series');
-- a non-member naming company P in the header gets nothing
select t.act('00000000-0000-0000-0000-0000000005b3', (select id from t.v where k = 'orgP'));
select t.ok(not exists (select 1 from branches) and document_identity(:'ryd') is null, 'forged header: no branches, no identity');
reset role;
select set_config('request.jwt.claim.sub', '', false);
\echo '  ✓ branches: default per company, per-branch series + shared series, one ZATCA chain, ledger per branch, identity fallback, permissions, tenants'
