-- Fixed assets (0047): categories and accounts, the schedule (straight line exact over a whole life with the
-- residual and the rounding in the last month, declining balance, proration rules), opening import
-- (all-or-nothing), an asset from a manual journal, capitalisation from a vendor bill, monthly runs
-- (idempotent, forward only, closed period refused, catch-up, reversal of the latest only), transfer between
-- branches with history, write-off, sale with a loss through a sales invoice and with a gain for cash
-- (balanced journals), the movement report against the trial balance, Qawaem PP&E lines, attention items,
-- change of estimate, a branch-restricted user, tenants and permissions
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-000000000da1', 'fa-owner@fa.test',   '{"full_name":"مالك الأصول"}'),
  ('00000000-0000-0000-0000-000000000da2', 'fa-acc@fa.test',     '{"full_name":"محاسب الأصول"}'),
  ('00000000-0000-0000-0000-000000000da3', 'fa-viewer@fa.test',  '{"full_name":"اطلاع الأصول"}'),
  ('00000000-0000-0000-0000-000000000da4', 'fa-branch@fa.test',  '{"full_name":"أصول الفرع"}'),
  ('00000000-0000-0000-0000-000000000da5', 'fa-other@fa.test',   '{"full_name":"مالك شركة أخرى"}'),
  ('00000000-0000-0000-0000-000000000da6', 'fa-sales@fa.test',   '{"full_name":"مبيعات"}');

create or replace function t.fa_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-000000000da' || p)::uuid, (select id from t.v where k = 'fa_org'))
$$;
create or replace function t.fa_acc(p_key text) returns uuid language sql stable security definer set search_path = public as $$
  select id from accounts where system_key = p_key and org_id = (select id from t.v where k = 'fa_org')
$$;
-- ledger balance (debit − credit) of an account up to a date
create or replace function t.fa_bal(p_key text, p_to date default '9999-12-31') returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(sum(l.debit - l.credit), 0) from journal_lines l join journal_entries e on e.id = l.entry_id
   where l.account_id = t.fa_acc(p_key) and e.status in ('posted', 'reversed') and e.entry_date <= p_to
$$;
-- the lines of an entry as "Dr|Cr key amount" (sorted)
create or replace function t.fa_lines(p_entry uuid) returns text[] language sql stable security definer set search_path = public as $$
  select array_agg(case when l.debit > 0 then 'Dr ' else 'Cr ' end || coalesce(a.system_key, a.code) || ' ' || (l.debit + l.credit)::text
                   order by case when l.debit > 0 then 0 else 1 end, coalesce(a.system_key, a.code), l.debit + l.credit)
    from journal_lines l join accounts a on a.id = l.account_id where l.entry_id = p_entry
$$;
create or replace function t.fa_balanced(p_entry uuid) returns boolean language sql stable security definer set search_path = public as $$
  select sum(debit) = sum(credit) and sum(debit) > 0 from journal_lines where entry_id = p_entry
$$;
create or replace function t.fa_asset(p_code text) returns uuid language sql stable security definer set search_path = public as $$
  select id from fixed_assets where code = p_code and org_id = (select id from t.v where k = 'fa_org')
$$;
create or replace function t.fa_run_amount(p_period date, p_code text) returns numeric language sql stable security definer set search_path = public as $$
  select l.amount from asset_depreciation_lines l join asset_depreciation_runs r on r.id = l.run_id
   where r.status = 'posted' and r.period = p_period and l.asset_id = t.fa_asset(p_code)
$$;
create or replace function t.fa_journals() returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from journal_entries where org_id = (select id from t.v where k = 'fa_org')
$$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. company, members, branches, categories and accounts ──────────────
select t.act('00000000-0000-0000-0000-000000000da1', null);
insert into t.v select 'fa_org', create_organization('شركة الأصول التجريبية', 'Fixed Assets Demo Co', '310000000700003');
select t.fa_as('1');
select id as org from organizations where id = (select id from t.v where k = 'fa_org') \gset
select add_member('fa-acc@fa.test', 'accountant', 'محاسب الأصول');
select add_member('fa-viewer@fa.test', 'viewer', 'اطلاع الأصول');
select add_member('fa-sales@fa.test', 'sales', 'مبيعات');
insert into roles (org_id, key, name_ar, name_en) values (:'org', 'custom_fa_branch', 'أصول فرع', 'Branch assets');
insert into role_permissions (org_id, role_key, perm_key)
select :'org', 'custom_fa_branch', key from permissions where key like 'assets.%' or key in ('accounting.view', 'accounting.manage', 'accounting.post');
select add_member('fa-branch@fa.test', 'custom_fa_branch', 'أصول الفرع');

select id as hq from branches where is_default \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('FAB', 'فرع الأصول', 'Assets branch', 'FAB') returning id as bb \gset
select set_member_branches('00000000-0000-0000-0000-000000000da4', array[:'bb']::uuid[]);
insert into vendors (name_ar) values ('مورد السيارات والأجهزة') returning id as ven \gset
insert into projects (name_ar, code, status) values ('مشروع الطريق الدائري', 'FA-P1', 'active') returning id as p1 \gset
select (save_employees('[{"first_name_ar": "خالد", "last_name_ar": "العهدة", "nationality": "SA", "hire_date": "2020-01-01", "basic_salary": 8000}]'))[1] as emp \gset

