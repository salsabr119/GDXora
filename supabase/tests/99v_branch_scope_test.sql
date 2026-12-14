-- Branch-restricted users (0043): reads confined to the allowed branches on every branch-bearing table and
-- in every aggregate / RPC, writes refused outside them; owner / branches.all / unrestricted see everything;
-- inter-branch settlement through «جاري الفروع» (each branch balances, the account nets to zero); payroll
-- tagged by employee branch with unchanged totals; single-branch companies unchanged; tenants; performance
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000009d1', 'bsc-owner@bsc.test',  '{"full_name":"مالك النطاق"}'),
  ('00000000-0000-0000-0000-0000000009d2', 'bsc-a@bsc.test',      '{"full_name":"محاسب الفرع أ"}'),
  ('00000000-0000-0000-0000-0000000009d3', 'bsc-b@bsc.test',      '{"full_name":"محاسب الفرع ب"}'),
  ('00000000-0000-0000-0000-0000000009d4', 'bsc-admin@bsc.test',  '{"full_name":"مدير النظام"}'),
  ('00000000-0000-0000-0000-0000000009d5', 'bsc-other@bsc.test',  '{"full_name":"مالك شركة أخرى"}'),
  ('00000000-0000-0000-0000-0000000009d6', 'bsc-single@bsc.test', '{"full_name":"مالك فرع واحد"}');

create or replace function t.bsc_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-0000000009' || p)::uuid, (select id from t.v where k = 'bsc_org'))
$$;
-- an issued simplified invoice of one line (net + 15% VAT) in a branch
create or replace function t.bsc_sale(p_branch uuid, p_customer uuid, p_net numeric, p_due date default null, p_project uuid default null)
returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into invoices (invoice_kind, branch_id, customer_id, project_id, due_date) values ('simplified', p_branch, p_customer, p_project, p_due)
  returning id into v;
  insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
  values (v, 'خدمة', 1, p_net, (select id from tax_codes where code = 'VAT15'));
  perform issue_invoice(v);
  perform zatca_attach(v, 'HASH-BSC-' || v, 'QR', '<Invoice/>');
  return v;
end $$;
-- a posted vendor bill of one line (net + 15% VAT) in a branch
create or replace function t.bsc_purchase(p_branch uuid, p_vendor uuid, p_net numeric) returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into bills (vendor_id, branch_id, vendor_ref) values (p_vendor, p_branch, 'BSC-' || p_net) returning id into v;
  insert into bill_lines (bill_id, description, account_id, quantity, unit_price, tax_code_id)
  values (v, 'مواد', (select id from accounts where system_key = 'cost_materials'), 1, p_net, (select id from tax_codes where code = 'VAT15'));
  perform post_bill(v);
  return v;
end $$;
-- a posted voucher settling an invoice / bill from a branch
create or replace function t.bsc_settle(p_branch uuid, p_amount numeric, p_invoice uuid default null, p_bill uuid default null) returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into payments (direction, purpose, account_id, amount, invoice_id, bill_id, branch_id)
  values (case when p_invoice is not null then 'receipt' else 'payment' end, case when p_invoice is not null then 'invoice' else 'bill' end,
          (select id from accounts where system_key = 'bank'), p_amount, p_invoice, p_bill, p_branch)
  returning id into v;
  perform post_payment(v);
  return v;
end $$;
-- the journal lines of a document, one per line: «BRANCH Dr|Cr account amount [↔COUNTER]»
create or replace function t.bsc_lines(p_entry uuid, p_sep text default ' | ') returns text language sql security definer set search_path = public as $$
  select string_agg(format('%s %s %s %s%s', b.code, case when l.debit > 0 then 'Dr' else 'Cr' end, coalesce(a.system_key, a.code),
                           greatest(l.debit, l.credit), coalesce(' ↔' || c.code, '')), p_sep order by l.line_no)
    from journal_lines l join accounts a on a.id = l.account_id join branches b on b.id = l.branch_id
    left join branches c on c.id = l.counter_branch_id
   where l.entry_id = p_entry
$$;
-- every branch of the company balances on its own (posted ledger)
create or replace function t.bsc_balanced(p_org uuid) returns boolean language sql security definer set search_path = public as $$
  select not exists (select 1 from journal_lines l join journal_entries e on e.id = l.entry_id
                      where e.org_id = p_org and e.status in ('posted', 'reversed')
                      group by l.branch_id having sum(l.debit) <> sum(l.credit))
$$;
-- the inter-branch account, company-wide
create or replace function t.bsc_inter_net(p_org uuid) returns numeric language sql security definer set search_path = public as $$
  select coalesce(sum(l.debit - l.credit), 0) from journal_lines l join accounts a on a.id = l.account_id and a.system_key = 'inter_branch'
    join journal_entries e on e.id = l.entry_id where e.org_id = p_org and e.status in ('posted', 'reversed')
$$;
-- average milliseconds of a query run p_n times as the current user
create or replace function t.bsc_ms(p_sql text, p_n int default 3) returns numeric language plpgsql as $$
declare t0 timestamptz := clock_timestamp(); i int; x bigint;
begin
  for i in 1..p_n loop execute 'select count(*) from (' || p_sql || ') q' into x; end loop;
  return round(extract(epoch from clock_timestamp() - t0) * 1000 / p_n, 2);
