-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0047 — Fixed assets and depreciation (الأصول الثابتة والإهلاك)
-- ════════════════════════════════════════════════════════════════════════
-- 1. Categories (asset_categories): default method (straight line, declining
--    balance, or none for land), useful life in months, residual %, the three
--    GL accounts (cost, accumulated depreciation, depreciation expense) and,
--    for reference only, the Saudi tax depreciation group / rate. Seeded for
--    every company with common Saudi categories and typical accounting lives —
--    DEFAULTS the company must confirm with its accountant. Tax (Zakat / income
--    tax) depreciation is pooled per group at the statutory rate and differs
--    from accounting depreciation: it is NOT computed here (out of scope).
--    New accounts: buildings, computers, leasehold improvements, land (12xx →
--    Qawaem BS 7 PP&E), asset sale clearing (11xx → BS 12), gain on disposal
--    (4xxx → PL 9 other income), loss on disposal (6xxx → PL 15 other expenses).
-- 2. Register (fixed_assets): code from the branch series (FA-00001 /
--    FA-RYD-00001), category, serial / plate, location, custodian, branch,
--    optional project (equipment cost to projects), dates, cost, residual,
--    life, method, status draft → in_service → fully_depreciated | disposed |
--    written_off, and the source: a vendor bill line (capitalised), an opening
--    balance (Excel import), a manual journal, or manual. Each asset keeps the
--    proration rule it was placed in service with.
--    Capitalisation («رسملة»): an action on a POSTED bill line, not a change to
--    post_bill. It creates the asset (several assets may share one line, up to
--    its net amount) and moves the amount from the line's account (expense,
--    project cost or the purchasing cost account of a PO line) to the
--    category's cost account with the line's branch and project — or posts
--    nothing when the line was already coded to that cost account. Bills keep
--    posting exactly as before; a posted line on an asset cost account that is
--    not in the register is an attention item.
--    Opening import (all-or-nothing): cost + accumulated depreciation at a month
--    end; the register only (the opening trial balance already holds the GL
--    balances), or also a journal against an offset account.
-- 3. Depreciation: monthly, one journal per run (Dr expense per category ×
--    branch × project / Cr accumulated per category × branch), dated the month
--    end. Proration (company setting, frozen on each asset when it goes into
--    service): next_month (default — from the month after the in-service
--    month, full months; the disposal month is charged), same_month (from the
--    in-service month; the disposal month is not charged) or daily (the first
--    and the disposal months by days). Straight line: equal monthly amounts
--    round((cost − residual) / life, 2), the last month absorbs the rounding;
--    declining balance: NBV × factor / life per month, switching to straight
--    line on the remainder when that is larger; never below the residual.
--    Every run books, per asset, the expected accumulated depreciation at the
--    month end minus what is already booked — so a skipped month or a late
--    capitalisation is caught up, and a second run of the same month books
--    nothing (idempotent: it returns the posted run). Runs go forward only,
--    refuse a closed fiscal period, and only the latest run can be reversed.
--    A run covers the whole company: a user limited to branches cannot run it.
--    Change of estimate (life / residual) is prospective: the asset is rebased
--    on what is booked.
-- 4. Disposal / sale / write-off: depreciation is first trued up to the
--    disposal date (by the asset's proration rule), then cost and accumulated
--    depreciation are removed, the proceeds debited (cash / bank, or the asset
--    sale clearing account credited by a sales invoice — the VAT route) and the
--    difference goes to gain / loss on disposal. Transfers between branches
--    (through «جاري الفروع», as 0043), custodians, projects and locations keep
--    their history (asset_movements).
-- 5. Reports: register with NBV at a date, schedule per asset (booked +
--    projected), movement report per category (cost and accumulated
--    depreciation: opening, additions, disposals, charge, closing) and its
--    reconciliation to the ledger. report_qawaem (0021, redefined): the
--    cash-flow depreciation counts every category's expense account, gain /
--    loss on disposal is CF line 7 and the disposals' proceeds CF line 15.
-- 6. attention_items (0046 + three kinds): depreciation not run for last
--    month, in-service assets without a custodian, posted bill lines on an
--    asset cost account not in the register. Permissions assets.view /
--    assets.manage / assets.depreciate; branch scope as 0043.
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. permissions ──────────────────────────────────────────────────────
insert into permissions (key, module, name_ar, name_en) values
  ('assets.view',       'assets', 'عرض الأصول الثابتة',                     'View fixed assets'),
  ('assets.manage',     'assets', 'إدارة الأصول الثابتة (رسملة، نقل، استبعاد)', 'Manage fixed assets (capitalise, transfer, dispose)'),
  ('assets.depreciate', 'assets', 'تشغيل الإهلاك الشهري وعكسه',             'Run and reverse monthly depreciation')
on conflict do nothing;

-- 0046 default_role_permissions + assets: accountants and finance managers hold assets.% (view, manage,
-- depreciate); the administrator has '%', viewers get assets.view from '%.view'. The only change: one line (0047).
create or replace function default_role_permissions()
returns table (role_key text, pattern text) language sql immutable as $$
  values ('admin', '%'),
    ('accountant', 'accounting.view'), ('accountant', 'accounting.manage'), ('accountant', 'accounting.post'),
    ('accountant', 'sales.view'), ('accountant', 'sales.manage'), ('accountant', 'sales.issue'),
    ('accountant', 'finance.view'), ('accountant', 'finance.manage'),
    ('finance_manager', 'accounting.%'), ('finance_manager', 'sales.%'), ('finance_manager', 'finance.%'),
    ('finance_manager', 'payroll.view'), ('finance_manager', 'payroll.approve'), ('finance_manager', 'audit.view'),
    ('finance_manager', 'approvals.view'), ('finance_manager', 'approvals.billing'),
    ('finance_manager', 'commissions.%'),
    ('finance_manager', 'purchasing.view'), ('finance_manager', 'purchasing.approve'), ('finance_manager', 'purchasing.override'),
    ('accountant', 'assets.%'), ('finance_manager', 'assets.%'),                              -- 0047
    ('sales', 'sales.view'), ('sales', 'sales.manage'), ('sales', 'sales.issue'),
    ('project_manager', 'projects.%'),
    ('hr', 'hr.%'), ('hr', 'payroll.view'), ('hr', 'payroll.manage'),
    ('hr', 'attendance.view'), ('hr', 'attendance.manage'),
    ('viewer', '%.view')
$$;

-- existing companies: the same grants on their existing roles
insert into role_permissions (org_id, role_key, perm_key)
select r.org_id, r.key, p.perm from roles r
  join (values ('admin', 'assets.view'), ('admin', 'assets.manage'), ('admin', 'assets.depreciate'),
               ('accountant', 'assets.view'), ('accountant', 'assets.manage'), ('accountant', 'assets.depreciate'),
               ('finance_manager', 'assets.view'), ('finance_manager', 'assets.manage'), ('finance_manager', 'assets.depreciate'),
               ('viewer', 'assets.view')) p(role_key, perm)
    on p.role_key = r.key
on conflict do nothing;

-- ── 2. accounts ─────────────────────────────────────────────────────────
-- like add_commission_accounts (0042): skipped when the key exists; a code already
-- taken by the company's own account moves to the next free number. The loss on
-- disposal is reported on Qawaem PL line 15 (other expenses), not 13 (G&A).
create or replace function add_fixed_asset_accounts(p_org uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r record; v_parent uuid; v_code int; v_id uuid;
begin
  if not exists (select 1 from accounts where org_id = p_org) then return; end if;   -- no chart yet
  for r in select * from (values
    -- code,  parent, name_ar,                           name_en,                          type,       system_key
    (1211,   '12',   'المباني',                          'Buildings',                      'asset',    'buildings'),
    (1212,   '12',   'أجهزة الحاسب الآلي',               'Computers',                      'asset',    'computers'),
    (1213,   '12',   'تحسينات على مبانٍ مستأجرة',        'Leasehold improvements',         'asset',    'leasehold_improvements'),
    (1210,   '12',   'الأراضي',                          'Land',                           'asset',    'land'),
    (1120,   '11',   'متحصلات بيع أصول تحت التسوية',     'Asset sale proceeds clearing',   'asset',    'asset_sale_clearing'),
    (4108,   '4',    'أرباح بيع واستبعاد الأصول',        'Gain on disposal of assets',     'revenue',  'asset_disposal_gain'),
    (6112,   '6',    'خسائر بيع واستبعاد الأصول',        'Loss on disposal of assets',     'expense',  'asset_disposal_loss')
  ) as t(code, parent, name_ar, name_en, type, system_key)
  loop
    if exists (select 1 from accounts where org_id = p_org and system_key = r.system_key) then continue; end if;
    select id into v_parent from accounts where org_id = p_org and code = r.parent and is_group;
    v_code := r.code;
    while exists (select 1 from accounts where org_id = p_org and code = v_code::text) loop v_code := v_code + 1; end loop;
    insert into accounts (org_id, code, parent_id, name_ar, name_en, type, system_key)
    values (p_org, v_code::text, v_parent, r.name_ar, r.name_en, r.type, r.system_key) returning id into v_id;
    if r.system_key = 'asset_disposal_loss' then        -- the 0020 trigger gave it PL 13
      update qawaem_line_map set statement = 'PL', line_no = 15 where org_id = p_org and account_id = v_id;
    end if;
  end loop;
end $$;
revoke execute on function add_fixed_asset_accounts(uuid) from public, anon, authenticated;
select add_fixed_asset_accounts(id) from organizations;

-- ── 3. settings and categories ──────────────────────────────────────────
create table asset_settings (
  org_id     uuid primary key references organizations(id) on delete cascade,
  proration  text not null default 'next_month' check (proration in ('next_month', 'same_month', 'daily')),
  updated_at timestamptz not null default now()
);
alter table asset_settings enable row level security;
create policy asset_settings_read on asset_settings for select to authenticated
  using (org_id = (select current_org_id()));
revoke insert, update, delete on asset_settings from anon, authenticated;

create or replace function set_asset_settings(p_proration text)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('assets.manage');
begin
  if p_proration is null or p_proration not in ('next_month', 'same_month', 'daily') then
    raise exception 'unknown proration rule: %', p_proration;
  end if;
  insert into asset_settings (org_id, proration) values (v_org, p_proration)
  on conflict (org_id) do update set proration = excluded.proration, updated_at = now();
  perform log_audit(v_org, 'assets.settings', 'asset_settings', v_org::text, jsonb_build_object('proration', p_proration));
end $$;

create or replace function _asset_proration(p_org uuid)
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select proration from asset_settings where org_id = p_org), 'next_month')
$$;

create table asset_categories (
  id                 uuid primary key default gen_random_uuid(),
  org_id             uuid not null references organizations(id) on delete cascade,
  code               text not null,
  name_ar            text not null,
  name_en            text,
  method             text not null default 'straight_line' check (method in ('straight_line', 'declining_balance', 'none')),
  life_months        int check (life_months between 1 and 1200),
  residual_pct       numeric(5,2) not null default 0 check (residual_pct between 0 and 100),
  db_factor          numeric(4,2) not null default 2 check (db_factor > 0 and db_factor <= 4),   -- declining balance: 2 = double
  asset_account_id   uuid not null references accounts(id),
  accum_account_id   uuid references accounts(id),
  expense_account_id uuid references accounts(id),
  tax_group          smallint check (tax_group between 1 and 5),       -- reference only (Income Tax Law, art. 17)
  tax_rate           numeric(5,2) check (tax_rate between 0 and 100),  -- reference only
  track_custodian    boolean not null default true,                    -- movable assets: warn when no custodian
  active             boolean not null default true,
  notes              text,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  unique (org_id, code),
  constraint asset_category_life check (method = 'none' or (life_months is not null and accum_account_id is not null and expense_account_id is not null))
);
select apply_org_policies('asset_categories', 'assets.view', 'assets.manage');
create trigger asset_categories_upd_at before update on asset_categories for each row execute function set_updated_at();

-- accounts of this company, postable, of the right type; accounts of a category in use stay fixed
create or replace function asset_categories_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from accounts where id = new.asset_account_id and org_id = new.org_id and not is_group and type = 'asset') then
    raise exception 'the asset cost account must be a postable asset account of this company';
  end if;
  if new.accum_account_id is not null and not exists (select 1 from accounts where id = new.accum_account_id and org_id = new.org_id and not is_group and type = 'asset') then
    raise exception 'the accumulated depreciation account must be a postable asset (contra) account of this company';
  end if;
  if new.expense_account_id is not null and not exists (select 1 from accounts where id = new.expense_account_id and org_id = new.org_id and not is_group and type = 'expense') then
    raise exception 'the depreciation expense account must be a postable expense account of this company';
  end if;
  if tg_op = 'UPDATE' and (new.asset_account_id, new.accum_account_id, new.expense_account_id)
                          is distinct from (old.asset_account_id, old.accum_account_id, old.expense_account_id)
     and exists (select 1 from fixed_assets a where a.category_id = new.id and a.status <> 'draft') then
    raise exception 'the accounts of a category with assets in service cannot change — create a new category';
  end if;
  return new;
end $$;
-- "zchk" sorts after the org_id trigger from apply_org_policies, so org_id is filled first
create trigger asset_categories_zchk before insert or update on asset_categories
  for each row execute function asset_categories_guard();