select t.ok((select count(*) = 5 from permissions where module = 'assets'), 'five asset permissions (0057: + capitalize, dispose)');
select t.ok(exists (select 1 from role_permissions where org_id = :'org' and role_key = 'accountant' and perm_key = 'assets.depreciate')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'finance_manager' and perm_key = 'assets.manage')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'admin' and perm_key = 'assets.depreciate')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'viewer' and perm_key = 'assets.view')
        and not exists (select 1 from role_permissions where org_id = :'org' and role_key = 'viewer' and perm_key = 'assets.manage')
        and not exists (select 1 from role_permissions where org_id = :'org' and role_key = 'sales' and perm_key like 'assets.%')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'accountant' and perm_key = 'assets.capitalize')
        and not exists (select 1 from role_permissions where org_id = :'org' and role_key = 'accountant' and perm_key = 'assets.dispose')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'finance_manager' and perm_key = 'assets.dispose'),
            'default roles: accountant view / manage / depreciate / capitalize (0057: not dispose), finance all, viewer views, sales none');
select t.ok((select count(*) = 8 from asset_categories) and (select proration = 'next_month' from asset_settings),
            'eight categories seeded, proration next_month by default');
select t.ok((select c.asset_account_id = t.fa_acc('vehicles') and c.accum_account_id = t.fa_acc('accum_depreciation')
                and c.expense_account_id = t.fa_acc('depreciation') and c.life_months = 60 and c.residual_pct = 10 from asset_categories c where c.code = 'VEH')
        and (select method = 'none' and life_months is null and asset_account_id = t.fa_acc('land') from asset_categories where code = 'LND'),
            'vehicles: 60 months, 10% residual on the vehicles / accumulated / depreciation accounts; land is not depreciated');
select t.ok((select string_agg(a.system_key || '=' || m.statement || ':' || m.line_no, ',' order by a.system_key)
               from accounts a join qawaem_line_map m on m.account_id = a.id
              where a.system_key in ('buildings', 'computers', 'leasehold_improvements', 'land', 'asset_sale_clearing', 'asset_disposal_gain', 'asset_disposal_loss'))
            = 'asset_disposal_gain=PL:9,asset_disposal_loss=PL:15,asset_sale_clearing=BS:12,buildings=BS:7,computers=BS:7,land=BS:7,leasehold_improvements=BS:7',
            'new accounts on their Qawaem lines: PP&E BS 7, clearing BS 12, gain PL 9, loss PL 15');
select t.fails($$update asset_categories set asset_account_id = t.fa_acc('rent') where code = 'FUR'$$, 'postable asset account');
-- 0047 redefines default_role_permissions / attention_items after 0046: the attendance additions survive
select t.ok(exists (select 1 from role_permissions where org_id = :'org' and role_key = 'hr' and perm_key = 'attendance.manage')
        and exists (select 1 from role_permissions where org_id = :'org' and role_key = 'hr' and perm_key = 'attendance.view')
        and exists (select 1 from default_role_permissions() where role_key = 'hr' and pattern = 'attendance.manage')
        and exists (select 1 from attendance_settings where org_id = :'org'),
            'a new company still gets the HR attendance permissions and attendance settings (0046)');
select t.ok(pg_get_functiondef('attention_items()'::regprocedure) ~ 'timesheets_waiting'
        and pg_get_functiondef('attention_items()'::regprocedure) ~ 'employees_absent'
        and pg_get_functiondef('attention_items()'::regprocedure) ~ 'depreciation_not_run',
            'attention_items keeps the attendance kinds (0046) next to the asset kinds');

-- ── 2. the schedule (same arrays as tests/assets.test.js) ───────────────
select t.ok((select array_agg(amount order by period) from asset_dep_schedule(10000, 1000, 7, 'straight_line', 2, '2025-01-15', 'next_month'))
            = '{1285.71,1285.71,1285.71,1285.71,1285.71,1285.71,1285.74}'::numeric[], 'straight line: the last month absorbs the rounding');
select t.ok((select array_agg(amount order by period) from asset_dep_schedule(12000, 0, 12, 'declining_balance', 2, '2025-01-01', 'same_month'))
            = '{2000,1666.67,1388.89,1157.41,964.51,803.75,669.80,669.79,669.80,669.79,669.80,669.79}'::numeric[], 'double declining balance switching to straight line');
select t.ok((select array_agg(amount order by period) = '{1666.67,1388.89,1157.41,964.51,803.75,669.80,558.16,465.14,387.61,323.01,307.53,307.52}'::numeric[]
                and max(accumulated) = 9000
               from asset_dep_schedule(10000, 1000, 12, 'declining_balance', 2, '2025-01-20', 'next_month')), 'declining balance never below the residual');
select t.ok((select array_agg(amount order by period) = '{150,310,310,310,310,310,310,310,310,310,160}'::numeric[] and min(period) = '2025-03-01' and max(period) = '2026-01-01'
               from asset_dep_schedule(3100, 0, 10, 'straight_line', 2, '2025-03-17', 'daily')), 'daily: 15 of 31 days in the first month, the rest after the life');