end $$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. a company with three branches and members ────────────────────────
select t.act('00000000-0000-0000-0000-0000000009d1', null);
insert into t.v select 'bsc_org', create_organization('شركة النطاق التجريبية', 'Scope Demo Co', '309990000094303');
select t.bsc_as('d1');
select id as org from organizations where id = (select id from t.v where k = 'bsc_org') \gset
select t.ok((select code = '1109' and type = 'asset' and name_ar = 'جاري الفروع' and not is_group from accounts where system_key = 'inter_branch'),
            'a new company has the inter-branch account 1109 «جاري الفروع» (balance sheet)');
select add_member('bsc-a@bsc.test', 'viewer', 'محاسب الفرع أ');
select add_member('bsc-b@bsc.test', 'viewer', 'محاسب الفرع ب');
select add_member('bsc-admin@bsc.test', 'admin', 'مدير النظام');
-- a branch accountant: every permission except branches.all (and user / company administration)
insert into roles (org_id, key, name_ar, name_en) values (:'org', 'custom_bsc', 'محاسب فرع', 'Branch accountant');
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'custom_bsc', key from permissions where key not in ('branches.all', 'users.manage', 'settings.manage');
update org_members set role_key = 'custom_bsc' where user_id in ('00000000-0000-0000-0000-0000000009d2', '00000000-0000-0000-0000-0000000009d3');
select t.ok(exists (select 1 from role_permissions where role_key = 'admin' and perm_key = 'branches.all'), 'administrators hold branches.all');

select id as hq from branches where is_default \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('BSA', 'فرع النطاق أ', 'Scope branch A', 'BSA') returning id as ba \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('BSB', 'فرع النطاق ب', 'Scope branch B', 'BSB') returning id as bb \gset
insert into t.v (k, id) values ('bsc_hq', :'hq'), ('bsc_ba', :'ba'), ('bsc_bb', :'bb');

-- ── 2. allowed branches per member ──────────────────────────────────────
select t.ok((select bool_and(branch_ids is null) from org_members where org_id = :'org'), 'members start unrestricted');
update org_members set default_branch_id = :'hq' where user_id = '00000000-0000-0000-0000-0000000009d2';
select set_member_branches('00000000-0000-0000-0000-0000000009d2', array[:'ba']::uuid[]);
select t.ok((select branch_ids = array[:'ba']::uuid[] and default_branch_id = :'ba' from org_members where user_id = '00000000-0000-0000-0000-0000000009d2' and org_id = :'org'),
            'restricted to A; the default branch (HQ) moved into the allowed set');
select set_member_branches('00000000-0000-0000-0000-0000000009d3', array[:'bb']::uuid[]);
select set_member_branches('00000000-0000-0000-0000-0000000009d4', array[:'ba']::uuid[]);
select t.fails(format('select set_member_branches(%L, array[%L]::uuid[])', '00000000-0000-0000-0000-0000000009d1', :'ba'), 'owner always has access');
select t.fails(format('select set_member_branches(%L, array[%L]::uuid[])', '00000000-0000-0000-0000-0000000009d2', '00000000-0000-0000-0000-0000000009df'), 'branch not found');
select t.fails(format('update org_members set branch_ids = null where user_id = %L', '00000000-0000-0000-0000-0000000009d2'), 'permission denied');
select t.fails(format('update org_members set default_branch_id = %L where user_id = %L', :'bb', '00000000-0000-0000-0000-0000000009d2'),
               'default branch must be one of the allowed');
select t.ok(branch_scope() is null and branch_allowed(:'bb') and branch_allowed(null), 'the owner is unrestricted');

select t.bsc_as('d2');
select t.ok(branch_scope() = array[:'ba']::uuid[] and branch_allowed(:'ba') and not branch_allowed(:'bb') and not branch_allowed(:'hq')
            and not branch_allowed(null), 'restricted to A: A allowed, B / HQ / no branch (= the default HQ) not');
select t.fails(format('select set_my_default_branch(%L)', :'hq'), 'default branch must be one of the allowed');
select set_my_default_branch(:'ba');
select t.fails(format('select set_member_branches(%L, null)', '00000000-0000-0000-0000-0000000009d3'), 'permission denied: users.manage');
select t.bsc_as('d4');
select t.ok(branch_scope() is null, 'an administrator (branches.all) is unrestricted even with a branch list');

-- ── 3. documents in every branch (owner) ────────────────────────────────
select t.bsc_as('d1');
select local_today() as today \gset
insert into customers (name_ar) values ('عميل النطاق أ') returning id as ca \gset
insert into customers (name_ar) values ('عميل النطاق ب') returning id as cb \gset
insert into customers (name_ar) values ('عميل النطاق الرئيسي') returning id as ch \gset
insert into vendors (name_ar) values ('مورد النطاق') returning id as ven \gset
insert into projects (name_ar, branch_id, customer_id, contract_value, status) values ('مشروع النطاق أ', :'ba', :'ca', 100000, 'active') returning id as pa \gset
insert into projects (name_ar, branch_id, customer_id, contract_value, status) values ('مشروع النطاق ب', :'bb', :'cb', 200000, 'active') returning id as pb \gset
insert into projects (name_ar, customer_id, contract_value, status) values ('مشروع بلا فرع', :'ch', 50000, 'active') returning id as ph \gset
select t.ok((select branch_id is null from projects where id = :'ph'), 'an unrestricted user may leave a project without a branch (= the default branch)');
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price) values
  (:'pa', '1', 'بند أ', 'م3', 10, 100), (:'pb', '1', 'بند ب', 'م3', 20, 100), (:'ph', '1', 'بند رئيسي', 'م3', 5, 100);