-- common Saudi categories with typical accounting lives (defaults to confirm with the company's accountant)
create or replace function seed_asset_categories(p_org uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_accum uuid; v_exp uuid;
begin
  select id into v_accum from accounts where org_id = p_org and system_key = 'accum_depreciation';
  select id into v_exp from accounts where org_id = p_org and system_key = 'depreciation';
  if v_accum is null or v_exp is null then return; end if;
  insert into asset_categories (org_id, code, name_ar, name_en, method, life_months, residual_pct, asset_account_id,
                                accum_account_id, expense_account_id, tax_group, tax_rate, track_custodian)
  select p_org, c.code, c.name_ar, c.name_en, c.method, c.life, c.residual, a.id,
         case when c.method <> 'none' then v_accum end, case when c.method <> 'none' then v_exp end, c.tg, c.tr, c.custodian
    from (values
      -- code,  name_ar,                          name_en,                        method,          life, residual, account,                  tax group, rate, custodian
      ('BLD',  'المباني',                         'Buildings',                    'straight_line', 360,  0,        'buildings',              1,   5,    false),
      ('LHI',  'تحسينات على مبانٍ مستأجرة',       'Leasehold improvements',       'straight_line', 60,   0,        'leasehold_improvements', null, null, false),
      ('VEH',  'السيارات',                        'Vehicles',                     'straight_line', 60,   10,       'vehicles',               4,   25,   true),
      ('HEQ',  'المعدات الثقيلة',                 'Heavy equipment',              'straight_line', 96,   10,       'equipment',              4,   25,   true),
      ('EQP',  'المعدات والعدد',                  'Equipment & tools',            'straight_line', 60,   0,        'equipment',              3,   12.5, true),
      ('CMP',  'أجهزة الحاسب الآلي',              'Computers',                    'straight_line', 48,   0,        'computers',              4,   25,   true),
      ('FUR',  'الأثاث والتجهيزات المكتبية',      'Furniture & office equipment', 'straight_line', 60,   0,        'furniture',              5,   10,   true),
      ('LND',  'الأراضي',                         'Land',                         'none',          null, 0,        'land',                   null, null, false)
    ) as c(code, name_ar, name_en, method, life, residual, acc, tg, tr, custodian)
    join accounts a on a.org_id = p_org and a.system_key = c.acc and not a.is_group
  on conflict (org_id, code) do nothing;
end $$;
revoke execute on function seed_asset_categories(uuid) from public, anon, authenticated;

-- 0043 seed_org_defaults — new companies also get the fixed-asset accounts, categories and settings (0047: three lines)
create or replace function seed_org_defaults(p_org uuid)
returns void language plpgsql security definer set search_path = public as $$
declare y int := extract(year from current_date)::int; m int;
begin
  -- roles (the owner bypasses role checks)
  insert into roles (org_id, key, name_ar, name_en) values
    (p_org, 'admin',           'مدير النظام',        'Administrator'),
    (p_org, 'accountant',      'محاسب',              'Accountant'),
    (p_org, 'finance_manager', 'المدير المالي',      'Finance manager'),
    (p_org, 'sales',           'مسؤول مبيعات',       'Sales officer'),
    (p_org, 'project_manager', 'مدير مشروع',         'Project manager'),
    (p_org, 'hr',              'موارد بشرية',        'HR officer'),
    (p_org, 'viewer',          'اطلاع فقط',          'Viewer')
  on conflict do nothing;

  insert into role_permissions (org_id, role_key, perm_key)
  select p_org, r.role_key, p.key from permissions p
  join default_role_permissions() r on p.key like r.pattern
  on conflict do nothing;

  insert into org_modules (org_id, module_key)
  select p_org, unnest(array['accounting','sales','finance','projects','hr','payroll','integrations'])
  on conflict do nothing;

  perform seed_default_coa(p_org);
  perform add_subscriptions_account(p_org);
  perform add_qawaem_accounts(p_org);
  perform add_commission_accounts(p_org);
  perform add_inter_branch_account(p_org);
  perform add_fixed_asset_accounts(p_org);                    -- 0047
  perform seed_asset_categories(p_org);                       -- 0047
  insert into asset_settings (org_id) values (p_org) on conflict do nothing;   -- 0047

  insert into tax_codes (org_id, code, name_ar, name_en, rate, category, exemption_code, exemption_reason) values
    (p_org, 'VAT15',   'ضريبة القيمة المضافة 15%',     'VAT 15%',                    15, 'S', null, null),
    (p_org, 'ZR-EXP',  'صفرية — تصدير خدمات',          'Zero-rated — export of services', 0, 'Z', 'VATEX-SA-33', 'Export of services'),
    (p_org, 'ZR-GDS',  'صفرية — تصدير سلع',            'Zero-rated — export of goods',    0, 'Z', 'VATEX-SA-32', 'Export of goods'),
    (p_org, 'EX-FIN',  'معفاة — خدمات مالية',          'Exempt — financial services',     0, 'E', 'VATEX-SA-29', 'Financial services'),
    (p_org, 'EX-RE',   'معفاة — توريد عقار سكني',      'Exempt — residential real estate',0, 'E', 'VATEX-SA-30', 'Real estate transactions'),
    (p_org, 'OOS',     'خارج نطاق الضريبة',            'Out of scope',                    0, 'O', 'VATEX-SA-OOS', 'Out of scope')
  on conflict do nothing;

  -- monthly fiscal periods for the current year
  for m in 1..12 loop
    insert into fiscal_periods (org_id, name, start_date, end_date)
    values (p_org, to_char(make_date(y, m, 1), 'YYYY-MM'), make_date(y, m, 1),
            (make_date(y, m, 1) + interval '1 month - 1 day')::date)
    on conflict do nothing;
  end loop;

  insert into doc_sequences (org_id, doc_type, prefix) values
    (p_org, 'JV', 'JV-'), (p_org, 'INV', 'INV-'), (p_org, 'CN', 'CN-'), (p_org, 'DN', 'DN-'),
    (p_org, 'BIL', 'BIL-'), (p_org, 'RV', 'RV-'), (p_org, 'PV', 'PV-'), (p_org, 'PAY', 'PAY-'),
    (p_org, 'CUS', 'CUS-'), (p_org, 'VEN', 'VEN-'), (p_org, 'PRJ', 'PRJ-'), (p_org, 'EMP', 'EMP-'),
    (p_org, 'ITM', 'ITM-')
  on conflict do nothing;

  insert into payroll_settings (org_id) values (p_org) on conflict do nothing;
  insert into zatca_state (org_id) values (p_org) on conflict do nothing;
end $$;


-- ── 4. register, runs, disposals, movements ─────────────────────────────
create table fixed_assets (
  id                  uuid primary key default gen_random_uuid(),
  org_id              uuid not null references organizations(id) on delete cascade,
  branch_id           uuid not null,
  code                text not null,
  name_ar             text not null,
  name_en             text,
  category_id         uuid not null references asset_categories(id),
  serial_no           text,
  plate_no            text,
  location            text,
  custodian_id        uuid references employees(id) on delete set null,
  project_id          uuid references projects(id),
  acquisition_date    date,
  in_service_date     date,
  recognised_on       date,                                  -- cost in the books from (capitalisation / opening date)
  cost                numeric(18,2) not null default 0 check (cost >= 0),
  residual_value      numeric(18,2) not null default 0 check (residual_value >= 0),
  life_months         int check (life_months between 1 and 1200),
  method              text not null default 'straight_line' check (method in ('straight_line', 'declining_balance', 'none')),
  db_factor           numeric(4,2) not null default 2 check (db_factor > 0 and db_factor <= 4),
  proration           text check (proration in ('next_month', 'same_month', 'daily')),   -- frozen when placed in service
  status              text not null default 'draft'
                        check (status in ('draft', 'in_service', 'fully_depreciated', 'disposed', 'written_off')),
  source_type         text not null default 'manual' check (source_type in ('manual', 'bill', 'opening', 'journal')),
  source_bill_line_id uuid references bill_lines(id),
  source_journal_id   uuid references journal_entries(id),
  capitalisation_entry_id uuid references journal_entries(id),
  opening_accum       numeric(18,2) not null default 0 check (opening_accum >= 0),   -- imported with the opening balances
  base_date           date,                                  -- month end the schedule restarts after (opening / change of estimate)
  base_accum          numeric(18,2) not null default 0,      -- accumulated depreciation at base_date
  accum_depreciation  numeric(18,2) not null default 0,      -- booked so far (opening + runs + disposal true-up)
  depreciated_to      date,                                  -- month end of the last run that included the asset
  disposed_on         date,
  reference           text,                                  -- paper file / invoice / contract reference
  notes               text,
  created_by          uuid default auth.uid(),
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  unique (org_id, code),
  foreign key (org_id, branch_id) references branches(org_id, id),
  constraint fixed_asset_residual check (residual_value <= cost),
  constraint fixed_asset_life check (method = 'none' or life_months is not null),
  constraint fixed_asset_in_service check (status = 'draft' or (in_service_date is not null and proration is not null and recognised_on is not null)),
  constraint fixed_asset_disposed check ((status in ('disposed', 'written_off')) = (disposed_on is not null))
);
create index on fixed_assets(org_id, status);
create index on fixed_assets(org_id, branch_id);
create index on fixed_assets(category_id);
create index on fixed_assets(source_bill_line_id) where source_bill_line_id is not null;
create index on fixed_assets(custodian_id) where custodian_id is not null;

create table asset_depreciation_runs (
  id                uuid primary key default gen_random_uuid(),
  org_id            uuid not null references organizations(id) on delete cascade,
  period            date not null check (extract(day from period) = 1),     -- first day of the month
  period_end        date not null,
  status            text not null default 'posted' check (status in ('posted', 'reversed')),
  journal_entry_id  uuid references journal_entries(id),                    -- null when nothing was due
  reversal_entry_id uuid references journal_entries(id),
  total             numeric(18,2) not null default 0,
  assets_count      int not null default 0,
  posted_by         uuid default auth.uid(),
  posted_at         timestamptz not null default now(),
  reversed_by       uuid,
  reversed_at       timestamptz
);
create unique index asset_depreciation_runs_one_posted on asset_depreciation_runs(org_id, period) where status = 'posted';

create table asset_depreciation_lines (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  run_id      uuid not null references asset_depreciation_runs(id) on delete cascade,
  asset_id    uuid not null references fixed_assets(id) on delete cascade,
  category_id uuid not null references asset_categories(id),
  branch_id   uuid not null,
  project_id  uuid references projects(id),
  period      date not null,
  period_end  date not null,
  amount      numeric(18,2) not null,
  accum_after numeric(18,2) not null,
  foreign key (org_id, branch_id) references branches(org_id, id)
);
create index on asset_depreciation_lines(run_id);
create index on asset_depreciation_lines(asset_id, period);

create table asset_disposals (
  id                  uuid primary key default gen_random_uuid(),
  org_id              uuid not null references organizations(id) on delete cascade,
  branch_id           uuid not null,
  asset_id            uuid not null unique references fixed_assets(id) on delete cascade,
  disposal_date       date not null,
  kind                text not null check (kind in ('sale', 'write_off')),
  proceeds            numeric(18,2) not null default 0 check (proceeds >= 0),
  proceeds_account_id uuid references accounts(id),
  invoice_id          uuid unique references invoices(id),
  cost                numeric(18,2) not null,
  accum_before        numeric(18,2) not null,          -- booked before the disposal
  dep_adjustment      numeric(18,2) not null,          -- true-up to the disposal date (may be negative)
  accum_removed       numeric(18,2) not null,          -- accum_before + dep_adjustment
  nbv                 numeric(18,2) not null,
  gain_loss           numeric(18,2) not null,          -- > 0 gain, < 0 loss
  journal_entry_id    uuid references journal_entries(id),
  reason              text,
  created_by          uuid default auth.uid(),
  created_at          timestamptz not null default now(),
  foreign key (org_id, branch_id) references branches(org_id, id)
);

create table asset_movements (
  id                uuid primary key default gen_random_uuid(),
  org_id            uuid not null references organizations(id) on delete cascade,
  asset_id          uuid not null references fixed_assets(id) on delete cascade,
  branch_id         uuid not null,                     -- the asset's branch after the movement
  movement_date     date not null,
  kind              text not null check (kind in ('capitalisation', 'opening', 'in_service', 'transfer', 'revision', 'disposal', 'write_off')),
  from_branch_id    uuid, to_branch_id uuid,
  from_custodian_id uuid, to_custodian_id uuid,
  from_project_id   uuid, to_project_id uuid,
  from_location     text, to_location text,
  amount            numeric(18,2),
  journal_entry_id  uuid references journal_entries(id),
  notes             text,
  created_by        uuid default auth.uid(),
  created_at        timestamptz not null default now(),
  foreign key (org_id, branch_id) references branches(org_id, id)
);
create index on asset_movements(asset_id, movement_date);

-- access: read by permission; every write goes through the functions below
select apply_org_policies('fixed_assets',             'assets.view', 'assets.manage');
select apply_org_policies('asset_depreciation_runs',  'assets.view', 'assets.depreciate');
select apply_org_policies('asset_depreciation_lines', 'assets.view', 'assets.depreciate');
select apply_org_policies('asset_disposals',          'assets.view', 'assets.manage');
select apply_org_policies('asset_movements',          'assets.view', 'assets.manage');
revoke insert, update, delete on fixed_assets, asset_depreciation_runs, asset_depreciation_lines, asset_disposals, asset_movements
  from anon, authenticated;
create trigger fixed_assets_upd_at before update on fixed_assets for each row execute function set_updated_at();
-- the branch: given, else the project's → the user's default → the company default (0037 / 0043)
create trigger fixed_assets_zbranch before insert or update of branch_id on fixed_assets for each row execute function doc_branch_fill();

-- branch scope (0043 pattern): restrictive read policy + *_zzscope write trigger. A depreciation run is
-- company-wide: its header is read by unrestricted users only, its lines by branch
do $$
declare r record;
begin
  for r in select * from (values
    ('fixed_assets', 'branch_id'), ('asset_depreciation_lines', 'branch_id'),
    ('asset_disposals', 'branch_id'), ('asset_movements', 'branch_id')
  ) as t(tbl, expr) loop
    execute format('create policy %1$s_branch_scope on %1$I as restrictive for all to authenticated
                      using ((select branch_scope()) is null or %2$s = any((select branch_scope())::uuid[]))
                      with check ((select branch_scope()) is null or %2$s = any((select branch_scope())::uuid[]))', r.tbl, r.expr);
    execute format('create trigger %1$s_zzscope before insert or update or delete on %1$I
                      for each row execute function branch_scope_guard(%2$L)', r.tbl, 'self');
  end loop;
end $$;
create policy asset_depreciation_runs_branch_scope on asset_depreciation_runs as restrictive for all to authenticated
  using ((select branch_scope()) is null) with check ((select branch_scope()) is null);

-- existing companies: settings + categories (new companies: seed_org_defaults below)
insert into asset_settings (org_id) select id from organizations on conflict do nothing;
select seed_asset_categories(id) from organizations;

-- ── 5. the depreciation schedule (pure; src/lib/assets.js mirrors it) ───
-- One row per month from the first depreciable month (or the month after
-- p_base_date) until fully depreciated or p_until: the month's amount and the
-- accumulated depreciation after it (base included).
--   u(k) = min(life, f + k) months used after the k-th month (k = 0 is the
--   first month; f = 1, or the in-service month's share of days for 'daily')
--   straight line: M = round((cost − residual − base) / (life − u(base)), 2),
--     amount = round(M × share, 2); the month reaching u = life takes the rest
--   declining balance: max(round(NBV × factor / life × share, 2),
--     round(rest / (life − u(k−1)) × share, 2)) — switching to straight line
--   never more than what is left above the residual
create or replace function asset_dep_schedule(p_cost numeric, p_residual numeric, p_life int, p_method text, p_db_factor numeric,
                                              p_in_service date, p_proration text, p_base_date date default null,
                                              p_base_accum numeric default 0, p_until date default null)
returns table (period date, amount numeric, accumulated numeric)
language plpgsql immutable set search_path = public as $$
declare
  v_total numeric := round(coalesce(p_cost, 0) - coalesce(p_residual, 0), 2);
  v_start date; v_f numeric := 1; v_dim int; v_k int; v_k0 int := 0; v_ub numeric := 0;
  v_acc numeric := 0; v_m numeric; v_u numeric; v_uprev numeric; v_frac numeric; v_amt numeric; v_rem numeric;
begin
  if p_method is null or p_method = 'none' or coalesce(p_life, 0) <= 0 or p_in_service is null or v_total <= 0 then return; end if;
  v_start := date_trunc('month', p_in_service)::date;
  if p_proration = 'next_month' then
    v_start := (v_start + interval '1 month')::date;
  elsif p_proration = 'daily' then
    v_dim := extract(day from (v_start + interval '1 month - 1 day'))::int;
    v_f := (v_dim - extract(day from p_in_service)::int + 1)::numeric / v_dim;
  end if;
  if p_base_date is not null then
    v_acc := round(coalesce(p_base_accum, 0), 2);
    v_k := (extract(year from p_base_date)::int * 12 + extract(month from p_base_date)::int)
         - (extract(year from v_start)::int * 12 + extract(month from v_start)::int);
    if v_k >= 0 then v_k0 := v_k + 1; v_ub := least(p_life, v_f + v_k); end if;
  end if;
  if v_acc >= v_total then return; end if;
  v_rem := p_life - v_ub;
  v_m := case when v_rem > 0 then round((v_total - v_acc) / v_rem, 2) else v_total - v_acc end;
  v_uprev := v_ub; v_k := v_k0;
  loop
    period := (v_start + make_interval(months => v_k))::date;
    exit when p_until is not null and period > p_until;
    v_frac := case when v_k = 0 then v_f else 1 end;
    v_u := least(p_life, v_f + v_k);
    if p_method = 'declining_balance' then
      v_amt := greatest(round((p_cost - v_acc) * coalesce(p_db_factor, 2) / p_life * v_frac, 2),
                        case when p_life - v_uprev > 0 then round((v_total - v_acc) / (p_life - v_uprev) * v_frac, 2) else v_total - v_acc end);
    else
      v_amt := round(v_m * v_frac, 2);
    end if;
    if v_u >= p_life or v_rem <= 0 or v_amt > v_total - v_acc then v_amt := v_total - v_acc; end if;
    v_acc := v_acc + v_amt;
    amount := v_amt; accumulated := v_acc;
    return next;
    exit when v_acc >= v_total;
    v_uprev := v_u; v_k := v_k + 1;
  end loop;
end $$;

-- expected accumulated depreciation of an asset at the end of the month p_period
create or replace function _asset_accum_end(a fixed_assets, p_period date)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(
    (select s.accumulated from public.asset_dep_schedule(a.cost, a.residual_value, a.life_months, a.method, a.db_factor, a.in_service_date,
                                                         a.proration, a.base_date, a.base_accum, date_trunc('month', p_period)::date) s
      order by s.period desc limit 1),
    case when a.base_date is not null then a.base_accum else 0 end)
$$;

-- expected accumulated depreciation of an asset on a disposal date, by its proration rule:
-- next_month charges the disposal month, same_month does not, daily charges its days
create or replace function _asset_accum_at(a fixed_assets, p_date date)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare v_m date := date_trunc('month', p_date)::date; v_prev numeric; v_amt numeric; v_dim int; v_first date;
begin
  if a.proration = 'next_month' then return _asset_accum_end(a, v_m); end if;
  v_prev := _asset_accum_end(a, (v_m - interval '1 month')::date);
  if a.proration = 'same_month' then return v_prev; end if;
  -- daily: the share of the month's amount for the days up to and including the disposal date
  select s.amount into v_amt
    from asset_dep_schedule(a.cost, a.residual_value, a.life_months, a.method, a.db_factor, a.in_service_date,
                            a.proration, a.base_date, a.base_accum, v_m) s where s.period = v_m;
  if v_amt is null then return v_prev; end if;
  v_dim := extract(day from (v_m + interval '1 month - 1 day'))::int;
  v_first := case when date_trunc('month', a.in_service_date) = v_m then a.in_service_date else v_m end;
  return v_prev + round(v_amt * ((p_date - v_first + 1)::numeric / (v_dim - extract(day from v_first)::int + 1)), 2);
end $$;

-- gl_post (0043) with the entry's branch given: module entries otherwise fall into the company's default
-- branch (0037 journal_entry_branch), which a branch-restricted user may not write to. Lines without a
-- branch take the entry's.
create or replace function _asset_gl_post(p_org uuid, p_branch uuid, p_date date, p_memo text,
                                          p_source_type text, p_source_id uuid, p_lines jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; l jsonb; v_acc uuid; i int := 0;
begin
  insert into journal_entries (org_id, branch_id, entry_date, memo, source_type, source_id)
  values (p_org, p_branch, p_date, p_memo, p_source_type, p_source_id) returning id into v_id;
  for l in select * from jsonb_array_elements(p_lines) loop
    if coalesce((l->>'debit')::numeric, 0) = 0 and coalesce((l->>'credit')::numeric, 0) = 0 then continue; end if;
    v_acc := nullif(l->>'account_id', '')::uuid;
    if v_acc is null then
      select id into v_acc from accounts where org_id = p_org and system_key = l->>'account_key';
      if v_acc is null then raise exception 'system account "%" is not configured', l->>'account_key'; end if;
    end if;
    i := i + 1;
    insert into journal_lines (entry_id, org_id, line_no, account_id, debit, credit, description, project_id, branch_id, counter_branch_id)
    values (v_id, p_org, i, v_acc,
            round(coalesce((l->>'debit')::numeric, 0), 2), round(coalesce((l->>'credit')::numeric, 0), 2),
            l->>'description', nullif(l->>'project_id','')::uuid,
            coalesce(nullif(l->>'branch_id','')::uuid, p_branch), nullif(l->>'counter_branch_id','')::uuid);
  end loop;
  perform _post_entry(v_id);
  return v_id;
end $$;

-- a journal line {account_id, debit | credit, …}; a negative amount flips to the other side
create or replace function _asset_line(p_account uuid, p_amount numeric, p_desc text, p_branch uuid, p_project uuid default null,
                                       p_counter uuid default null)
returns jsonb language sql immutable as $$
  select jsonb_strip_nulls(jsonb_build_object('account_id', p_account,
           'debit', case when p_amount > 0 then p_amount end, 'credit', case when p_amount < 0 then -p_amount end,
           'description', left(p_desc, 200), 'branch_id', p_branch, 'project_id', p_project, 'counter_branch_id', p_counter))
$$;

create or replace function _asset_closed(p_org uuid, p_date date)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from fiscal_periods where org_id = p_org and status = 'closed' and p_date between start_date and end_date)
$$;

-- an asset of the caller's company, locked; its branch must be allowed
create or replace function _asset_get(p_org uuid, p_asset uuid)
returns fixed_assets language plpgsql security definer set search_path = public as $$
declare a fixed_assets%rowtype;
begin
  select * into a from fixed_assets where id = p_asset and org_id = p_org for update;
  if not found or not branch_allowed(a.branch_id) then raise exception 'asset not found'; end if;
  return a;
end $$;

create or replace function _asset_category(p_org uuid, p_category uuid)
returns asset_categories language plpgsql stable security definer set search_path = public as $$
declare c asset_categories%rowtype;
begin
  select * into c from asset_categories where id = p_category and org_id = p_org;
  if not found then raise exception 'asset category not found'; end if;
  return c;
end $$;

create or replace function _asset_code(p_org uuid, p_branch uuid, p_code text)
returns text language plpgsql security definer set search_path = public as $$
declare v text := nullif(trim(p_code), '');
begin
  if v is not null then
    if exists (select 1 from fixed_assets where org_id = p_org and code = v) then raise exception 'asset code % already exists', v; end if;
    return v;
  end if;
  loop      -- auto code from the branch series, skipping codes typed by hand (0026)
    v := next_doc_number(p_org, 'FA', p_branch);
    exit when not exists (select 1 from fixed_assets where org_id = p_org and code = v);
  end loop;
  return v;
end $$;

-- ── 6. the register ─────────────────────────────────────────────────────
-- p { id, code, name_ar, name_en, category_id, serial_no, plate_no, location, custodian_id, branch_id, project_id,
--     acquisition_date, in_service_date, cost, residual_value, life_months, method, db_factor,
--     source_type (manual | journal), source_journal_id, reference, notes }
-- A draft takes everything (life / method / residual default from the category). An asset in service
-- changes its descriptive fields only — custodian, branch and project move through transfer_asset (history),
-- life and residual through revise_asset_estimate.
create or replace function save_fixed_asset(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('assets.manage'); a fixed_assets%rowtype; c asset_categories%rowtype;
  v_id uuid := nullif(p ->> 'id', '')::uuid; v_cost numeric; v_branch uuid; v_project uuid; v_src text;
begin
  if coalesce(trim(p ->> 'name_ar'), '') = '' then raise exception 'the asset name is required'; end if;
  if v_id is not null then
    a := _asset_get(v_org, v_id);
    if a.status <> 'draft' then
      update fixed_assets set name_ar = trim(p ->> 'name_ar'), name_en = nullif(trim(p ->> 'name_en'), ''),
             serial_no = nullif(trim(p ->> 'serial_no'), ''), plate_no = nullif(trim(p ->> 'plate_no'), ''),
             location = case when p ? 'location' then nullif(trim(p ->> 'location'), '') else location end,
             reference = nullif(trim(p ->> 'reference'), ''), notes = nullif(trim(p ->> 'notes'), '')
       where id = v_id;
      return v_id;
    end if;
  end if;
  c := _asset_category(v_org, nullif(p ->> 'category_id', '')::uuid);
  v_cost := round(coalesce(nullif(p ->> 'cost', '')::numeric, 0), 2);
  if v_cost < 0 then raise exception 'cost cannot be negative'; end if;
  v_project := nullif(p ->> 'project_id', '')::uuid;
  if v_project is not null and not exists (select 1 from projects where id = v_project and org_id = v_org) then raise exception 'project not found'; end if;
  if nullif(p ->> 'custodian_id', '') is not null
     and not exists (select 1 from employees where id = (p ->> 'custodian_id')::uuid and org_id = v_org) then
    raise exception 'custodian not found';
  end if;
  v_src := coalesce(nullif(p ->> 'source_type', ''), 'manual');
  if v_src not in ('manual', 'journal') then raise exception 'an asset from a bill or the opening balances is created by capitalisation or the import'; end if;
  if v_src = 'journal' and not exists (select 1 from journal_entries where id = nullif(p ->> 'source_journal_id', '')::uuid
                                         and org_id = v_org and status in ('posted', 'reversed')) then
    raise exception 'choose the posted journal entry that recorded the asset';
  end if;
  v_branch := coalesce(nullif(p ->> 'branch_id', '')::uuid, _resolve_branch(v_org, v_project));
  if v_id is null then
    insert into fixed_assets (org_id, branch_id, code, name_ar, category_id, method)     -- the update below fills the rest
    values (v_org, v_branch, _asset_code(v_org, v_branch, p ->> 'code'), trim(p ->> 'name_ar'), c.id, 'none') returning id into v_id;
  elsif nullif(trim(p ->> 'code'), '') is not null and trim(p ->> 'code') <> a.code then
    if exists (select 1 from fixed_assets where org_id = v_org and code = trim(p ->> 'code')) then raise exception 'asset code % already exists', trim(p ->> 'code'); end if;
    update fixed_assets set code = trim(p ->> 'code') where id = v_id;
  end if;
  update fixed_assets set
    name_ar = trim(p ->> 'name_ar'), name_en = nullif(trim(p ->> 'name_en'), ''), category_id = c.id,
    serial_no = nullif(trim(p ->> 'serial_no'), ''), plate_no = nullif(trim(p ->> 'plate_no'), ''), location = nullif(trim(p ->> 'location'), ''),
    custodian_id = nullif(p ->> 'custodian_id', '')::uuid, branch_id = v_branch, project_id = v_project,
    acquisition_date = nullif(p ->> 'acquisition_date', '')::date, in_service_date = nullif(p ->> 'in_service_date', '')::date,
    cost = v_cost,
    method = coalesce(nullif(p ->> 'method', ''), c.method),
    life_months = case when coalesce(nullif(p ->> 'method', ''), c.method) = 'none' then null
                       else coalesce(nullif(p ->> 'life_months', '')::int, c.life_months) end,
    residual_value = coalesce(round(nullif(p ->> 'residual_value', '')::numeric, 2), round(v_cost * c.residual_pct / 100, 2)),
    db_factor = coalesce(nullif(p ->> 'db_factor', '')::numeric, c.db_factor),
    source_type = v_src, source_journal_id = case when v_src = 'journal' then (p ->> 'source_journal_id')::uuid end,
    reference = nullif(trim(p ->> 'reference'), ''), notes = nullif(trim(p ->> 'notes'), '')
   where id = v_id;
  perform log_audit(v_org, 'asset.save', 'fixed_asset', v_id::text, jsonb_build_object('name', p ->> 'name_ar'));
  return v_id;
end $$;

-- draft → in service (the rule of proration is frozen on the asset). The register entry posts nothing:
-- a manual asset's cost is already in the ledger (link the journal), or comes from a bill by capitalisation.
create or replace function place_asset_in_service(p_asset uuid, p_date date default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('assets.manage'); a fixed_assets%rowtype;
begin
  a := _asset_get(v_org, p_asset);
  if a.status <> 'draft' then raise exception 'only a draft asset can be placed in service'; end if;
  a.in_service_date := coalesce(p_date, a.in_service_date);
  if a.in_service_date is null then raise exception 'enter the in-service date'; end if;
  if a.cost <= 0 then raise exception 'the asset cost must be above zero'; end if;
  if a.acquisition_date is not null and a.acquisition_date > a.in_service_date then raise exception 'the in-service date is before the acquisition date'; end if;
  update fixed_assets set status = 'in_service', in_service_date = a.in_service_date, proration = _asset_proration(v_org),
         recognised_on = coalesce(acquisition_date, a.in_service_date)
   where id = p_asset;
  insert into asset_movements (org_id, asset_id, branch_id, movement_date, kind, to_branch_id, to_custodian_id, to_project_id, to_location, amount)
  values (v_org, p_asset, a.branch_id, a.in_service_date, 'in_service', a.branch_id, a.custodian_id, a.project_id, a.location, a.cost);
  perform log_audit(v_org, 'asset.in_service', 'fixed_asset', p_asset::text, jsonb_build_object('date', a.in_service_date));
end $$;

create or replace function delete_fixed_asset(p_asset uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('assets.manage'); a fixed_assets%rowtype;
begin
  a := _asset_get(v_org, p_asset);
  if a.status <> 'draft' then raise exception 'only a draft asset can be deleted — dispose of or write off an asset in service'; end if;
  delete from fixed_assets where id = p_asset;
  perform log_audit(v_org, 'asset.delete', 'fixed_asset', p_asset::text, jsonb_build_object('code', a.code));
end $$;

-- «رسملة» of a posted vendor bill line.
-- p { bill_line_id, category_id, name_ar, name_en, amount (default: what is left of the line), date (of the
--     reclassification, default the bill date), in_service_date (default the bill date), serial_no, plate_no,
--     location, custodian_id, project_id (default the line's), life_months, residual_value, method, code }
create or replace function capitalize_bill_line(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('assets.manage'); l bill_lines%rowtype; b bills%rowtype; c asset_categories%rowtype;
  v_left numeric; v_amt numeric; v_date date; v_id uuid; v_je uuid; v_project uuid; v_line_project uuid; v_in date;
begin
  select * into l from bill_lines where id = nullif(p ->> 'bill_line_id', '')::uuid and org_id = v_org;
  if not found then raise exception 'bill line not found'; end if;
  select * into b from bills where id = l.bill_id for update;
  if b.status <> 'posted' then raise exception 'only a line of a posted bill can be capitalised'; end if;
  if not branch_allowed(b.branch_id) then raise exception 'bill line not found'; end if;
  c := _asset_category(v_org, nullif(p ->> 'category_id', '')::uuid);
  if not c.active then raise exception 'the asset category is inactive'; end if;
  if coalesce(trim(p ->> 'name_ar'), '') = '' then raise exception 'the asset name is required'; end if;
  v_left := l.line_net - coalesce((select sum(cost) from fixed_assets where source_bill_line_id = l.id), 0);
  v_amt := round(coalesce(nullif(p ->> 'amount', '')::numeric, v_left), 2);
  if v_amt <= 0 then raise exception 'the amount to capitalise must be above zero'; end if;
  if v_amt > v_left then raise exception 'the bill line has % left to capitalise (asked %)', v_left, v_amt; end if;
  v_date := coalesce(nullif(p ->> 'date', '')::date, b.bill_date);
  if v_date < b.bill_date then raise exception 'the capitalisation date is before the bill date'; end if;
  v_in := coalesce(nullif(p ->> 'in_service_date', '')::date, b.bill_date);
  v_line_project := coalesce(l.project_id, b.project_id);
  v_project := case when p ? 'project_id' then nullif(p ->> 'project_id', '')::uuid else v_line_project end;
  if v_project is not null and not exists (select 1 from projects where id = v_project and org_id = v_org) then raise exception 'project not found'; end if;

  insert into fixed_assets (org_id, branch_id, code, name_ar, name_en, category_id, serial_no, plate_no, location, custodian_id, project_id,
                            acquisition_date, in_service_date, recognised_on, cost, residual_value, life_months, method, db_factor, proration,
                            status, source_type, source_bill_line_id, reference)
  values (v_org, b.branch_id, _asset_code(v_org, b.branch_id, p ->> 'code'), trim(p ->> 'name_ar'), nullif(trim(p ->> 'name_en'), ''), c.id,
          nullif(trim(p ->> 'serial_no'), ''), nullif(trim(p ->> 'plate_no'), ''), nullif(trim(p ->> 'location'), ''),
          nullif(p ->> 'custodian_id', '')::uuid, v_project, b.bill_date, v_in, v_date, v_amt,
          coalesce(round(nullif(p ->> 'residual_value', '')::numeric, 2), round(v_amt * c.residual_pct / 100, 2)),
          case when coalesce(nullif(p ->> 'method', ''), c.method) = 'none' then null else coalesce(nullif(p ->> 'life_months', '')::int, c.life_months) end,
          coalesce(nullif(p ->> 'method', ''), c.method), c.db_factor, _asset_proration(v_org),
          'in_service', 'bill', l.id, coalesce(b.number, '') || coalesce(' / ' || b.vendor_ref, ''))
  returning id into v_id;

  -- the line was coded to an expense / cost account: move the amount to the asset cost account
  if l.account_id <> c.asset_account_id then
    v_je := _asset_gl_post(v_org, b.branch_id, v_date, 'رسملة أصل من فاتورة المورد ' || b.number, 'asset_capitalisation', v_id,
      jsonb_build_array(
        _asset_line(c.asset_account_id, v_amt, 'رسملة: ' || trim(p ->> 'name_ar'), b.branch_id),
        _asset_line(l.account_id, -v_amt, 'رسملة: ' || l.description, b.branch_id, v_line_project)));
    update fixed_assets set capitalisation_entry_id = v_je where id = v_id;
  end if;
  insert into asset_movements (org_id, asset_id, branch_id, movement_date, kind, to_branch_id, to_custodian_id, to_project_id, to_location,
                               amount, journal_entry_id, notes)
  values (v_org, v_id, b.branch_id, v_date, 'capitalisation', b.branch_id, nullif(p ->> 'custodian_id', '')::uuid, v_project,
          nullif(trim(p ->> 'location'), ''), v_amt, v_je, b.number);
  perform log_audit(v_org, 'asset.capitalise', 'fixed_asset', v_id::text,
                    jsonb_build_object('bill', b.number, 'bill_line_id', l.id, 'amount', v_amt, 'journal', v_je));
  perform emit_event(v_org, 'asset.capitalised', 'fixed_asset', v_id, jsonb_build_object('bill_id', b.id, 'amount', v_amt));
  return v_id;
end $$;

-- the posted bill lines on an account a category uses as its cost account, or on any line not fully
-- capitalised that the caller may want to capitalise (the bill screen)
create or replace function bill_lines_capitalisation(p_bill uuid)
returns table (bill_line_id uuid, capitalised numeric, remaining numeric, on_asset_account boolean, assets jsonb)
language sql stable security definer set search_path = public as $$
  select l.id, coalesce(s.amt, 0), l.line_net - coalesce(s.amt, 0),
         exists (select 1 from asset_categories c where c.org_id = l.org_id and c.asset_account_id = l.account_id),
         coalesce(s.list, '[]'::jsonb)
    from bill_lines l join bills b on b.id = l.bill_id
    left join lateral (select sum(a.cost) as amt, jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name_ar', a.name_ar, 'cost', a.cost) order by a.code) as list
                         from fixed_assets a where a.source_bill_line_id = l.id) s on true
   where b.id = p_bill and b.org_id = current_org_id() and branch_allowed(b.branch_id)
     and (has_perm('assets.view') or has_perm('finance.view'))
   order by l.line_no
$$;

-- Opening balances of existing assets (all-or-nothing). p_as_of: the month end the balances are at.
-- rows [{ code, name_ar, name_en, category_id, branch_id, project_id, custodian_id, serial_no, plate_no, location,
--         acquisition_date, in_service_date, cost, accumulated, residual_value, life_months, method }]
-- p_offset_account null: register only (the opening trial balance already carries cost and accumulated
-- depreciation); else one journal on p_as_of: Dr cost / Cr accumulated / Cr the offset account (NBV).
create or replace function import_opening_assets(p_as_of date, p_rows jsonb, p_offset_account uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('assets.manage'); r jsonb; i int := 0; v_err text[] := '{}'; c asset_categories%rowtype;
  v_cost numeric; v_acc numeric; v_res numeric; v_life int; v_method text; v_in date; v_branch uuid; v_id uuid; v_lines jsonb := '[]'::jsonb;
  v_codes text[] := '{}'; v_code text; v_je uuid; v_entry_branch uuid; x record;
begin
  if p_as_of is null or p_as_of <> (date_trunc('month', p_as_of) + interval '1 month - 1 day')::date then
    raise exception 'the opening date must be the last day of a month';
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'no rows to import'; end if;
  if p_offset_account is not null and not exists (select 1 from accounts where id = p_offset_account and org_id = v_org and not is_group) then
    raise exception 'offset account not found';
  end if;
  -- validate every row first: nothing is written when one row is wrong
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1;
    begin
      if coalesce(trim(r ->> 'name_ar'), '') = '' then raise exception 'the name is required'; end if;
      select * into c from asset_categories where id = nullif(r ->> 'category_id', '')::uuid and org_id = v_org;
      if not found then raise exception 'category not found'; end if;
      v_cost := round(nullif(r ->> 'cost', '')::numeric, 2); v_acc := round(coalesce(nullif(r ->> 'accumulated', '')::numeric, 0), 2);
      v_method := coalesce(nullif(r ->> 'method', ''), c.method);
      v_res := coalesce(round(nullif(r ->> 'residual_value', '')::numeric, 2), round(coalesce(v_cost, 0) * c.residual_pct / 100, 2));
      v_life := coalesce(nullif(r ->> 'life_months', '')::int, c.life_months);
      v_in := nullif(r ->> 'in_service_date', '')::date;
      if v_cost is null or v_cost <= 0 then raise exception 'the cost must be above zero'; end if;
      if v_acc < 0 then raise exception 'accumulated depreciation cannot be negative'; end if;
      if v_res < 0 or v_res > v_cost then raise exception 'the residual value must be between 0 and the cost'; end if;
      if v_acc > v_cost - v_res then raise exception 'accumulated depreciation % exceeds cost less residual %', v_acc, v_cost - v_res; end if;
      if v_method not in ('straight_line', 'declining_balance', 'none') then raise exception 'unknown method %', v_method; end if;
      if v_method <> 'none' and coalesce(v_life, 0) <= 0 then raise exception 'the useful life is required'; end if;
      if v_method = 'none' and v_acc > 0 then raise exception 'an asset that is not depreciated has no accumulated depreciation'; end if;
      if v_in is null or v_in > p_as_of then raise exception 'the in-service date is required and on or before the opening date'; end if;
      if nullif(r ->> 'branch_id', '') is not null and not exists (select 1 from branches where id = (r ->> 'branch_id')::uuid and org_id = v_org and active) then
        raise exception 'branch not found';
      end if;
      if nullif(r ->> 'project_id', '') is not null and not exists (select 1 from projects where id = (r ->> 'project_id')::uuid and org_id = v_org) then
        raise exception 'project not found';
      end if;
      if nullif(r ->> 'custodian_id', '') is not null and not exists (select 1 from employees where id = (r ->> 'custodian_id')::uuid and org_id = v_org) then
        raise exception 'custodian not found';
      end if;
      v_code := nullif(trim(r ->> 'code'), '');
      if v_code is not null and (v_code = any(v_codes) or exists (select 1 from fixed_assets where org_id = v_org and code = v_code)) then
        raise exception 'code % is used twice or already exists', v_code;
      end if;
      v_codes := v_codes || v_code;
      v_branch := coalesce(nullif(r ->> 'branch_id', '')::uuid, _resolve_branch(v_org, nullif(r ->> 'project_id', '')::uuid));
      if not branch_allowed(v_branch) then raise exception 'branch outside your access'; end if;
    exception when others then
      v_err := v_err || format('row %s: %s', i, sqlerrm);
    end;
  end loop;
  if cardinality(v_err) > 0 then
    raise exception 'opening assets not imported — % problem(s): %', cardinality(v_err), array_to_string(v_err[1:20], '; ');
  end if;

  for r in select * from jsonb_array_elements(p_rows) loop
    c := _asset_category(v_org, (r ->> 'category_id')::uuid);
    v_cost := round((r ->> 'cost')::numeric, 2); v_acc := round(coalesce(nullif(r ->> 'accumulated', '')::numeric, 0), 2);
    v_method := coalesce(nullif(r ->> 'method', ''), c.method);
    v_branch := coalesce(nullif(r ->> 'branch_id', '')::uuid, _resolve_branch(v_org, nullif(r ->> 'project_id', '')::uuid));
    insert into fixed_assets (org_id, branch_id, code, name_ar, name_en, category_id, serial_no, plate_no, location, custodian_id, project_id,
                              acquisition_date, in_service_date, recognised_on, cost, residual_value, life_months, method, db_factor, proration,
                              status, source_type, opening_accum, base_date, base_accum, accum_depreciation, depreciated_to)
    values (v_org, v_branch, _asset_code(v_org, v_branch, r ->> 'code'), trim(r ->> 'name_ar'), nullif(trim(r ->> 'name_en'), ''), c.id,
            nullif(trim(r ->> 'serial_no'), ''), nullif(trim(r ->> 'plate_no'), ''), nullif(trim(r ->> 'location'), ''),
            nullif(r ->> 'custodian_id', '')::uuid, nullif(r ->> 'project_id', '')::uuid,
            coalesce(nullif(r ->> 'acquisition_date', '')::date, (r ->> 'in_service_date')::date), (r ->> 'in_service_date')::date, p_as_of,
            v_cost, coalesce(round(nullif(r ->> 'residual_value', '')::numeric, 2), round(v_cost * c.residual_pct / 100, 2)),
            case when v_method = 'none' then null else coalesce(nullif(r ->> 'life_months', '')::int, c.life_months) end,
            v_method, c.db_factor, _asset_proration(v_org),
            'in_service', 'opening', v_acc, p_as_of, v_acc, v_acc, p_as_of)
    returning id into v_id;
    update fixed_assets set status = 'fully_depreciated' where id = v_id and method <> 'none' and accum_depreciation >= cost - residual_value;
    insert into asset_movements (org_id, asset_id, branch_id, movement_date, kind, to_branch_id, to_custodian_id, to_project_id, to_location, amount, notes)
    values (v_org, v_id, v_branch, p_as_of, 'opening', v_branch, nullif(r ->> 'custodian_id', '')::uuid, nullif(r ->> 'project_id', '')::uuid,
            nullif(trim(r ->> 'location'), ''), v_cost, 'مجمع الإهلاك الافتتاحي ' || to_char(v_acc, 'FM999,999,999,990.00'));
  end loop;

  if p_offset_account is not null then
    for x in select k.asset_account_id, k.accum_account_id, a.branch_id, sum(a.cost) as cost, sum(a.opening_accum) as acc
               from fixed_assets a join asset_categories k on k.id = a.category_id
              where a.org_id = v_org and a.source_type = 'opening' and a.base_date = p_as_of
                and a.created_at = now()                       -- the rows of this import (same transaction)
              group by 1, 2, 3 loop
      v_lines := v_lines || _asset_line(x.asset_account_id, x.cost, 'أرصدة افتتاحية — تكلفة الأصول', x.branch_id)
                         || case when x.acc > 0 then jsonb_build_array(_asset_line(x.accum_account_id, -x.acc, 'أرصدة افتتاحية — مجمع الإهلاك', x.branch_id)) else '[]'::jsonb end
                         || _asset_line(p_offset_account, -(x.cost - x.acc), 'أرصدة افتتاحية — الأصول الثابتة', x.branch_id);
    end loop;
    v_entry_branch := _resolve_branch(v_org);
    v_je := _asset_gl_post(v_org, v_entry_branch, p_as_of, 'الأرصدة الافتتاحية للأصول الثابتة', 'asset_opening', null, v_lines);
    update asset_movements m set journal_entry_id = v_je
      from fixed_assets a where a.id = m.asset_id and a.org_id = v_org and a.created_at = now() and m.kind = 'opening';
  end if;
  perform log_audit(v_org, 'asset.opening_import', 'fixed_asset', null,
                    jsonb_build_object('rows', i, 'as_of', p_as_of, 'journal', v_je));
  return i;
end $$;

-- ── 7. depreciation runs ────────────────────────────────────────────────
-- what the run for p_period books per asset: the expected accumulated depreciation at the month end
-- minus what is already booked (assets in service or fully depreciated; the caller's branches)
create or replace function _asset_run_lines(p_org uuid, p_period date)
returns table (asset_id uuid, code text, name_ar text, category_id uuid, category_name text, branch_id uuid, project_id uuid,
               expense_account_id uuid, accum_account_id uuid, accum_before numeric, amount numeric, accum_after numeric, nbv_after numeric)
language sql stable security definer set search_path = public as $$
  select a.id, a.code, a.name_ar, c.id, c.name_ar, a.branch_id, a.project_id, c.expense_account_id, c.accum_account_id,
         a.accum_depreciation, x.amt, a.accum_depreciation + x.amt, a.cost - a.accum_depreciation - x.amt
    from fixed_assets a join asset_categories c on c.id = a.category_id
   cross join lateral (select public._asset_accum_end(a, p_period) - a.accum_depreciation as amt) x
   where a.org_id = p_org and a.status in ('in_service', 'fully_depreciated') and a.method <> 'none'
     and a.in_service_date <= (p_period + interval '1 month - 1 day')::date
     and x.amt <> 0
   order by c.code, a.code
$$;

create or replace function _asset_period(p_date date)
returns date language plpgsql immutable as $$
begin
  if p_date is null then raise exception 'choose the month'; end if;
  return date_trunc('month', p_date)::date;
end $$;

-- preview (nothing is posted): one row per asset
create or replace function depreciation_preview(p_period date)
returns table (asset_id uuid, code text, name_ar text, category_id uuid, category_name text, branch_id uuid, project_id uuid,
               accum_before numeric, amount numeric, accum_after numeric, nbv_after numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('assets.view');
begin
  return query select l.asset_id, l.code, l.name_ar, l.category_id, l.category_name, l.branch_id, l.project_id,
                      l.accum_before, l.amount, l.accum_after, l.nbv_after
                 from _asset_run_lines(v_org, _asset_period(p_period)) l
                where branch_allowed(l.branch_id);
end $$;

-- post the month: one journal (Dr expense per category × branch × project / Cr accumulated per category ×
-- branch) dated the month end. A posted month returns its run (idempotent); runs go forward only.
create or replace function run_depreciation(p_period date)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('assets.depreciate'); v_p date := _asset_period(p_period); v_end date; v_run uuid; v_je uuid;
  v_lines jsonb := '[]'::jsonb; v_rows jsonb; v_total numeric; v_n int; x record; v_label text;
begin
  if branch_scope() is not null then
    raise exception 'a depreciation run covers the whole company — it needs access to every branch' using errcode = '42501';
  end if;
  v_end := (v_p + interval '1 month - 1 day')::date;
  perform pg_advisory_xact_lock(hashtext('asset_depreciation:' || v_org::text));
  select id into v_run from asset_depreciation_runs where org_id = v_org and period = v_p and status = 'posted';
  if found then return v_run; end if;                                   -- already posted: nothing more to book
  if exists (select 1 from asset_depreciation_runs where org_id = v_org and status = 'posted' and period > v_p) then
    raise exception 'a later depreciation run is posted — runs go forward only (reverse the later run first)';
  end if;
  if v_p > local_today() then raise exception 'cannot run depreciation for a future month'; end if;
  if _asset_closed(v_org, v_end) then raise exception 'period is closed for %', v_end; end if;
  v_label := to_char(v_p, 'YYYY-MM');

  select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb) into v_rows from _asset_run_lines(v_org, v_p) l;
  select coalesce(sum((e ->> 'amount')::numeric), 0), count(*) into v_total, v_n from jsonb_array_elements(v_rows) e;

  insert into asset_depreciation_runs (org_id, period, period_end, total, assets_count)
  values (v_org, v_p, v_end, v_total, v_n) returning id into v_run;

  if v_n > 0 then
    for x in select l.category_id, l.category_name, l.expense_account_id, l.branch_id, l.project_id, sum(l.amount) amt
               from jsonb_to_recordset(v_rows) as l(asset_id uuid, category_id uuid, category_name text, branch_id uuid, project_id uuid, expense_account_id uuid, accum_account_id uuid, amount numeric, accum_after numeric)
              group by 1, 2, 3, 4, 5 order by 2, 4, 5 loop
      v_lines := v_lines || _asset_line(x.expense_account_id, x.amt, 'إهلاك ' || x.category_name || ' — ' || v_label, x.branch_id, x.project_id);
    end loop;
    for x in select l.category_id, l.category_name, l.accum_account_id, l.branch_id, sum(l.amount) amt
               from jsonb_to_recordset(v_rows) as l(asset_id uuid, category_id uuid, category_name text, branch_id uuid, project_id uuid, expense_account_id uuid, accum_account_id uuid, amount numeric, accum_after numeric)
              group by 1, 2, 3, 4 order by 2, 4 loop
      v_lines := v_lines || _asset_line(x.accum_account_id, -x.amt, 'مجمع إهلاك ' || x.category_name || ' — ' || v_label, x.branch_id);
    end loop;
    v_je := _asset_gl_post(v_org, default_branch_id(v_org), v_end, 'إهلاك الأصول الثابتة لشهر ' || v_label, 'asset_depreciation', v_run, v_lines);
    update asset_depreciation_runs set journal_entry_id = v_je where id = v_run;

    insert into asset_depreciation_lines (org_id, run_id, asset_id, category_id, branch_id, project_id, period, period_end, amount, accum_after)
    select v_org, v_run, l.asset_id, l.category_id, l.branch_id, l.project_id, v_p, v_end, l.amount, l.accum_after
      from jsonb_to_recordset(v_rows) as l(asset_id uuid, category_id uuid, category_name text, branch_id uuid, project_id uuid, expense_account_id uuid, accum_account_id uuid, amount numeric, accum_after numeric);
    update fixed_assets a set accum_depreciation = l.accum_after, depreciated_to = v_end,
           status = case when a.accum_depreciation + l.amount >= a.cost - a.residual_value then 'fully_depreciated' else 'in_service' end
      from jsonb_to_recordset(v_rows) as l(asset_id uuid, category_id uuid, category_name text, branch_id uuid, project_id uuid, expense_account_id uuid, accum_account_id uuid, amount numeric, accum_after numeric)
     where a.id = l.asset_id;
  end if;
  perform log_audit(v_org, 'asset.depreciation_run', 'asset_depreciation_run', v_run::text,
                    jsonb_build_object('period', v_label, 'total', v_total, 'assets', v_n, 'journal', v_je));
  perform emit_event(v_org, 'asset.depreciation_posted', 'asset_depreciation_run', v_run, jsonb_build_object('period', v_label, 'total', v_total));
  return v_run;
end $$;

-- reverse the latest posted run (its journal is reversed on the same date — refused in a closed period)
create or replace function reverse_depreciation_run(p_run uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('assets.depreciate'); r asset_depreciation_runs%rowtype; v_rev uuid; v_prev date;
begin
  if branch_scope() is not null then
    raise exception 'a depreciation run covers the whole company — it needs access to every branch' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtext('asset_depreciation:' || v_org::text));
  select * into r from asset_depreciation_runs where id = p_run and org_id = v_org for update;
  if not found or r.status <> 'posted' then raise exception 'posted depreciation run not found'; end if;
  if exists (select 1 from asset_depreciation_runs where org_id = v_org and status = 'posted' and period > r.period) then
    raise exception 'only the latest depreciation run can be reversed';
  end if;
  if exists (select 1 from asset_depreciation_lines l join fixed_assets a on a.id = l.asset_id
              where l.run_id = p_run and (a.status in ('disposed', 'written_off')
                     or exists (select 1 from asset_movements m where m.asset_id = a.id and m.kind = 'revision' and m.created_at > r.posted_at))) then
    raise exception 'an asset of this run has since been disposed of or revised — the run can no longer be reversed';
  end if;
  if _asset_closed(v_org, r.period_end) then raise exception 'period is closed for %', r.period_end; end if;
  if r.journal_entry_id is not null then
    v_rev := _reverse_entry(r.journal_entry_id, r.period_end, 'عكس إهلاك الأصول الثابتة لشهر ' || to_char(r.period, 'YYYY-MM'));
  end if;
  update fixed_assets a set accum_depreciation = a.accum_depreciation - l.amount,
         status = case when a.status = 'fully_depreciated' and a.accum_depreciation - l.amount < a.cost - a.residual_value then 'in_service' else a.status end,
         depreciated_to = (select max(x.period_end) from asset_depreciation_lines x join asset_depreciation_runs xr on xr.id = x.run_id
                            where x.asset_id = a.id and xr.status = 'posted' and xr.id <> p_run)
    from asset_depreciation_lines l where l.run_id = p_run and a.id = l.asset_id;
  -- an opening asset falls back to its opening date
  update fixed_assets a set depreciated_to = a.base_date
    from asset_depreciation_lines l where l.run_id = p_run and a.id = l.asset_id and a.depreciated_to is null and a.base_date is not null;
  update asset_depreciation_runs set status = 'reversed', reversal_entry_id = v_rev, reversed_by = auth.uid(), reversed_at = now() where id = p_run;
  perform log_audit(v_org, 'asset.depreciation_reverse', 'asset_depreciation_run', p_run::text,
                    jsonb_build_object('period', to_char(r.period, 'YYYY-MM'), 'reversal', v_rev));
  return v_rev;
end $$;

-- the runs (unrestricted users; a restricted user sees the lines of their branches on each asset)
create or replace function depreciation_runs()
returns table (id uuid, period date, period_end date, status text, total numeric, assets_count int, journal_entry_id uuid,
               journal_number text, reversal_entry_id uuid, posted_at timestamptz, is_latest boolean)
language sql stable security definer set search_path = public as $$
  select r.id, r.period, r.period_end, r.status, r.total, r.assets_count, r.journal_entry_id, je.number, r.reversal_entry_id, r.posted_at,
         r.status = 'posted' and not exists (select 1 from asset_depreciation_runs x where x.org_id = r.org_id and x.status = 'posted' and x.period > r.period)
    from asset_depreciation_runs r left join journal_entries je on je.id = r.journal_entry_id
   where r.org_id = current_org_id() and has_perm('assets.view') and branch_scope() is null
   order by r.period desc, r.posted_at desc
$$;

-- ── 8. disposal, sale, write-off ────────────────────────────────────────
-- the figures of a disposal on p_date (also the preview): depreciation is trued up to the date first
create or replace function _asset_disposal_figures(a fixed_assets, p_date date, p_proceeds numeric)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_exp numeric; v_adj numeric; v_acc numeric;
begin
  v_exp := case when a.method = 'none' then a.accum_depreciation else greatest(_asset_accum_at(a, p_date), case when a.base_date is not null then a.base_accum else 0 end) end;
  -- never above cost less residual, never a true-up below what an opening balance already carried
  v_exp := least(v_exp, a.cost - a.residual_value);
  if a.method <> 'none' and a.base_date is not null and p_date <= a.base_date then v_exp := a.accum_depreciation; end if;
  v_adj := v_exp - a.accum_depreciation;
  v_acc := a.accum_depreciation + v_adj;
  return jsonb_build_object('cost', a.cost, 'accum_before', a.accum_depreciation, 'dep_adjustment', v_adj, 'accum', v_acc,
                            'nbv', a.cost - v_acc, 'proceeds', coalesce(p_proceeds, 0), 'gain_loss', coalesce(p_proceeds, 0) - (a.cost - v_acc));
end $$;

create or replace function asset_disposal_preview(p_asset uuid, p_date date, p_proceeds numeric default 0)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('assets.view'); a fixed_assets%rowtype;
begin
  select * into a from fixed_assets where id = p_asset and org_id = v_org;
  if not found or not branch_allowed(a.branch_id) then raise exception 'asset not found'; end if;
  if a.status not in ('in_service', 'fully_depreciated') then raise exception 'only an asset in service can be disposed of'; end if;
  return _asset_disposal_figures(a, p_date, p_proceeds);
end $$;

-- p { asset_id, date, kind: sale | write_off, proceeds, proceeds_account_id (cash / bank …), invoice_id (a sales
--     invoice whose lines credit the asset sale clearing account: the proceeds are those lines' net), reason }
-- Journal (asset's branch; the expense keeps the asset's project):
--   true-up    Dr depreciation expense / Cr accumulated (or the reverse when negative)
--   removal    Dr accumulated depreciation, Dr proceeds account, Dr loss | Cr asset cost, Cr gain
create or replace function dispose_asset(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('assets.manage'); a fixed_assets%rowtype; c asset_categories%rowtype; v_date date; v_kind text;
  v_proceeds numeric; v_acc_id uuid; v_inv invoices%rowtype; v_fig jsonb; v_id uuid := gen_random_uuid(); v_je uuid; v_lines jsonb;
  v_adj numeric; v_accum numeric; v_gl numeric; v_desc text;
begin
  a := _asset_get(v_org, nullif(p ->> 'asset_id', '')::uuid);
  if a.status not in ('in_service', 'fully_depreciated') then raise exception 'only an asset in service can be disposed of'; end if;
  c := _asset_category(v_org, a.category_id);
  v_date := nullif(p ->> 'date', '')::date;
  v_kind := coalesce(nullif(p ->> 'kind', ''), 'sale');
  if v_date is null then raise exception 'enter the disposal date'; end if;
  if v_kind not in ('sale', 'write_off') then raise exception 'unknown disposal kind: %', v_kind; end if;
  if v_date < a.in_service_date or v_date < a.recognised_on then raise exception 'the disposal date is before the asset was in service'; end if;
  if _asset_closed(v_org, v_date) then raise exception 'period is closed for %', v_date; end if;
  v_proceeds := round(coalesce(nullif(p ->> 'proceeds', '')::numeric, 0), 2);
  if nullif(p ->> 'invoice_id', '') is not null then
    if v_kind <> 'sale' then raise exception 'a write-off has no sales invoice'; end if;
    select * into v_inv from invoices where id = (p ->> 'invoice_id')::uuid and org_id = v_org;
    if not found or v_inv.status <> 'issued' or v_inv.doc_type <> 'invoice' then raise exception 'issued sales invoice not found'; end if;
    if exists (select 1 from asset_disposals where invoice_id = v_inv.id) then raise exception 'this invoice is already linked to a disposal'; end if;
    select id into v_acc_id from accounts where org_id = v_org and system_key = 'asset_sale_clearing';
    select coalesce(sum(l.line_net), 0) into v_proceeds from invoice_lines l left join items it on it.id = l.item_id
     where l.invoice_id = v_inv.id and coalesce(l.revenue_account_id, it.revenue_account_id) = v_acc_id;
    if v_proceeds <= 0 then raise exception 'the invoice has no line on the asset sale clearing account'; end if;
  else
    v_acc_id := nullif(p ->> 'proceeds_account_id', '')::uuid;
    if v_proceeds < 0 then raise exception 'proceeds cannot be negative'; end if;
    if v_kind = 'write_off' and v_proceeds > 0 then raise exception 'a write-off has no proceeds — record a sale'; end if;
    if v_proceeds > 0 and not exists (select 1 from accounts where id = v_acc_id and org_id = v_org and not is_group and active) then
      raise exception 'choose the account that received the proceeds';
    end if;
  end if;

  v_fig := _asset_disposal_figures(a, v_date, v_proceeds);
  v_adj := (v_fig ->> 'dep_adjustment')::numeric; v_accum := (v_fig ->> 'accum')::numeric; v_gl := (v_fig ->> 'gain_loss')::numeric;
  v_desc := a.code || ' ' || a.name_ar;
  v_lines := jsonb_build_array(
    _asset_line(c.expense_account_id, v_adj, 'إهلاك حتى تاريخ الاستبعاد: ' || v_desc, a.branch_id, a.project_id),
    _asset_line(c.accum_account_id, -v_adj, 'إهلاك حتى تاريخ الاستبعاد: ' || v_desc, a.branch_id),
    _asset_line(c.accum_account_id, v_accum, 'استبعاد مجمع إهلاك: ' || v_desc, a.branch_id),
    _asset_line(c.asset_account_id, -a.cost, 'استبعاد تكلفة: ' || v_desc, a.branch_id),
    _asset_line(v_acc_id, v_proceeds, 'متحصلات بيع: ' || v_desc, a.branch_id),
    _asset_line((select id from accounts where org_id = v_org and system_key = case when v_gl > 0 then 'asset_disposal_gain' else 'asset_disposal_loss' end),
                -v_gl, case when v_gl > 0 then 'ربح بيع أصل: ' when v_kind = 'write_off' then 'شطب أصل: ' else 'خسارة بيع أصل: ' end || v_desc, a.branch_id, a.project_id));
  v_je := _asset_gl_post(v_org, a.branch_id, v_date,
            case v_kind when 'sale' then 'بيع أصل ثابت ' else 'شطب أصل ثابت ' end || a.code || coalesce(' — فاتورة ' || v_inv.number, ''),
            'asset_disposal', v_id, v_lines);

  insert into asset_disposals (id, org_id, branch_id, asset_id, disposal_date, kind, proceeds, proceeds_account_id, invoice_id, cost,
                               accum_before, dep_adjustment, accum_removed, nbv, gain_loss, journal_entry_id, reason)
  values (v_id, v_org, a.branch_id, a.id, v_date, v_kind, v_proceeds, case when v_proceeds > 0 then v_acc_id end, v_inv.id, a.cost,
          a.accum_depreciation, v_adj, v_accum, a.cost - v_accum, v_gl, v_je, nullif(trim(p ->> 'reason'), ''));
  update fixed_assets set status = case v_kind when 'sale' then 'disposed' else 'written_off' end, disposed_on = v_date,
         accum_depreciation = v_accum
   where id = a.id;
  insert into asset_movements (org_id, asset_id, branch_id, movement_date, kind, from_branch_id, from_custodian_id, from_project_id, from_location,
                               amount, journal_entry_id, notes)
  values (v_org, a.id, a.branch_id, v_date, case v_kind when 'sale' then 'disposal' else 'write_off' end, a.branch_id, a.custodian_id,
          a.project_id, a.location, v_proceeds, v_je, nullif(trim(p ->> 'reason'), ''));
  perform log_audit(v_org, 'asset.dispose', 'fixed_asset', a.id::text, v_fig || jsonb_build_object('kind', v_kind, 'journal', v_je));
  perform emit_event(v_org, 'asset.disposed', 'fixed_asset', a.id, v_fig || jsonb_build_object('kind', v_kind));
  return v_id;
end $$;

-- ── 9. transfers (branch / custodian / project / location) and change of estimate ─
-- p { asset_id, date, branch_id, custodian_id, project_id, location, notes } — the keys given change.
-- A branch move carries cost and accumulated depreciation to the new branch through «جاري الفروع»
-- (0043), so each branch keeps balancing: old branch Cr cost / Dr accumulated / Dr inter-branch (NBV),
-- new branch Dr cost / Cr accumulated / Cr inter-branch. Later depreciation follows the new values.
create or replace function transfer_asset(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('assets.manage'); a fixed_assets%rowtype; c asset_categories%rowtype; v_date date; v_je uuid; v_id uuid;
  v_branch uuid; v_cust uuid; v_project uuid; v_loc text; v_ib uuid; v_nbv numeric; v_desc text;
begin
  a := _asset_get(v_org, nullif(p ->> 'asset_id', '')::uuid);
  if a.status not in ('draft', 'in_service', 'fully_depreciated') then raise exception 'a disposed asset cannot be transferred'; end if;
  c := _asset_category(v_org, a.category_id);
  v_date := coalesce(nullif(p ->> 'date', '')::date, local_today());
  v_branch := case when p ? 'branch_id' then coalesce(nullif(p ->> 'branch_id', '')::uuid, a.branch_id) else a.branch_id end;
  v_cust := case when p ? 'custodian_id' then nullif(p ->> 'custodian_id', '')::uuid else a.custodian_id end;
  v_project := case when p ? 'project_id' then nullif(p ->> 'project_id', '')::uuid else a.project_id end;
  v_loc := case when p ? 'location' then nullif(trim(p ->> 'location'), '') else a.location end;
  if (v_branch, v_cust, v_project, v_loc) is not distinct from (a.branch_id, a.custodian_id, a.project_id, a.location) then
    raise exception 'nothing to transfer — choose a new branch, custodian, project or location';
  end if;
  if not exists (select 1 from branches where id = v_branch and org_id = v_org and active) then raise exception 'branch not found or inactive'; end if;
  if v_cust is not null and not exists (select 1 from employees where id = v_cust and org_id = v_org) then raise exception 'custodian not found'; end if;
  if v_project is not null and not exists (select 1 from projects where id = v_project and org_id = v_org) then raise exception 'project not found'; end if;
  if a.status <> 'draft' and v_date < a.recognised_on then raise exception 'the transfer date is before the asset was recognised'; end if;

  if v_branch <> a.branch_id and a.status <> 'draft' then
    if _asset_closed(v_org, v_date) then raise exception 'period is closed for %', v_date; end if;
    select id into v_ib from accounts where org_id = v_org and system_key = 'inter_branch';
    v_nbv := a.cost - a.accum_depreciation; v_desc := 'نقل أصل ' || a.code || ' بين الفروع';
    v_je := _asset_gl_post(v_org, a.branch_id, v_date, v_desc, 'asset_transfer', a.id, jsonb_build_array(
      _asset_line(c.asset_account_id, -a.cost, v_desc, a.branch_id),
      _asset_line(c.accum_account_id, a.accum_depreciation, v_desc, a.branch_id),
      _asset_line(v_ib, v_nbv, v_desc, a.branch_id, null, v_branch),
      _asset_line(c.asset_account_id, a.cost, v_desc, v_branch),
      _asset_line(c.accum_account_id, -a.accum_depreciation, v_desc, v_branch),
      _asset_line(v_ib, -v_nbv, v_desc, v_branch, null, a.branch_id)));
  end if;
  update fixed_assets set branch_id = v_branch, custodian_id = v_cust, project_id = v_project, location = v_loc where id = a.id;
  insert into asset_movements (org_id, asset_id, branch_id, movement_date, kind, from_branch_id, to_branch_id, from_custodian_id, to_custodian_id,
                               from_project_id, to_project_id, from_location, to_location, amount, journal_entry_id, notes)
  values (v_org, a.id, v_branch, v_date, 'transfer', a.branch_id, v_branch, a.custodian_id, v_cust, a.project_id, v_project, a.location, v_loc,
          case when v_je is not null then a.cost - a.accum_depreciation end, v_je, nullif(trim(p ->> 'notes'), ''))
  returning id into v_id;
  perform log_audit(v_org, 'asset.transfer', 'fixed_asset', a.id::text,
                    jsonb_build_object('branch', v_branch, 'custodian', v_cust, 'project', v_project, 'location', v_loc, 'journal', v_je));
  return v_id;
end $$;

-- change of estimate (prospective): new total life and / or residual; the schedule restarts from what is
-- booked at the last run (IAS 8 — no catch-up of earlier months)
create or replace function revise_asset_estimate(p_asset uuid, p_life_months int, p_residual numeric, p_notes text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('assets.manage'); a fixed_assets%rowtype; v_base date;
begin
  a := _asset_get(v_org, p_asset);
  if a.status not in ('in_service', 'fully_depreciated') or a.method = 'none' then raise exception 'only a depreciated asset in service can be revised'; end if;
  if coalesce(p_life_months, 0) < 1 then raise exception 'the useful life must be at least one month'; end if;
  if p_residual is null or p_residual < 0 or p_residual > a.cost - a.accum_depreciation then
    raise exception 'the residual value must be between 0 and the net book value';
  end if;
  v_base := coalesce(a.depreciated_to, a.base_date);
  update fixed_assets set life_months = p_life_months, residual_value = round(p_residual, 2),
         base_date = v_base, base_accum = case when v_base is not null then accum_depreciation else 0 end,
         status = case when accum_depreciation >= cost - round(p_residual, 2) then 'fully_depreciated' else 'in_service' end
   where id = a.id;
  insert into asset_movements (org_id, asset_id, branch_id, movement_date, kind, amount, notes)
  values (v_org, a.id, a.branch_id, coalesce(v_base, local_today()), 'revision', a.accum_depreciation,
          format('العمر %s ← %s شهراً، الخردة %s ← %s%s', p_life_months, a.life_months, round(p_residual, 2), a.residual_value,
                 coalesce(' — ' || nullif(trim(p_notes), ''), '')));
  perform log_audit(v_org, 'asset.revise', 'fixed_asset', a.id::text,
                    jsonb_build_object('life', p_life_months, 'residual', p_residual, 'base_date', v_base));
end $$;

-- ── 10. reports ─────────────────────────────────────────────────────────
-- held on p_date: in the books (an opening asset from the start of any report reaching its opening date)
-- and not disposed of yet
create or replace function _asset_held(a fixed_assets, p_date date, p_report_to date default null)
returns boolean language sql stable as $$
  select a.status <> 'draft'
     and (a.recognised_on <= p_date or (a.source_type = 'opening' and a.recognised_on <= coalesce(p_report_to, p_date)))
     and (a.disposed_on is null or a.disposed_on > p_date)
$$;

-- accumulated depreciation booked on p_date: opening + posted runs to that month end + disposal true-up
create or replace function _asset_accum_asof(a fixed_assets, p_date date)
returns numeric language sql stable security definer set search_path = public as $$
  select case when a.status = 'draft' then 0 else
           a.opening_accum
           + coalesce((select sum(l.amount) from public.asset_depreciation_lines l join public.asset_depreciation_runs r on r.id = l.run_id
                        where l.asset_id = a.id and r.status = 'posted' and l.period_end <= p_date), 0)
           + coalesce((select d.dep_adjustment from public.asset_disposals d where d.asset_id = a.id and d.disposal_date <= p_date), 0) end
$$;

-- the register with NBV on a date (default today); held = in the books on that date
create or replace function asset_register(p_as_of date default null)
returns table (id uuid, code text, name_ar text, name_en text, category_id uuid, category_code text, category_name text,
               branch_id uuid, project_id uuid, project_name text, custodian_id uuid, custodian_name text, location text,
               serial_no text, plate_no text, acquisition_date date, in_service_date date, source_type text, method text,
               life_months int, residual_value numeric, status text, held boolean, cost numeric, accum numeric, nbv numeric,
               disposed_on date, depreciated_to date, track_custodian boolean)
language sql stable security definer set search_path = public as $$
  with d as (select coalesce(p_as_of, local_today()) as d)
  select a.id, a.code, a.name_ar, a.name_en, c.id, c.code, c.name_ar, a.branch_id, a.project_id, p.name_ar,
         a.custodian_id, nullif(trim(coalesce(e.first_name_ar, '') || ' ' || coalesce(e.last_name_ar, '')), ''), a.location,
         a.serial_no, a.plate_no, a.acquisition_date, a.in_service_date, a.source_type, a.method, a.life_months, a.residual_value,
         a.status, h.held, case when h.held then a.cost else 0 end, case when h.held then x.acc else 0 end,
         case when h.held then a.cost - x.acc else 0 end, a.disposed_on, a.depreciated_to, c.track_custodian
    from fixed_assets a cross join d
    join asset_categories c on c.id = a.category_id
    left join projects p on p.id = a.project_id
    left join employees e on e.id = a.custodian_id
   cross join lateral (select public._asset_held(a, d.d) as held) h
   cross join lateral (select public._asset_accum_asof(a, d.d) as acc) x
   where a.org_id = current_org_id() and has_perm('assets.view') and branch_allowed(a.branch_id)
   order by a.code
$$;

-- one asset's depreciation: what is booked (opening, runs, disposal true-up), then the projection
create or replace function asset_schedule(p_asset uuid)
returns table (period date, kind text, amount numeric, accumulated numeric, nbv numeric, journal_entry_id uuid, journal_number text)
language plpgsql stable security definer set search_path = public as $$
declare a fixed_assets%rowtype; s record; v_prev numeric; v_last date;
begin
  if not has_perm('assets.view') then raise exception 'permission denied: assets.view' using errcode = '42501'; end if;
  select * into a from fixed_assets where id = p_asset and org_id = current_org_id();
  if not found or not branch_allowed(a.branch_id) then raise exception 'asset not found'; end if;
  if a.source_type = 'opening' then
    period := date_trunc('month', a.base_date)::date; kind := 'opening'; amount := a.opening_accum; accumulated := a.opening_accum;
    nbv := a.cost - a.opening_accum; journal_entry_id := null; journal_number := null;
    return next;
  end if;
  for s in select l.period, l.amount, l.accum_after, r.journal_entry_id, je.number
             from asset_depreciation_lines l join asset_depreciation_runs r on r.id = l.run_id
             left join journal_entries je on je.id = r.journal_entry_id
            where l.asset_id = a.id and r.status = 'posted' order by l.period loop
    period := s.period; kind := 'booked'; amount := s.amount; accumulated := s.accum_after; nbv := a.cost - s.accum_after;
    journal_entry_id := s.journal_entry_id; journal_number := s.number;
    return next;
  end loop;
  if a.status in ('disposed', 'written_off') then
    select d.disposal_date, d.dep_adjustment, d.accum_removed, d.journal_entry_id, je.number into s
      from asset_disposals d left join journal_entries je on je.id = d.journal_entry_id where d.asset_id = a.id;
    period := date_trunc('month', s.disposal_date)::date; kind := 'disposal'; amount := s.dep_adjustment; accumulated := s.accum_removed;
    nbv := a.cost - s.accum_removed; journal_entry_id := s.journal_entry_id; journal_number := s.number;
    return next;
    return;
  end if;
  if a.status = 'draft' and a.in_service_date is null then return; end if;
  if a.status = 'draft' then a.proration := _asset_proration(a.org_id); end if;
  -- projection: the expected accumulated depreciation month by month; the first month catches up anything not booked
  v_prev := a.accum_depreciation;
  v_last := coalesce(a.depreciated_to, a.base_date);
  for s in select x.period, x.accumulated from asset_dep_schedule(a.cost, a.residual_value, a.life_months, a.method, a.db_factor,
                                                                    a.in_service_date, a.proration, a.base_date, a.base_accum) x
            where v_last is null or x.period > v_last order by x.period loop
    continue when s.accumulated <= v_prev;
    period := s.period; kind := 'projected'; amount := s.accumulated - v_prev; accumulated := s.accumulated; nbv := a.cost - s.accumulated;
    journal_entry_id := null; journal_number := null;
    v_prev := s.accumulated;
    return next;
  end loop;
end $$;

-- one asset with its names, history and disposal (the detail screen)
create or replace function asset_detail(p_asset uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a fixed_assets%rowtype;
begin
  if not has_perm('assets.view') then raise exception 'permission denied: assets.view' using errcode = '42501'; end if;
  select * into a from fixed_assets where id = p_asset and org_id = current_org_id();
  if not found or not branch_allowed(a.branch_id) then raise exception 'asset not found'; end if;
  return to_jsonb(a) || jsonb_build_object(
    'category', (select jsonb_build_object('id', c.id, 'code', c.code, 'name_ar', c.name_ar, 'name_en', c.name_en, 'method', c.method,
                                           'track_custodian', c.track_custodian) from asset_categories c where c.id = a.category_id),
    'project_name', (select name_ar from projects where id = a.project_id),
    'custodian_name', (select trim(first_name_ar || ' ' || last_name_ar) from employees where id = a.custodian_id),
    'proration_effective', coalesce(a.proration, _asset_proration(a.org_id)),
    'bill', (select jsonb_build_object('id', b.id, 'number', b.number, 'line', l.description)
               from bill_lines l join bills b on b.id = l.bill_id where l.id = a.source_bill_line_id),
    'source_journal_number', (select number from journal_entries where id = a.source_journal_id),
    'capitalisation_number', (select number from journal_entries where id = a.capitalisation_entry_id),
    'disposal', (select to_jsonb(d) || jsonb_build_object('journal_number', je.number, 'invoice_number', i.number)
                   from asset_disposals d left join journal_entries je on je.id = d.journal_entry_id left join invoices i on i.id = d.invoice_id
                  where d.asset_id = a.id),
    'movements', coalesce((select jsonb_agg(to_jsonb(m) || jsonb_build_object(
        'journal_number', je.number,
        'from_branch', (select name_ar from branches where id = m.from_branch_id), 'to_branch', (select name_ar from branches where id = m.to_branch_id),
        'from_custodian', (select trim(first_name_ar || ' ' || last_name_ar) from employees where id = m.from_custodian_id),
        'to_custodian', (select trim(first_name_ar || ' ' || last_name_ar) from employees where id = m.to_custodian_id),
        'from_project', (select name_ar from projects where id = m.from_project_id), 'to_project', (select name_ar from projects where id = m.to_project_id))
        order by m.movement_date, m.created_at)
      from asset_movements m left join journal_entries je on je.id = m.journal_entry_id where m.asset_id = a.id), '[]'::jsonb));
end $$;

-- movement report per category for p_from..p_to (what auditors and the Qawaem PP&E note ask for):
-- cost: opening + additions − disposals = closing; accumulated depreciation: opening + charge − disposals = closing
create or replace function asset_movement_report(p_from date, p_to date)
returns table (category_id uuid, code text, name_ar text, name_en text,
               cost_open numeric, additions numeric, disposals numeric, cost_close numeric,
               accum_open numeric, charge numeric, accum_disposals numeric, accum_close numeric,
               nbv_open numeric, nbv_close numeric, assets_close int)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('assets.view');
begin
  if p_from is null or p_to is null or p_to < p_from then raise exception 'choose a valid period'; end if;
  return query
  with a as (select f.* from fixed_assets f where f.org_id = v_org and f.status <> 'draft' and branch_allowed(f.branch_id)),
  per as (
    select a.category_id as cat,
           sum(case when _asset_held(a, p_from - 1, p_to) then a.cost else 0 end) as c_open,
           sum(case when a.source_type <> 'opening' and a.recognised_on between p_from and p_to then a.cost else 0 end) as c_add,
           sum(case when a.disposed_on between p_from and p_to then a.cost else 0 end) as c_disp,
           sum(case when _asset_held(a, p_to) then a.cost else 0 end) as c_close,
           sum(case when _asset_held(a, p_from - 1, p_to) then _asset_accum_asof(a, p_from - 1) else 0 end) as a_open,
           sum(coalesce((select sum(l.amount) from asset_depreciation_lines l join asset_depreciation_runs r on r.id = l.run_id
                          where l.asset_id = a.id and r.status = 'posted' and l.period_end between p_from and p_to), 0)
               + coalesce((select d.dep_adjustment from asset_disposals d where d.asset_id = a.id and d.disposal_date between p_from and p_to), 0)) as a_charge,
           sum(coalesce((select d.accum_removed from asset_disposals d where d.asset_id = a.id and d.disposal_date between p_from and p_to), 0)) as a_disp,
           sum(case when _asset_held(a, p_to) then _asset_accum_asof(a, p_to) else 0 end) as a_close,
           count(*) filter (where _asset_held(a, p_to))::int as n
      from a group by a.category_id)
  select c.id, c.code, c.name_ar, c.name_en, coalesce(per.c_open, 0), coalesce(per.c_add, 0), coalesce(per.c_disp, 0), coalesce(per.c_close, 0),
         coalesce(per.a_open, 0), coalesce(per.a_charge, 0), coalesce(per.a_disp, 0), coalesce(per.a_close, 0),
         coalesce(per.c_open, 0) - coalesce(per.a_open, 0), coalesce(per.c_close, 0) - coalesce(per.a_close, 0), coalesce(per.n, 0)
    from asset_categories c left join per on per.cat = c.id
   where c.org_id = v_org and (per.cat is not null or c.active)
   order by c.code;
end $$;

-- the register against the ledger on a date, per account (cost accounts: debit balance; accumulated
-- depreciation: credit balance). A difference means postings to the account outside the register
-- (or an asset recorded in the register only).
create or replace function asset_gl_reconciliation(p_as_of date default null)
returns table (account_id uuid, code text, name_ar text, kind text, register numeric, ledger numeric, difference numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('assets.view'); v_d date := coalesce(p_as_of, local_today()); v_s uuid[] := branch_scope();
begin
  return query
  with acc as (
    select distinct c.asset_account_id as id, 'cost'::text as k from asset_categories c where c.org_id = v_org
    union select distinct c.accum_account_id, 'accum' from asset_categories c where c.org_id = v_org and c.accum_account_id is not null),
  reg as (
    select c.asset_account_id as id, 'cost'::text as k, sum(a.cost) as amt
      from fixed_assets a join asset_categories c on c.id = a.category_id
     where a.org_id = v_org and _asset_held(a, v_d) and (v_s is null or a.branch_id = any(v_s)) group by 1
    union all
    select c.accum_account_id, 'accum', sum(_asset_accum_asof(a, v_d))
      from fixed_assets a join asset_categories c on c.id = a.category_id
     where a.org_id = v_org and _asset_held(a, v_d) and c.accum_account_id is not null and (v_s is null or a.branch_id = any(v_s)) group by 1),
  gl as (
    select l.account_id as id, sum(l.debit - l.credit) as bal
      from journal_lines l join journal_entries e on e.id = l.entry_id
     where e.org_id = v_org and e.status in ('posted', 'reversed') and e.entry_date <= v_d
       and l.account_id in (select id from acc) and (v_s is null or l.branch_id = any(v_s))
     group by 1)
  select x.id, ac.code, ac.name_ar, x.k,
         coalesce((select sum(r.amt) from reg r where r.id = x.id and r.k = x.k), 0),
         case when x.k = 'cost' then coalesce(gl.bal, 0) else -coalesce(gl.bal, 0) end,
         coalesce((select sum(r.amt) from reg r where r.id = x.id and r.k = x.k), 0)
           - case when x.k = 'cost' then coalesce(gl.bal, 0) else -coalesce(gl.bal, 0) end
    from acc x join accounts ac on ac.id = x.id left join gl on gl.id = x.id
   order by x.k desc, ac.code;
end $$;

-- posted bill lines on an asset cost account that are not (fully) in the register
create or replace function uncapitalised_bill_lines()
returns table (bill_line_id uuid, bill_id uuid, bill_number text, bill_date date, vendor_name text, description text,
               account_code text, account_name text, line_net numeric, remaining numeric, branch_id uuid, project_id uuid)
language sql stable security definer set search_path = public as $$
  select l.id, b.id, b.number, b.bill_date, v.name_ar, l.description, ac.code, ac.name_ar, l.line_net,
         l.line_net - coalesce((select sum(a.cost) from fixed_assets a where a.source_bill_line_id = l.id), 0), b.branch_id,
         coalesce(l.project_id, b.project_id)
    from bill_lines l join bills b on b.id = l.bill_id join vendors v on v.id = b.vendor_id join accounts ac on ac.id = l.account_id
   where b.org_id = current_org_id() and b.status = 'posted' and has_perm('assets.view') and branch_allowed(b.branch_id)
     and l.account_id in (select c.asset_account_id from asset_categories c where c.org_id = b.org_id)
     and l.line_net > coalesce((select sum(a.cost) from fixed_assets a where a.source_bill_line_id = l.id), 0)
   order by b.bill_date, b.number, l.line_no
$$;

-- what the asset forms need, without the HR / projects / accounting permissions
create or replace function asset_lookups()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('assets.view'); v_s uuid[] := branch_scope();
begin
  return jsonb_build_object(
    'proration', _asset_proration(v_org),
    'categories', coalesce((select jsonb_agg(to_jsonb(c) order by c.code) from asset_categories c where c.org_id = v_org), '[]'::jsonb),
    'employees', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'code', e.code, 'name', trim(e.first_name_ar || ' ' || e.last_name_ar),
                                                               'status', e.status) order by e.code)
                             from employees e where e.org_id = v_org
                              and (v_s is null or coalesce(e.branch_id, default_branch_id(v_org)) = any(v_s))), '[]'::jsonb),
    'projects', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'code', p.code, 'name_ar', p.name_ar, 'branch_id', p.branch_id,
                                                              'status', p.status) order by p.code)
                            from projects p where p.org_id = v_org
                             and (v_s is null or coalesce(p.branch_id, default_branch_id(v_org)) = any(v_s))), '[]'::jsonb),
    'accounts', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name_ar', a.name_ar, 'name_en', a.name_en, 'type', a.type,
                                                              'is_cash', a.is_cash, 'system_key', a.system_key) order by a.code)
                            from accounts a where a.org_id = v_org and not a.is_group and a.active), '[]'::jsonb));
end $$;

-- ── 11. Qawaem and attention items ──────────────────────────────────────
-- 0021 report_qawaem — the PP&E figures of the cash flow follow the fixed-asset module (0047, marked):
--   CF 4 depreciation also counts every asset category's expense account; CF 7 (gain) / loss on disposal
--   (added back in operating); CF 15 proceeds of the year's disposals, CF 16 additions = the rest of the PP&E
--   change. Without disposals the figures are exactly as before.
create or replace function report_qawaem(p_year int)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_org uuid := require_perm('accounting.view');
  v_from date := make_date(p_year, 1, 1); v_to date := make_date(p_year, 12, 31);
  bs jsonb; bs0 jsonb; pl jsonb := '{}'::jsonb; cf jsonb; soce jsonb; checks jsonb := '[]'::jsonb;
  n int; raw jsonb; profit numeric; dep numeric; v_first boolean; v_emp int; v_capital numeric;
  unb_a numeric; unb_le numeric;
  d jsonb := '{}'::jsonb;   -- change in each balance-sheet line over the year
  ppe numeric; inv numeric; cap numeric; loans numeric; eq_other numeric;
  v_gl numeric; v_proc numeric;                                  -- 0047
begin
  if p_year not between 2000 and 2100 then raise exception 'invalid year'; end if;

  bs  := _qawaem_bs(v_org, v_from, v_to);
  bs0 := _qawaem_bs(v_org, v_from - 365 * 100, v_from - 1);
  foreach n in array array[2,3,4,5,6,7,8,9,10,11,12,16,17,18,19,20,21,22,25,26,27,28,30] loop
    d := d || jsonb_build_object(n::text, (bs ->> n::text)::numeric - (bs0 ->> n::text)::numeric);
  end loop;

  -- profit or loss
  select coalesce(jsonb_object_agg(q.line_no::text, q.amt), '{}'::jsonb) into raw
    from (select line_no, sum(amount) as amt from _qawaem_lines(v_org, v_from, v_to) where statement = 'PL' group by line_no) q;
  foreach n in array array[2,3,4,6,7,8,9,12,13,14,15,18,19] loop
    pl := pl || jsonb_build_object(n::text, round(coalesce((raw ->> n::text)::numeric, 0)));
  end loop;
  profit := (pl->>'2')::numeric + (pl->>'3')::numeric - (pl->>'4')::numeric + (pl->>'6')::numeric + (pl->>'7')::numeric
          + (pl->>'8')::numeric + (pl->>'9')::numeric - (pl->>'12')::numeric - (pl->>'13')::numeric - (pl->>'14')::numeric
          - (pl->>'15')::numeric - (pl->>'18')::numeric - (pl->>'19')::numeric;
  pl := pl || jsonb_build_object('22', 0, '23', profit);

  -- cash flow, indirect method
  select round(coalesce(sum(l.debit - l.credit), 0)) into dep
    from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
   where e.org_id = v_org and e.status in ('posted','reversed') and e.entry_date between v_from and v_to
     and (a.system_key = 'depreciation'
          or a.id in (select c.expense_account_id from asset_categories c where c.org_id = v_org));   -- 0047: every category's expense account
  -- ── 0047: (gain) loss on disposal of assets (CF 7, non-cash) and the disposals' proceeds (CF 15) ──
  select round(coalesce(sum(l.debit - l.credit), 0)) into v_gl
    from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
   where e.org_id = v_org and e.status in ('posted','reversed') and e.entry_date between v_from and v_to
     and a.system_key in ('asset_disposal_gain', 'asset_disposal_loss');
  select round(coalesce(sum(x.proceeds), 0)) into v_proc
    from asset_disposals x where x.org_id = v_org and x.disposal_date between v_from and v_to;
  -- ── end 0047 ──
  ppe := (d->>'7')::numeric + (d->>'8')::numeric + (d->>'9')::numeric + dep + v_gl;   -- additions less disposals' proceeds (0047: + v_gl)
  inv := (d->>'6')::numeric + (d->>'10')::numeric;
  cap := (d->>'25')::numeric; loans := (d->>'16')::numeric;
  eq_other := (d->>'26')::numeric - profit + (d->>'27')::numeric + (d->>'28')::numeric + (d->>'30')::numeric;
  cf := jsonb_build_object(
    'profit', profit,
    '4', dep, '5', 0, '6', 0, '7', v_gl,                                            -- 0047: v_gl
    '8', (d->>'18')::numeric + (d->>'21')::numeric + (d->>'22')::numeric,           -- non-cash: zakat accrued, EOSB, deferred tax
    '10', -((d->>'3')::numeric + (d->>'4')::numeric + (d->>'11')::numeric + (d->>'12')::numeric),
    '11', -(d->>'5')::numeric,
    '12', (d->>'17')::numeric + (d->>'19')::numeric + (d->>'20')::numeric,
    '15', v_proc + greatest(-(ppe + v_proc), 0), '16', greatest(ppe + v_proc, 0), '17', -inv,   -- 0047: v_proc
    '20', greatest(cap, 0), '21', greatest(loans, 0), '22', greatest(-loans, 0), '23', 0,
    '24', eq_other + least(cap, 0),
    '27', (bs0->>'2')::numeric);
  cf := cf || jsonb_build_object(
    'operating', profit + (cf->>'4')::numeric + (cf->>'7')::numeric + (cf->>'8')::numeric + (cf->>'10')::numeric + (cf->>'11')::numeric + (cf->>'12')::numeric,
    'investing', (cf->>'15')::numeric - (cf->>'16')::numeric + (cf->>'17')::numeric,
    'financing', (cf->>'20')::numeric + (cf->>'21')::numeric - (cf->>'22')::numeric - (cf->>'23')::numeric + (cf->>'24')::numeric);
  cf := cf || jsonb_build_object('28', (cf->>'27')::numeric + (cf->>'operating')::numeric + (cf->>'investing')::numeric + (cf->>'financing')::numeric);

  -- changes in equity: rows 1, 4, 5, 7, 8, 9, 11 × capital, retained, statutory, other, parent, nci, total
  soce := jsonb_build_object(
    '1',  _qawaem_soce_row((bs0->>'25')::numeric, (bs0->>'26')::numeric, (bs0->>'27')::numeric, (bs0->>'28')::numeric, (bs0->>'30')::numeric),
    '4',  _qawaem_soce_row(0, profit, 0, 0, 0),
    '5',  _qawaem_soce_row(0, 0, 0, 0, 0),
    '7',  _qawaem_soce_row(0, -(d->>'27')::numeric, (d->>'27')::numeric, 0, 0),
    '8',  _qawaem_soce_row(0, 0, 0, 0, 0),
    '9',  _qawaem_soce_row((d->>'25')::numeric, (d->>'26')::numeric - profit + (d->>'27')::numeric, 0, (d->>'28')::numeric, (d->>'30')::numeric),
    '11', _qawaem_soce_row((bs->>'25')::numeric, (bs->>'26')::numeric, (bs->>'27')::numeric, (bs->>'28')::numeric, (bs->>'30')::numeric));

  -- before-filing checks (unrounded balance first: the ledger itself must balance)
  select coalesce(sum(amount) filter (where line_no < 13), 0), coalesce(sum(amount) filter (where line_no > 13), 0)
    into unb_a, unb_le from _qawaem_lines(v_org, v_from, v_to) where statement = 'BS';
  select coalesce(sum(l.credit - l.debit), 0) into v_capital
    from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
   where e.org_id = v_org and e.status in ('posted','reversed') and e.entry_date <= v_to and a.system_key = 'capital';
  if v_capital = 0 then v_capital := (bs->>'25')::numeric; end if;

  checks := jsonb_build_array(
    _qawaem_check('balance', unb_a = unb_le, 'error',
      'الموجودات = المطلوبات + حقوق الملكية', 'Assets = liabilities + equity',
      jsonb_build_object('assets', unb_a, 'liabilities_equity', unb_le)),
    _qawaem_check('landing_assets', (bs->>'13')::numeric = (bs->>'32')::numeric, 'error',
      'مجموع الموجودات في صفحة البداية = خانة 13 في الميزانية', 'Landing-page total assets = balance sheet line 13',
      jsonb_build_object('line_13', bs->'13', 'line_32', bs->'32')),
    _qawaem_check('cash', (cf->>'28')::numeric = (bs->>'2')::numeric, 'error',
      'النقد نهاية الفترة في التدفقات = النقد في الميزانية', 'Closing cash in the cash flow = cash on the balance sheet',
      jsonb_build_object('cash_flow', cf->'28', 'balance_sheet', bs->'2')),
    _qawaem_check('equity_columns',
      (soce->'11'->>'capital')::numeric = (bs->>'25')::numeric and (soce->'11'->>'retained')::numeric = (bs->>'26')::numeric
      and (soce->'11'->>'statutory')::numeric = (bs->>'27')::numeric and (soce->'11'->>'other')::numeric = (bs->>'28')::numeric
      and (soce->'11'->>'nci')::numeric = (bs->>'30')::numeric and (soce->'11'->>'total')::numeric = (bs->>'31')::numeric, 'error',
      'رصيد نهاية الفترة في التغير بحقوق الملكية = حقوق الملكية في الميزانية', 'Closing equity by column = balance sheet equity', null),
    _qawaem_check('profit', (pl->>'23')::numeric = profit and (cf->>'profit')::numeric = profit
      and (soce->'4'->>'retained')::numeric = profit, 'error',
      'صافي الربح نفسه في كل القوائم', 'Net profit agrees across the statements', jsonb_build_object('profit', profit)),
    _qawaem_check('half_capital', not ((bs->>'26')::numeric < 0 and -(bs->>'26')::numeric > v_capital / 2), 'warning',
      'الخسائر المتراكمة تجاوزت نصف رأس المال — يلزم إجراء حسب نظام الشركات', 'Accumulated losses exceed half the capital (Companies Law)',
      jsonb_build_object('losses', -(bs->>'26')::numeric, 'capital', v_capital)),
    _qawaem_check('negative_equity', (bs->>'31')::numeric >= 0, 'warning',
      'حقوق الملكية سالبة — أضف إيضاح «الاستمرارية»', 'Equity is negative — add a going-concern note', jsonb_build_object('equity', bs->'31')),
    _qawaem_check('rounding', (bs->>'_rounding')::numeric = 0, 'info',
      'فرق التقريب أُضيف إلى الأرباح المبقاة (خانة 26)', 'Rounding difference added to retained earnings (line 26)',
      jsonb_build_object('amount', bs->'_rounding')),
    _qawaem_check('drafts', not exists (select 1 from journal_entries where org_id = v_org and status = 'draft' and entry_date between v_from and v_to), 'warning',
      'توجد قيود مسودة في السنة لم تُرحّل — الأرقام لا تشملها', 'Draft journal entries in the year are not included', null));

  v_first := not exists (select 1 from journal_entries where org_id = v_org and status in ('posted','reversed') and entry_date < v_from);
  select count(*) into v_emp from employees
   where org_id = v_org and hire_date <= v_to and (termination_date is null or termination_date > v_to)
     and not (status = 'terminated' and termination_date is null);

  return jsonb_build_object(
    'year', p_year, 'from', v_from, 'to', v_to,
    'landing', jsonb_build_object('revenue', (pl->>'2')::numeric + (pl->>'3')::numeric, 'total_assets', bs->'13', 'employees', v_emp),
    'inputs', jsonb_build_object('separate', true, 'first_time', v_first, 'bs_method', 'liquidity', 'pl_method', 'function',
                                 'oci_method', 'net_of_tax', 'cf_method', 'indirect', 'ecommerce', (pl->>'3')::numeric <> 0),
    'bs', bs - '_rounding', 'pl', pl,
    'oci', jsonb_build_object('1', profit, '3', 0, '4', 0, '8', 0, '9', profit),
    'cf', cf, 'soce', soce,
    'rounding', bs->'_rounding', 'checks', checks);
end $$;

-- 0046 attention_items + three fixed-asset kinds (0047, between the «0047» markers — the rest is unchanged):
-- depreciation of last month not posted, bill lines on asset accounts not in the register, assets without a custodian
create or replace function attention_items()
returns table (kind text, severity text, title_ar text, title_en text, amount numeric, count int,
               link text, action_ar text, action_en text)
language sql stable security definer set search_path = public as $$
  with
  sc as materialized (select branch_scope() as s, current_default_branch() as d),
  -- ── customer invoices past due (same basis as ar_aging) ──────────────
  ar as (
    select count(*)::int as n, sum(i.net_payable - i.amount_paid) as amt,
           max(local_today() - coalesce(i.due_date, i.issue_date))::int as oldest
      from invoices i
     where i.org_id = current_org_id() and i.status = 'issued' and i.doc_type <> 'credit_note'
       and i.net_payable - i.amount_paid > 0 and coalesce(i.due_date, i.issue_date) < local_today()
       and has_perm('sales.view')
       and ((select s from sc) is null or i.branch_id = any((select s from sc)::uuid[]))),
  -- ── vendor bills overdue or due within 7 days (same basis as ap_aging) ─
  ap as (
    select count(*)::int as n, sum(b.bal) as amt,
           count(*) filter (where b.due < local_today())::int as late,
           count(*) filter (where b.due < local_today() - 30)::int as very_late
      from (select net_payable - amount_paid as bal, coalesce(due_date, bill_date) as due
              from bills where org_id = current_org_id() and status = 'posted' and has_perm('finance.view')
               and ((select s from sc) is null or branch_id = any((select s from sc)::uuid[]))) b
     where b.bal > 0 and b.due <= local_today() + 7),
  -- ── projects with red / amber health warnings ─────────────────────────
  ph as (
    select s.project_id, s.danger, s.warning, s.items -> 0 as top, p.code
      from projects_health_summary() s join projects p on p.id = s.project_id
     where s.danger + s.warning > 0 and has_perm('projects.view')),
  ph_n as (select count(*)::int as n, count(*) filter (where danger > 0)::int as nd from ph),
  -- ── posted payroll whose whole cost stayed general expense ───────────
  --    (labour cost to projects on, the company has active projects, the
  --    period is not closed — a closed period cannot be redistributed)
  pr as (
    select r.id, r.period, r.total_gross
      from payroll_runs r
     where r.org_id = current_org_id() and r.status = 'posted' and has_perm('payroll.view')
       and (select s from sc) is null
       and coalesce((select s.labour_cost_to_projects from payroll_settings s where s.org_id = r.org_id), true)
       and exists (select 1 from projects p where p.org_id = r.org_id and p.status = 'active')
       and not exists (select 1 from fiscal_periods f where f.org_id = r.org_id and f.status = 'closed'
                          and r.period_end between f.start_date and f.end_date)
       and case when exists (select 1 from payroll_allocation_snapshots s where s.run_id = r.id and s.is_current)
                then not exists (select 1 from payroll_allocation_snapshots s join payroll_line_allocations a on a.snapshot_id = s.id
                                  where s.run_id = r.id and s.is_current and a.project_id is not null)
                else not exists (select 1 from payroll_lines l where l.run_id = r.id and l.project_id is not null) end),
  pr_n as (select count(*)::int as n, sum(total_gross) as amt, min(id::text)::uuid as one, min(period) as period from pr),
  -- ── employees outside the structure (only when the company uses units) ─
  --    no unit, or no direct manager — except the head of a top-level unit
  emp as (
    select count(*) filter (where e.department_id is null)::int as no_unit,
           count(*) filter (where e.manager_id is null
                              and not exists (select 1 from departments d where d.org_id = e.org_id and d.head_employee_id = e.id
                                                 and d.parent_id is null))::int as no_mgr,
           count(*) filter (where e.department_id is null or (e.manager_id is null
                              and not exists (select 1 from departments d where d.org_id = e.org_id and d.head_employee_id = e.id
                                                 and d.parent_id is null)))::int as n
      from employees e
     where e.org_id = current_org_id() and e.status <> 'terminated' and has_perm('hr.view')
       and ((select s from sc) is null or coalesce(e.branch_id, (select d from sc)) = any((select s from sc)::uuid[]))
       and exists (select 1 from departments d where d.org_id = e.org_id)),
  -- ── ID / iqama, passport and fixed-term contracts: expired or ≤ 30 days ─
  docs as (
    select d.doc, d.exp
      from employees e
     cross join lateral (values ('id', e.id_expiry), ('passport', e.passport_expiry),
                                ('contract', case when e.contract_type = 'limited' then e.contract_end_date end)) d(doc, exp)
     where e.org_id = current_org_id() and e.status <> 'terminated' and has_perm('hr.view')
       and ((select s from sc) is null or coalesce(e.branch_id, (select d from sc)) = any((select s from sc)::uuid[]))
       and d.exp is not null and d.exp <= local_today() + 30),
  doc_n as (
    select count(*) filter (where doc <> 'contract')::int as n, count(*) filter (where doc <> 'contract' and exp < local_today())::int as expired,
           count(*) filter (where doc = 'contract')::int as cn, count(*) filter (where doc = 'contract' and exp < local_today())::int as c_expired
      from docs),
  -- ── Ajeer contracts ending (ajeer_expiring checks hr.view) ────────────
  aj as (select count(*)::int as n, min(days_left) as soonest from ajeer_expiring(30)),
  -- ── approvals waiting for me (people, not a permission) ──────────────
  apr as (select count(*)::int as n, sum(amount) as amt from my_approvals() where current_org_id() is not null),
  -- ── open fiscal periods older than last month, with entries in them ───
  fp as (
    select count(*)::int as n, min(f.name) as oldest
      from fiscal_periods f
     where f.org_id = current_org_id() and f.status = 'open' and has_perm('accounting.view')
       and f.end_date < (date_trunc('month', local_today()) - interval '1 month')::date
       and exists (select 1 from journal_entries j where j.org_id = f.org_id and j.entry_date between f.start_date and f.end_date
                      and ((select s from sc) is null or j.branch_id = any((select s from sc)::uuid[])))),
  -- ── ZATCA phase 2 active: issued invoices not reported / cleared ─────
  zt as (
    select count(*)::int as n, sum(i.total) as amt, count(*) filter (where i.zatca_status = 'rejected')::int as rejected
      from invoices i
      join zatca_egs g on g.org_id = i.org_id and g.status = 'active'
     where i.org_id = current_org_id() and i.status = 'issued' and has_perm('sales.view')
       and i.zatca_status in ('not_submitted', 'rejected')
       and ((select s from sc) is null or i.branch_id = any((select s from sc)::uuid[]))
       and coalesce(i.issued_at, i.created_at) >= coalesce(g.activated_at, g.created_at)),   -- issued once phase 2 was on
  -- ── commission agreements ending within 30 days ───────────────────────
  ca as (
    select count(*)::int as n, min(a.valid_to - local_today())::int as soonest
      from commission_agreements a
     where a.org_id = current_org_id() and a.status = 'active' and has_perm('commissions.view')
       and a.valid_to between local_today() and local_today() + 30),
  -- ── approved commissions not paid yet ─────────────────────────────────
  cu as (
    select count(*)::int as n, sum(e.amount) as amt, count(*) filter (where e.due_date < local_today())::int as late
      from commission_entries e
     where e.org_id = current_org_id() and e.status = 'approved' and has_perm('commissions.view')
       and ((select s from sc) is null or e.branch_id = any((select s from sc)::uuid[]))),
  -- ── purchase requests waiting for approval (approvers) ────────────────
  prq as (
    select count(*)::int as n, sum((select sum(round(l.quantity * l.est_unit_price, 2)) from purchase_request_lines l where l.request_id = r.id)) as amt
      from purchase_requests r
     where r.org_id = current_org_id() and r.status = 'submitted' and has_perm('purchasing.approve')
       and ((select s from sc) is null or r.branch_id = any((select s from sc)::uuid[]))),
  -- ── purchase orders past their delivery date ──────────────────────────
  pod as (
    select count(*)::int as n, sum(o.total) as amt, max(local_today() - o.delivery_date)::int as oldest
      from purchase_orders o
     where o.org_id = current_org_id() and o.status in ('approved', 'sent', 'partially_received')
       and o.delivery_date < local_today() and has_perm('purchasing.view')
       and ((select s from sc) is null or o.branch_id = any((select s from sc)::uuid[]))),
  -- ── received more than 30 days ago and not billed (oldest receipts billed first) ─
  rnb as (
    select count(distinct x.order_id)::int as n, sum(round(x.q * x.unit_price, 2)) as amt
      from (select l.order_id, l.unit_price,
                   greatest(coalesce((select sum(rl.quantity) from purchase_receipt_lines rl join purchase_receipts rc on rc.id = rl.receipt_id
                                       where rl.order_line_id = l.id and rc.receipt_date < local_today() - 30), 0) - l.billed_qty, 0) as q
              from purchase_order_lines l join purchase_orders o on o.id = l.order_id
             where o.org_id = current_org_id() and o.status in ('approved', 'sent', 'partially_received', 'received')
               and l.received_qty > l.billed_qty and (has_perm('purchasing.view') or has_perm('finance.view'))
               and ((select s from sc) is null or o.branch_id = any((select s from sc)::uuid[]))) x
     where x.q > 0),
  -- ── timesheets waiting for my approval for more than 7 days ───────────
  tsw as (
    select count(distinct m.request_id)::int as n, sum(m.amount) as hrs
      from my_approvals() m
     where current_org_id() is not null and m.doc_type = 'timesheet' and m.submitted_at < now() - interval '7 days'),
  -- ── employees absent 3+ working days in a row up to yesterday, without leave ─
  --    (tracked employees only: those with at least one punch; weekends / holidays do not break a streak)
  abs3 as (
    select count(*)::int as n, max(z.streak)::int as longest
      from (select a.employee_id, count(*) as streak
              from (select d.employee_id, d.status, d.work_date,
                           row_number() over (partition by d.employee_id order by d.work_date desc) as rn,
                           row_number() over (partition by d.employee_id, d.status = 'absent' order by d.work_date desc) as rs
                      from _attendance_days(current_org_id(), local_today() - 21, local_today() - 1, null) d
                     where d.day_type = 'workday'
                       and ((select s from sc) is null or d.branch_id = any((select s from sc)::uuid[]))
                       and exists (select 1 from attendance_punches x where x.employee_id = d.employee_id)
                       and not exists (select 1 from employees ex where ex.id = d.employee_id and ex.attendance_exempt)) a
             where a.status = 'absent' and a.rn = a.rs        -- the run of absences that reaches the latest working day
             group by a.employee_id
            having count(*) >= 3) z
     where current_org_id() is not null and has_perm('attendance.view')),
  -- ── 0047: depreciation of last month not posted (assets in service that it would charge) ──
  fad as (
    select count(*)::int as n, to_char(date_trunc('month', local_today()) - interval '1 month', 'YYYY-MM') as period
      from fixed_assets a
     where a.org_id = current_org_id() and a.status = 'in_service' and a.method <> 'none' and has_perm('assets.view')
       and ((select s from sc) is null or a.branch_id = any((select s from sc)::uuid[]))
       and a.accum_depreciation < a.cost - a.residual_value
       and a.in_service_date <= case when a.proration = 'next_month' then (date_trunc('month', local_today()) - interval '1 month' - interval '1 day')::date
                                     else (date_trunc('month', local_today()) - interval '1 day')::date end
       and coalesce(a.base_date, '0001-01-01') < (date_trunc('month', local_today()) - interval '1 day')::date
       and not exists (select 1 from asset_depreciation_runs r where r.org_id = a.org_id and r.status = 'posted'
                          and r.period >= (date_trunc('month', local_today()) - interval '1 month')::date)),
  -- ── 0047: movable assets in service without a custodian ──
  fnc as (
    select count(*)::int as n
      from fixed_assets a join asset_categories c on c.id = a.category_id
     where a.org_id = current_org_id() and a.status in ('in_service', 'fully_depreciated') and a.custodian_id is null
       and c.track_custodian and has_perm('assets.view')
       and ((select s from sc) is null or a.branch_id = any((select s from sc)::uuid[]))),
  -- ── 0047: posted bill lines on an asset cost account not in the register ──
  fbl as (
    select count(*)::int as n, sum(y.rem) as amt
      from (select l.line_net - coalesce((select sum(fa.cost) from fixed_assets fa where fa.source_bill_line_id = l.id), 0) as rem
              from bill_lines l join bills b on b.id = l.bill_id
             where b.org_id = current_org_id() and b.status = 'posted' and has_perm('assets.manage')
               and l.account_id in (select c.asset_account_id from asset_categories c where c.org_id = b.org_id)
               and ((select s from sc) is null or b.branch_id = any((select s from sc)::uuid[]))) y
     where y.rem > 0),
  -- ── end 0047 ──
  x as (
    select 1 as ord, 'ar_overdue'::text as kind, case when oldest > 60 then 'danger' else 'warning' end as severity,
           'فواتير عملاء متأخرة السداد: ' || n || ' — أقدمها متأخرة ' || oldest || ' يوم' as title_ar,
           'Overdue customer invoices: ' || n || ' — the oldest is ' || oldest || ' days late' as title_en,
           amt as amount, n as count, '/reports/overdue'::text as link, 'تحصيل'::text as action_ar, 'Collect'::text as action_en
      from ar where n > 0
    union all
    select 2, 'bills_due', case when very_late > 0 then 'danger' when late > 0 then 'warning' else 'info' end,
           'فواتير موردين مستحقة خلال 7 أيام: ' || n || case when late > 0 then ' (منها ' || late || ' متأخرة)' else '' end,
           'Vendor bills due within 7 days: ' || n || case when late > 0 then ' (' || late || ' overdue)' else '' end,
           amt, n, '/finance/bills', 'سداد', 'Pay'
      from ap where n > 0
    union all
    select 3, 'project_health', case when ph.danger > 0 then 'danger' else 'warning' end,
           case ph.top ->> 'code'
             when 'boq_over_contract'     then 'جدول كميات ' || ph.code || ' يتجاوز العقد'
             when 'boq_under_contract'    then 'جدول كميات ' || ph.code || ' أقل من العقد'
             when 'billed_over_boq'       then 'المفوتر في ' || ph.code || ' يتجاوز جدول الكميات'
             when 'billed_over_completed' then 'فواتير ' || ph.code || ' أكبر من الأعمال المنجزة'
             when 'billed_over_contract'  then 'المفوتر في ' || ph.code || ' تجاوز قيمة العقد'
             when 'invoices_overdue'      then 'مستحقات متأخرة على ' || ph.code
             when 'budget_exceeded'       then 'تكاليف ' || ph.code || ' تجاوزت الميزانية'
             when 'budget_near_limit'     then 'تكاليف ' || ph.code || ' قاربت الميزانية'
             when 'committed_over_budget' then 'تكاليف ' || ph.code || ' مع أوامر الشراء تتجاوز الميزانية'
             when 'no_cost_recorded'      then ph.code || ' بلا تكاليف مسجّلة'
             when 'retention_held'        then 'محتجزات ' || ph.code || ' لدى العميل'
             else 'تنبيهات على المشروع ' || ph.code end
             || case when ph.danger + ph.warning > 1 then ' (+' || (ph.danger + ph.warning - 1) || ')' else '' end,
           case ph.top ->> 'code'
             when 'boq_over_contract'     then ph.code || ' BOQ exceeds the contract'
             when 'boq_under_contract'    then ph.code || ' BOQ is below the contract'
             when 'billed_over_boq'       then ph.code || ' billed beyond the BOQ'
             when 'billed_over_completed' then ph.code || ' billed above the certified work'
             when 'billed_over_contract'  then ph.code || ' billed beyond the contract'
             when 'invoices_overdue'      then ph.code || ' has overdue invoices'
             when 'budget_exceeded'       then ph.code || ' cost is over budget'
             when 'budget_near_limit'     then ph.code || ' cost is near the budget'
             when 'committed_over_budget' then ph.code || ' cost with purchase orders exceeds the budget'
             when 'no_cost_recorded'      then ph.code || ' has no recorded cost'
             when 'retention_held'        then ph.code || ' retention held by the customer'
             else 'Warnings on project ' || ph.code end
             || case when ph.danger + ph.warning > 1 then ' (+' || (ph.danger + ph.warning - 1) || ')' else '' end,
           abs(coalesce((ph.top ->> 'difference')::numeric, (ph.top ->> 'amount')::numeric)),
           ph.danger + ph.warning, '/projects/' || ph.project_id, 'مراجعة', 'Review'
      from ph, ph_n where ph_n.n = 1
    union all
    select 3, 'projects_health', case when nd > 0 then 'danger' else 'warning' end,
           'مشاريع فيها تنبيهات: ' || n, 'Projects with warnings: ' || n,
           null::numeric, n, '/projects', 'مراجعة', 'Review'
      from ph_n where n > 1
    union all
    select 4, 'payroll_unallocated', 'warning',
           case when n = 1 then 'رواتب ' || period || ' حُمّلت كلها على المصروفات العامة لا على المشاريع'
                else 'مسيّرات رواتب لم تُوزّع على المشاريع: ' || n end,
           case when n = 1 then 'Payroll ' || period || ' was charged to general expense, not to projects'
                else 'Payroll runs not allocated to projects: ' || n end,
           amt, n, case when n = 1 then '/payroll/' || one else '/payroll/allocations' end, 'توزيع', 'Allocate'
      from pr_n where n > 0
    union all
    select 5, 'documents_expiring', case when expired > 0 then 'danger' else 'warning' end,
           'هويات وإقامات وجوازات منتهية أو تنتهي خلال 30 يوماً: ' || n || case when expired > 0 then ' (منها ' || expired || ' منتهية)' else '' end,
           'IDs / iqamas / passports expired or expiring within 30 days: ' || n || case when expired > 0 then ' (' || expired || ' expired)' else '' end,
           null::numeric, n, '/reports/expiry', 'تجديد', 'Renew'
      from doc_n where n > 0
    union all
    select 6, 'contracts_expiring', case when c_expired > 0 then 'danger' else 'warning' end,
           'عقود عمل منتهية أو تنتهي خلال 30 يوماً: ' || cn || case when c_expired > 0 then ' (منها ' || c_expired || ' منتهية)' else '' end,
           'Employment contracts expired or ending within 30 days: ' || cn || case when c_expired > 0 then ' (' || c_expired || ' expired)' else '' end,
           null::numeric, cn, '/reports/expiry', 'تجديد', 'Renew'
      from doc_n where cn > 0
    union all
    select 7, 'ajeer_expiring', case when soonest <= 7 then 'warning' else 'info' end,
           'عقود عمالة مؤقتة (أجير) تنتهي خلال 30 يوماً: ' || n,
           'Temporary-worker (Ajeer) contracts ending within 30 days: ' || n,
           null::numeric, n, '/hr/ajeer', 'تجديد', 'Renew'
      from aj where n > 0
    union all
    select 8, 'approvals_pending', 'warning',
           'اعتمادات بانتظارك: ' || n, 'Approvals waiting for you: ' || n,
           amt, n, '/approvals', 'اعتماد', 'Approve'
      from apr where n > 0
    union all
    select 9, 'employees_structure', 'info',
           case when no_unit > 0 and no_mgr > 0 then 'موظفون بلا وحدة تنظيمية (' || no_unit || ') أو بلا مدير مباشر (' || no_mgr || ')'
                when no_unit > 0 then 'موظفون بلا وحدة تنظيمية: ' || no_unit
                else 'موظفون بلا مدير مباشر: ' || no_mgr end,
           case when no_unit > 0 and no_mgr > 0 then 'Employees without a unit (' || no_unit || ') or a direct manager (' || no_mgr || ')'
                when no_unit > 0 then 'Employees without a unit: ' || no_unit
                else 'Employees without a direct manager: ' || no_mgr end,
           null::numeric, n, '/hr/employees', 'إكمال', 'Complete'
      from emp where n > 0
    union all
    select 10, 'periods_open', 'info',
           'فترات مالية مفتوحة أقدم من الشهر السابق: ' || n || ' (أقدمها ' || oldest || ')',
           'Open fiscal periods older than last month: ' || n || ' (oldest ' || oldest || ')',
           null::numeric, n, '/accounting/periods', 'إقفال', 'Close'
      from fp where n > 0
    union all
    select 11, 'zatca_unreported', case when rejected > 0 then 'danger' else 'warning' end,
           'فواتير لم تُبلَّغ إلى زاتكا بعد: ' || n || case when rejected > 0 then ' (منها ' || rejected || ' مرفوضة)' else '' end,
           'Invoices not yet reported to ZATCA: ' || n || case when rejected > 0 then ' (' || rejected || ' rejected)' else '' end,
           amt, n, '/sales/invoices', 'إرسال', 'Submit'
      from zt where n > 0
    union all
    select 12, 'commission_agreements_expiring', case when soonest <= 7 then 'warning' else 'info' end,
           'اتفاقيات عمولة وسطاء تنتهي خلال 30 يوماً: ' || n,
           'Referral commission agreements ending within 30 days: ' || n,
           null::numeric, n, '/finance/commissions?tab=agreements', 'تجديد', 'Renew'
      from ca where n > 0
    union all
    select 13, 'commissions_unpaid', case when late > 0 then 'warning' else 'info' end,
           'عمولات وسطاء معتمدة لم تُصرف: ' || n || case when late > 0 then ' (منها ' || late || ' مستحقة)' else '' end,
           'Approved referral commissions not paid: ' || n || case when late > 0 then ' (' || late || ' due)' else '' end,
           amt, n, '/finance/commissions?tab=entries&status=approved', 'صرف', 'Pay'
      from cu where n > 0
    union all
    select 14, 'purchase_requests_pending', 'warning',
           'طلبات شراء بانتظار الاعتماد: ' || n, 'Purchase requests awaiting approval: ' || n,
           amt, n, '/purchasing/requests?status=submitted', 'اعتماد', 'Approve'
      from prq where n > 0
    union all
    select 15, 'purchase_orders_overdue', case when oldest > 14 then 'danger' else 'warning' end,
           'أوامر شراء تأخر توريدها: ' || n || ' — أقدمها متأخر ' || oldest || ' يوم',
           'Purchase orders past their delivery date: ' || n || ' — the oldest is ' || oldest || ' days late',
           amt, n, '/purchasing/orders?status=overdue', 'متابعة المورد', 'Chase the vendor'
      from pod where n > 0
    union all
    select 16, 'received_not_billed', 'warning',
           'مستلمات لم تصل فاتورتها منذ أكثر من 30 يوماً: ' || n || ' أمر شراء',
           'Received more than 30 days ago and not billed: ' || n || ' purchase order(s)',
           amt, n, '/purchasing/orders?status=unbilled', 'طلب الفاتورة', 'Get the bill'
      from rnb where n > 0
    union all
    select 17, 'timesheets_waiting', 'warning',
           'جداول ساعات بانتظار اعتمادك منذ أكثر من 7 أيام: ' || n,
           'Timesheets waiting for your approval for more than 7 days: ' || n,
           hrs, n, '/approvals?type=timesheet', 'اعتماد', 'Approve'
      from tsw where n > 0
    union all
    select 18, 'employees_absent', case when longest >= 10 then 'danger' else 'warning' end,
           'موظفون غائبون 3 أيام عمل متتالية أو أكثر دون إجازة: ' || n,
           'Employees absent 3 or more working days in a row without leave: ' || n,
           null::numeric, n, '/attendance/reports?tab=absence', 'متابعة', 'Follow up'
      from abs3 where n > 0
    -- ── 0047 ──
    union all
    select 19, 'depreciation_not_run', 'warning',
           'إهلاك شهر ' || period || ' لم يُرحّل بعد: ' || n || ' أصل',
           'Depreciation for ' || period || ' not posted yet: ' || n || ' asset(s)',
           null::numeric, n, '/assets/depreciation', 'تشغيل الإهلاك', 'Run depreciation'
      from fad where n > 0
    union all
    select 20, 'asset_bill_lines_unregistered', 'warning',
           'بنود فواتير موردين على حسابات الأصول لم تُسجّل في سجل الأصول: ' || n,
           'Vendor bill lines on asset accounts not in the asset register: ' || n,
           amt, n, '/assets?view=bills', 'رسملة', 'Capitalise'
      from fbl where n > 0
    union all
    select 21, 'assets_no_custodian', 'info',
           'أصول في الخدمة بلا عهدة (موظف مسؤول): ' || n, 'Assets in service without a custodian: ' || n,
           null::numeric, n, '/assets?status=no_custodian', 'تعيين العهدة', 'Assign'
      from fnc where n > 0
    -- ── end 0047 ──
    )
  select r.kind, r.severity, r.title_ar, r.title_en, round(r.amount, 2), r.count, r.link, r.action_ar, r.action_en
    from x r
   where current_org_id() is not null
   order by case r.severity when 'danger' then 0 when 'warning' then 1 when 'info' then 2 else 3 end, r.ord
$$;


-- ── 12. grants ──────────────────────────────────────────────────────────
revoke execute on function _asset_proration(uuid), asset_categories_guard(), _asset_accum_end(fixed_assets, date),
  _asset_accum_at(fixed_assets, date), _asset_gl_post(uuid, uuid, date, text, text, uuid, jsonb),
  _asset_line(uuid, numeric, text, uuid, uuid, uuid), _asset_closed(uuid, date), _asset_get(uuid, uuid), _asset_category(uuid, uuid),
  _asset_code(uuid, uuid, text), _asset_run_lines(uuid, date), _asset_period(date), _asset_disposal_figures(fixed_assets, date, numeric),
  _asset_held(fixed_assets, date, date), _asset_accum_asof(fixed_assets, date)
  from public, anon, authenticated;
revoke execute on function set_asset_settings(text), save_fixed_asset(jsonb), place_asset_in_service(uuid, date), delete_fixed_asset(uuid),
  capitalize_bill_line(jsonb), bill_lines_capitalisation(uuid), import_opening_assets(date, jsonb, uuid), depreciation_preview(date),
  run_depreciation(date), reverse_depreciation_run(uuid), depreciation_runs(), asset_disposal_preview(uuid, date, numeric),
  dispose_asset(jsonb), transfer_asset(jsonb), revise_asset_estimate(uuid, int, numeric, text), asset_register(date),
  asset_schedule(uuid), asset_detail(uuid), asset_movement_report(date, date), asset_gl_reconciliation(date),
  uncapitalised_bill_lines(), asset_lookups(),
  asset_dep_schedule(numeric, numeric, int, text, numeric, date, text, date, numeric, date)
  from public, anon;
grant execute on function set_asset_settings(text), save_fixed_asset(jsonb), place_asset_in_service(uuid, date), delete_fixed_asset(uuid),
  capitalize_bill_line(jsonb), bill_lines_capitalisation(uuid), import_opening_assets(date, jsonb, uuid), depreciation_preview(date),
  run_depreciation(date), reverse_depreciation_run(uuid), depreciation_runs(), asset_disposal_preview(uuid, date, numeric),
  dispose_asset(jsonb), transfer_asset(jsonb), revise_asset_estimate(uuid, int, numeric, text), asset_register(date),
  asset_schedule(uuid), asset_detail(uuid), asset_movement_report(date, date), asset_gl_reconciliation(date),
  uncapitalised_bill_lines(), asset_lookups(),
  asset_dep_schedule(numeric, numeric, int, text, numeric, date, text, date, numeric, date)
  to authenticated, service_role;