select t.ok((select min(period) = '2025-03-01' and count(*) = 10 from asset_dep_schedule(3100, 0, 10, 'straight_line', 2, '2025-03-17', 'same_month'))
        and (select min(period) = '2025-04-01' and count(*) = 10 from asset_dep_schedule(3100, 0, 10, 'straight_line', 2, '2025-03-17', 'next_month')),
            'same month starts in the in-service month, next month the month after');
select t.ok(not exists (select 1 from asset_dep_schedule(5000, 0, null, 'none', 2, '2025-01-01', 'next_month')), 'land: no schedule');

-- ── 3. opening balances (all-or-nothing) ────────────────────────────────
select id as c_heq from asset_categories where code = 'HEQ' \gset
select id as c_bld from asset_categories where code = 'BLD' \gset
select id as c_veh from asset_categories where code = 'VEH' \gset
select id as c_cmp from asset_categories where code = 'CMP' \gset
select id as c_fur from asset_categories where code = 'FUR' \gset
select t.fails(format($$select import_opening_assets('2024-12-30', '[{"name_ar": "x"}]', null)$$), 'last day of a month');
select t.fails(format($$select import_opening_assets('2024-12-31', %L, null)$$, jsonb_build_array(
    jsonb_build_object('code', 'OP-1', 'name_ar', 'رافعة شوكية', 'category_id', :'c_heq', 'in_service_date', '2022-01-01', 'cost', 96000, 'accumulated', 30000),
    jsonb_build_object('code', 'OP-9', 'name_ar', 'معدة خاطئة', 'category_id', :'c_heq', 'in_service_date', '2022-01-01', 'cost', 1000, 'accumulated', 5000))),
  'not imported.*row 2: accumulated depreciation 5000.00 exceeds cost less residual 900.00');
select t.ok(not exists (select 1 from fixed_assets), 'a wrong row imports nothing');
select import_opening_assets('2024-12-31', jsonb_build_array(
    jsonb_build_object('code', 'OP-1', 'name_ar', 'رافعة شوكية', 'category_id', :'c_heq', 'in_service_date', '2022-01-01', 'cost', 96000,
                       'accumulated', 30000, 'serial_no', 'FL-2201', 'location', 'المستودع'),
    jsonb_build_object('code', 'OP-2', 'name_ar', 'مبنى المستودع', 'category_id', :'c_bld', 'in_service_date', '2015-06-30', 'cost', 360000, 'accumulated', 120000)),
  t.fa_acc('retained_earnings')) as n \gset
select t.ok(:n = 2, 'two opening assets imported');
select t.ok((select residual_value = 9600 and life_months = 96 and status = 'in_service' and base_date = '2024-12-31' and accum_depreciation = 30000
               and source_type = 'opening' and branch_id = :'hq' from fixed_assets where code = 'OP-1'), 'category defaults: 96 months, 10% residual; base at the opening date');
select t.ok(t.fa_bal('equipment') = 96000 and t.fa_bal('buildings') = 360000 and t.fa_bal('accum_depreciation') = -150000
        and t.fa_bal('retained_earnings') = -306000, 'opening journal: Dr cost / Cr accumulated / Cr retained earnings (NBV)');
select t.fails(format($$select import_opening_assets('2024-12-31', %L, null)$$, jsonb_build_array(
    jsonb_build_object('code', 'OP-1', 'name_ar', 'مكرر', 'category_id', :'c_heq', 'in_service_date', '2022-01-01', 'cost', 100))), 'OP-1 is used twice or already exists');

-- ── 4. an asset recorded by a manual journal (straight line over a whole life) ─
select create_journal('2025-01-15', 'شراء أثاث مكتبي', jsonb_build_array(
  jsonb_build_object('account_id', t.fa_acc('furniture'), 'debit', 10000), jsonb_build_object('account_id', t.fa_acc('bank'), 'credit', 10000)), true) as jv_fur \gset
select t.fails($$select save_fixed_asset('{"name_ar": "أثاث"}')$$, 'asset category not found');
select save_fixed_asset(jsonb_build_object('name_ar', 'أثاث الإدارة', 'category_id', :'c_fur', 'cost', 10000, 'residual_value', 1000, 'life_months', 7,
  'acquisition_date', '2025-01-15', 'in_service_date', '2025-01-15', 'source_type', 'journal', 'source_journal_id', :'jv_fur', 'custodian_id', :'emp')) as fur \gset
select t.ok((select status = 'draft' and code = 'FA-00001' and residual_value = 1000 and life_months = 7 from fixed_assets where id = :'fur'), 'draft FA-00001');
select place_asset_in_service(:'fur');
select t.ok((select status = 'in_service' and proration = 'next_month' and recognised_on = '2025-01-15' from fixed_assets where id = :'fur'), 'in service, proration frozen');
select t.fails(format('select delete_fixed_asset(%L)', :'fur'), 'only a draft asset can be deleted');