insert into project_budget_lines (project_id, category, amount) values (:'pa', 'materials', 1000), (:'pb', 'materials', 2000), (:'ph', 'labour', 500);

select t.bsc_sale(:'ba', :'ca', 1000, :'today'::date - 40) as ia1 \gset
select t.bsc_sale(:'ba', :'ca', 500, null, :'pa') as ia2 \gset
select t.bsc_sale(:'bb', :'cb', 2000, :'today'::date - 40) as ib1 \gset
select t.bsc_sale(:'bb', :'cb', 3000, null, :'pb') as ib2 \gset
select t.bsc_sale(:'hq', :'ch', 4000, :'today'::date - 40) as ih1 \gset
select t.bsc_purchase(:'ba', :'ven', 800) as bla \gset
select t.bsc_purchase(:'bb', :'ven', 1200) as blb \gset
select save_quotation(jsonb_build_object('title', 'عرض أ', 'prospect_name', 'جهة أ', 'branch_id', :'ba',
                                         'lines', jsonb_build_array(jsonb_build_object('description', 'بند', 'quantity', 1, 'unit_price', 100)))) as qa \gset
select save_quotation(jsonb_build_object('title', 'عرض ب', 'prospect_name', 'جهة ب', 'branch_id', :'bb',
                                         'lines', jsonb_build_array(jsonb_build_object('description', 'بند', 'quantity', 1, 'unit_price', 200)))) as qb \gset

select (save_employees(jsonb_build_array(jsonb_build_object('first_name_ar', 'موظف', 'last_name_ar', 'أول أ', 'nationality', 'SA', 'hire_date', '2024-01-01',
          'basic_salary', 10000, 'housing_allowance', 2500, 'branch_id', :'ba'))))[1] as ea1 \gset
select (save_employees(jsonb_build_array(jsonb_build_object('first_name_ar', 'موظف', 'last_name_ar', 'ثان أ', 'nationality', 'EG', 'hire_date', '2024-01-01',
          'basic_salary', 4000, 'housing_allowance', 1000, 'branch_id', :'ba'))))[1] as ea2 \gset
select (save_employees(jsonb_build_array(jsonb_build_object('first_name_ar', 'موظف', 'last_name_ar', 'ب', 'nationality', 'SA', 'hire_date', '2024-01-01',
          'basic_salary', 6000, 'housing_allowance', 1500, 'branch_id', :'bb'))))[1] as eb1 \gset
select (save_employees('[{"first_name_ar": "موظف", "last_name_ar": "بلا فرع", "nationality": "IN", "hire_date": "2024-01-01", "basic_salary": 3000.33}]'))[1] as eh1 \gset
insert into leave_requests (employee_id, leave_type, start_date, end_date) values (:'ea1', 'annual', :'today', :'today'), (:'eb1', 'annual', :'today', :'today');

-- ── 4. inter-branch settlement ──────────────────────────────────────────
-- (a) receipt in A for the whole invoice of B
select t.bsc_settle(:'ba', 2300, :'ib1') as rv1 \gset
select journal_entry_id as rv1_je from payments where id = :'rv1' \gset
select t.ok(t.bsc_lines(:'rv1_je') = 'BSA Dr bank 2300.00 | BSA Cr inter_branch 2300.00 ↔BSB | BSB Dr inter_branch 2300.00 ↔BSA | BSB Cr ar 2300.00',
            'receipt in A for an invoice of B: A Dr cash / Cr inter (B); B Dr inter (A) / Cr receivable');
select t.bsc_lines(:'rv1_je', E'\n      ') as rv1_lines \gset
\echo '  · receipt in A (BSA) for an invoice of B (BSB):'
\echo '      ' :rv1_lines
select t.ok((select amount_paid = 2300 from invoices where id = :'ib1'), 'the invoice of B is settled');
-- (b) partial settlements of several invoices of different branches: each gets its own pair
select t.bsc_settle(:'hq', 200, :'ia2') as rv2 \gset
select t.bsc_settle(:'hq', 1000, :'ib2') as rv3 \gset
select t.bsc_settle(:'ba', 100, :'ia1') as rv4 \gset
select t.ok(t.bsc_lines((select journal_entry_id from payments where id = :'rv2'))
              = 'HQ Dr bank 200.00 | HQ Cr inter_branch 200.00 ↔BSA | BSA Dr inter_branch 200.00 ↔HQ | BSA Cr ar 200.00'
        and t.bsc_lines((select journal_entry_id from payments where id = :'rv3'))
              = 'HQ Dr bank 1000.00 | HQ Cr inter_branch 1000.00 ↔BSB | BSB Dr inter_branch 1000.00 ↔HQ | BSB Cr ar 1000.00',
            'partial receipts in HQ for invoices of A and of B: one pair each');
select t.ok(t.bsc_lines((select journal_entry_id from payments where id = :'rv4')) = 'BSA Dr bank 100.00 | BSA Cr ar 100.00',
            'same branch: no inter-branch lines (as before)');
