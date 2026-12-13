-- Referral commissions (عمولات الوسطاء): every trigger type accrues, split between two parties, validity window,
-- credit-note reversal, idempotency, ledger (balanced, project + branch), approval, payout by voucher and by bill,
-- cancellation, attention items, permissions, tenant isolation
\set QUIET on
set client_min_messages = warning;
insert into auth.users (id, email, raw_user_meta_data, invited_at) values
  ('00000000-0000-0000-0000-0000000008c1', 'com-owner@c.test', '{"full_name":"مالك العمولات"}', now()),
  ('00000000-0000-0000-0000-0000000008c2', 'com-fm@c.test',    '{"full_name":"المدير المالي"}', null),
  ('00000000-0000-0000-0000-0000000008c3', 'com-pm@c.test',    '{"full_name":"مدير المشروع"}', null);

create or replace function t.com_as(p_user text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-0000000008' || p_user)::uuid, (select id from t.v where k = 'com_org'))
$$;
-- a simplified invoice (or credit note) on a project, one line at 15% VAT, issued and hashed
create or replace function t.com_inv(p_project uuid, p_customer uuid, p_net numeric, p_date date, p_ref uuid default null)
returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into invoices (invoice_kind, doc_type, customer_id, project_id, issue_date, ref_invoice_id, reason)
  values ('simplified', case when p_ref is null then 'invoice' else 'credit_note' end, p_customer, p_project, p_date, p_ref,
          case when p_ref is not null then 'تخفيض قيمة أعمال' end) returning id into v;
  insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
  values (v, 'أعمال المشروع', 1, p_net, (select id from tax_codes where code = 'VAT15'));
  perform issue_invoice(v);
  perform zatca_attach(v, 'HASH-COM-' || v, 'QR', '<Invoice/>');
  return v;
end $$;
create or replace function t.com_receipt(p_purpose text, p_amount numeric, p_invoice uuid, p_customer uuid, p_project uuid, p_date date)
returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into payments (direction, purpose, account_id, amount, invoice_id, customer_id, project_id, payment_date)
  values ('receipt', p_purpose, (select id from accounts where system_key = 'bank'), p_amount, p_invoice, p_customer, p_project, p_date)
  returning id into v;
  perform post_payment(v);
  return v;
end $$;
-- entries of an agreement: count and total (cancelled excluded unless asked)
create or replace function t.com_n(p_agreement uuid) returns int language sql as $$
  select count(*)::int from commission_entries where agreement_id = p_agreement and status <> 'cancelled'
$$;
create or replace function t.com_sum(p_agreement uuid) returns numeric language sql as $$
  select coalesce(sum(amount), 0) from commission_entries where agreement_id = p_agreement and status <> 'cancelled'
$$;
-- the balance of a system account (debit − credit) in the current company
create or replace function t.com_bal(p_key text) returns numeric language sql as $$
  select coalesce(sum(l.debit - l.credit), 0) from journal_lines l join accounts a on a.id = l.account_id
   where a.org_id = current_org_id() and a.system_key = p_key
$$;
create or replace function t.com_attn(p_kind text) returns jsonb language sql as $$
  select to_jsonb(a) from attention_items() a where a.kind = p_kind
$$;
create or replace function t.com_stmt(p_payee uuid) returns jsonb language sql as $$
  select to_jsonb(s) from commission_statement() s where s.payee_id = p_payee
$$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── setup: a company, its people, customers, agents ─────────────────────
select t.act('00000000-0000-0000-0000-0000000008c1', null);
insert into t.v select 'com_org', create_organization('شركة العمولات التجريبية', 'Commissions Demo Co', '312345678900003');
select t.com_as('c1');
select add_member('com-fm@c.test', 'finance_manager', 'المدير المالي');
select add_member('com-pm@c.test', 'project_manager', 'مدير المشروع');

select t.ok((select count(*) = 2 from accounts where system_key in ('commission_expense', 'commission_payable')),
            'new company: commission expense and payable accounts');
reset role;
select t.ok(not exists (select 1 from organizations o where exists (select 1 from accounts where org_id = o.id)
                          and (select count(*) from accounts where org_id = o.id and system_key in ('commission_expense','commission_payable')) <> 2),
            'every company with a chart (earlier tests too) has both commission accounts');
select t.ok(exists (select 1 from role_permissions rp join t.v on v.k = 'com_org' and v.id = rp.org_id
                     where rp.role_key = 'finance_manager' and rp.perm_key = 'commissions.approve')
        and not exists (select 1 from role_permissions rp join t.v on v.k = 'com_org' and v.id = rp.org_id
                     where rp.role_key = 'project_manager' and rp.perm_key like 'commissions.%'),
            'default roles: finance manager holds commissions.*, project manager none');
set role authenticated;

insert into branches (code, name_ar) values ('COMB', 'فرع العمولات') returning id as comb \gset
insert into customers (name_ar) values ('عميل العمولات الأول') returning id as c1 \gset
insert into customers (name_ar) values ('عميل العمولات الثاني') returning id as c2 \gset
insert into customers (name_ar) values ('عميل العمولات الثالث') returning id as c3 \gset
insert into customers (name_ar) values ('عميل العمولات الرابع') returning id as c4 \gset
select create_commission_agent('{"name_ar": "مكتب الوسيط الأول للتجربة", "phone": "0500000001"}') as ag1 \gset
select create_commission_agent('{"name_ar": "شركة الشريك الثاني للتجربة"}') as ag2 \gset
select create_commission_agent('{"name_ar": "وسيط ثالث للتجربة", "vat_number": "300000000800083"}') as ag3 \gset
select t.ok((select bool_and(is_broker) from vendors where id in (:'ag1', :'ag2', :'ag3')), 'agents are vendors flagged «وسيط»');

-- validation (problems surface as errors)
select t.fails(format($$select save_commission_agreement('{"title": "x", "agent_id": "%s", "trigger_type": "per_invoice", "rate": 5, "valid_from": "2026-01-01"}')$$, :'ag1'),
               'choose the customer or the projects');
select t.fails(format($$select save_commission_agreement('{"title": "x", "agent_id": "%s", "customer_id": "%s", "trigger_type": "milestones", "rate": 5,
                       "valid_from": "2026-01-01", "milestones": [{"label": "ترسية", "pct": 40, "on": "award"}]}')$$, :'ag1', :'c1'),
               'add up to 100');
select t.fails(format($$select save_commission_agreement('{"title": "x", "agent_id": "%s", "second_party_id": "%s", "customer_id": "%s", "trigger_type": "on_award",
                       "rate": 5, "valid_from": "2026-01-01"}')$$, :'ag1', :'ag1', :'c1'), 'differ from the agent');

-- ── 1. per invoice, split 2.5 % + 2.5 %, catch-up on activation ────────
insert into projects (name_ar, customer_id, contract_value, branch_id, start_date) values ('مشروع العمولة الأول', :'c1', 1000000, :'comb', local_today() - 30)
returning id as p1 \gset
select t.com_inv(:'p1', :'c1', 100000, local_today() - 5) as inv1 \gset
select save_commission_agreement(jsonb_build_object('title', 'وساطة مشاريع العميل الأول', 'agent_id', :'ag1', 'second_party_id', :'ag2',
         'second_party_share', 50, 'customer_id', :'c1', 'trigger_type', 'per_invoice', 'rate', 5,
         'valid_from', local_today() - 10, 'payment_days', 30)) as a1 \gset
select t.ok((select number like 'COM-%' and basis = 'invoiced' and status = 'draft' from commission_agreements where id = :'a1'),
            'agreement saved as a draft, numbered, basis follows the trigger');
select t.ok(t.com_n(:'a1') = 0, 'a draft agreement accrues nothing');
select t.ok((set_commission_agreement_status(:'a1', 'active') ->> 'accrued')::int = 2, 'activation catches up on the invoice already issued (2 parties)');
select t.ok((select count(*) = 2 and sum(amount) = 5000 and bool_and(amount = 2500 and rate = 2.5 and base_amount = 100000
                     and source_type = 'invoice' and source_id = :'inv1' and status = 'accrued' and due_date = entry_date + 30)
               from commission_entries where agreement_id = :'a1'), 'invoice 100,000 × 5 % split 50/50 → 2,500 + 2,500, due after 30 days');
select t.com_inv(:'p1', :'c1', 200000, local_today() - 2) as inv2 \gset
select t.ok(t.com_n(:'a1') = 4 and t.com_sum(:'a1') = 15000, 'issuing the next invoice accrues automatically');
-- idempotent: replaying the hooks and the catch-up changes nothing
reset role;
select _commission_backfill(a) from commission_agreements a where id = :'a1';
select _commission_invoice_for(a, :'inv2') from commission_agreements a where id = :'a1';
insert into outbox (org_id, event_type, entity, entity_id) select id, 'invoice.issued', 'invoice', :'inv2' from t.v where k = 'com_org';
set role authenticated;
select t.ok(t.com_n(:'a1') = 4 and t.com_sum(:'a1') = 15000, 'idempotent: back-fill and a replayed event add nothing');
-- credit note on invoice 2 (a quarter) reverses proportionally
select t.com_inv(:'p1', :'c1', 50000, local_today() - 1, :'inv2') as cn1 \gset
select t.ok((select count(*) = 2 and bool_and(amount = -1250 and source_type = 'credit_note' and reverses_id is not null)
               from commission_entries where source_id = :'cn1'), 'credit note of 50,000 on 200,000 → −1,250 for each party');
select t.ok(t.com_sum(:'a1') = 12500, 'agreement total after the credit note: 12,500');
-- the ledger: every commission journal balanced, on the project and its branch, agent on the payable line
select t.ok((select bool_and(e.status = 'posted' and e.branch_id = :'comb'
                     and (select sum(debit) = sum(credit) from journal_lines where entry_id = e.id))
               from journal_entries e where e.source_type = 'commission'), 'commission journals are posted, balanced and in the project''s branch');
select t.ok(not exists (select 1 from journal_lines l join journal_entries e on e.id = l.entry_id
                         where e.source_type = 'commission' and (l.project_id is distinct from :'p1' or l.branch_id is distinct from :'comb')),
            'every commission line carries the project and the branch');
select t.ok((select bool_and(l.party_type = 'vendor' and l.party_id = c.payee_id) from journal_lines l
               join accounts a on a.id = l.account_id and a.system_key = 'commission_payable'
               join commission_entries c on c.journal_entry_id = l.entry_id), 'the payable line names the agent');
select t.ok(t.com_bal('commission_expense') = 12500 and t.com_bal('commission_payable') = -12500, 'expense 12,500 against commissions payable');
select t.ok((select revenue = 250000 and cost = 12500 from project_summary(:'p1')), 'the commission is a cost of the project');

-- ── 2. on award, validity window, expiry alert ──────────────────────────
select save_commission_agreement(jsonb_build_object('title', 'ترسية مشاريع العميل الثاني', 'agent_id', :'ag3', 'customer_id', :'c2',
         'trigger_type', 'on_award', 'rate', 2, 'valid_from', local_today(), 'valid_to', local_today() + 20)) as a2 \gset
select set_commission_agreement_status(:'a2', 'active');
insert into projects (name_ar, customer_id, contract_value, start_date) values ('مشروع قبل الاتفاقية', :'c2', 300000, local_today() - 30) returning id as p2 \gset
select t.ok(t.com_n(:'a2') = 0, 'a project awarded before valid_from accrues nothing');
update projects set contract_value = 350000 where id = :'p2';
select t.ok(t.com_n(:'a2') = 0, 'nor after its contract value changes');
insert into projects (name_ar, customer_id, contract_value, start_date) values ('مشروع الترسية', :'c2', 400000, local_today()) returning id as p3 \gset
select t.ok((select count(*) = 1 and sum(amount) = 8000 and min(source_type) = 'award' from commission_entries where agreement_id = :'a2'),
            'project awarded inside the window: 400,000 × 2 % = 8,000 at once');
update projects set status = 'on_hold' where id = :'p3';
select t.ok(t.com_n(:'a2') = 1, 'later project edits do not accrue again');
select t.ok((select a ->> 'severity' = 'info' and (a ->> 'count')::int = 1 and a ->> 'link' like '/finance/commissions%' from t.com_attn('commission_agreements_expiring') a),
            'agreement ending within 30 days → attention item');

-- ── 3. per collection (VAT-free share of each receipt) ─────────────────
insert into projects (name_ar, customer_id, contract_value) values ('مشروع التحصيل', :'c3', 900000) returning id as p4 \gset
select save_commission_agreement(jsonb_build_object('title', 'نسبة من التحصيل', 'agent_id', :'ag3', 'project_ids', jsonb_build_array(:'p4'),
         'trigger_type', 'per_collection', 'rate', 3, 'valid_from', local_today() - 60)) as a3 \gset
select set_commission_agreement_status(:'a3', 'active');
select t.com_inv(:'p4', :'c3', 100000, local_today()) as inv4 \gset
select t.ok(t.com_n(:'a3') = 0, 'per-collection: issuing the invoice accrues nothing');
select t.com_receipt('invoice', 57500, :'inv4', null, null, local_today()) as r4 \gset
select t.ok((select count(*) = 1 and sum(base_amount) = 50000 and sum(amount) = 1500 and min(source_type) = 'collection'
               from commission_entries where agreement_id = :'a3'), 'receipt 57,500 incl. VAT → base 50,000 × 3 % = 1,500');
select t.ok(t.com_n(:'a1') = 6, 'other customers'' documents do not touch the first agreement');

-- ── 4. on advance (once per project) ────────────────────────────────────
insert into projects (name_ar, customer_id, contract_value) values ('مشروع الدفعة المقدمة', :'c4', 500000) returning id as p5 \gset
select save_commission_agreement(jsonb_build_object('title', 'عند الدفعة المقدمة', 'agent_id', :'ag3', 'customer_id', :'c4',
         'trigger_type', 'on_advance', 'rate', 2, 'valid_from', local_today() - 60)) as a4 \gset
select set_commission_agreement_status(:'a4', 'active');
select t.ok(t.com_n(:'a4') = 0, 'no advance yet → nothing');
select t.com_receipt('customer_advance', 115000, null, :'c4', :'p5', local_today()) as adv1 \gset
select t.ok((select count(*) = 1 and sum(amount) = 10000 and min(source_type) = 'advance' from commission_entries where agreement_id = :'a4'),
            'advance received → 500,000 × 2 % = 10,000');
select t.com_receipt('customer_advance', 20000, null, :'c4', :'p5', local_today());
select t.ok(t.com_n(:'a4') = 1, 'a second advance does not accrue again');

-- ── 5. milestones: 50 % at award, 50 % at completion ───────────────────
insert into projects (name_ar, customer_id, contract_value, start_date) values ('مشروع الدفعات', :'c4', 300000, local_today() - 3) returning id as p6 \gset
select save_commission_agreement(jsonb_build_object('title', 'نصف عند الترسية ونصف عند الإنجاز', 'agent_id', :'ag3', 'project_ids', jsonb_build_array(:'p6'),
         'trigger_type', 'milestones', 'rate', 4, 'valid_from', local_today() - 10,
         'milestones', jsonb_build_array(jsonb_build_object('label', 'الترسية', 'pct', 50, 'on', 'award'),
                                         jsonb_build_object('label', 'الاستلام', 'pct', 50, 'on', 'completion')))) as a5 \gset
select set_commission_agreement_status(:'a5', 'active');
select t.ok((select count(*) = 1 and sum(amount) = 6000 and min(label) = 'الترسية' from commission_entries where agreement_id = :'a5'),
            'milestone at award (project already awarded): 150,000 × 4 % = 6,000');
select t.fails(format($$select record_commission_milestone('%s', '%s', 2)$$, :'a5', :'p6'), 'not recorded by hand');
update projects set status = 'completed' where id = :'p6';
select t.ok(t.com_n(:'a5') = 2 and t.com_sum(:'a5') = 12000, 'project completed → the second milestone accrues');
select t.ok(t.com_n(:'a4') = 1, 'the advance agreement does not cover the milestone project''s own events twice');

-- ── 6. termination: later documents no longer accrue ───────────────────
select set_commission_agreement_status(:'a1', 'terminated', local_today() - 1);
select t.com_inv(:'p1', :'c1', 80000, local_today());
select t.ok(t.com_n(:'a1') = 6 and t.com_sum(:'a1') = 12500, 'an invoice dated after the termination accrues nothing');
select t.fails(format($$select set_commission_agreement_status('%s', 'active')$$, :'a1'), 'only a draft');

-- ── 7. approval ─────────────────────────────────────────────────────────
select t.com_as('c3');
select t.fails(format($$select approve_commission_entries(array(select id from commission_entries where payee_id = '%s'))$$, :'ag1'), 'permission denied');
select t.fails($$select commission_lookups()$$, 'permission denied');
select t.ok(not exists (select 1 from commission_entries) and not exists (select 1 from commission_agreements_list()),
            'project manager without commissions.view sees no commissions');
select t.com_as('c2');
select t.fails(format($$insert into commission_entries (agreement_id, party_role, payee_id, source_type, source_id, entry_date, base_amount, rate, amount)
                       values ('%s', 'agent', '%s', 'award', gen_random_uuid(), current_date, 1, 1, 1)$$, :'a1', :'ag1'), 'permission denied');
select t.ok(approve_commission_entries(array(select id from commission_entries where payee_id = :'ag1')) = 3, 'finance manager approves the agent''s 3 entries');
select t.fails(format($$select approve_commission_entries(array(select id from commission_entries where payee_id = '%s'))$$, :'ag1'), 'only accrued');
select t.ok((select (s ->> 'accrued')::numeric = 0 and (s ->> 'approved')::numeric = 6250 and (s ->> 'paid')::numeric = 0 and (s ->> 'balance')::numeric = 6250 from t.com_stmt(:'ag1') s), 'statement: 6,250 approved, still owed');
select t.ok((select a ->> 'severity' = 'info' and (a ->> 'count')::int = 3 and (a ->> 'amount')::numeric = 6250 from t.com_attn('commissions_unpaid') a), 'approved but unpaid → attention item');

-- ── 8. payout through a payment voucher ────────────────────────────────
select t.fails(format($$select commission_payout_voucher(array(select id from commission_entries where payee_id in ('%s', '%s')), (select id from accounts where system_key = 'bank'))$$, :'ag1', :'ag2'),
               'only approved');
select commission_payout_voucher(array(select id from commission_entries where payee_id = :'ag1'), (select id from accounts where system_key = 'bank'),
                                 local_today(), 'bank_transfer', 'TRF-COM-1') as pv1 \gset
select t.ok((select status = 'draft' and amount = 6250 and vendor_id = :'ag1' and purpose = 'other' from payments where id = :'pv1'),
            'a draft payment voucher for the net 6,250 (credit-note reversal netted)');
select t.ok((select (s ->> 'balance')::numeric = 6250 and (s ->> 'in_payout')::numeric = 6250 from t.com_stmt(:'ag1') s), 'until it is posted the commission is still owed');
select t.fails(format($$select commission_payout_voucher(array(select id from commission_entries where payee_id = '%s'), (select id from accounts where system_key = 'bank'))$$, :'ag1'),
               'not on another payout');
select post_payment(:'pv1');
select t.ok((select bool_and(status = 'paid' and paid_at is not null) from commission_entries where payee_id = :'ag1'), 'posting the voucher marks the entries paid');
select t.ok((select (s ->> 'accrued')::numeric = 0 and (s ->> 'approved')::numeric = 0 and (s ->> 'paid')::numeric = 6250 and (s ->> 'balance')::numeric = 0 from t.com_stmt(:'ag1') s), 'statement: paid, balance 0');
select t.ok(t.com_bal('commission_payable') = -(12500 + 8000 + 1500 + 10000 + 12000) + 6250, 'the voucher clears its part of commissions payable');
-- the second party: a voucher whose amount was edited no longer matches → refused when posted
select approve_commission_entries(array(select id from commission_entries where payee_id = :'ag2'));
select commission_payout_voucher(array(select id from commission_entries where payee_id = :'ag2'), (select id from accounts where system_key = 'bank')) as pv2 \gset
reset role;
update payments set amount = 6000 where id = :'pv2';
set role authenticated;
select t.fails(format($$select post_payment('%s')$$, :'pv2'), 'differs from the linked commissions');
reset role;
update payments set amount = 6250 where id = :'pv2';
set role authenticated;
select post_payment(:'pv2');
select t.ok((select (s ->> 'paid')::numeric = 6250 and (s ->> 'balance')::numeric = 0 from t.com_stmt(:'ag2') s), 'second party paid its own share');

-- ── 9. payout through the agent's bill (with VAT) ──────────────────────
select approve_commission_entries(array(select id from commission_entries where agreement_id = :'a2'));
select commission_payout_bill(array(select id from commission_entries where agreement_id = :'a2'), 'AG3-INV-1', local_today(),
                              (select id from tax_codes where code = 'VAT15')) as b1 \gset
select t.ok((select status = 'draft' and vendor_id = :'ag3' and total = 9200 and project_id = :'p3' from bills where id = :'b1'),
            'a draft bill from the agent: 8,000 + VAT 1,200');
select post_bill(:'b1');
select t.ok((select status = 'paid' from commission_entries where agreement_id = :'a2'), 'posting the bill settles the commission (now owed in payables)');
select t.ok(t.com_bal('commission_payable') = -(1500 + 10000 + 12000), 'commissions payable = the unpaid commissions');
select t.ok(t.com_attn('commissions_unpaid') is null, 'nothing approved left unpaid → no attention item');

-- ── 10. cancellation ────────────────────────────────────────────────────
select t.fails(format($$select cancel_commission_entry((select id from commission_entries where agreement_id = '%s'), '')$$, :'a4'), 'reason is required');
select cancel_commission_entry((select id from commission_entries where agreement_id = :'a4'), 'احتُسبت بالخطأ');
select t.ok((select status = 'cancelled' and cancel_journal_id is not null from commission_entries where agreement_id = :'a4'), 'cancelled with a reversing journal');
select t.ok(t.com_bal('commission_expense') = 12500 + 8000 + 1500 + 12000, 'the cancelled commission left the expense');
reset role;
select _commission_backfill(a) from commission_agreements a where id = :'a4';
set role authenticated;
select t.ok((select count(*) from commission_entries where agreement_id = :'a4') = 1, 'a cancelled source never accrues again');
select t.fails(format($$select cancel_commission_entry((select id from commission_entries where agreement_id = '%s'), 'x')$$, :'a2'), 'only an unpaid');
select t.ok((select sum(debit) = sum(credit) from journal_lines l join journal_entries e on e.id = l.entry_id
              where e.org_id = (select id from t.v where k = 'com_org')), 'the whole ledger stays balanced');

-- ── 11. reading ─────────────────────────────────────────────────────────
select t.ok((select count(*) = 5 from commission_agreements_list()), 'agreements list');
select t.ok((select state = 'terminated' and accrued = 12500 and paid = 12500 and balance = 0 from commission_agreements_list() where id = :'a1'),
            'agreement totals: accrued, paid, balance');
select t.ok((select count(*) = 6 from commission_entries_list(:'p1')), 'per-project list');
select t.ok(jsonb_array_length(commission_lookups() -> 'agents') >= 3, 'lookups for the screens');

-- ── 12. tenant isolation ────────────────────────────────────────────────
select id as e3 from commission_entries where agreement_id = :'a3' \gset
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgB'));
select t.ok(not exists (select 1 from commission_entries) and not exists (select 1 from commission_agreements)
            and not exists (select 1 from commission_agreements_list()) and not exists (select 1 from commission_statement())
            and t.com_attn('commissions_unpaid') is null, 'another company sees none of these commissions');
select t.fails(format($$select approve_commission_entries(array['%s'::uuid])$$, :'e3'), 'only accrued');
select t.fails(format($$select set_commission_agreement_status('%s', 'terminated')$$, :'a3'), 'not found');
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'com_org'));
select t.ok(not exists (select 1 from commission_entries_list()) and not exists (select 1 from commission_statement()), 'forged company header → nothing');
reset role;
select t.ok(not has_function_privilege('authenticated', '_commission_backfill(commission_agreements)', 'execute')
            and not has_function_privilege('anon', 'approve_commission_entries(uuid[])', 'execute'),
            'internal functions are not callable by users');
\echo '  ✓ commissions: per invoice / collection / award / advance / milestones, split, validity, credit notes, idempotent, ledger (project + branch), approval, payout by voucher and bill, cancel, attention, permissions, tenants'