-- ── 5. January: first run, idempotent ───────────────────────────────────
select t.ok((select count(*) = 2 and sum(amount) = 924.59 + 975.61 from depreciation_preview('2025-01-01')), 'preview: the opening assets only (furniture starts in February)');
select t.fa_journals() as j0 \gset
select run_depreciation('2025-01-01') as run_jan \gset
select t.ok((select total = 1900.20 and assets_count = 2 and period_end = '2025-01-31' from asset_depreciation_runs where id = :'run_jan'), 'January: 924.59 + 975.61');
select journal_entry_id as je_jan from asset_depreciation_runs where id = :'run_jan' \gset
select t.ok(t.fa_lines(:'je_jan') = '{"Dr depreciation 924.59","Dr depreciation 975.61","Cr accum_depreciation 924.59","Cr accum_depreciation 975.61"}'
        and (select entry_date = '2025-01-31' and source_type = 'asset_depreciation' from journal_entries where id = :'je_jan'),
            'one journal: Dr expense / Cr accumulated per category, dated the month end');
select t.ok(run_depreciation('2025-01-01') = :'run_jan', 'a second run of January returns the posted run');
select t.ok(t.fa_journals() = :j0 + 1, 'and books nothing more');
select run_depreciation('2025-02-01');
select t.ok(t.fa_run_amount('2025-02-01', 'FA-00001') = 1285.71, 'February: furniture 1,285.71');

-- ── 6. capitalisation from a vendor bill ────────────────────────────────
insert into bills (vendor_id, bill_date, vendor_ref, project_id) values (:'ven', '2025-03-10', 'INV-77', :'p1') returning id as bill \gset
insert into bill_lines (bill_id, line_no, description, account_id, quantity, unit_price, tax_code_id) values
  (:'bill', 1, 'سيارتا بيك أب', t.fa_acc('cost_equipment'), 2, 50000, (select id from tax_codes where code = 'VAT15')),
  (:'bill', 2, 'أجهزة حاسب محمولة', t.fa_acc('computers'), 3, 3000, (select id from tax_codes where code = 'VAT15')),
  (:'bill', 3, 'صيانة', t.fa_acc('expense_other'), 1, 500, (select id from tax_codes where code = 'VAT15'));
select post_bill(:'bill');
select id as bl_veh from bill_lines where bill_id = :'bill' and line_no = 1 \gset
select id as bl_cmp from bill_lines where bill_id = :'bill' and line_no = 2 \gset
select t.ok((select count = 1 and amount = 9000 and link = '/assets?view=bills' from attention_items() where kind = 'asset_bill_lines_unregistered'),
            'attention: the bill line on the computers account is not in the register');
select capitalize_bill_line(jsonb_build_object('bill_line_id', :'bl_veh', 'category_id', :'c_veh', 'name_ar', 'بيك أب 1', 'amount', 50000,
  'plate_no', 'أ ب ج 1234', 'custodian_id', :'emp')) as veh1 \gset
select capitalize_bill_line(jsonb_build_object('bill_line_id', :'bl_veh', 'category_id', :'c_veh', 'name_ar', 'بيك أب 2', 'plate_no', 'د هـ و 5678')) as veh2 \gset
select t.fails(format($$select capitalize_bill_line(jsonb_build_object('bill_line_id', %L, 'category_id', %L, 'name_ar', 'ثالثة', 'amount', 1))$$, :'bl_veh', :'c_veh'),
               'has 0.00 left to capitalise');
select t.ok((select cost = 50000 and residual_value = 5000 and life_months = 60 and in_service_date = '2025-03-10' and project_id = :'p1'
               and source_bill_line_id = :'bl_veh' and branch_id = :'hq' and status = 'in_service' from fixed_assets where id = :'veh2'),
            'the second pickup takes what is left of the line (50,000), the line project, the bill branch');
select capitalisation_entry_id as je_cap from fixed_assets where id = :'veh1' \gset
select t.ok(t.fa_lines(:'je_cap') = '{"Dr vehicles 50000.00","Cr cost_equipment 50000.00"}'
        and (select project_id = :'p1' from journal_lines where entry_id = :'je_cap' and credit > 0), 'reclassified from the project cost to vehicles');
select t.ok(t.fa_bal('cost_equipment') = 0 and t.fa_bal('vehicles') = 100000, 'the project cost of the pickups is now on the vehicles account');
select capitalize_bill_line(jsonb_build_object('bill_line_id', :'bl_cmp', 'category_id', :'c_cmp', 'name_ar', 'أجهزة حاسب للمكتب الفني')) as cmp \gset
select t.ok((select capitalisation_entry_id is null and cost = 9000 from fixed_assets where id = :'cmp'), 'a line already on the asset account: register only, no journal');
select t.ok(not exists (select 1 from attention_items() where kind = 'asset_bill_lines_unregistered'), 'attention cleared');
select t.ok((select remaining = 0 and jsonb_array_length(assets) = 2 from bill_lines_capitalisation(:'bill') where bill_line_id = :'bl_veh'), 'the bill shows its two assets');

-- a daily-prorated asset (the setting is frozen on the asset)
select set_asset_settings('daily');
select create_journal('2025-03-17', 'جهاز قياس', jsonb_build_array(
  jsonb_build_object('account_id', t.fa_acc('computers'), 'debit', 3100), jsonb_build_object('account_id', t.fa_acc('bank'), 'credit', 3100)), true) as jv_dly \gset