-- (c) vendor payments: from B for a bill of A, and from A for its own bill
select t.bsc_settle(:'bb', 500, null, :'bla') as pv1 \gset
select t.bsc_settle(:'ba', 100, null, :'bla') as pv2 \gset
select journal_entry_id as pv1_je from payments where id = :'pv1' \gset
select t.ok(t.bsc_lines(:'pv1_je') = 'BSB Cr bank 500.00 | BSB Dr inter_branch 500.00 ↔BSA | BSA Cr inter_branch 500.00 ↔BSB | BSA Dr ap 500.00',
            'payment in B for a bill of A: B Dr inter (A) / Cr cash; A Dr payable / Cr inter (B)');
select t.bsc_lines(:'pv1_je', E'\n      ') as pv1_lines \gset
\echo '  · vendor payment in B (BSB) for a bill of A (BSA):'
\echo '      ' :pv1_lines
select t.ok((select amount_paid = 600 from bills where id = :'bla'), 'the bill of A is settled by both vouchers');
select t.ok(t.bsc_balanced(:'org'), 'every branch balances on its own');
select t.ok(t.bsc_inter_net(:'org') = 0, 'company-wide the inter-branch account nets to zero');
select t.ok((select bool_and(balanced) and count(*) = 3 from branch_balance_check()), 'branch_balance_check: HQ, A and B all balance');
select t.ok((select sum(balance) = 0 and count(*) = 6 from inter_branch_balances())
        and not exists (select 1 from inter_branch_balances() x join inter_branch_balances() y
                         on y.branch_id = x.counter_branch_id and y.counter_branch_id = x.branch_id where x.balance + y.balance <> 0)
        and (select balance = -2800 from inter_branch_balances() where branch_id = :'ba' and counter_branch_id = :'bb')
        and (select balance = 1000 from inter_branch_balances() where branch_id = :'bb' and counter_branch_id = :'hq'),
            'the branch × branch matrix mirrors itself and nets to zero (A owes B 2,800; HQ owes B 1,000)');

-- ── 5. payroll by employee branch ───────────────────────────────────────
select generate_payroll('2026-03') as run \gset
select approve_payroll(:'run');
select post_payroll(:'run') as run_je \gset
select t.ok((select count(*) = 0 from payroll_line_allocations a join employees e on e.id = a.employee_id
              where a.run_id = :'run' and a.branch_id <> coalesce(e.branch_id, :'hq')),
            'the snapshot keeps each employee branch (no branch → the default branch)');
select t.ok(not exists (
  with emp as (select coalesce(e.branch_id, :'hq'::uuid) br, sum(l.gross - l.other_deductions) cost, sum(l.gosi_employer) gosi, sum(l.net) net,
                      sum(l.gosi_employee + l.gosi_employer) gosi_pay
                 from payroll_lines l join employees e on e.id = l.employee_id where l.run_id = :'run' group by 1),
  led as (select l.branch_id br,
                 sum(l.debit) filter (where a.system_key in ('salaries_expense', 'cost_labour')) cost,
                 sum(l.debit) filter (where a.system_key = 'gosi_expense') gosi,
                 sum(l.credit) filter (where a.system_key = 'salaries_payable') net,
                 sum(l.credit) filter (where a.system_key = 'gosi_payable') gosi_pay
            from journal_lines l join accounts a on a.id = l.account_id where l.entry_id = :'run_je' group by 1)
  select * from emp except select * from led), 'per branch: salary cost, GOSI, net payable and GOSI payable follow the employees');
select t.ok((select sum(l.credit) filter (where a.system_key = 'salaries_payable') = (select total_net from payroll_runs where id = :'run')
                and sum(l.credit) filter (where a.system_key = 'gosi_payable') = (select total_gosi_employee + total_gosi_employer from payroll_runs where id = :'run')
                and sum(l.debit) filter (where a.system_key in ('salaries_expense', 'cost_labour')) = (select sum(gross - other_deductions) from payroll_lines where run_id = :'run')
                and sum(l.debit) filter (where a.system_key = 'gosi_expense') = (select total_gosi_employer from payroll_runs where id = :'run')
                and sum(l.debit) = sum(l.credit) and count(distinct l.branch_id) = 3
               from journal_lines l join accounts a on a.id = l.account_id where l.entry_id = :'run_je'),
            'the run totals are unchanged, spread over the three branches');
select t.ok(t.bsc_balanced(:'org'), 'every branch still balances after payroll');
select t.bsc_lines(:'run_je', E'\n      ') as run_lines \gset
\echo '  · payroll journal by employee branch:'
\echo '      ' :run_lines
-- re-distribution keeps each line in its branch
select t.ok(set_employee_allocations(:'ea1', jsonb_build_array(jsonb_build_object('project_id', :'pa', 'pct', 100, 'valid_from', '2026-03-01'))) = 1,
            'employee A1 moves to project A');
select redistribute_payroll_run(:'run') as adj \gset
select t.ok((select bool_and(l.branch_id = :'ba') and sum(l.debit) = sum(l.credit) and count(*) >= 2 from journal_lines l where l.entry_id = :'adj'),
            're-distribution: the adjusting lines stay in A and net to zero there');
select t.ok(t.bsc_balanced(:'org') and (select count(*) = 0 from payroll_line_allocations a join payroll_allocation_snapshots s on s.id = a.snapshot_id
                                          join employees e on e.id = a.employee_id
                                         where s.run_id = :'run' and s.is_current and a.branch_id <> coalesce(e.branch_id, :'hq')),
            'the new snapshot keeps the branches; every branch balances');

-- expected figures for A, computed by the unrestricted owner
insert into t.v (k, txt) values
  ('bsc_tb_a',   (select sum(l.debit)::text from journal_lines l join journal_entries e on e.id = l.entry_id
                   where l.branch_id = :'ba' and e.status in ('posted','reversed'))),
  ('bsc_cash_a', (select sum(l.debit - l.credit)::text from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
                   where l.branch_id = :'ba' and a.is_cash and e.status in ('posted','reversed'))),
  ('bsc_ar_a',   (select sum(net_payable - amount_paid)::text from invoices where branch_id = :'ba' and status = 'issued')),
  ('bsc_ap_a',   (select sum(net_payable - amount_paid)::text from bills where branch_id = :'ba' and status = 'posted')),
  ('bsc_arl_a',  (select count(*)::text from journal_lines l join accounts a on a.id = l.account_id where a.system_key = 'ar' and l.branch_id = :'ba')),
  ('bsc_pay_a',  (select sum(l.net)::text from payroll_lines l where l.run_id = :'run' and l.employee_id in (:'ea1', :'ea2')));
select t.ok((select count(*) = 5 from invoices) and (select count(*) = 3 from projects) and (select count(*) = 4 from employees)
            and (select count(*) = 3 from branch_balance_check()), 'the owner sees every branch');
select number as ib2_no from invoices where id = :'ib2' \gset
select number as ia2_no from invoices where id = :'ia2' \gset
select t.ok(exists (select 1 from global_search(:'ib2_no') where kind = 'invoice'), 'owner: search finds the invoice of B');
select t.ok((select count = 2 from attention_items() where kind = 'ar_overdue'), 'owner: two overdue invoices (A and HQ)');

-- ── 6. the restricted user (A) reads only A ─────────────────────────────
select t.bsc_as('d2');
select t.ok((select array_agg(distinct branch_id) = array[:'ba']::uuid[] and count(*) = 2 from invoices), 'invoices: only A');
select t.ok((select count(*) = 2 from invoice_lines) and not exists (select 1 from invoice_lines where invoice_id not in (:'ia1', :'ia2')), 'invoice lines: only of A invoices');
select t.ok((select count(*) = 1 from quotations where id = :'qa') and (select count(*) = 1 from quotations)
            and not exists (select 1 from quotation_lines where quotation_id <> :'qa'), 'quotations and their lines: only A');
select t.ok((select array_agg(id order by id) from payments) = (select array_agg(x order by x) from unnest(array[:'rv1', :'rv4', :'pv2']::uuid[]) x),
            'vouchers: only those of A (the B voucher for an A bill stays in B)');
select t.ok((select count(*) = 1 from bills where id = :'bla') and (select count(*) = 1 from bills)
            and not exists (select 1 from bill_lines where bill_id <> :'bla'), 'bills and their lines: only A');
select t.ok(not exists (select 1 from journal_lines where branch_id <> :'ba') and exists (select 1 from journal_lines), 'ledger lines: only A');
select t.ok(exists (select 1 from journal_entries where id = :'pv1_je')
            and (select count(*) = 2 from journal_lines where entry_id = :'pv1_je'),
            'an inter-branch entry of B is visible to A with only its A lines');
select t.ok(not exists (select 1 from journal_entries e where not exists (select 1 from journal_lines l where l.entry_id = e.id) and e.status <> 'draft'),
            'no posted entry without a line of A');
select t.ok((select array_agg(id) from projects) = array[:'pa']::uuid[]
            and not exists (select 1 from project_boq_items where project_id <> :'pa')
            and not exists (select 1 from project_budget_lines where project_id <> :'pa'), 'projects, BOQ and budget: only A (no branch = HQ: hidden)');
select t.ok((select array_agg(id order by id) from employees) = (select array_agg(x order by x) from unnest(array[:'ea1', :'ea2']::uuid[]) x)
            and not exists (select 1 from employee_pay where employee_id not in (:'ea1', :'ea2'))
            and not exists (select 1 from leave_requests where employee_id not in (:'ea1', :'ea2'))
            and not exists (select 1 from payroll_lines where employee_id not in (:'ea1', :'ea2'))
            and not exists (select 1 from payroll_line_allocations where branch_id <> :'ba')
            and not exists (select 1 from employee_project_allocations where employee_id not in (:'ea1', :'ea2')),
            'employees, pay, leave, payroll lines and allocations: only A');
-- aggregates and reports
select t.ok((select sum(debit) from trial_balance()) = (select txt::numeric from t.v where k = 'bsc_tb_a')
            and (select sum(closing) = 0 from trial_balance()), 'trial balance «all branches» = A only, and A balances');
select t.ok(not exists (select 1 from trial_balance(null, null, :'bb')) and not exists (select 1 from trial_balance(null, null, :'hq'))
            and (select sum(debit) from trial_balance(null, null, :'ba')) = (select txt::numeric from t.v where k = 'bsc_tb_a'),
            'trial balance for another branch: nothing; for A: A');
select t.ok((select count(*) from account_ledger((select id from accounts where system_key = 'ar')))::text = (select txt from t.v where k = 'bsc_arl_a')
            and not exists (select 1 from account_ledger((select id from accounts where system_key = 'ar'), null, null, :'bb')), 'account ledger: A lines only');
select t.ok((select array_agg(customer_id) from ar_aging()) = array[:'ca']::uuid[]
            and (select sum(total) from ar_aging()) = (select txt::numeric from t.v where k = 'bsc_ar_a')
            and not exists (select 1 from ar_aging(local_today(), :'bb')), 'receivables aging: A only (another branch: nothing)');