select save_fixed_asset(jsonb_build_object('code', 'DLY-1', 'name_ar', 'جهاز قياس', 'category_id', :'c_cmp', 'cost', 3100, 'life_months', 10,
  'in_service_date', '2025-03-17', 'source_type', 'journal', 'source_journal_id', :'jv_dly')) as dly \gset
select place_asset_in_service(:'dly');
select set_asset_settings('next_month');
select t.ok((select proration = 'daily' from fixed_assets where id = :'dly') and (select proration = 'next_month' from asset_settings), 'daily frozen on the asset');
select t.ok((select dep_adjustment = 40 and gain_loss = -3060 from jsonb_to_record(asset_disposal_preview(:'dly', '2025-03-20', 0))
               as x(dep_adjustment numeric, gain_loss numeric)), 'disposal preview, daily: 150 × 4/15 days = 40');

-- ── 7. March … July; transfer to the branch in June ─────────────────────
select run_depreciation('2025-03-01');
select t.ok(t.fa_run_amount('2025-03-01', 'DLY-1') = 150 and t.fa_run_amount('2025-03-01', 'FA-00001') = 1285.71
        and t.fa_run_amount('2025-03-01', (select code from fixed_assets where id = :'veh1')) is null, 'March: daily asset 150 (15 of 31 days), pickups start in April');
select run_depreciation('2025-04-01');
select run_depreciation('2025-05-01');
select t.ok(t.fa_run_amount('2025-04-01', (select code from fixed_assets where id = :'veh1')) = 750
        and t.fa_run_amount('2025-04-01', (select code from fixed_assets where id = :'cmp')) = 187.5, 'April: pickups 750, computers 187.50');
select (select project_id = :'p1' from journal_lines l join asset_depreciation_runs r on r.journal_entry_id = l.entry_id
         where r.period = '2025-04-01' and r.status = 'posted' and l.debit > 0 and l.description like '%السيارات%') as proj_ok \gset
select t.ok(:'proj_ok', 'the pickups depreciation is charged to their project');

select transfer_asset(jsonb_build_object('asset_id', t.fa_asset('OP-1'), 'date', '2025-06-15', 'branch_id', :'bb', 'custodian_id', :'emp', 'location', 'موقع الفرع')) as mv1 \gset
select journal_entry_id as je_tr from asset_movements where id = :'mv1' \gset
select t.ok((select branch_id = :'bb' and custodian_id = :'emp' and location = 'موقع الفرع' from fixed_assets where code = 'OP-1')
        and (select from_branch_id = :'hq' and to_branch_id = :'bb' and from_location = 'المستودع' and amount = 96000 - 30000 - 924.59 * 5 from asset_movements where id = :'mv1'),
            'transfer recorded with its history (NBV after five months)');
select t.ok(t.fa_balanced(:'je_tr') and (select bool_and(balanced) from branch_balance_check()), 'transfer through the inter-branch account: every branch still balances');
select t.ok((select count(*) = 6 and count(*) filter (where counter_branch_id is not null) = 2 from journal_lines where entry_id = :'je_tr'), 'six lines, two inter-branch');
select transfer_asset(jsonb_build_object('asset_id', t.fa_asset('OP-1'), 'date', '2025-06-20', 'custodian_id', null)) as mv2 \gset
select t.ok((select journal_entry_id is null and from_custodian_id = :'emp' and to_custodian_id is null from asset_movements where id = :'mv2'), 'custodian change: history only');
select t.fails(format($$select transfer_asset(jsonb_build_object('asset_id', %L))$$, t.fa_asset('OP-1')), 'nothing to transfer');
select run_depreciation('2025-06-01');
select run_depreciation('2025-07-01');
select t.ok((select l.branch_id = :'bb' from asset_depreciation_lines l join asset_depreciation_runs r on r.id = l.run_id
              where r.period = '2025-06-01' and l.asset_id = t.fa_asset('OP-1')), 'June depreciation follows the new branch');

-- ── 8. the branch-restricted user ───────────────────────────────────────
select t.fa_as('4');
select t.ok((select count(*) = 1 and bool_and(code = 'OP-1') from asset_register()), 'restricted user: only the asset of their branch');
select t.ok((select count(*) = 1 from fixed_assets), 'and through the table');
select t.ok(not exists (select 1 from depreciation_runs()), 'company-wide run headers hidden');
select t.ok((select count(*) = 1 from depreciation_preview('2025-08-01')), 'preview of their branch only');
select t.fails($$select run_depreciation('2025-08-01')$$, 'whole company');
select t.fails(format($$select asset_detail(%L)$$, :'fur'), 'asset not found');
select t.fails(format($$select dispose_asset(jsonb_build_object('asset_id', %L, 'date', '2025-07-31', 'kind', 'write_off'))$$, :'fur'), 'asset not found');
select t.fails(format($$select save_fixed_asset(jsonb_build_object('name_ar', 'خارج الفرع', 'category_id', %L, 'branch_id', %L))$$, :'c_fur', :'hq'), 'branch access denied');
select t.fails(format($$select transfer_asset(jsonb_build_object('asset_id', %L, 'branch_id', %L))$$, t.fa_asset('OP-1'), :'hq'), 'branch access denied');
select t.ok((select jsonb_array_length(asset_detail(t.fa_asset('OP-1')) -> 'movements') = 3), 'the asset history (opening + two transfers)');
select t.fa_as('1');

-- ── 9. August: the furniture is fully depreciated; reversal; closed periods ─
select run_depreciation('2025-08-01') as run_aug \gset
select t.ok(t.fa_run_amount('2025-08-01', 'FA-00001') = 1285.74
        and (select accum_depreciation = 9000 and status = 'fully_depreciated' and cost - accum_depreciation = residual_value from fixed_assets where id = :'fur'),
            'August: the last month 1,285.74 — 9,000 in all, NBV = the 1,000 residual');
select t.ok(not exists (select 1 from asset_schedule(:'fur') where kind = 'projected')
        and (select count(*) = 7 and sum(amount) = 9000 from asset_schedule(:'fur') where kind = 'booked'), 'its schedule: seven booked months');
select t.fails(format('select reverse_depreciation_run(%L)', (select id from asset_depreciation_runs where period = '2025-07-01')), 'only the latest');
select reverse_depreciation_run(:'run_aug') as rev_aug \gset
select t.ok((select status = 'in_service' and accum_depreciation = 7714.26 and depreciated_to = '2025-07-31' from fixed_assets where id = :'fur')
        and (select status = 'reversed' from asset_depreciation_runs where id = :'run_aug')
        and (select journal_entry_id from asset_depreciation_runs where id = :'run_aug') in (select reversal_of from journal_entries where id = :'rev_aug'),
            'August reversed: the furniture is back in service with 7,714.26');
select run_depreciation('2025-08-01') as run_aug2 \gset
select t.ok(:'run_aug2' <> :'run_aug' and t.fa_run_amount('2025-08-01', 'FA-00001') = 1285.74, 'August posted again');
insert into fiscal_periods (name, start_date, end_date) values ('2025-08', '2025-08-01', '2025-08-31'), ('2025-09', '2025-09-01', '2025-09-30');
select close_period((select id from fiscal_periods where start_date = '2025-08-01'));
select t.fails(format('select reverse_depreciation_run(%L)', :'run_aug2'), 'period is closed');
select t.ok(run_depreciation('2025-08-01') = :'run_aug2', 'August again: the posted run');
select close_period((select id from fiscal_periods where start_date = '2025-09-01'));
select t.fails($$select run_depreciation('2025-09-01')$$, 'period is closed for 2025-09-30');
select t.fails($$select run_depreciation('2099-01-01')$$, 'future month');
select run_depreciation('2025-10-01');
select t.ok(t.fa_run_amount('2025-10-01', (select code from fixed_assets where id = :'veh1')) = 1500
        and t.fa_run_amount('2025-10-01', 'FA-00001') is null, 'October catches up the closed September (2 × 750); nothing more for the furniture');
select t.fails($$select run_depreciation('2025-09-01')$$, 'a later depreciation run is posted');

-- ── 10. write-off (loss) ────────────────────────────────────────────────
select dispose_asset(jsonb_build_object('asset_id', :'cmp', 'date', '2025-11-30', 'kind', 'write_off', 'reason', 'تلف')) as d_cmp \gset
select journal_entry_id as je_wo from asset_disposals where id = :'d_cmp' \gset
select t.ok((select accum_before = 1312.5 and dep_adjustment = 187.5 and nbv = 7500 and gain_loss = -7500 from asset_disposals where id = :'d_cmp'),
            'write-off: depreciation trued up to November, loss = NBV 7,500');
select t.ok(t.fa_balanced(:'je_wo') and t.fa_lines(:'je_wo') = '{"Dr accum_depreciation 1500.00","Dr asset_disposal_loss 7500.00","Dr depreciation 187.50","Cr accum_depreciation 187.50","Cr computers 9000.00"}',
            'write-off journal balanced');
select t.ok((select status = 'written_off' and disposed_on = '2025-11-30' from fixed_assets where id = :'cmp'), 'written off');
select t.fails(format($$select dispose_asset(jsonb_build_object('asset_id', %L, 'date', '2025-11-30'))$$, :'cmp'), 'only an asset in service');
select run_depreciation('2025-11-01');
select t.ok(t.fa_run_amount('2025-11-01', (select code from fixed_assets where id = :'cmp')) is null, 'November skips the written-off asset');

-- ── 11. sale with a loss through a sales invoice (VAT route) ────────────
insert into invoices (invoice_kind, issue_date) values ('simplified', '2025-12-15') returning id as inv \gset
insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id, revenue_account_id)
values (:'inv', 'بيع سيارة بيك أب 2', 1, 40000, (select id from tax_codes where code = 'VAT15'), t.fa_acc('asset_sale_clearing'));
select issue_invoice(:'inv');
select t.ok(t.fa_bal('asset_sale_clearing') = -40000, 'the invoice credits the clearing account (net of VAT)');
select dispose_asset(jsonb_build_object('asset_id', :'veh2', 'date', '2025-12-15', 'kind', 'sale', 'invoice_id', :'inv')) as d_veh2 \gset
select journal_entry_id as je_loss from asset_disposals where id = :'d_veh2' \gset
select t.ok((select proceeds = 40000 and accum_before = 6000 and dep_adjustment = 750 and accum_removed = 6750 and nbv = 43250 and gain_loss = -3250
               from asset_disposals where id = :'d_veh2'), 'sale: 8 months booked + December (next_month charges the disposal month), loss 3,250');