select t.ok((select sum(total) from ap_aging()) = (select txt::numeric from t.v where k = 'bsc_ap_a')
            and not exists (select 1 from ap_aging(local_today(), :'bb')), 'payables aging: A only');
select t.ok((dashboard_finance() -> 'ar' ->> 'total')::numeric = (select txt::numeric from t.v where k = 'bsc_ar_a')
            and (dashboard_finance() -> 'ap' ->> 'total')::numeric = (select txt::numeric from t.v where k = 'bsc_ap_a')
            and (dashboard_finance() ->> 'cash')::numeric = (select txt::numeric from t.v where k = 'bsc_cash_a')
            and (dashboard_finance() -> 'payroll' ->> 'amount')::numeric = (select txt::numeric from t.v where k = 'bsc_pay_a')
            and (select array_agg(x ->> 'customer_id') from jsonb_array_elements(dashboard_finance() -> 'top_overdue') x) = array[:'ca'],
            'finance dashboard: cash, AR, AP, payroll and overdue customers of A only');
select t.ok((select array_agg(x ->> 'project_id') from jsonb_array_elements(dashboard_projects() -> 'projects') x) = array[:'pa'],
            'projects dashboard: project A only');
select t.ok((dashboard_hr() ->> 'headcount')::int = 2
            and (select (x ->> 'net')::numeric from jsonb_array_elements(dashboard_hr() -> 'payroll') x where x ->> 'period' = '2026-03')
                = (select txt::numeric from t.v where k = 'bsc_pay_a'), 'HR dashboard: A employees, leave and payroll only');
select t.ok((select count = 1 and amount = 1050 from attention_items() where kind = 'ar_overdue')
            and not exists (select 1 from attention_items() where kind = 'payroll_unallocated'), 'attention: one overdue invoice of A (1,050), no company-wide payroll item');
select t.ok(not exists (select 1 from global_search(:'ib2_no')) and exists (select 1 from global_search(:'ia2_no') where kind = 'invoice')
            and not exists (select 1 from global_search('مشروع النطاق ب')) and not exists (select 1 from global_search('بلا فرع'))
            and exists (select 1 from global_search('مشروع النطاق أ')), 'global search: A documents, projects and employees only');
select t.ok((select array_agg(project_id) from projects_health_summary()) = array[:'pa']::uuid[], 'project health summary: A only');
select t.ok((select array_agg(id) from lookup_projects()) = array[:'pa']::uuid[]
            and (select count(*) = 2 from lookup_employees()), 'pickers: A projects and employees only');
select t.ok((select bool_and(branch_id = :'ba') and count(*) = 2 from inter_branch_balances()), 'inter-branch balances: the rows of A only');
select t.ok((select count(*) = 1 and bool_and(branch_id = :'ba' and balanced) from branch_balance_check()), 'branch check: A balances');
select t.bsc_as('d3');
select t.ok((select array_agg(distinct branch_id) = array[:'bb']::uuid[] from invoices)
            and (select bool_and(branch_id = :'bb') and count(*) = 2 from inter_branch_balances())
            and (select sum(closing) = 0 from trial_balance()), 'the B user sees B only, and B balances');

-- ── 7. the restricted user (A) cannot write outside A ───────────────────
select t.bsc_as('d1');
insert into invoices (invoice_kind, branch_id, customer_id) values ('simplified', :'bb', :'cb') returning id as ib_draft \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id) values (:'ib_draft', 'خدمة', 1, 10, (select id from tax_codes where code = 'VAT15'));
insert into bills (vendor_id, branch_id) values (:'ven', :'bb') returning id as bb_draft \gset
insert into bill_lines (bill_id, description, account_id, quantity, unit_price) values (:'bb_draft', 'مواد', (select id from accounts where system_key = 'cost_materials'), 1, 10);
select t.bsc_as('d2');
select t.fails(format($$insert into invoices (invoice_kind, branch_id, customer_id) values ('simplified', %L, %L)$$, :'bb', :'cb'), 'branch access denied');
insert into invoices (invoice_kind, customer_id) values ('simplified', :'ca') returning id as ia_draft \gset
select t.ok((select branch_id = :'ba' from invoices where id = :'ia_draft'), 'a new invoice without a branch lands in A (the user default)');
select t.fails(format('update invoices set branch_id = %L where id = %L', :'bb', :'ia_draft'), 'branch access denied');
select t.fails(format('select issue_invoice(%L)', :'ib_draft'), 'branch access denied');
select t.fails(format('select post_bill(%L)', :'bb_draft'), 'branch access denied');
select t.fails(format($$insert into invoice_lines (invoice_id, description, quantity, unit_price) values (%L, 'x', 1, 1)$$, :'ib_draft'), 'branch access denied');
update invoices set notes = 'x' where id = :'ib_draft';
delete from invoices where id = :'ib_draft';
select t.fails(format($$select save_quotation(jsonb_build_object('title', 'عرض', 'prospect_name', 'جهة', 'branch_id', %L,
                         'lines', jsonb_build_array(jsonb_build_object('description', 'بند', 'quantity', 1, 'unit_price', 1))))$$, :'bb'), 'branch access denied');
select t.fails(format($$select save_quotation(jsonb_build_object('id', %L, 'title', 'عرض ب', 'prospect_name', 'جهة ب',
                         'lines', jsonb_build_array(jsonb_build_object('description', 'بند', 'quantity', 1, 'unit_price', 1))))$$, :'qb'), 'branch access denied');