select t.ok(t.fa_balanced(:'je_loss') and t.fa_lines(:'je_loss') =
  '{"Dr accum_depreciation 6750.00","Dr asset_disposal_loss 3250.00","Dr asset_sale_clearing 40000.00","Dr depreciation 750.00","Cr accum_depreciation 750.00","Cr vehicles 50000.00"}',
            'loss journal balanced: Dr accumulated 6,750 + clearing 40,000 + loss 3,250 / Cr vehicles 50,000 (+ the true-up)');
select t.ok(t.fa_bal('asset_sale_clearing') = 0, 'the clearing account is settled');
select t.fails(format($$select dispose_asset(jsonb_build_object('asset_id', %L, 'date', '2025-12-15', 'invoice_id', %L))$$, :'veh1', :'inv'), 'already linked');
select run_depreciation('2025-12-01') as run_dec \gset

-- ── 12. movement report, trial balance, Qawaem (2025) ───────────────────
select t.ok((select bool_and(cost_open + additions - disposals = cost_close and accum_open + charge - accum_disposals = accum_close)
               from asset_movement_report('2025-01-01', '2025-12-31')), 'every category adds up');
select t.ok((select cost_open = 0 and additions = 100000 and disposals = 50000 and cost_close = 50000 and accum_close = 6750 and accum_disposals = 6750
               from asset_movement_report('2025-01-01', '2025-12-31') where code = 'VEH'), 'vehicles: +100,000 −50,000; accumulated 6,750 left');
select t.ok((select cost_open = 96000 and accum_open = 30000 and charge = 924.59 * 12 from asset_movement_report('2025-01-01', '2025-12-31') where code = 'HEQ'),
            'opening assets open the year with their imported balances');
select t.ok(not exists (select 1 from asset_gl_reconciliation('2025-12-31') where difference <> 0)
        and (select count(*) >= 2 from asset_gl_reconciliation('2025-12-31') where register <> 0), 'register = ledger on every asset account');
select t.ok((select sum(cost_close) from asset_movement_report('2025-01-01', '2025-12-31'))
            = (select sum(closing) from trial_balance(null, '2025-12-31') where code in (select a.code from accounts a join asset_categories c on c.asset_account_id = a.id))
        and (select sum(accum_close) from asset_movement_report('2025-01-01', '2025-12-31'))
            = -(select closing from trial_balance(null, '2025-12-31') where code = (select code from accounts where system_key = 'accum_depreciation')),
            'movement report closing = trial balance (cost and accumulated depreciation)');
select t.ok((select sum(charge) from asset_movement_report('2025-01-01', '2025-12-31')) = t.fa_bal('depreciation', '2025-12-31'),
            'the year charge = the depreciation expense in the ledger');
select report_qawaem(2025) as q \gset
select t.ok((:'q'::jsonb -> 'bs' ->> '7')::numeric = round((select sum(nbv_close) from asset_movement_report('2025-01-01', '2025-12-31'))),
            'Qawaem BS 7 (PP&E) = the register NBV');
select t.ok((:'q'::jsonb -> 'cf' ->> '4')::numeric = round(t.fa_bal('depreciation', '2025-12-31'))
        and (:'q'::jsonb -> 'cf' ->> '7')::numeric = 10750 and (:'q'::jsonb -> 'cf' ->> '15')::numeric = 40000
        and (:'q'::jsonb -> 'pl' ->> '15')::numeric = 10750,
            'Qawaem: CF 4 depreciation, CF 7 loss on disposal 10,750 (3,250 + 7,500), CF 15 proceeds 40,000, PL 15 the losses');
select t.ok(not exists (select 1 from jsonb_array_elements(:'q'::jsonb -> 'checks') c where c ->> 'severity' = 'error' and not (c ->> 'ok')::boolean),
            'Qawaem consistency checks pass');
select t.ok((select sum(nbv) from asset_register('2025-12-31') where held) = (select sum(nbv_close) from asset_movement_report('2025-01-01', '2025-12-31'))
        and (select count(*) filter (where held) = 5 from asset_register('2025-12-31')), 'register on 31-12-2025: five assets held, same NBV');

-- ── 13. sale with a gain (cash) ─────────────────────────────────────────
select dispose_asset(jsonb_build_object('asset_id', :'veh1', 'date', '2026-01-20', 'kind', 'sale', 'proceeds', 45000, 'proceeds_account_id', t.fa_acc('bank'))) as d_veh1 \gset
select journal_entry_id as je_gain from asset_disposals where id = :'d_veh1' \gset
select t.ok((select accum_before = 6750 and dep_adjustment = 750 and nbv = 42500 and gain_loss = 2500 from asset_disposals where id = :'d_veh1'), 'gain 2,500');
select t.ok(t.fa_balanced(:'je_gain') and t.fa_lines(:'je_gain') =
  '{"Dr accum_depreciation 7500.00","Dr bank 45000.00","Dr depreciation 750.00","Cr accum_depreciation 750.00","Cr asset_disposal_gain 2500.00","Cr vehicles 50000.00"}',
            'gain journal balanced: Dr accumulated 7,500 + bank 45,000 / Cr vehicles 50,000 + gain 2,500 (+ the true-up)');