select t.fails(format($$insert into projects (name_ar, branch_id) values ('مشروع ممنوع', %L)$$, :'bb'), 'branch access denied');
insert into projects (name_ar) values ('مشروع جديد أ') returning id as pa2 \gset
select t.ok((select branch_id = :'ba' from projects where id = :'pa2'), 'a restricted user''s new project without a branch gets A');
select t.fails(format($$insert into project_boq_items (project_id, description) values (%L, 'بند')$$, :'pb'), 'branch access denied');
select t.fails(format($$select save_employees(jsonb_build_array(jsonb_build_object('first_name_ar', 'م', 'last_name_ar', 'ب', 'hire_date', '2024-01-01', 'branch_id', %L)))$$, :'bb'),
               'branch access denied');
insert into payments (direction, purpose, account_id, amount, invoice_id, branch_id)
values ('receipt', 'invoice', (select id from accounts where system_key = 'bank'), 10, :'ib2', :'ba') returning id as rv_x \gset
select t.fails(format('select post_payment(%L)', :'rv_x'), 'branch access denied');
select t.fails(format($$select create_journal(current_date, 'قيد', jsonb_build_array(
                 jsonb_build_object('account_id', (select id from accounts where system_key = 'bank'), 'debit', 5, 'branch_id', %L),
                 jsonb_build_object('account_id', (select id from accounts where system_key = 'rent'), 'credit', 5)), true)$$, :'bb'), 'branch access denied');
select t.fails(format($$select create_journal(current_date, 'قيد', jsonb_build_array(
                 jsonb_build_object('account_id', (select id from accounts where system_key = 'bank'), 'debit', 5),
                 jsonb_build_object('account_id', (select id from accounts where system_key = 'rent'), 'credit', 5)), true, 'manual', %L)$$, :'bb'), 'branch access denied');
-- inside A everything works
select t.bsc_settle(:'ba', 75, :'ia2') as rv_ok \gset
select t.ok((select t.bsc_lines(journal_entry_id) = 'BSA Dr bank 75.00 | BSA Cr ar 75.00' from payments where id = :'rv_ok'), 'a receipt in A for an A invoice posts');
select generate_payroll('2026-04') as run2 \gset
select approve_payroll(:'run2');
select t.fails(format('select post_payroll(%L)', :'run2'), 'branch access denied');
select t.bsc_as('d1');
select t.ok((select count(*) = 1 from invoices where id = :'ib_draft' and notes is null), 'the hidden B draft was neither changed nor deleted');

-- ── 8. unrestricted: owner, branches.all, administrators ────────────────
select t.ok((select count(*) from invoices) = 7, 'the owner sees every invoice');
select t.bsc_as('d4');
select t.ok((select count(*) from invoices) = 7 and (select count(*) = 3 from branch_balance_check()), 'an administrator (branches.all) sees every branch');
select t.bsc_as('d1');
insert into role_permissions (org_id, role_key, perm_key) values (:'org', 'custom_bsc', 'branches.all');
select t.bsc_as('d2');
select t.ok(branch_scope() is null and (select count(*) from invoices) = 7, 'granting branches.all to the role lifts the restriction');
select t.bsc_as('d1');
delete from role_permissions where role_key = 'custom_bsc' and perm_key = 'branches.all';
select set_member_branches('00000000-0000-0000-0000-0000000009d3', null);
select t.bsc_as('d3');
select t.ok(branch_scope() is null and (select count(*) from invoices) = 7, 'an empty list = every branch again');
select t.bsc_as('d1');
select t.fails(format('delete from branches where id = %L', :'ba'), 'limited to this branch only');
reset role;
select t.ok(not exists (select 1 from organizations o where exists (select 1 from accounts a where a.org_id = o.id)
                         and not exists (select 1 from accounts a where a.org_id = o.id and a.system_key = 'inter_branch')),
            'every company with a chart has the inter-branch account');
select t.ok(not exists (select 1 from org_members m where m.branch_ids is not null
                         and m.user_id not in ('00000000-0000-0000-0000-0000000009d2', '00000000-0000-0000-0000-0000000009d4')),
            'every other member of every company stays unrestricted');
set role authenticated;

-- ── 9. a single-branch company works exactly as before ──────────────────
select t.act('00000000-0000-0000-0000-0000000009d6', null);
insert into t.v select 'bsc_single', create_organization('شركة الفرع الواحد', 'Single Branch Co');
select t.act('00000000-0000-0000-0000-0000000009d6', (select id from t.v where k = 'bsc_single'));
insert into customers (name_ar) values ('عميل الفرع الواحد') returning id as cs \gset
select t.bsc_sale(null, :'cs', 100, null) as is1 \gset
select t.bsc_settle(null, 50, :'is1') as rs1 \gset
select t.ok((select t.bsc_lines(journal_entry_id) = 'HQ Dr bank 50.00 | HQ Cr ar 50.00' from payments where id = :'rs1'), 'single branch: a receipt is two lines, as before');
select save_employees('[{"first_name_ar": "موظف", "last_name_ar": "وحيد", "nationality": "SA", "hire_date": "2024-01-01", "basic_salary": 5000}]');
select generate_payroll('2026-03') as srun \gset
select approve_payroll(:'srun');
select post_payroll(:'srun') as srun_je \gset
select t.ok((select count(distinct branch_id) = 1 and bool_and(counter_branch_id is null) from journal_lines where entry_id = :'srun_je')
            and (select string_agg(a.system_key, ',' order by l.line_no) from journal_lines l join accounts a on a.id = l.account_id where l.entry_id = :'srun_je')
                = 'salaries_expense,gosi_expense,gosi_payable,salaries_payable',
            'single branch: the payroll journal has the same lines as before, on the one branch');
select t.ok(not exists (select 1 from inter_branch_balances()) and (select count(*) = 1 and bool_and(balanced) from branch_balance_check())
            and branch_scope() is null, 'single branch: no inter-branch balances, the branch balances, the owner is unrestricted');

-- ── 10. tenant isolation ────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000009d5', null);
insert into t.v select 'bsc_other', create_organization('شركة أخرى للنطاق', 'Other Scope Co');
select t.act('00000000-0000-0000-0000-0000000009d5', (select id from t.v where k = 'bsc_other'));
select t.ok(not exists (select 1 from invoices) and not exists (select 1 from inter_branch_balances()) and not exists (select 1 from branch_balance_check())
            and not exists (select 1 from journal_lines), 'another company sees none of it');
select t.fails(format('select set_member_branches(%L, array[%L]::uuid[])', '00000000-0000-0000-0000-0000000009d2', :'ba'), 'member not found');
select t.fails(format('select set_member_branches(%L, array[%L]::uuid[])', '00000000-0000-0000-0000-0000000009d1', :'ba'), 'member not found');
-- a branch that is some member's only allowed branch cannot be deleted; once widened it can
insert into branches (code, name_ar) values ('BSX', 'فرع مؤقت') returning id as bx \gset
select add_member('bsc-single@bsc.test', 'viewer', 'عضو مقيد');
select set_member_branches('00000000-0000-0000-0000-0000000009d6', array[:'bx', (select id from branches where is_default)]::uuid[]);
update org_members set default_branch_id = :'bx' where user_id = '00000000-0000-0000-0000-0000000009d6';
delete from branches where id = :'bx';
select t.ok((select branch_ids = array[(select id from branches where is_default)] and default_branch_id is null from org_members
              where user_id = '00000000-0000-0000-0000-0000000009d6' and org_id = (select id from t.v where k = 'bsc_other')),
            'a deleted branch leaves the allowed list (and the default branch)');
insert into branches (code, name_ar) values ('BSY', 'فرع مؤقت آخر') returning id as by \gset
select set_member_branches('00000000-0000-0000-0000-0000000009d6', array[:'by']::uuid[]);
select t.fails(format('delete from branches where id = %L', :'by'), 'limited to this branch only');
select t.act('00000000-0000-0000-0000-0000000009d5', (select id from t.v where k = 'bsc_org'));
select t.ok(current_org_id() is null and not exists (select 1 from invoices) and not exists (select 1 from inter_branch_balances()),
            'forged company header → nothing');
select t.act('00000000-0000-0000-0000-0000000009d2', (select id from t.v where k = 'bsc_other'));
select t.ok(not exists (select 1 from invoices) and not exists (select 1 from branch_balance_check()), 'the restricted user has nothing in a company they do not belong to');

-- ── 11. performance: 2,000 more invoices, the restricted list stays fast ─
select t.bsc_as('d1');
select clock_timestamp() as ins0 \gset
insert into invoices (invoice_kind, branch_id, customer_id)
select 'simplified', case when g % 2 = 0 then :'ba'::uuid else :'bb'::uuid end, :'ca' from generate_series(1, 2000) g;
select round(extract(epoch from clock_timestamp() - :'ins0'::timestamptz) * 1000) as ins_ms \gset
reset role;
analyze invoices;
analyze journal_lines;
set role authenticated;
select t.bsc_ms('select id, number, branch_id, total from invoices order by created_at desc limit 50') as own_ms \gset
select t.bsc_ms('select id from invoices') as own_all_ms \gset
select t.bsc_as('d2');
select t.ok((select count(*) = 1000 + 3 from invoices), 'restricted: A sees its 1,000 + 3 invoices');
select t.bsc_ms('select id, number, branch_id, total from invoices order by created_at desc limit 50') as res_ms \gset
select t.bsc_ms('select id from invoices') as res_all_ms \gset
select t.bsc_ms('select * from trial_balance()') as res_tb_ms \gset
\echo '  · 2,000 draft invoices inserted in' :ins_ms 'ms'
\echo '  · 2,000+ invoices — latest 50: owner' :own_ms 'ms, restricted' :res_ms 'ms; whole list: owner' :own_all_ms 'ms, restricted' :res_all_ms 'ms; restricted trial balance' :res_tb_ms 'ms'
-- the branch filter runs before the (pre-existing, per-row) permission check, so a restricted list is never slower than the owner's
select t.ok(:res_ms <= :own_ms * 1.25 + 20 and :res_all_ms <= :own_all_ms * 1.25 + 20 and :res_tb_ms < 2000, 'restricted list queries are no slower than the unrestricted ones');
reset role;
\echo '  ✓ branch scope: restricted reads (tables, ledger, reports, dashboards, attention, search, pickers), writes refused outside the scope, owner / branches.all / admins unrestricted, inter-branch settlement (receipts, partial multi-invoice, vendor payments) balanced per branch and netting to zero, payroll by employee branch (+ redistribution), single-branch unchanged, tenants, performance'