select t.fails(format('select reverse_depreciation_run(%L)', :'run_dec'), 'disposed of or revised');

-- ── 14. attention: last month not depreciated; then posted ──────────────
select t.ok((select count >= 1 and link = '/assets/depreciation' from attention_items() where kind = 'depreciation_not_run'), 'attention: last month not depreciated');
select run_depreciation((date_trunc('month', local_today()) - interval '1 month')::date);
select t.ok(not exists (select 1 from attention_items() where kind = 'depreciation_not_run'), 'posted: the item goes');
select t.ok((select count = 2 from attention_items() where kind = 'assets_no_custodian'), 'attention: the forklift and the measuring device have no custodian (the building is not tracked)');

-- ── 15. change of estimate (prospective) ────────────────────────────────
select accum_depreciation as op2_acc, depreciated_to as op2_to from fixed_assets where code = 'OP-2' \gset
select revise_asset_estimate(t.fa_asset('OP-2'), 300, 0, 'مراجعة العمر');
select t.ok((select base_date = :'op2_to' and base_accum = :'op2_acc' and life_months = 300 from fixed_assets where code = 'OP-2'), 'rebased on what is booked');
select t.ok((select amount from asset_schedule(t.fa_asset('OP-2')) where kind = 'projected' order by period limit 1)
            = round((360000 - :'op2_acc'::numeric) / (300 - (extract(year from age((:'op2_to'::date + 1), '2015-07-01')) * 12
                                                                + extract(month from age((:'op2_to'::date + 1), '2015-07-01')))), 2),
            'the next month: the NBV over the remaining life');

-- ── 16. tenants, permissions ────────────────────────────────────────────
select t.fa_as('3');
select t.ok((select count(*) >= 5 from asset_register()), 'the viewer reads the register');
select t.fails($$select save_fixed_asset('{"name_ar": "x"}')$$, 'permission denied: assets.manage');
select t.fails($$select run_depreciation('2025-12-01')$$, 'permission denied: assets.depreciate');
select t.fails(format($$select dispose_asset(jsonb_build_object('asset_id', %L, 'date', '2026-02-01'))$$, t.fa_asset('OP-2')), 'permission denied: assets.dispose');
select t.fails($$insert into asset_categories (code, name_ar, asset_account_id) values ('X', 'x', t.fa_acc('equipment'))$$, 'row-level security');
select t.fa_as('6');
select t.ok(not exists (select 1 from asset_register()), 'sales: the register is empty');
select t.fails($$select asset_lookups()$$, 'permission denied: assets.view');
select t.ok(not exists (select 1 from fixed_assets), 'sales: no rows');
select t.fa_as('2');
select t.ok((select count(*) >= 1 from depreciation_runs()), 'the accountant sees the runs');

select t.act('00000000-0000-0000-0000-000000000da5', null);
insert into t.v select 'fa_org2', create_organization('شركة أخرى للأصول', 'Other Assets Co');
select t.act('00000000-0000-0000-0000-000000000da5', (select id from t.v where k = 'fa_org2'));
select t.ok(not exists (select 1 from asset_register()) and not exists (select 1 from fixed_assets) and not exists (select 1 from asset_disposals),
            'another company sees none of these assets');
select t.ok((select count(*) = 8 from asset_categories) and (select proration = 'next_month' from asset_settings)
        and exists (select 1 from accounts where system_key = 'asset_disposal_gain'), 'a new company gets the categories, settings and accounts');
select t.fails(format($$select capitalize_bill_line(jsonb_build_object('bill_line_id', %L, 'category_id', %L, 'name_ar', 'x'))$$, :'bl_veh',
               (select id from asset_categories where code = 'VEH')), 'bill line not found');
select t.fails(format($$select asset_detail(%L)$$, :'fur'), 'asset not found');
select t.fails(format($$select transfer_asset(jsonb_build_object('asset_id', %L, 'location', 'x'))$$, :'fur'), 'asset not found');
select t.act('00000000-0000-0000-0000-000000000da1', (select id from t.v where k = 'fa_org2'));
select t.ok(not exists (select 1 from asset_register()) and not exists (select 1 from fixed_assets), 'a forged company header: nothing');
select t.fails($$select run_depreciation('2025-12-01')$$, 'no active organization');

reset role;
select t.ok(not has_function_privilege('anon', 'run_depreciation(date)', 'execute')
        and not has_function_privilege('anon', 'asset_register(date)', 'execute')
        and not has_function_privilege('authenticated', '_asset_gl_post(uuid, uuid, date, text, text, uuid, jsonb)', 'execute')
        and has_function_privilege('authenticated', 'dispose_asset(jsonb)', 'execute'), 'function grants');
set role authenticated;
\echo '  ✓ fixed assets: categories + accounts (Qawaem lines), schedule (straight line exact with residual and rounding, declining balance, next month / same month / daily), opening import all-or-nothing, journal-sourced asset, capitalisation from a bill (reclass or register only), runs (idempotent, forward only, closed period refused, catch-up, latest-only reversal), transfer between branches with history, write-off, sale with loss (invoice) and gain (cash), movement report = trial balance, Qawaem PP&E, attention items, change of estimate, branch scope, tenants, permissions'
