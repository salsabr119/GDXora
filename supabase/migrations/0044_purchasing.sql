-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0044 — Purchasing (المشتريات) for contracting companies
-- ════════════════════════════════════════════════════════════════════════
-- طلب شراء ← عروض أسعار الموردين ← أمر شراء ← استلام ← فاتورة مورد مطابقة
--
-- 1. Purchase requests (PR-…): lines with an item or a free description, unit,
--    quantity, needed-by date, project, optional BOQ item, budget category and
--    an estimated price. draft → submitted → approved | rejected →
--    partially_ordered → ordered; cancelled. A rejected request is edited and
--    submitted again. Requests are prepared by purchasing.manage OR
--    projects.manage (project managers request what their sites need without
--    holding the purchasing permissions) and read with purchasing.view OR
--    projects.view. «ordered» counts every purchase order that is not cancelled
--    (drafts included, so the same need is never ordered twice).
-- 2. RFQs (RFQ-…, light): from an approved request, one RFQ to several vendors;
--    each vendor's quote has a price per line, delivery days, validity, terms
--    and VAT. award_rfq() awards per line (or a whole vendor = all its lines)
--    and creates one draft purchase order per awarded vendor.
-- 3. Purchase orders (PO-…, numbered on approval from the branch series):
--    draft → submitted → approved | rejected → sent → partially_received →
--    received → closed; cancelled (nothing received or billed).
--    Lines link to request lines and quote lines and carry project, BOQ item
--    and budget category. Printed in Arabic / English / bilingual with the
--    branch identity (UI).
-- 4. Approvals through the generic engine (0028): doc types purchase_request
--    and purchase_order, one step decided by holders of purchasing.approve,
--    on/off per company (Settings). A purchase order below
--    purchase_settings.po_approval_threshold is approved without the workflow.
--    With the workflow off a request is approved when submitted and an order
--    is approved by a holder of purchasing.approve. A trigger on
--    approval_requests moves the document: request → submitted, approved →
--    approved (+ the PO number), rejected → rejected, withdrawn → draft.
-- 5. Receipts (GRN-…): quantities received per order line, partial receipts;
--    over-receipt beyond purchase_settings.receipt_tolerance_pct (default 0%)
--    is refused. Receipts are operational records only — there is no stock
--    valuation in this module: the cost is recognised when the vendor bill is
--    posted (Dr the cost account of the line's budget category, project-tagged).
-- 6. Three-way match: bill_from_po() drafts a vendor bill from the received,
--    not yet billed quantities (bill_lines.po_line_id; project and branch from
--    the order). post_bill (0037, redefined with one extra call) refuses a bill
--    whose PO-linked lines bill more than was received, or at a unit price that
--    differs from the order price beyond purchase_settings.price_tolerance_pct
--    (default 0%) — unless a holder of purchasing.override approved exactly
--    that variance with a reason (bill_match_overrides, kept with the bill).
--    Bills without PO lines post exactly as before.
-- 7. Committed cost: approved (and sent / receiving / received, not closed or
--    cancelled) order quantities not yet billed × the order price. Shown with
--    the project budget (project_commitments) and in project_health
--    ('committed_over_budget' when actual + committed exceed the budget).
-- 8. attention_items (0043 + three kinds): purchase requests waiting for
--    approval (approvers), purchase orders past their delivery date,
--    received-not-billed for more than 30 days.
-- 9. Branch scope (0043 pattern): every new table has a RESTRICTIVE read
--    policy and a *_zzscope write trigger (children through their parent).
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. permissions ──────────────────────────────────────────────────────
insert into permissions (key, module, name_ar, name_en) values
  ('purchasing.view',     'purchasing', 'عرض المشتريات',                          'View purchasing'),
  ('purchasing.manage',   'purchasing', 'إعداد طلبات وأوامر الشراء والاستلام',     'Prepare purchase requests, orders and receipts'),
  ('purchasing.approve',  'purchasing', 'اعتماد طلبات وأوامر الشراء',              'Approve purchase requests and orders'),
  ('purchasing.override', 'purchasing', 'تجاوز فروقات المطابقة الثلاثية',          'Override three-way match variances')
on conflict do nothing;

-- 0042 default_role_permissions + purchasing: the administrator holds everything ('%'),
-- the finance manager views, approves and overrides; viewers get purchasing.view
-- from '%.view'. Project managers keep projects.% only — they prepare and read
-- purchase requests through projects.manage / projects.view (see the policies below)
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
    ('sales', 'sales.view'), ('sales', 'sales.manage'), ('sales', 'sales.issue'),
    ('project_manager', 'projects.%'),
    ('hr', 'hr.%'), ('hr', 'payroll.view'), ('hr', 'payroll.manage'),
    ('viewer', '%.view')
$$;
-- existing companies: the same grants on their existing roles
insert into role_permissions (org_id, role_key, perm_key)
select r.org_id, r.key, p.perm from roles r
  join (values ('admin', 'purchasing.view'), ('admin', 'purchasing.manage'), ('admin', 'purchasing.approve'), ('admin', 'purchasing.override'),
               ('finance_manager', 'purchasing.view'), ('finance_manager', 'purchasing.approve'), ('finance_manager', 'purchasing.override'),
               ('viewer', 'purchasing.view')) p(role_key, perm)
    on p.role_key = r.key
on conflict do nothing;

-- ── 2. settings ─────────────────────────────────────────────────────────
create table purchase_settings (
  org_id                uuid primary key references organizations(id) on delete cascade,
  receipt_tolerance_pct numeric(5,2) not null default 0 check (receipt_tolerance_pct between 0 and 100),
  price_tolerance_pct   numeric(5,2) not null default 0 check (price_tolerance_pct between 0 and 100),
  po_approval_threshold numeric(18,2) check (po_approval_threshold >= 0),   -- null: every order goes through the workflow
  updated_at            timestamptz not null default now()
);
alter table purchase_settings enable row level security;
create policy purchase_settings_read on purchase_settings for select to authenticated
  using (org_id = (select current_org_id()));
revoke insert, update, delete on purchase_settings from anon, authenticated;

create or replace function set_purchase_settings(p_receipt_tolerance numeric, p_price_tolerance numeric, p_po_threshold numeric default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('settings.manage');
begin
  if coalesce(p_receipt_tolerance, 0) not between 0 and 100 or coalesce(p_price_tolerance, 0) not between 0 and 100 then
    raise exception 'a tolerance is a percentage between 0 and 100';
  end if;
  if p_po_threshold < 0 then raise exception 'the approval threshold cannot be negative'; end if;
  insert into purchase_settings (org_id, receipt_tolerance_pct, price_tolerance_pct, po_approval_threshold)
  values (v_org, coalesce(p_receipt_tolerance, 0), coalesce(p_price_tolerance, 0), p_po_threshold)
  on conflict (org_id) do update set receipt_tolerance_pct = excluded.receipt_tolerance_pct,
    price_tolerance_pct = excluded.price_tolerance_pct, po_approval_threshold = excluded.po_approval_threshold, updated_at = now();
  perform log_audit(v_org, 'purchasing.settings', 'purchase_settings', v_org::text,
                    jsonb_build_object('receipt_tolerance_pct', p_receipt_tolerance, 'price_tolerance_pct', p_price_tolerance,
                                       'po_approval_threshold', p_po_threshold));
end $$;

create or replace function _purchase_tolerance(p_org uuid, p_kind text)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce((select case p_kind when 'receipt' then s.receipt_tolerance_pct else s.price_tolerance_pct end
                     from purchase_settings s where s.org_id = p_org), 0)
$$;

-- ── 3. tables ───────────────────────────────────────────────────────────
create table purchase_requests (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references organizations(id) on delete cascade,
  branch_id      uuid not null,
  number         text,                                   -- PR-…, given when first submitted
  project_id     uuid references projects(id),
  request_date   date not null default local_today(),
  needed_by      date,
  status         text not null default 'draft'
                   check (status in ('draft','submitted','approved','rejected','partially_ordered','ordered','cancelled')),
  notes          text,
  requested_by   uuid default auth.uid(),
  requester_name text,
  submitted_at   timestamptz,
  approved_at    timestamptz,
  approved_by    uuid,
  approved_name  text,
  decision_note  text,                                   -- the rejection reason
  cancel_reason  text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  unique (org_id, number),
  foreign key (org_id, branch_id) references branches(org_id, id)
);
create index on purchase_requests(org_id, status);
create index on purchase_requests(org_id, branch_id);
create index on purchase_requests(project_id) where project_id is not null;

create table purchase_request_lines (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references organizations(id) on delete cascade,
  request_id      uuid not null references purchase_requests(id) on delete cascade,
  line_no         int not null default 1,
  item_id         uuid references items(id),
  description     text not null,
  unit            text,
  quantity        numeric(18,3) not null check (quantity > 0),
  needed_by       date,
  project_id      uuid references projects(id),
  boq_item_id     uuid references project_boq_items(id) on delete set null,
  budget_category text not null default 'materials'
                    check (budget_category in ('materials','labour','subcontract','equipment','overhead','other')),
  est_unit_price  numeric(18,2) not null default 0 check (est_unit_price >= 0),
  ordered_qty     numeric(18,3) not null default 0       -- on purchase orders that are not cancelled
);
create index on purchase_request_lines(request_id);
create index on purchase_request_lines(boq_item_id) where boq_item_id is not null;

create table purchase_rfqs (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  branch_id   uuid not null,
  number      text,                                      -- RFQ-…
  request_id  uuid references purchase_requests(id),
  project_id  uuid references projects(id),
  title       text,
  rfq_date    date not null default local_today(),
  due_date    date,
  status      text not null default 'open' check (status in ('open','awarded','cancelled')),
  notes       text,
  created_by  uuid default auth.uid(),
  awarded_at  timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (org_id, number),
  foreign key (org_id, branch_id) references branches(org_id, id)
);
create index on purchase_rfqs(org_id, status);
create index on purchase_rfqs(request_id);

create table purchase_rfq_lines (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references organizations(id) on delete cascade,
  rfq_id          uuid not null references purchase_rfqs(id) on delete cascade,
  line_no         int not null default 1,
  request_line_id uuid references purchase_request_lines(id),
  item_id         uuid references items(id),
  description     text not null,
  unit            text,
  quantity        numeric(18,3) not null check (quantity > 0),
  project_id      uuid references projects(id),
  boq_item_id     uuid references project_boq_items(id) on delete set null,
  budget_category text not null default 'materials'
);
create index on purchase_rfq_lines(rfq_id);

create table purchase_quotes (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references organizations(id) on delete cascade,
  rfq_id        uuid not null references purchase_rfqs(id) on delete cascade,
  vendor_id     uuid not null references vendors(id),
  status        text not null default 'invited' check (status in ('invited','received','awarded','not_awarded')),
  quote_ref     text,                                    -- the vendor's own quotation number
  quote_date    date,
  delivery_days int check (delivery_days >= 0),
  valid_until   date,
  payment_terms text,
  vat_rate      numeric(5,2) not null default 15 check (vat_rate between 0 and 100),
  notes         text,
  received_at   timestamptz,
  created_at    timestamptz not null default now(),
  unique (rfq_id, vendor_id)
);
create index on purchase_quotes(rfq_id);

create table purchase_quote_lines (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  quote_id    uuid not null references purchase_quotes(id) on delete cascade,
  rfq_line_id uuid not null references purchase_rfq_lines(id) on delete cascade,
  unit_price  numeric(18,2) not null check (unit_price >= 0),
  available   boolean not null default true,              -- false: the vendor does not quote this line
  awarded     boolean not null default false,
  unique (quote_id, rfq_line_id)
);
create index on purchase_quote_lines(quote_id);

create table purchase_orders (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references organizations(id) on delete cascade,
  branch_id      uuid not null,
  number         text,                                   -- PO-…, given on approval
  vendor_id      uuid not null references vendors(id),
  project_id     uuid references projects(id),
  request_id     uuid references purchase_requests(id),
  rfq_id         uuid references purchase_rfqs(id),
  quote_id       uuid references purchase_quotes(id),
  order_date     date not null default local_today(),
  delivery_date  date,
  payment_terms  text,
  delivery_place text,
  notes          text,
  doc_language   text check (doc_language is null or doc_language in ('ar', 'en', 'bi')),
  status         text not null default 'draft'
                   check (status in ('draft','submitted','approved','rejected','sent','partially_received','received','closed','cancelled')),
  subtotal       numeric(18,2) not null default 0,
  vat_amount     numeric(18,2) not null default 0,
  total          numeric(18,2) not null default 0,
  submitted_at   timestamptz,
  approved_at    timestamptz,
  approved_by    uuid,
  approved_name  text,
  sent_at        timestamptz,
  closed_at      timestamptz,
  decision_note  text,
  cancel_reason  text,
  created_by     uuid default auth.uid(),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  unique (org_id, number),
  foreign key (org_id, branch_id) references branches(org_id, id)
);
create index on purchase_orders(org_id, status);
create index on purchase_orders(org_id, branch_id);
create index on purchase_orders(vendor_id);
create index on purchase_orders(project_id) where project_id is not null;

create table purchase_order_lines (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references organizations(id) on delete cascade,
  order_id        uuid not null references purchase_orders(id) on delete cascade,
  line_no         int not null default 1,
  request_line_id uuid references purchase_request_lines(id),
  quote_line_id   uuid references purchase_quote_lines(id),
  item_id         uuid references items(id),
  description     text not null,
  unit            text,
  quantity        numeric(18,3) not null check (quantity > 0),
  unit_price      numeric(18,2) not null default 0 check (unit_price >= 0),
  vat_rate        numeric(5,2) not null default 15 check (vat_rate between 0 and 100),
  line_net        numeric(18,2) generated always as (round(quantity * unit_price, 2)) stored,
  line_vat        numeric(18,2) generated always as (round(round(quantity * unit_price, 2) * vat_rate / 100, 2)) stored,
  project_id      uuid references projects(id),
  boq_item_id     uuid references project_boq_items(id) on delete set null,
  budget_category text not null default 'materials'
                    check (budget_category in ('materials','labour','subcontract','equipment','overhead','other')),
  received_qty    numeric(18,3) not null default 0,       -- receipts
  billed_qty      numeric(18,3) not null default 0,       -- posted vendor bills
  billed_amount   numeric(18,2) not null default 0
);
create index on purchase_order_lines(order_id);
create index on purchase_order_lines(request_line_id) where request_line_id is not null;
create index on purchase_order_lines(project_id) where project_id is not null;

create table purchase_receipts (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references organizations(id) on delete cascade,
  branch_id     uuid not null,
  number        text,                                    -- GRN-…
  order_id      uuid not null references purchase_orders(id),
  receipt_date  date not null default local_today(),
  received_by   uuid default auth.uid(),
  receiver_name text,
  notes         text,
  created_at    timestamptz not null default now(),
  unique (org_id, number),
  foreign key (org_id, branch_id) references branches(org_id, id)
);
create index on purchase_receipts(order_id);
create index on purchase_receipts(org_id, receipt_date desc);

create table purchase_receipt_lines (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references organizations(id) on delete cascade,
  receipt_id    uuid not null references purchase_receipts(id) on delete cascade,
  order_line_id uuid not null references purchase_order_lines(id),
  quantity      numeric(18,3) not null check (quantity > 0),
  notes         text
);
create index on purchase_receipt_lines(receipt_id);
create index on purchase_receipt_lines(order_line_id);

-- vendor bills ↔ purchase orders
alter table bills      add column purchase_order_id uuid references purchase_orders(id);
alter table bill_lines add column po_line_id uuid references purchase_order_lines(id);
create index on bill_lines(po_line_id) where po_line_id is not null;
create index on bills(purchase_order_id) where purchase_order_id is not null;

-- a variance approved by a holder of purchasing.override (one per bill, replaced by a new approval)
create table bill_match_overrides (
  bill_id       uuid primary key references bills(id) on delete cascade,
  org_id        uuid not null references organizations(id) on delete cascade,
  reason        text not null,
  variances     jsonb not null,                          -- the variances approved, as bill_match_check() showed them
  approved_by   uuid default auth.uid(),
  approved_name text,
  approved_at   timestamptz not null default now()
);

-- ── 4. access: permission policies, branch scope, writes through functions ─
select apply_org_policies('purchase_requests',      'purchasing.view', 'purchasing.manage');
select apply_org_policies('purchase_request_lines', 'purchasing.view', 'purchasing.manage');
select apply_org_policies('purchase_rfqs',          'purchasing.view', 'purchasing.manage');
select apply_org_policies('purchase_rfq_lines',     'purchasing.view', 'purchasing.manage');
select apply_org_policies('purchase_quotes',        'purchasing.view', 'purchasing.manage');
select apply_org_policies('purchase_quote_lines',   'purchasing.view', 'purchasing.manage');
select apply_org_policies('purchase_orders',        'purchasing.view', 'purchasing.manage');
select apply_org_policies('purchase_order_lines',   'purchasing.view', 'purchasing.manage');
select apply_org_policies('purchase_receipts',      'purchasing.view', 'purchasing.manage');
select apply_org_policies('purchase_receipt_lines', 'purchasing.view', 'purchasing.manage');
select apply_org_policies('bill_match_overrides',   'finance.view',    'purchasing.override');
-- project managers read the purchase requests (they prepare them through projects.manage)
create policy purchase_requests_read_projects on purchase_requests for select to authenticated
  using (org_id = (select current_org_id()) and has_perm('projects.view'));
create policy purchase_request_lines_read_projects on purchase_request_lines for select to authenticated
  using (org_id = (select current_org_id()) and has_perm('projects.view'));
create policy bill_match_overrides_read_purchasing on bill_match_overrides for select to authenticated
  using (org_id = (select current_org_id()) and has_perm('purchasing.view'));
-- every write goes through the functions below (numbers, statuses, quantities and totals are theirs)
revoke insert, update, delete on purchase_requests, purchase_request_lines, purchase_rfqs, purchase_rfq_lines,
  purchase_quotes, purchase_quote_lines, purchase_orders, purchase_order_lines, purchase_receipts,
  purchase_receipt_lines, bill_match_overrides from anon, authenticated;

create trigger purchase_requests_upd_at before update on purchase_requests for each row execute function set_updated_at();
create trigger purchase_rfqs_upd_at     before update on purchase_rfqs     for each row execute function set_updated_at();
create trigger purchase_orders_upd_at   before update on purchase_orders   for each row execute function set_updated_at();
-- the branch: given, else the project's → the user's default → the company default (0037 / 0043)
create trigger purchase_requests_zbranch before insert or update of branch_id on purchase_requests for each row execute function doc_branch_fill();
create trigger purchase_rfqs_zbranch     before insert or update of branch_id on purchase_rfqs     for each row execute function doc_branch_fill();
create trigger purchase_orders_zbranch   before insert or update of branch_id on purchase_orders   for each row execute function doc_branch_fill();
create trigger purchase_receipts_zbranch before insert or update of branch_id on purchase_receipts for each row execute function doc_branch_fill();

-- branch of a parent row (as 0043)
create or replace function _pr_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select branch_id from purchase_requests where id = p $$;
create or replace function _rfq_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select branch_id from purchase_rfqs where id = p $$;
create or replace function _quote_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select r.branch_id from purchase_quotes q join purchase_rfqs r on r.id = q.rfq_id where q.id = p $$;
create or replace function _po_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select branch_id from purchase_orders where id = p $$;
create or replace function _receipt_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select branch_id from purchase_receipts where id = p $$;

do $$
declare r record;
begin
  for r in select * from (values
    ('purchase_requests',      'branch_id'),
    ('purchase_rfqs',          'branch_id'),
    ('purchase_orders',        'branch_id'),
    ('purchase_receipts',      'branch_id'),
    ('purchase_request_lines', '_pr_branch(request_id)'),
    ('purchase_rfq_lines',     '_rfq_branch(rfq_id)'),
    ('purchase_quotes',        '_rfq_branch(rfq_id)'),
    ('purchase_quote_lines',   '_quote_branch(quote_id)'),
    ('purchase_order_lines',   '_po_branch(order_id)'),
    ('purchase_receipt_lines', '_receipt_branch(receipt_id)'),
    ('bill_match_overrides',   '_bill_branch(bill_id)')
  ) as t(tbl, expr) loop
    execute format('create policy %1$s_branch_scope on %1$I as restrictive for all to authenticated
                      using ((select branch_scope()) is null or %2$s = any((select branch_scope())::uuid[]))
                      with check ((select branch_scope()) is null or %2$s = any((select branch_scope())::uuid[]))', r.tbl, r.expr);
  end loop;
end $$;

-- 0043 _scope_row_branch + the purchasing parents
create or replace function _scope_row_branch(p_kind text, j jsonb)
returns uuid language sql stable security definer set search_path = public as $$
  select case p_kind
    when 'self'             then nullif(j ->> 'branch_id', '')::uuid
    when 'self_default'     then coalesce(nullif(j ->> 'branch_id', '')::uuid, default_branch_id((j ->> 'org_id')::uuid))
    when 'invoice'          then _invoice_branch(nullif(j ->> 'invoice_id', '')::uuid)
    when 'quotation'        then _quotation_branch(nullif(j ->> 'quotation_id', '')::uuid)
    when 'bill'             then _bill_branch(nullif(j ->> 'bill_id', '')::uuid)
    when 'project'          then _project_branch(nullif(j ->> 'project_id', '')::uuid)
    when 'billing'          then _billing_branch(nullif(j ->> 'billing_id', '')::uuid)
    when 'employee'         then _employee_branch(nullif(j ->> 'employee_id', '')::uuid)
    when 'purchase_request' then _pr_branch(nullif(j ->> 'request_id', '')::uuid)
    when 'rfq'              then _rfq_branch(nullif(j ->> 'rfq_id', '')::uuid)
    when 'quote'            then _quote_branch(nullif(j ->> 'quote_id', '')::uuid)
    when 'purchase_order'   then _po_branch(nullif(j ->> 'order_id', '')::uuid)
    when 'receipt'          then _receipt_branch(nullif(j ->> 'receipt_id', '')::uuid)
  end
$$;

do $$
declare r record;
begin
  for r in select * from (values
    ('purchase_requests', 'self'), ('purchase_rfqs', 'self'), ('purchase_orders', 'self'), ('purchase_receipts', 'self'),
    ('purchase_request_lines', 'purchase_request'), ('purchase_rfq_lines', 'rfq'), ('purchase_quotes', 'rfq'),
    ('purchase_quote_lines', 'quote'), ('purchase_order_lines', 'purchase_order'), ('purchase_receipt_lines', 'receipt'),
    ('bill_match_overrides', 'bill')
  ) as t(tbl, kind) loop
    execute format('create trigger %1$s_zzscope before insert or update or delete on %1$I
                      for each row execute function branch_scope_guard(%2$L)', r.tbl, r.kind);
  end loop;
end $$;

-- ── 5. helpers ──────────────────────────────────────────────────────────
create or replace function _purchase_member_name()
returns text language sql stable security definer set search_path = public as $$
  select full_name from org_members where org_id = current_org_id() and user_id = auth.uid()
$$;

-- purchase requests: purchasing.manage or projects.manage
create or replace function _purchase_request_perm()
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id();
begin
  if v_org is null then perform require_perm('purchasing.manage'); end if;     -- the usual «no active organization» / 2FA errors
  if not (has_perm('purchasing.manage') or has_perm('projects.manage')) then
    raise exception 'permission denied: purchasing.manage' using errcode = '42501';
  end if;
  return v_org;
end $$;

-- the cost account a bill line from a purchase order is charged to (by budget category)
create or replace function _purchase_cost_account(p_org uuid, p_category text)
returns uuid language sql stable security definer set search_path = public as $$
  select coalesce(
    (select id from accounts where org_id = p_org and system_key = case p_category
        when 'materials' then 'cost_materials' when 'labour' then 'cost_labour' when 'subcontract' then 'cost_subcontract'
        when 'equipment' then 'cost_equipment' else 'expense_other' end),
    (select id from accounts where org_id = p_org and system_key = 'cost_materials'))
$$;

-- the standard-rated tax code of a VAT rate (0% → no tax code)
create or replace function _purchase_tax_code(p_org uuid, p_rate numeric)
returns uuid language sql stable security definer set search_path = public as $$
  select case when coalesce(p_rate, 0) > 0 then
    (select id from tax_codes where org_id = p_org and active and rate = p_rate order by (category = 'S') desc, code limit 1) end
$$;

-- order totals from the lines
create or replace function _po_totals(p_po uuid)
returns void language sql security definer set search_path = public as $$
  update purchase_orders o set subtotal = s.net, vat_amount = s.vat, total = s.net + s.vat
    from (select coalesce(sum(line_net), 0) as net, coalesce(sum(line_vat), 0) as vat from purchase_order_lines where order_id = p_po) s
   where o.id = p_po
$$;

-- a request's ordered quantities (orders that are not cancelled) and its status;
-- p_check: refuse ordering more than was requested
create or replace function _pr_refresh(p_request uuid, p_check boolean default true)
returns void language plpgsql security definer set search_path = public as $$
declare v_line int;
begin
  if p_request is null then return; end if;
  update purchase_request_lines l
     set ordered_qty = s.q
    from (select x.id, coalesce((select sum(ol.quantity) from purchase_order_lines ol join purchase_orders o on o.id = ol.order_id
                                   where ol.request_line_id = x.id and o.status <> 'cancelled'), 0) as q
            from purchase_request_lines x where x.request_id = p_request) s
   where l.id = s.id and l.ordered_qty is distinct from s.q;
  if p_check then
    select line_no into v_line from purchase_request_lines
     where request_id = p_request and ordered_qty > quantity + 0.0005 order by line_no limit 1;
    if found then raise exception 'the ordered quantity exceeds the requested quantity (request line %)', v_line; end if;
  end if;
  update purchase_requests r set status = case
      when not exists (select 1 from purchase_request_lines x where x.request_id = r.id and x.ordered_qty < x.quantity - 0.0005) then 'ordered'
      when exists (select 1 from purchase_request_lines x where x.request_id = r.id and x.ordered_qty > 0) then 'partially_ordered'
      else 'approved' end
   where r.id = p_request and r.status in ('approved', 'partially_ordered', 'ordered')
     and r.status is distinct from case
      when not exists (select 1 from purchase_request_lines x where x.request_id = r.id and x.ordered_qty < x.quantity - 0.0005) then 'ordered'
      when exists (select 1 from purchase_request_lines x where x.request_id = r.id and x.ordered_qty > 0) then 'partially_ordered'
      else 'approved' end;
end $$;

-- the requests behind an order's lines
create or replace function _po_requests(p_po uuid)
returns uuid[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(distinct rl.request_id), '{}') from purchase_order_lines ol
    join purchase_request_lines rl on rl.id = ol.request_line_id where ol.order_id = p_po
$$;

-- approve an order: its number from the branch series
create or replace function _po_approve(p_po uuid)
returns void language plpgsql security definer set search_path = public as $$
declare o purchase_orders%rowtype;
begin
  update purchase_orders set status = 'approved', number = coalesce(number, next_doc_number(org_id, 'PO', branch_id)),
         approved_at = now(), approved_by = auth.uid(), approved_name = _purchase_member_name(), decision_note = null
   where id = p_po returning * into o;
  perform log_audit(o.org_id, 'purchase_order.approve', 'purchase_order', p_po::text, jsonb_build_object('number', o.number, 'total', o.total));
  perform emit_event(o.org_id, 'purchase_order.approved', 'purchase_order', p_po,
                     jsonb_build_object('number', o.number, 'total', o.total, 'vendor_id', o.vendor_id));
end $$;

-- ── 6. approvals: two more document types in the generic engine (0028) ──
alter table approval_settings drop constraint approval_settings_doc_type_check;
alter table approval_settings add constraint approval_settings_doc_type_check
  check (doc_type in ('progress_billing','payroll_run','purchase_request','purchase_order'));

-- 0028 set_approval_workflow + the purchasing types
create or replace function set_approval_workflow(p_doc_type text, p_enabled boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('settings.manage');
begin
  if p_doc_type not in ('progress_billing','payroll_run','purchase_request','purchase_order') then raise exception 'unknown document type for approvals'; end if;
  insert into approval_settings (org_id, doc_type, enabled) values (v_org, p_doc_type, coalesce(p_enabled, false))
  on conflict (org_id, doc_type) do update set enabled = excluded.enabled, updated_at = now();
  perform log_audit(v_org, 'approval.settings', 'approval_settings', p_doc_type, jsonb_build_object('enabled', p_enabled));
end $$;

-- 0028 _approval_doc_view_perm + the purchasing types
create or replace function _approval_doc_view_perm(p_doc_type text)
returns text language sql immutable as $$
  select case p_doc_type when 'progress_billing' then 'projects.view' when 'payroll_run' then 'payroll.view'
                         when 'purchase_request' then 'purchasing.view' when 'purchase_order' then 'purchasing.view' end
$$;

-- 0028 _approval_doc + the purchasing types (a rejected request / order is a draft again;
-- a purchase request is prepared with purchasing.manage or projects.manage)
create or replace function _approval_doc(p_doc_type text, p_doc_id uuid,
                                         out org_id uuid, out is_draft boolean, out label text, out amount numeric,
                                         out manage_perm text, out link text)
language plpgsql stable security definer set search_path = public as $$
begin
  if p_doc_type = 'progress_billing' then
    select b.org_id, b.status = 'draft', 'مستخلص رقم ' || b.billing_no || ' — ' || p.name_ar,
           (select coalesce(sum(current_amount), 0) from progress_billing_lines where billing_id = b.id),
           'projects.manage', '/projects/' || b.project_id || '/billing/' || b.id
      into org_id, is_draft, label, amount, manage_perm, link
      from progress_billings b join projects p on p.id = b.project_id where b.id = p_doc_id;
  elsif p_doc_type = 'payroll_run' then
    select r.org_id, r.status = 'draft',
           'مسيّر ' || case r.run_type when 'overtime' then 'عمل إضافي' when 'bonus' then 'مكافآت'
                                       when 'other' then coalesce(r.title, 'إضافي') else 'رواتب' end || ' ' || r.period,
           r.total_net, 'payroll.manage', '/payroll/' || r.id
      into org_id, is_draft, label, amount, manage_perm, link
      from payroll_runs r where r.id = p_doc_id;
  elsif p_doc_type = 'purchase_request' then
    select r.org_id, r.status in ('draft','submitted','rejected'),
           'طلب شراء ' || coalesce(r.number, '(مسودة)') || coalesce(' — ' || p.name_ar, ''),
           (select coalesce(sum(round(l.quantity * l.est_unit_price, 2)), 0) from purchase_request_lines l where l.request_id = r.id),
           case when has_perm('purchasing.manage') then 'purchasing.manage' else 'projects.manage' end,
           '/purchasing/requests/' || r.id
      into org_id, is_draft, label, amount, manage_perm, link
      from purchase_requests r left join projects p on p.id = r.project_id where r.id = p_doc_id;
  elsif p_doc_type = 'purchase_order' then
    select o.org_id, o.status in ('draft','submitted','rejected'),
           'أمر شراء ' || coalesce(o.number, '(مسودة)') || ' — ' || v.name_ar, o.total,
           'purchasing.manage', '/purchasing/orders/' || o.id
      into org_id, is_draft, label, amount, manage_perm, link
      from purchase_orders o join vendors v on v.id = o.vendor_id where o.id = p_doc_id;
  else
    raise exception 'unknown document type for approvals';
  end if;
end $$;
revoke execute on function _approval_doc(text, uuid) from public, anon, authenticated;

-- 0028 _approval_build_steps + the purchasing types: one step, holders of purchasing.approve
create or replace function _approval_build_steps(r approval_requests)
returns void language plpgsql security definer set search_path = public as $$
declare g record;
begin
  if r.doc_type = 'progress_billing' then
    insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_perm, approver_name, amount)
    values (r.org_id, r.id, 1, 'اعتماد المالية', 'Finance approval', 'approvals.billing', 'المالية', r.doc_amount);
  elsif r.doc_type = 'payroll_run' then
    for g in
      select e.department_id, _payroll_line_approver(e.id) as approver,
             array_agg(l.id order by e.code) as ids, sum(l.net) as amount
        from payroll_lines l join employees e on e.id = l.employee_id
       where l.run_id = r.doc_id
       group by 1, 2
    loop
      insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_employee_id, approver_name,
                                  department_id, scope_ids, amount)
      select r.org_id, r.id, 1, coalesce(d.name_ar, 'بدون قسم'), coalesce(d.name_en, d.name_ar, 'No department'),
             g.approver, m.first_name_ar || ' ' || m.last_name_ar, g.department_id, g.ids, g.amount
        from (select 1) x
        left join departments d on d.id = g.department_id
        left join employees m on m.id = g.approver;
    end loop;
  elsif r.doc_type in ('purchase_request', 'purchase_order') then
    insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_perm, approver_name, amount)
    values (r.org_id, r.id, 1, 'اعتماد المشتريات', 'Purchasing approval', 'purchasing.approve', 'معتمد المشتريات', r.doc_amount);
  end if;
end $$;
revoke execute on function _approval_build_steps(approval_requests) from public, anon, authenticated;

-- 0028 approval_step_details + the lines of a purchase request / order
create or replace function approval_step_details(p_step uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s approval_steps%rowtype; r approval_requests%rowtype;
begin
  select * into s from approval_steps where id = p_step and org_id = current_org_id();
  if not found then raise exception 'approval step not found'; end if;
  select * into r from approval_requests where id = s.request_id;
  if _approval_can_decide(s) is null and not has_perm(_approval_doc_view_perm(r.doc_type)) then
    raise exception 'permission denied: %', _approval_doc_view_perm(r.doc_type) using errcode = '42501';
  end if;
  if r.doc_type = 'progress_billing' then
    return coalesce((select jsonb_agg(jsonb_build_object('item_no', b.item_no, 'description', b.description, 'unit', b.unit,
                     'contract_qty', b.quantity, 'previous_qty', l.previous_qty, 'cumulative_qty', l.cumulative_qty,
                     'unit_price', l.unit_price, 'amount', l.current_amount) order by b.sort, b.item_no)
                       from progress_billing_lines l join project_boq_items b on b.id = l.boq_item_id
                      where l.billing_id = r.doc_id and l.cumulative_qty <> l.previous_qty), '[]'::jsonb);
  elsif r.doc_type = 'payroll_run' then
    return coalesce((select jsonb_agg(jsonb_build_object('code', e.code, 'name', e.first_name_ar || ' ' || e.last_name_ar,
                     'job_title', e.job_title, 'gross', l.gross, 'deductions', l.gosi_employee + l.advance_deduction + l.other_deductions,
                     'net', l.net) order by e.code)
                       from payroll_lines l join employees e on e.id = l.employee_id
                      where l.id = any(s.scope_ids)), '[]'::jsonb);
  elsif r.doc_type = 'purchase_request' then
    return coalesce((select jsonb_agg(jsonb_build_object('item_no', l.line_no, 'description', l.description, 'unit', l.unit,
                     'quantity', l.quantity, 'unit_price', l.est_unit_price, 'amount', round(l.quantity * l.est_unit_price, 2),
                     'needed_by', l.needed_by) order by l.line_no)
                       from purchase_request_lines l where l.request_id = r.doc_id), '[]'::jsonb);
  elsif r.doc_type = 'purchase_order' then
    return coalesce((select jsonb_agg(jsonb_build_object('item_no', l.line_no, 'description', l.description, 'unit', l.unit,
                     'quantity', l.quantity, 'unit_price', l.unit_price, 'amount', l.line_net) order by l.line_no)
                       from purchase_order_lines l where l.order_id = r.doc_id), '[]'::jsonb);
  end if;
  return '[]'::jsonb;
end $$;

-- the engine moves the purchasing documents: submitted → approved / rejected / back to draft
create or replace function purchase_approval_sync()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.doc_type = 'purchase_request' then
    if tg_op = 'INSERT' then
      if not exists (select 1 from purchase_request_lines where request_id = new.doc_id) then
        raise exception 'the purchase request has no lines';
      end if;
      update purchase_requests set status = 'submitted', submitted_at = now(), decision_note = null,
             number = coalesce(number, next_doc_number(org_id, 'PR', branch_id))
       where id = new.doc_id;
    elsif new.status = 'approved' then
      update purchase_requests set status = 'approved', approved_at = now(), approved_by = auth.uid(), approved_name = _purchase_member_name()
       where id = new.doc_id and status = 'submitted';
      perform _pr_refresh(new.doc_id, false);
    elsif new.status = 'rejected' then
      update purchase_requests set status = 'rejected', decision_note = new.decision_note where id = new.doc_id and status = 'submitted';
    elsif new.status = 'cancelled' then
      update purchase_requests set status = 'draft' where id = new.doc_id and status = 'submitted';
    end if;
  elsif new.doc_type = 'purchase_order' then
    if tg_op = 'INSERT' then
      if not exists (select 1 from purchase_order_lines where order_id = new.doc_id) then
        raise exception 'the purchase order has no lines';
      end if;
      update purchase_orders set status = 'submitted', submitted_at = now(), decision_note = null where id = new.doc_id;
    elsif new.status = 'approved' then
      if exists (select 1 from purchase_orders where id = new.doc_id and status = 'submitted') then
        perform _po_approve(new.doc_id);
      end if;
    elsif new.status = 'rejected' then
      update purchase_orders set status = 'rejected', decision_note = new.decision_note where id = new.doc_id and status = 'submitted';
    elsif new.status = 'cancelled' then
      update purchase_orders set status = 'draft' where id = new.doc_id and status = 'submitted';
    end if;
  end if;
  return null;
end $$;
create trigger approval_requests_purchasing after insert or update of status on approval_requests
  for each row when (new.doc_type in ('purchase_request', 'purchase_order')) execute function purchase_approval_sync();

-- ── 7. purchase requests ────────────────────────────────────────────────
-- create / update a draft (or rejected) request with its lines
-- p: { id?, project_id, branch_id, request_date, needed_by, notes,
--      lines: [{ item_id, description, unit, quantity, needed_by, project_id, boq_item_id, budget_category, est_unit_price }] }
create or replace function save_purchase_request(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := _purchase_request_perm(); v_id uuid := nullif(p ->> 'id', '')::uuid;
  v_project uuid := nullif(p ->> 'project_id', '')::uuid; r purchase_requests%rowtype; x record; n int := 0;
  v_item uuid; v_desc text; v_qty numeric; v_price numeric; v_cat text; v_lproj uuid; v_boq uuid; v_boq_proj uuid;
begin
  if v_project is not null and not exists (select 1 from projects where id = v_project and org_id = v_org) then
    raise exception 'project not found';
  end if;
  if v_id is null then
    insert into purchase_requests (org_id, branch_id, project_id, request_date, needed_by, notes, requester_name)
    values (v_org, nullif(p ->> 'branch_id', '')::uuid, v_project, coalesce(nullif(p ->> 'request_date', '')::date, local_today()),
            nullif(p ->> 'needed_by', '')::date, nullif(trim(p ->> 'notes'), ''), _purchase_member_name())
    returning * into r;
  else
    select * into r from purchase_requests where id = v_id and org_id = v_org for update;
    if not found then raise exception 'purchase request not found'; end if;
    if r.status not in ('draft', 'rejected') then raise exception 'only a draft purchase request can be changed'; end if;
    update purchase_requests
       set project_id = v_project, branch_id = coalesce(nullif(p ->> 'branch_id', '')::uuid, branch_id),
           request_date = coalesce(nullif(p ->> 'request_date', '')::date, request_date),
           needed_by = nullif(p ->> 'needed_by', '')::date, notes = nullif(trim(p ->> 'notes'), '')
     where id = v_id returning * into r;
    delete from purchase_request_lines where request_id = v_id;
  end if;

  for x in select e.value as l from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) e loop
    v_item := nullif(x.l ->> 'item_id', '')::uuid;
    v_desc := nullif(trim(x.l ->> 'description'), '');
    continue when v_item is null and v_desc is null;
    n := n + 1;
    if v_item is not null then
      if not exists (select 1 from items where id = v_item and org_id = v_org) then raise exception 'line %: item not found', n; end if;
      v_desc := coalesce(v_desc, (select name_ar from items where id = v_item));
    end if;
    v_qty := coalesce(nullif(x.l ->> 'quantity', '')::numeric, 0);
    if v_qty <= 0 then raise exception 'line %: the quantity must be above zero', n; end if;
    v_price := coalesce(nullif(x.l ->> 'est_unit_price', '')::numeric, 0);
    if v_price < 0 then raise exception 'line %: the estimated price cannot be negative', n; end if;
    v_cat := coalesce(nullif(x.l ->> 'budget_category', ''), 'materials');
    if v_cat not in ('materials','labour','subcontract','equipment','overhead','other') then raise exception 'line %: invalid budget category', n; end if;
    v_lproj := coalesce(nullif(x.l ->> 'project_id', '')::uuid, r.project_id);
    v_boq := nullif(x.l ->> 'boq_item_id', '')::uuid;
    if v_boq is not null then
      select project_id into v_boq_proj from project_boq_items where id = v_boq and org_id = v_org and not is_group;
      if not found then raise exception 'line %: BOQ item not found', n; end if;
      if v_lproj is not null and v_lproj <> v_boq_proj then raise exception 'line %: the BOQ item belongs to another project', n; end if;
      v_lproj := v_boq_proj;
    end if;
    if v_lproj is not null and not exists (select 1 from projects where id = v_lproj and org_id = v_org) then
      raise exception 'line %: project not found', n;
    end if;
    insert into purchase_request_lines (org_id, request_id, line_no, item_id, description, unit, quantity, needed_by,
                                        project_id, boq_item_id, budget_category, est_unit_price)
    values (v_org, r.id, n, v_item, v_desc, nullif(trim(x.l ->> 'unit'), ''), v_qty, nullif(x.l ->> 'needed_by', '')::date,
            v_lproj, v_boq, v_cat, v_price);
  end loop;
  perform log_audit(v_org, case when v_id is null then 'purchase_request.create' else 'purchase_request.update' end,
                    'purchase_request', r.id::text, jsonb_build_object('lines', n));
  return r.id;
end $$;

-- submit: through the approval workflow when it is on, else approved at once
create or replace function submit_purchase_request(p_id uuid, p_note text default null)
returns text language plpgsql security definer set search_path = public as $$
declare v_org uuid := _purchase_request_perm(); r purchase_requests%rowtype;
begin
  select * into r from purchase_requests where id = p_id and org_id = v_org for update;
  if not found then raise exception 'purchase request not found'; end if;
  if r.status not in ('draft', 'rejected') then raise exception 'only a draft purchase request can be submitted'; end if;
  if not exists (select 1 from purchase_request_lines where request_id = p_id) then raise exception 'the purchase request has no lines'; end if;
  if r.number is null then
    update purchase_requests set number = next_doc_number(v_org, 'PR', branch_id) where id = p_id;
  end if;
  if approval_enabled(v_org, 'purchase_request') then
    perform submit_for_approval('purchase_request', p_id, p_note);    -- → submitted (trigger)
    return 'submitted';
  end if;
  update purchase_requests set status = 'approved', submitted_at = now(), approved_at = now(), approved_by = auth.uid(),
         approved_name = _purchase_member_name(), decision_note = null
   where id = p_id returning * into r;
  perform log_audit(v_org, 'purchase_request.approve', 'purchase_request', p_id::text, jsonb_build_object('number', r.number, 'workflow', false));
  perform emit_event(v_org, 'purchase_request.approved', 'purchase_request', p_id, jsonb_build_object('number', r.number));
  return 'approved';
end $$;

-- cancel a request nothing was ordered on (a live approval request is withdrawn)
create or replace function cancel_purchase_request(p_id uuid, p_reason text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := _purchase_request_perm(); r purchase_requests%rowtype; v_live uuid;
begin
  select * into r from purchase_requests where id = p_id and org_id = v_org for update;
  if not found then raise exception 'purchase request not found'; end if;
  if r.status in ('cancelled', 'ordered', 'partially_ordered') or exists (
       select 1 from purchase_order_lines ol join purchase_orders o on o.id = ol.order_id
         join purchase_request_lines rl on rl.id = ol.request_line_id
        where rl.request_id = p_id and o.status <> 'cancelled') then
    raise exception 'the purchase request already has purchase orders — cancel them first';
  end if;
  v_live := (_approval_live('purchase_request', p_id)).id;
  if v_live is not null and r.status = 'submitted' then perform cancel_approval(v_live, p_reason); end if;
  update purchase_requests set status = 'cancelled', cancel_reason = nullif(trim(p_reason), '') where id = p_id;
  perform log_audit(v_org, 'purchase_request.cancel', 'purchase_request', p_id::text, jsonb_build_object('reason', p_reason));
end $$;

-- ── 8. RFQs and vendor quotes ───────────────────────────────────────────
-- an RFQ to several vendors for what is still to order on an approved request
create or replace function create_rfq(p_request uuid, p_vendors uuid[], p_due date default null, p_notes text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.manage'); r purchase_requests%rowtype; v_id uuid; n int;
begin
  select * into r from purchase_requests where id = p_request and org_id = v_org;
  if not found then raise exception 'purchase request not found'; end if;
  if r.status not in ('approved', 'partially_ordered') then raise exception 'the purchase request is not approved'; end if;
  if coalesce(cardinality(p_vendors), 0) = 0 then raise exception 'choose at least one vendor'; end if;
  if exists (select 1 from unnest(p_vendors) x where not exists (select 1 from vendors v where v.id = x and v.org_id = v_org)) then
    raise exception 'vendor not found';
  end if;
  insert into purchase_rfqs (org_id, branch_id, number, request_id, project_id, title, due_date, notes)
  values (v_org, r.branch_id, next_doc_number(v_org, 'RFQ', r.branch_id), r.id, r.project_id,
          'طلب عروض أسعار — ' || r.number, p_due, nullif(trim(p_notes), ''))
  returning id into v_id;
  insert into purchase_rfq_lines (org_id, rfq_id, line_no, request_line_id, item_id, description, unit, quantity, project_id, boq_item_id, budget_category)
  select v_org, v_id, row_number() over (order by l.line_no), l.id, l.item_id, l.description, l.unit, l.quantity - l.ordered_qty,
         l.project_id, l.boq_item_id, l.budget_category
    from purchase_request_lines l where l.request_id = r.id and l.quantity - l.ordered_qty > 0.0005;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'nothing is left to order on this purchase request'; end if;
  insert into purchase_quotes (org_id, rfq_id, vendor_id)
  select distinct v_org, v_id, x from unnest(p_vendors) x;
  perform log_audit(v_org, 'rfq.create', 'rfq', v_id::text, jsonb_build_object('request_id', r.id, 'vendors', cardinality(p_vendors)));
  return v_id;
end $$;

create or replace function add_rfq_vendor(p_rfq uuid, p_vendor uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.manage'); v_id uuid;
begin
  if not exists (select 1 from purchase_rfqs where id = p_rfq and org_id = v_org and status = 'open') then raise exception 'open RFQ not found'; end if;
  if not exists (select 1 from vendors where id = p_vendor and org_id = v_org) then raise exception 'vendor not found'; end if;
  insert into purchase_quotes (org_id, rfq_id, vendor_id) values (v_org, p_rfq, p_vendor)
  on conflict (rfq_id, vendor_id) do nothing returning id into v_id;
  return coalesce(v_id, (select id from purchase_quotes where rfq_id = p_rfq and vendor_id = p_vendor));
end $$;

-- record a vendor's quote: p { rfq_id, vendor_id, quote_ref, quote_date, delivery_days, valid_until,
--   payment_terms, vat_rate, notes, lines: [{ rfq_line_id, unit_price, available }] }
create or replace function save_rfq_quote(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.manage'); v_rfq uuid := nullif(p ->> 'rfq_id', '')::uuid;
        v_vendor uuid := nullif(p ->> 'vendor_id', '')::uuid; v_id uuid; x record; n int := 0; v_vat numeric; v_days int;
begin
  if not exists (select 1 from purchase_rfqs where id = v_rfq and org_id = v_org and status = 'open') then raise exception 'open RFQ not found'; end if;
  if not exists (select 1 from vendors where id = v_vendor and org_id = v_org) then raise exception 'vendor not found'; end if;
  v_vat := coalesce(nullif(p ->> 'vat_rate', '')::numeric, 15);
  if v_vat not between 0 and 100 then raise exception 'invalid VAT rate'; end if;
  v_days := nullif(p ->> 'delivery_days', '')::int;
  if v_days < 0 then raise exception 'delivery days cannot be negative'; end if;
  insert into purchase_quotes (org_id, rfq_id, vendor_id, status, quote_ref, quote_date, delivery_days, valid_until, payment_terms, vat_rate, notes, received_at)
  values (v_org, v_rfq, v_vendor, 'received', nullif(trim(p ->> 'quote_ref'), ''), coalesce(nullif(p ->> 'quote_date', '')::date, local_today()),
          v_days, nullif(p ->> 'valid_until', '')::date, nullif(trim(p ->> 'payment_terms'), ''), v_vat, nullif(trim(p ->> 'notes'), ''), now())
  on conflict (rfq_id, vendor_id) do update set status = 'received', quote_ref = excluded.quote_ref, quote_date = excluded.quote_date,
    delivery_days = excluded.delivery_days, valid_until = excluded.valid_until, payment_terms = excluded.payment_terms,
    vat_rate = excluded.vat_rate, notes = excluded.notes, received_at = now()
  returning id into v_id;
  delete from purchase_quote_lines where quote_id = v_id;
  for x in select (e ->> 'rfq_line_id')::uuid as line, nullif(e ->> 'unit_price', '')::numeric as price,
                  coalesce((e ->> 'available')::boolean, true) as available
             from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) e loop
    if not exists (select 1 from purchase_rfq_lines where id = x.line and rfq_id = v_rfq) then raise exception 'RFQ line not found'; end if;
    continue when x.price is null and x.available;
    if x.price < 0 then raise exception 'a quoted price cannot be negative'; end if;
    insert into purchase_quote_lines (org_id, quote_id, rfq_line_id, unit_price, available)
    values (v_org, v_id, x.line, coalesce(x.price, 0), x.available and x.price is not null);
    n := n + 1;
  end loop;
  if not exists (select 1 from purchase_quote_lines where quote_id = v_id and available) then
    raise exception 'enter the vendor''s price for at least one line';
  end if;
  perform log_audit(v_org, 'rfq.quote', 'rfq', v_rfq::text, jsonb_build_object('vendor_id', v_vendor, 'lines', n));
  return v_id;
end $$;

-- award: p_award [{ rfq_line_id, quote_id }] (a whole vendor = all its quoted lines) → one draft order per vendor
create or replace function award_rfq(p_rfq uuid, p_award jsonb)
returns uuid[] language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.manage'); f purchase_rfqs%rowtype; q record; v_po uuid; v_ids uuid[] := '{}'; v_req uuid;
        v_aw jsonb := coalesce(p_award, '[]'::jsonb);
begin
  select * into f from purchase_rfqs where id = p_rfq and org_id = v_org for update;
  if not found or f.status <> 'open' then raise exception 'open RFQ not found'; end if;
  if jsonb_typeof(v_aw) <> 'array' or jsonb_array_length(v_aw) = 0 then raise exception 'choose the lines to award'; end if;
  if exists (select a.rfq_line_id from jsonb_to_recordset(v_aw) a(rfq_line_id uuid, quote_id uuid) group by 1 having count(*) > 1) then
    raise exception 'a line can be awarded to one vendor only';
  end if;
  if exists (select 1 from jsonb_to_recordset(v_aw) a(rfq_line_id uuid, quote_id uuid)
              where not exists (select 1 from purchase_rfq_lines l where l.id = a.rfq_line_id and l.rfq_id = p_rfq)) then
    raise exception 'RFQ line not found';
  end if;
  if exists (select 1 from jsonb_to_recordset(v_aw) a(rfq_line_id uuid, quote_id uuid) where not exists (
               select 1 from purchase_quotes qq join purchase_quote_lines ql on ql.quote_id = qq.id
                where qq.id = a.quote_id and qq.rfq_id = p_rfq and qq.status = 'received' and ql.rfq_line_id = a.rfq_line_id and ql.available)) then
    raise exception 'the vendor did not quote an awarded line';
  end if;
  for q in select qq.* from purchase_quotes qq
            where qq.id in (select a.quote_id from jsonb_to_recordset(v_aw) a(rfq_line_id uuid, quote_id uuid))
            order by qq.created_at, qq.id loop
    insert into purchase_orders (org_id, branch_id, vendor_id, project_id, request_id, rfq_id, quote_id, delivery_date, payment_terms, notes)
    values (v_org, f.branch_id, q.vendor_id, f.project_id, f.request_id, f.id, q.id,
            case when q.delivery_days is not null then local_today() + q.delivery_days end, q.payment_terms,
            'ترسية ' || f.number || coalesce(' — عرض المورد ' || q.quote_ref, ''))
    returning id into v_po;
    insert into purchase_order_lines (org_id, order_id, line_no, request_line_id, quote_line_id, item_id, description, unit, quantity,
                                      unit_price, vat_rate, project_id, boq_item_id, budget_category)
    select v_org, v_po, row_number() over (order by l.line_no), l.request_line_id, ql.id, l.item_id, l.description, l.unit, l.quantity,
           ql.unit_price, q.vat_rate, l.project_id, l.boq_item_id, l.budget_category
      from jsonb_to_recordset(v_aw) a(rfq_line_id uuid, quote_id uuid)
      join purchase_rfq_lines l on l.id = a.rfq_line_id
      join purchase_quote_lines ql on ql.quote_id = q.id and ql.rfq_line_id = l.id
     where a.quote_id = q.id;
    update purchase_quote_lines set awarded = true
     where quote_id = q.id and rfq_line_id in (select a.rfq_line_id from jsonb_to_recordset(v_aw) a(rfq_line_id uuid, quote_id uuid) where a.quote_id = q.id);
    perform _po_totals(v_po);
    v_ids := v_ids || v_po;
  end loop;
  update purchase_quotes set status = case when id in (select a.quote_id from jsonb_to_recordset(v_aw) a(rfq_line_id uuid, quote_id uuid))
                                           then 'awarded' else 'not_awarded' end
   where rfq_id = p_rfq and status in ('invited', 'received');
  update purchase_rfqs set status = 'awarded', awarded_at = now() where id = p_rfq;
  for v_req in select distinct rl.request_id from purchase_rfq_lines l join purchase_request_lines rl on rl.id = l.request_line_id
                where l.rfq_id = p_rfq loop
    perform _pr_refresh(v_req);
  end loop;
  perform log_audit(v_org, 'rfq.award', 'rfq', p_rfq::text, jsonb_build_object('orders', to_jsonb(v_ids)));
  perform emit_event(v_org, 'rfq.awarded', 'rfq', p_rfq, jsonb_build_object('orders', to_jsonb(v_ids)));
  return v_ids;
end $$;

create or replace function cancel_rfq(p_rfq uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.manage');
begin
  update purchase_rfqs set status = 'cancelled' where id = p_rfq and org_id = v_org and status = 'open';
  if not found then raise exception 'open RFQ not found'; end if;
  perform log_audit(v_org, 'rfq.cancel', 'rfq', p_rfq::text);
end $$;

-- ── 9. purchase orders ──────────────────────────────────────────────────
-- create / update a draft (or rejected) order:
-- p { id?, vendor_id, project_id, branch_id, request_id, order_date, delivery_date, payment_terms, delivery_place, notes, doc_language,
--     lines: [{ request_line_id, quote_line_id, item_id, description, unit, quantity, unit_price, vat_rate, project_id, boq_item_id, budget_category }] }
create or replace function save_purchase_order(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('purchasing.manage'); v_id uuid := nullif(p ->> 'id', '')::uuid; o purchase_orders%rowtype;
  v_vendor uuid := nullif(p ->> 'vendor_id', '')::uuid; v_project uuid := nullif(p ->> 'project_id', '')::uuid;
  v_lang text := nullif(p ->> 'doc_language', ''); v_reqs uuid[] := '{}'; v_req uuid; x record; n int := 0;
  v_rl purchase_request_lines%rowtype; v_desc text; v_qty numeric; v_price numeric; v_vat numeric; v_cat text; v_lproj uuid; v_boq uuid; v_boq_proj uuid;
  v_item uuid;
begin
  if v_vendor is null or not exists (select 1 from vendors where id = v_vendor and org_id = v_org) then raise exception 'choose the vendor'; end if;
  if v_project is not null and not exists (select 1 from projects where id = v_project and org_id = v_org) then raise exception 'project not found'; end if;
  if v_lang is not null and v_lang not in ('ar', 'en', 'bi') then raise exception 'unknown document language: %', v_lang; end if;
  if v_id is null then
    insert into purchase_orders (org_id, branch_id, vendor_id, project_id, request_id, order_date, delivery_date, payment_terms, delivery_place, notes, doc_language)
    values (v_org, nullif(p ->> 'branch_id', '')::uuid, v_vendor, v_project, nullif(p ->> 'request_id', '')::uuid,
            coalesce(nullif(p ->> 'order_date', '')::date, local_today()), nullif(p ->> 'delivery_date', '')::date,
            nullif(trim(p ->> 'payment_terms'), ''), nullif(trim(p ->> 'delivery_place'), ''), nullif(trim(p ->> 'notes'), ''), v_lang)
    returning * into o;
  else
    select * into o from purchase_orders where id = v_id and org_id = v_org for update;
    if not found then raise exception 'purchase order not found'; end if;
    if o.status not in ('draft', 'rejected') then raise exception 'only a draft purchase order can be changed'; end if;
    v_reqs := _po_requests(v_id);
    update purchase_orders
       set vendor_id = v_vendor, project_id = v_project, branch_id = coalesce(nullif(p ->> 'branch_id', '')::uuid, branch_id),
           order_date = coalesce(nullif(p ->> 'order_date', '')::date, order_date), delivery_date = nullif(p ->> 'delivery_date', '')::date,
           payment_terms = nullif(trim(p ->> 'payment_terms'), ''), delivery_place = nullif(trim(p ->> 'delivery_place'), ''),
           notes = nullif(trim(p ->> 'notes'), ''), doc_language = v_lang
     where id = v_id returning * into o;
    delete from purchase_order_lines where order_id = v_id;
  end if;

  for x in select e.value as l from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) e loop
    v_item := nullif(x.l ->> 'item_id', '')::uuid;
    v_desc := nullif(trim(x.l ->> 'description'), '');
    continue when v_desc is null and v_item is null;
    n := n + 1;
    if v_item is not null then
      if not exists (select 1 from items where id = v_item and org_id = v_org) then raise exception 'line %: item not found', n; end if;
      v_desc := coalesce(v_desc, (select name_ar from items where id = v_item));
    end if;
    v_qty := coalesce(nullif(x.l ->> 'quantity', '')::numeric, 0);
    if v_qty <= 0 then raise exception 'line %: the quantity must be above zero', n; end if;
    v_price := coalesce(nullif(x.l ->> 'unit_price', '')::numeric, 0);
    if v_price < 0 then raise exception 'line %: the price cannot be negative', n; end if;
    v_vat := coalesce(nullif(x.l ->> 'vat_rate', '')::numeric, 15);
    if v_vat not between 0 and 100 then raise exception 'line %: invalid VAT rate', n; end if;
    v_rl := null;
    if nullif(x.l ->> 'request_line_id', '') is not null then
      select * into v_rl from purchase_request_lines where id = (x.l ->> 'request_line_id')::uuid and org_id = v_org;
      if not found then raise exception 'line %: purchase request line not found', n; end if;
      if not exists (select 1 from purchase_requests where id = v_rl.request_id and status in ('approved', 'partially_ordered', 'ordered')) then
        raise exception 'the purchase request is not approved';
      end if;
      v_reqs := v_reqs || v_rl.request_id;
    end if;
    v_cat := coalesce(nullif(x.l ->> 'budget_category', ''), v_rl.budget_category, 'materials');
    if v_cat not in ('materials','labour','subcontract','equipment','overhead','other') then raise exception 'line %: invalid budget category', n; end if;
    v_lproj := coalesce(nullif(x.l ->> 'project_id', '')::uuid, v_rl.project_id, v_project);
    v_boq := coalesce(nullif(x.l ->> 'boq_item_id', '')::uuid, v_rl.boq_item_id);
    if v_boq is not null then
      select project_id into v_boq_proj from project_boq_items where id = v_boq and org_id = v_org;
      if not found then raise exception 'line %: BOQ item not found', n; end if;
      if v_lproj is not null and v_lproj <> v_boq_proj then raise exception 'line %: the BOQ item belongs to another project', n; end if;
      v_lproj := v_boq_proj;
    end if;
    if v_lproj is not null and not exists (select 1 from projects where id = v_lproj and org_id = v_org) then
      raise exception 'line %: project not found', n;
    end if;
    insert into purchase_order_lines (org_id, order_id, line_no, request_line_id, quote_line_id, item_id, description, unit, quantity,
                                      unit_price, vat_rate, project_id, boq_item_id, budget_category)
    values (v_org, o.id, n, v_rl.id,
            (select ql.id from purchase_quote_lines ql where ql.id = nullif(x.l ->> 'quote_line_id', '')::uuid and ql.org_id = v_org),
            v_item, v_desc, coalesce(nullif(trim(x.l ->> 'unit'), ''), v_rl.unit), v_qty, v_price, v_vat, v_lproj, v_boq, v_cat);
  end loop;
  perform _po_totals(o.id);
  for v_req in select distinct u from unnest(v_reqs) u loop perform _pr_refresh(v_req); end loop;
  perform log_audit(v_org, case when v_id is null then 'purchase_order.create' else 'purchase_order.update' end,
                    'purchase_order', o.id::text, jsonb_build_object('lines', n));
  return o.id;
end $$;

-- a draft order for what is still to order on an approved request, at the estimated prices
create or replace function po_from_request(p_request uuid, p_vendor uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.manage'); r purchase_requests%rowtype;
begin
  select * into r from purchase_requests where id = p_request and org_id = v_org;
  if not found then raise exception 'purchase request not found'; end if;
  if r.status not in ('approved', 'partially_ordered') then raise exception 'the purchase request is not approved'; end if;
  if not exists (select 1 from purchase_request_lines where request_id = r.id and quantity - ordered_qty > 0.0005) then
    raise exception 'nothing is left to order on this purchase request';
  end if;
  return save_purchase_order(jsonb_build_object('vendor_id', p_vendor, 'project_id', r.project_id, 'branch_id', r.branch_id, 'request_id', r.id,
    'delivery_date', r.needed_by, 'notes', 'من طلب الشراء ' || r.number,
    'lines', (select jsonb_agg(jsonb_build_object('request_line_id', l.id, 'item_id', l.item_id, 'description', l.description, 'unit', l.unit,
                     'quantity', l.quantity - l.ordered_qty, 'unit_price', l.est_unit_price, 'vat_rate', 15, 'project_id', l.project_id,
                     'boq_item_id', l.boq_item_id, 'budget_category', l.budget_category) order by l.line_no)
                from purchase_request_lines l where l.request_id = r.id and l.quantity - l.ordered_qty > 0.0005)));
end $$;

-- submit: the workflow when on (and the total reaches the threshold), else approved at once —
-- by a holder of purchasing.approve when the workflow is off, by the preparer below the threshold
create or replace function submit_purchase_order(p_id uuid, p_note text default null)
returns text language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.manage'); o purchase_orders%rowtype; v_thr numeric;
begin
  select * into o from purchase_orders where id = p_id and org_id = v_org for update;
  if not found then raise exception 'purchase order not found'; end if;
  if o.status not in ('draft', 'rejected') then raise exception 'only a draft purchase order can be submitted'; end if;
  if not exists (select 1 from purchase_order_lines where order_id = p_id) then raise exception 'the purchase order has no lines'; end if;
  perform _po_totals(p_id);
  select * into o from purchase_orders where id = p_id;
  if o.total <= 0 then raise exception 'the purchase order total must be above zero'; end if;
  v_thr := (select po_approval_threshold from purchase_settings where org_id = v_org);
  if approval_enabled(v_org, 'purchase_order') and (v_thr is null or o.total >= v_thr) then
    perform submit_for_approval('purchase_order', p_id, p_note);      -- → submitted (trigger)
    return 'submitted';
  end if;
  if not approval_enabled(v_org, 'purchase_order') then perform require_perm('purchasing.approve'); end if;
  update purchase_orders set submitted_at = now() where id = p_id;
  perform _po_approve(p_id);
  return 'approved';
end $$;

create or replace function mark_purchase_order_sent(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.manage');
begin
  update purchase_orders set status = 'sent', sent_at = now() where id = p_id and org_id = v_org and status = 'approved';
  if not found then raise exception 'only an approved purchase order can be marked as sent'; end if;
  perform log_audit(v_org, 'purchase_order.sent', 'purchase_order', p_id::text);
end $$;

-- close: nothing more is expected (the rest is no longer committed)
create or replace function close_purchase_order(p_id uuid, p_reason text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.manage');
begin
  update purchase_orders set status = 'closed', closed_at = now(), cancel_reason = nullif(trim(p_reason), '')
   where id = p_id and org_id = v_org and status in ('approved', 'sent', 'partially_received', 'received');
  if not found then raise exception 'only an approved purchase order can be closed'; end if;
  perform log_audit(v_org, 'purchase_order.close', 'purchase_order', p_id::text, jsonb_build_object('reason', p_reason));
end $$;

-- cancel: nothing received or billed yet (a live approval request is withdrawn)
create or replace function cancel_purchase_order(p_id uuid, p_reason text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.manage'); o purchase_orders%rowtype; v_live uuid; v_req uuid;
begin
  select * into o from purchase_orders where id = p_id and org_id = v_org for update;
  if not found then raise exception 'purchase order not found'; end if;
  if exists (select 1 from purchase_order_lines where order_id = p_id and (received_qty > 0 or billed_qty > 0))
     or exists (select 1 from bill_lines bl join purchase_order_lines ol on ol.id = bl.po_line_id where ol.order_id = p_id) then
    raise exception 'goods were received or billed on this purchase order — close it instead';
  end if;
  if o.status not in ('draft', 'submitted', 'rejected', 'approved', 'sent') then raise exception 'this purchase order can no longer be cancelled'; end if;
  if coalesce(trim(p_reason), '') = '' and o.status not in ('draft', 'rejected') then raise exception 'a reason for the cancellation is required'; end if;
  v_live := (_approval_live('purchase_order', p_id)).id;
  if v_live is not null and o.status = 'submitted' then perform cancel_approval(v_live, p_reason); end if;
  update purchase_orders set status = 'cancelled', cancel_reason = nullif(trim(p_reason), '') where id = p_id;
  for v_req in select unnest(_po_requests(p_id)) loop perform _pr_refresh(v_req, false); end loop;
  perform log_audit(v_org, 'purchase_order.cancel', 'purchase_order', p_id::text, jsonb_build_object('reason', p_reason));
end $$;

-- delete a draft that was never numbered (request) / never submitted (order)
create or replace function delete_purchase_draft(p_kind text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid; v_reqs uuid[]; v_req uuid;
begin
  if p_kind = 'request' then
    v_org := _purchase_request_perm();
    delete from purchase_requests where id = p_id and org_id = v_org and status = 'draft' and number is null;
    if not found then raise exception 'only a draft that was never submitted can be deleted'; end if;
  elsif p_kind = 'order' then
    v_org := require_perm('purchasing.manage');
    if (_approval_live('purchase_order', p_id)).id is not null then raise exception 'this document is under approval'; end if;
    v_reqs := _po_requests(p_id);
    delete from purchase_orders where id = p_id and org_id = v_org and status = 'draft' and number is null
       and not exists (select 1 from approval_requests a where a.doc_type = 'purchase_order' and a.doc_id = p_id);
    if not found then raise exception 'only a draft that was never submitted can be deleted'; end if;
    for v_req in select unnest(v_reqs) loop perform _pr_refresh(v_req, false); end loop;
  else
    raise exception 'unknown purchasing document: %', p_kind;
  end if;
  perform log_audit(v_org, 'purchasing.delete_draft', p_kind, p_id::text);
end $$;

-- ── 10. receipts ────────────────────────────────────────────────────────
-- p { order_id, receipt_date, receiver_name, notes, lines: [{ order_line_id, quantity, notes }] }
create or replace function create_purchase_receipt(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('purchasing.manage'); o purchase_orders%rowtype; l purchase_order_lines%rowtype; x record;
  v_id uuid; v_tol numeric; n int := 0;
begin
  select * into o from purchase_orders where id = nullif(p ->> 'order_id', '')::uuid and org_id = v_org for update;
  if not found then raise exception 'purchase order not found'; end if;
  if o.status not in ('approved', 'sent', 'partially_received') then raise exception 'the purchase order is not open for receiving'; end if;
  v_tol := _purchase_tolerance(v_org, 'receipt');
  insert into purchase_receipts (org_id, branch_id, number, order_id, receipt_date, receiver_name, notes)
  values (v_org, o.branch_id, next_doc_number(v_org, 'GRN', o.branch_id), o.id, coalesce(nullif(p ->> 'receipt_date', '')::date, local_today()),
          coalesce(nullif(trim(p ->> 'receiver_name'), ''), _purchase_member_name()), nullif(trim(p ->> 'notes'), ''))
  returning id into v_id;
  for x in select (e ->> 'order_line_id')::uuid as line, coalesce(nullif(e ->> 'quantity', '')::numeric, 0) as qty, nullif(trim(e ->> 'notes'), '') as notes
             from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) e loop
    continue when x.qty = 0;
    if x.qty < 0 then raise exception 'a received quantity cannot be negative'; end if;
    select * into l from purchase_order_lines where id = x.line and order_id = o.id for update;
    if not found then raise exception 'the line does not belong to this purchase order'; end if;
    if l.received_qty + x.qty > l.quantity * (1 + v_tol / 100) + 0.0005 then
      raise exception 'over-receipt on line %: ordered %, already received %, receiving % (tolerance % percent)',
        l.line_no, trim_scale(l.quantity), trim_scale(l.received_qty), trim_scale(x.qty), trim_scale(v_tol);
    end if;
    insert into purchase_receipt_lines (org_id, receipt_id, order_line_id, quantity, notes) values (v_org, v_id, l.id, x.qty, x.notes);
    update purchase_order_lines set received_qty = received_qty + x.qty where id = l.id;
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'enter the received quantity of at least one line'; end if;
  update purchase_orders set status = case when exists (select 1 from purchase_order_lines where order_id = o.id and received_qty < quantity - 0.0005)
                                           then 'partially_received' else 'received' end
   where id = o.id;
  perform log_audit(v_org, 'purchase_receipt.create', 'purchase_receipt', v_id::text, jsonb_build_object('order_id', o.id, 'lines', n));
  perform emit_event(v_org, 'purchase_receipt.created', 'purchase_receipt', v_id, jsonb_build_object('order_id', o.id, 'order_number', o.number));
  return v_id;
end $$;

-- ── 11. vendor bills from purchase orders + three-way match ─────────────
-- a bill line from an order carries the order line's project
create or replace function bill_lines_po_fill()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.po_line_id is not null then
    select coalesce(ol.project_id, o.project_id) into new.project_id
      from purchase_order_lines ol join purchase_orders o on o.id = ol.order_id
     where ol.id = new.po_line_id and ol.org_id = new.org_id;
  end if;
  return new;
end $$;
create trigger bill_lines_po before insert or update of po_line_id, project_id on bill_lines
  for each row when (new.po_line_id is not null) execute function bill_lines_po_fill();

-- a draft bill from the order: received, not yet billed (posted or on another draft) quantities
create or replace function bill_from_po(p_po uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('finance.manage'); o purchase_orders%rowtype; v_bill uuid; r record; n int := 0;
begin
  select * into o from purchase_orders where id = p_po and org_id = v_org;
  if not found then raise exception 'purchase order not found'; end if;
  if o.status not in ('approved', 'sent', 'partially_received', 'received') then raise exception 'the purchase order is not open for billing'; end if;
  insert into bills (org_id, vendor_id, project_id, branch_id, purchase_order_id, notes)
  values (v_org, o.vendor_id, o.project_id, o.branch_id, o.id, 'من أمر الشراء ' || o.number)
  returning id into v_bill;
  for r in
    select ol.*, greatest(ol.received_qty - ol.billed_qty - coalesce((
             select sum(bl.quantity) from bill_lines bl join bills b on b.id = bl.bill_id
              where bl.po_line_id = ol.id and b.status = 'draft' and b.id <> v_bill), 0), 0) as open_qty
      from purchase_order_lines ol where ol.order_id = o.id order by ol.line_no
  loop
    continue when r.open_qty <= 0;
    n := n + 1;
    insert into bill_lines (org_id, bill_id, line_no, description, account_id, project_id, quantity, unit_price, tax_code_id, po_line_id)
    values (v_org, v_bill, n, r.description, _purchase_cost_account(v_org, r.budget_category), coalesce(r.project_id, o.project_id),
            r.open_qty, r.unit_price, _purchase_tax_code(v_org, r.vat_rate), r.id);
  end loop;
  if n = 0 then raise exception 'nothing was received on this purchase order that is not billed yet'; end if;
  perform log_audit(v_org, 'bill.from_po', 'bill', v_bill::text, jsonb_build_object('order_id', o.id, 'number', o.number, 'lines', n));
  return v_bill;
end $$;

-- the variances of a bill's PO-linked lines (per order line):
--   qty   — billed before + this bill > received
--   price — this bill's unit price differs from the order price beyond the tolerance
create or replace function _bill_po_variances(p_bill uuid)
returns table (po_line_id uuid, order_id uuid, order_number text, line_no int, description text, kind text,
               bill_qty numeric, received_qty numeric, billed_before numeric, bill_price numeric, po_price numeric, tolerance_pct numeric)
language sql stable security definer set search_path = public as $$
  with b as (select * from bills where id = p_bill),
  bl as (select l.po_line_id, sum(l.quantity) as qty, max(l.unit_price) as hi, min(l.unit_price) as lo
           from bill_lines l where l.bill_id = p_bill and l.po_line_id is not null group by l.po_line_id),
  x as (select bl.*, ol.order_id, o.number, ol.line_no, ol.description, ol.received_qty, ol.billed_qty, ol.unit_price as po_price,
               (select public._purchase_tolerance(b.org_id, 'price') from b) as tol
          from bl join purchase_order_lines ol on ol.id = bl.po_line_id join purchase_orders o on o.id = ol.order_id)
  select x.po_line_id, x.order_id, x.number, x.line_no, x.description, 'qty'::text, x.qty, x.received_qty, x.billed_qty,
         null::numeric, x.po_price, null::numeric
    from x where x.billed_qty + x.qty > x.received_qty + 0.0005
  union all
  select x.po_line_id, x.order_id, x.number, x.line_no, x.description, 'price'::text, x.qty, x.received_qty, x.billed_qty,
         case when abs(x.hi - x.po_price) >= abs(x.lo - x.po_price) then x.hi else x.lo end, x.po_price, x.tol
    from x where greatest(abs(x.hi - x.po_price), abs(x.lo - x.po_price)) > round(x.po_price * x.tol / 100, 2) + 0.004
  order by 4, 6
$$;

-- is this variance covered by the approved ones? (a quantity excess up to the approved one;
-- the same unit price as approved)
create or replace function _bill_variance_covered(p_approved jsonb, v_line uuid, v_kind text, v_excess numeric, v_price numeric)
returns boolean language sql immutable as $$
  select coalesce(exists (select 1 from jsonb_array_elements(coalesce(p_approved, '[]'::jsonb)) a
                           where (a ->> 'po_line_id')::uuid = v_line and a ->> 'kind' = v_kind
                             and case when v_kind = 'qty'
                                      then (a ->> 'bill_qty')::numeric + (a ->> 'billed_before')::numeric - (a ->> 'received_qty')::numeric >= v_excess - 0.0005
                                      else (a ->> 'bill_price')::numeric = v_price end), false)
$$;

-- what the bill screen shows: the PO-linked lines' variances and any approved override
create or replace function bill_match_check(p_bill uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare b bills%rowtype; ov bill_match_overrides%rowtype;
begin
  if not (has_perm('finance.view') or has_perm('purchasing.view')) then raise exception 'permission denied: finance.view' using errcode = '42501'; end if;
  select * into b from bills where id = p_bill and org_id = current_org_id();
  if not found or not branch_allowed(b.branch_id) then raise exception 'bill not found'; end if;
  select * into ov from bill_match_overrides where bill_id = p_bill;
  return jsonb_build_object(
    'linked', (select count(*) from bill_lines where bill_id = p_bill and po_line_id is not null),
    'orders', coalesce((select jsonb_agg(distinct jsonb_build_object('id', o.id, 'number', o.number))
                          from bill_lines l join purchase_order_lines ol on ol.id = l.po_line_id join purchase_orders o on o.id = ol.order_id
                         where l.bill_id = p_bill), '[]'::jsonb),
    'price_tolerance_pct', _purchase_tolerance(b.org_id, 'price'),
    'variances', case when b.status = 'draft' then coalesce((
       select jsonb_agg(to_jsonb(v) || jsonb_build_object('approved',
                _bill_variance_covered(ov.variances, v.po_line_id, v.kind, v.bill_qty + v.billed_before - v.received_qty, v.bill_price)))
         from _bill_po_variances(p_bill) v), '[]'::jsonb) else '[]'::jsonb end,
    'override', case when ov.bill_id is not null then jsonb_build_object('reason', ov.reason, 'approved_name', ov.approved_name,
                                                                         'approved_at', ov.approved_at, 'variances', ov.variances) end);
end $$;

-- a holder of purchasing.override approves the bill's current variances with a reason
create or replace function approve_bill_variance(p_bill uuid, p_reason text)
returns int language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('purchasing.override'); b bills%rowtype; v jsonb;
begin
  select * into b from bills where id = p_bill and org_id = v_org for update;
  if not found or b.status <> 'draft' then raise exception 'draft bill not found'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'a reason for approving the variance is required'; end if;
  select jsonb_agg(to_jsonb(x)) into v from _bill_po_variances(p_bill) x;
  if v is null then raise exception 'the bill has no three-way match variance to approve'; end if;
  insert into bill_match_overrides (bill_id, org_id, reason, variances, approved_name)
  values (p_bill, v_org, trim(p_reason), v, _purchase_member_name())
  on conflict (bill_id) do update set reason = excluded.reason, variances = excluded.variances,
    approved_by = auth.uid(), approved_name = excluded.approved_name, approved_at = now();
  perform log_audit(v_org, 'bill.match_override', 'bill', p_bill::text, jsonb_build_object('reason', trim(p_reason), 'variances', v));
  return jsonb_array_length(v);
end $$;

-- at posting: the orders must be open, of the bill's vendor and branch; every variance approved;
-- then the order lines take the billed quantities
create or replace function _bill_po_match(p_bill uuid)
returns void language plpgsql security definer set search_path = public as $$
declare b bills%rowtype; o record; v record; ov bill_match_overrides%rowtype; v_bad text := ''; n int := 0;
begin
  if not exists (select 1 from bill_lines where bill_id = p_bill and po_line_id is not null) then return; end if;
  select * into b from bills where id = p_bill;
  for o in select distinct po.id, po.org_id, po.number, po.vendor_id, po.branch_id, po.status
             from bill_lines l join purchase_order_lines ol on ol.id = l.po_line_id join purchase_orders po on po.id = ol.order_id
            where l.bill_id = p_bill loop
    if o.org_id <> b.org_id then raise exception 'purchase order not found'; end if;
    if o.vendor_id <> b.vendor_id then raise exception 'the bill vendor differs from the vendor of purchase order %', o.number; end if;
    if o.branch_id <> b.branch_id then raise exception 'the bill branch differs from the branch of purchase order %', o.number; end if;
    if o.status not in ('approved', 'sent', 'partially_received', 'received') then
      raise exception 'purchase order % is not open for billing (%)', o.number, o.status;
    end if;
  end loop;
  select * into ov from bill_match_overrides where bill_id = p_bill;
  for v in select * from _bill_po_variances(p_bill) loop
    continue when _bill_variance_covered(ov.variances, v.po_line_id, v.kind, v.bill_qty + v.billed_before - v.received_qty, v.bill_price);
    n := n + 1;
    v_bad := v_bad || case when n > 1 then '; ' else '' end || case v.kind
      when 'qty' then format('%s line %s: billing %s (+%s billed before) exceeds the %s received', v.order_number, v.line_no,
                             trim_scale(v.bill_qty), trim_scale(v.billed_before), trim_scale(v.received_qty))
      else format('%s line %s: unit price %s differs from the order price %s', v.order_number, v.line_no,
                  trim_scale(v.bill_price), trim_scale(v.po_price)) end;
  end loop;
  if n > 0 then
    raise exception 'three-way match failed — %', v_bad
      using hint = 'a holder of purchasing.override can approve the variance with a reason';
  end if;
  update purchase_order_lines ol set billed_qty = ol.billed_qty + s.qty, billed_amount = ol.billed_amount + s.amt
    from (select l.po_line_id, sum(l.quantity) as qty, sum(l.line_net) as amt from bill_lines l
           where l.bill_id = p_bill and l.po_line_id is not null group by 1) s
   where ol.id = s.po_line_id;
  perform log_audit(b.org_id, 'bill.three_way_match', 'bill', p_bill::text,
                    jsonb_build_object('override', ov.bill_id is not null, 'reason', ov.reason));
end $$;

-- 0037 post_bill — + the three-way match of PO-linked lines (bills without them: unchanged)
create or replace function post_bill(p_bill uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('finance.approve'); b bills%rowtype; v_lines jsonb := '[]'::jsonb; r record; v_je uuid;
begin
  select * into b from bills where id = p_bill and org_id = v_org for update;
  if not found or b.status <> 'draft' then raise exception 'draft bill not found'; end if;
  if b.total <= 0 then raise exception 'bill total must be positive'; end if;
  if b.retention_amount > b.total then raise exception 'retention exceeds bill total'; end if;
  perform _bill_po_match(p_bill);

  update bills set number = next_doc_number(v_org, 'BIL', b.branch_id), status = 'posted',
         due_date = coalesce(due_date, bill_date + (select payment_terms_days from vendors where id = b.vendor_id))
   where id = p_bill returning * into b;

  for r in select account_id, coalesce(project_id, b.project_id) as project_id, sum(line_net) amt, string_agg(description, ' / ') d
             from bill_lines where bill_id = p_bill group by 1, 2 loop
    v_lines := v_lines || jsonb_build_object('account_id', r.account_id, 'debit', r.amt,
                                             'description', left(r.d, 200), 'project_id', r.project_id);
  end loop;
  v_lines := v_lines
    || jsonb_build_object('account_key','vat_input','debit', b.vat_amount, 'description', b.number)
    || jsonb_build_object('account_key','ap','credit', b.net_payable, 'description', b.number,
                          'party_type','vendor','party_id', b.vendor_id, 'project_id', b.project_id)
    || jsonb_build_object('account_key','retention_payable','credit', b.retention_amount, 'description', b.number,
                          'party_type','vendor','party_id', b.vendor_id, 'project_id', b.project_id);

  v_je := gl_post(v_org, b.bill_date, 'فاتورة مورد ' || b.number || coalesce(' (' || b.vendor_ref || ')', ''), 'bill', b.id, v_lines);
  update bills set journal_entry_id = v_je where id = p_bill;
  perform log_audit(v_org, 'bill.post', 'bill', p_bill::text, jsonb_build_object('number', b.number, 'total', b.total));
  perform emit_event(v_org, 'bill.posted', 'bill', p_bill, jsonb_build_object('number', b.number, 'total', b.total, 'vendor_id', b.vendor_id));
  return b.number;
end $$;

-- ── 12. committed cost ──────────────────────────────────────────────────
-- approved order quantities not yet billed × the order price (net of VAT, as the budget)
create or replace function _project_committed(p_project uuid)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(sum(round(greatest(l.quantity - l.billed_qty, 0) * l.unit_price, 2)), 0)
    from purchase_order_lines l join purchase_orders o on o.id = l.order_id
   where l.project_id = p_project and o.status in ('approved', 'sent', 'partially_received', 'received')
$$;

-- the project budget tab: budget, actual, committed (per category and per order), remaining
create or replace function project_commitments(p_project uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare p projects%rowtype; v_actual numeric; v_budget numeric;
begin
  if not (has_perm('projects.view') or has_perm('purchasing.view')) then return null; end if;
  select * into p from projects where id = p_project and org_id = current_org_id();
  if not found or not branch_allowed(p.branch_id) then return null; end if;
  select coalesce(sum(case when a.type = 'expense' then l.debit - l.credit else 0 end), 0) into v_actual
    from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
   where e.org_id = p.org_id and e.status in ('posted','reversed') and l.project_id = p.id;
  select coalesce(sum(amount), 0) into v_budget from project_budget_lines where project_id = p.id;
  return jsonb_build_object(
    'budget', v_budget, 'actual', v_actual, 'committed', _project_committed(p.id),
    'remaining', v_budget - v_actual - _project_committed(p.id),
    'by_category', coalesce((select jsonb_object_agg(cat, amt) from (
        select l.budget_category as cat, sum(round(greatest(l.quantity - l.billed_qty, 0) * l.unit_price, 2)) as amt
          from purchase_order_lines l join purchase_orders o on o.id = l.order_id
         where l.project_id = p.id and o.status in ('approved', 'sent', 'partially_received', 'received')
         group by 1 having sum(greatest(l.quantity - l.billed_qty, 0)) > 0) c), '{}'::jsonb),
    'orders', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'number', x.number, 'vendor', x.vendor, 'status', x.status,
                                                            'committed', x.amt) order by x.number)
        from (select o.id, o.number, v.name_ar as vendor, o.status, sum(round(greatest(l.quantity - l.billed_qty, 0) * l.unit_price, 2)) as amt
                from purchase_order_lines l join purchase_orders o on o.id = l.order_id join vendors v on v.id = o.vendor_id
               where l.project_id = p.id and o.status in ('approved', 'sent', 'partially_received', 'received')
               group by o.id, o.number, v.name_ar, o.status having sum(greatest(l.quantity - l.billed_qty, 0)) > 0) x), '[]'::jsonb));
end $$;

-- 0038 project_health + committed cost: actual + committed above the budget → warning
create or replace function project_health(p_project uuid)
returns table (code text, severity text, message_ar text, message_en text,
               amount numeric, reference numeric, difference numeric, days int, action text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare
  v_org uuid := current_org_id(); p projects%rowtype;
  v_items int; v_boq_base numeric; v_var numeric; v_boq numeric; v_opening numeric;
  v_revised numeric; v_invoiced numeric; v_billed numeric; v_certified numeric;
  v_overdue numeric; v_overdue_days int; v_overdue_n int;
  v_revenue numeric; v_cost numeric; v_budget numeric; v_committed numeric;
  v_ret_out numeric; v_ret_avail numeric;
  v_unbilled numeric; v_base numeric;
  m constant text := ' ر.س';
begin
  if v_org is null or not (has_perm('projects.view') or has_perm('accounting.view')) then return; end if;
  select * into p from projects where id = p_project and org_id = v_org;
  if not found then return; end if;

  -- contract and BOQ (variation orders are BOQ items with a variation number:
  -- they raise the contract value and the BOQ together)
  select count(*) filter (where not is_group), coalesce(sum(amount) filter (where variation_no is null), 0),
         coalesce(sum(amount) filter (where variation_no is not null), 0),
         coalesce(sum(round(opening_billed_qty * unit_price, 2)), 0)
    into v_items, v_boq_base, v_var, v_opening
    from project_boq_items where project_id = p.id;
  v_boq := v_boq_base + v_var;
  v_revised := p.contract_value + v_var;

  -- billed: issued invoices of the project (credit notes reduce) + what was billed on paper before the system
  select coalesce(sum(case when doc_type = 'credit_note' then -subtotal else subtotal end), 0) into v_invoiced
    from invoices where project_id = p.id and org_id = v_org and status = 'issued';
  v_billed := v_opening + v_invoiced;
  -- certified (completed) work: the latest invoiced progress billing, to date
  select greatest(v_opening, coalesce(max(gross_to_date), 0)) into v_certified
    from progress_billings where project_id = p.id and status = 'invoiced';

  -- ── contract value vs BOQ ────────────────────────────────────────────
  if p.contract_value > 0 and v_items = 0 then
    return query select 'boq_missing'::text, 'info'::text,
      'لا يوجد جدول كميات لهذا المشروع — أضف بنود العقد (قيمة العقد ' || _money_txt(p.contract_value) || m || ') لتتمكن من إعداد المستخلصات',
      'This project has no bill of quantities — add the contract items (contract value ' || _money_txt(p.contract_value) || ' SAR) to prepare progress billings',
      0::numeric, p.contract_value, p.contract_value, null::int, 'add_boq'::text;
  elsif p.contract_value > 0 and v_boq_base > p.contract_value + 1 then
    return query select 'boq_over_contract'::text, 'warning'::text,
      'إجمالي جدول الكميات (' || _money_txt(v_boq_base) || m || ') يتجاوز قيمة العقد (' || _money_txt(p.contract_value) || m || ') بمبلغ '
        || _money_txt(v_boq_base - p.contract_value) || m || ' — راجع البنود، أو سجّل الأعمال الإضافية كأمر تغيير',
      'The BOQ total (' || _money_txt(v_boq_base) || ' SAR) exceeds the contract value (' || _money_txt(p.contract_value) || ' SAR) by '
        || _money_txt(v_boq_base - p.contract_value) || ' SAR — review the items, or record the extra work as a variation order',
      v_boq_base, p.contract_value, v_boq_base - p.contract_value, null::int, 'review_boq'::text;
  elsif p.contract_value > 0 and v_boq_base > 0 and v_boq_base < p.contract_value - 1 then
    return query select 'boq_under_contract'::text, 'info'::text,
      'إجمالي جدول الكميات (' || _money_txt(v_boq_base) || m || ') أقل من قيمة العقد (' || _money_txt(p.contract_value) || m || ') بمبلغ '
        || _money_txt(p.contract_value - v_boq_base) || m || ' — قد تكون بعض البنود ناقصة',
      'The BOQ total (' || _money_txt(v_boq_base) || ' SAR) is below the contract value (' || _money_txt(p.contract_value) || ' SAR) by '
        || _money_txt(p.contract_value - v_boq_base) || ' SAR — some items may be missing',
      v_boq_base, p.contract_value, v_boq_base - p.contract_value, null::int, 'review_boq'::text;
  end if;

  -- ── billing vs work done, BOQ and contract ───────────────────────────
  if v_boq > 0 and v_billed > v_boq + 1 then
    return query select 'billed_over_boq'::text, 'danger'::text,
      'المفوتر (' || _money_txt(v_billed) || m || ') يتجاوز قيمة جدول الكميات (' || _money_txt(v_boq) || m || ') بمبلغ ' || _money_txt(v_billed - v_boq) || m,
      'Billed (' || _money_txt(v_billed) || ' SAR) exceeds the BOQ value (' || _money_txt(v_boq) || ' SAR) by ' || _money_txt(v_billed - v_boq) || ' SAR',
      v_billed, v_boq, v_billed - v_boq, null::int, 'review_billings'::text;
  elsif v_boq > 0 and v_billed > v_certified + 1 then
    return query select 'billed_over_completed'::text, 'warning'::text,
      'المفوتر (' || _money_txt(v_billed) || m || ') أكبر من الأعمال المنجزة في المستخلصات (' || _money_txt(v_certified) || m || ') بمبلغ '
        || _money_txt(v_billed - v_certified) || m || ' — فواتير على المشروع خارج المستخلصات',
      'Billed (' || _money_txt(v_billed) || ' SAR) is above the work certified in progress billings (' || _money_txt(v_certified) || ' SAR) by '
        || _money_txt(v_billed - v_certified) || ' SAR — invoices on the project outside the billings',
      v_billed, v_certified, v_billed - v_certified, null::int, 'review_billings'::text;
  end if;
  if p.contract_value > 0 and v_billed > v_revised + 1 then
    return query select 'billed_over_contract'::text, 'danger'::text,
      'المفوتر (' || _money_txt(v_billed) || m || ') تجاوز قيمة العقد' || case when v_var > 0 then ' بعد أوامر التغيير' else '' end
        || ' (' || _money_txt(v_revised) || m || ') بمبلغ ' || _money_txt(v_billed - v_revised) || m,
      'Billed (' || _money_txt(v_billed) || ' SAR) is beyond the contract value' || case when v_var > 0 then ' with variations' else '' end
        || ' (' || _money_txt(v_revised) || ' SAR) by ' || _money_txt(v_billed - v_revised) || ' SAR',
      v_billed, v_revised, v_billed - v_revised, null::int, 'review_billings'::text;
  end if;

  -- ── recorded progress not yet billed ─────────────────────────────────
  select coalesce(sum(round(greatest(least(pr.cumulative_qty, b.quantity) - coalesce(bq.billed_qty, 0), 0) * b.unit_price, 2)), 0)
    into v_unbilled
    from boq_progress_latest(p.id) pr
    join project_boq_items b on b.id = pr.boq_item_id
    left join boq_billed_qty(p.id) bq on bq.boq_item_id = b.id;
  v_base := case when v_revised > 0 then v_revised else v_boq end;
  if v_base > 0 and v_unbilled > v_base * 0.10 then
    return query select 'unbilled_progress'::text, 'warning'::text,
      'أعمال منجزة غير مفوترة: ' || _money_txt(v_unbilled) || m || ' (' || round(v_unbilled / v_base * 100) || '% من العقد) — أعدّ مستخلصاً من الإنجاز',
      'Recorded progress not yet billed: ' || _money_txt(v_unbilled) || ' SAR (' || round(v_unbilled / v_base * 100) || '% of the contract) — prepare a billing from progress',
      v_unbilled, v_base, v_unbilled, null::int, 'bill_progress'::text;
  end if;

  -- ── invoices overdue more than 30 days (same basis as ar_aging) ──────
  select count(*), coalesce(sum(net_payable - amount_paid), 0), max(local_today() - coalesce(due_date, issue_date))
    into v_overdue_n, v_overdue, v_overdue_days
    from invoices
   where project_id = p.id and org_id = v_org and status = 'issued' and doc_type <> 'credit_note'
     and net_payable - amount_paid > 0 and local_today() - coalesce(due_date, issue_date) > 30;
  if v_overdue_n > 0 then
    return query select 'invoices_overdue'::text, case when v_overdue_days > 90 then 'danger' else 'warning' end,
      'مستحقات متأخرة: ' || _money_txt(v_overdue) || m || ' في ' || v_overdue_n || ' فاتورة — أقدمها متأخرة ' || v_overdue_days || ' يوماً عن تاريخ الاستحقاق',
      'Overdue: ' || _money_txt(v_overdue) || ' SAR on ' || v_overdue_n || ' invoice(s) — the oldest is ' || v_overdue_days || ' days past due',
      v_overdue, null::numeric, null::numeric, v_overdue_days, 'collect'::text;
  end if;

  -- ── cost: ledger vs budget, and billings with no cost ────────────────
  select coalesce(sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end), 0),
         coalesce(sum(case when a.type = 'expense' then l.debit - l.credit else 0 end), 0)
    into v_revenue, v_cost
    from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
   where e.org_id = v_org and e.status in ('posted','reversed') and l.project_id = p.id;
  select coalesce(sum(amount), 0) into v_budget from project_budget_lines where project_id = p.id and org_id = v_org;

  if v_budget > 0 and v_cost > v_budget then
    return query select 'budget_exceeded'::text, 'danger'::text,
      'التكاليف الفعلية (' || _money_txt(v_cost) || m || ') تجاوزت الميزانية (' || _money_txt(v_budget) || m || ') بمبلغ ' || _money_txt(v_cost - v_budget) || m,
      'Actual cost (' || _money_txt(v_cost) || ' SAR) is over the budget (' || _money_txt(v_budget) || ' SAR) by ' || _money_txt(v_cost - v_budget) || ' SAR',
      v_cost, v_budget, v_cost - v_budget, null::int, 'review_budget'::text;
  elsif v_budget > 0 and v_cost >= v_budget * 0.9 then
    return query select 'budget_near_limit'::text, 'warning'::text,
      'التكاليف الفعلية (' || _money_txt(v_cost) || m || ') بلغت ' || floor(v_cost / v_budget * 100) || '% من الميزانية (' || _money_txt(v_budget) || m || ')',
      'Actual cost (' || _money_txt(v_cost) || ' SAR) has reached ' || floor(v_cost / v_budget * 100) || '% of the budget (' || _money_txt(v_budget) || ' SAR)',
      v_cost, v_budget, v_cost - v_budget, null::int, 'review_budget'::text;
  end if;

  -- ── committed purchase orders on top of the actual cost (0044) ───────
  v_committed := _project_committed(p.id);
  if v_budget > 0 and v_committed > 0 and v_cost <= v_budget and v_cost + v_committed > v_budget then
    return query select 'committed_over_budget'::text, 'warning'::text,
      'التكاليف الفعلية (' || _money_txt(v_cost) || m || ') مع الالتزامات بأوامر الشراء (' || _money_txt(v_committed) || m
        || ') تتجاوز الميزانية (' || _money_txt(v_budget) || m || ') بمبلغ ' || _money_txt(v_cost + v_committed - v_budget) || m,
      'Actual cost (' || _money_txt(v_cost) || ' SAR) plus purchase-order commitments (' || _money_txt(v_committed)
        || ' SAR) exceed the budget (' || _money_txt(v_budget) || ' SAR) by ' || _money_txt(v_cost + v_committed - v_budget) || ' SAR',
      v_cost + v_committed, v_budget, v_cost + v_committed - v_budget, null::int, 'review_budget'::text;
  end if;

  if v_revenue > 0 and v_cost <= 0 then
    return query select 'no_cost_recorded'::text, 'warning'::text,
      'على المشروع إيرادات (' || _money_txt(v_revenue) || m || ') بلا أي تكلفة مسجّلة، فيظهر الهامش 100% — حمّل تكاليف المشروع (فواتير الموردين، الرواتب، القيود)',
      'The project has revenue (' || _money_txt(v_revenue) || ' SAR) but no recorded cost, so the margin shows 100% — charge the project''s costs (vendor bills, payroll, journals)',
      v_revenue, 0::numeric, v_revenue, null::int, 'record_cost'::text;
  end if;

  -- ── retention held by the customer ───────────────────────────────────
  select outstanding, available into v_ret_out, v_ret_avail from project_retention(p.id);
  if coalesce(v_ret_out, 0) > 0 then
    return query select 'retention_held'::text,
      case when p.status in ('completed','closed') then 'warning' else 'info' end,
      'محتجزات ضمان لدى العميل: ' || _money_txt(v_ret_out) || m
        || case when p.status in ('completed','closed') and v_ret_avail > 0 then ' — المشروع منتهٍ، قدّم مطالبة الإفراج عن المحتجزات' else '' end,
      'Retention held by the customer: ' || _money_txt(v_ret_out) || ' SAR'
        || case when p.status in ('completed','closed') and v_ret_avail > 0 then ' — the project is finished, claim the retention release' else '' end,
      v_ret_out, v_ret_avail, null::numeric, null::int, 'retention'::text;
  end if;
end $$;

-- ── 13. attention items (0043 + purchasing) ─────────────────────────────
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
      from rnb where n > 0)
  select r.kind, r.severity, r.title_ar, r.title_en, round(r.amount, 2), r.count, r.link, r.action_ar, r.action_en
    from x r
   where current_org_id() is not null
   order by case r.severity when 'danger' then 0 when 'warning' then 1 when 'info' then 2 else 3 end, r.ord
$$;

-- ── 14. small redefinitions ─────────────────────────────────────────────
-- 0041 set_document_language + purchase orders (presentation only: any status)
create or replace function set_document_language(p_doc text, p_id uuid, p_lang text)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid; n int;
begin
  p_lang := nullif(p_lang, '');
  if p_lang is not null and p_lang not in ('ar', 'en', 'bi') then raise exception 'unknown document language: %', p_lang; end if;
  case p_doc
    when 'quotation' then
      v_org := require_perm('sales.manage');
      if exists (select 1 from quotations where id = p_id and org_id = v_org and status = 'superseded') then
        raise exception 'a superseded quotation is read-only';
      end if;
      update quotations set doc_language = p_lang where id = p_id and org_id = v_org;
    when 'invoice' then
      v_org := require_perm('sales.manage');
      update invoices set doc_language = p_lang where id = p_id and org_id = v_org;
    when 'progress_billing' then
      v_org := require_perm('projects.manage');
      update progress_billings set doc_language = p_lang where id = p_id and org_id = v_org;
    when 'retention_release' then
      v_org := require_perm('projects.manage');
      update retention_releases set doc_language = p_lang where id = p_id and org_id = v_org;
    when 'purchase_order' then
      v_org := require_perm('purchasing.manage');
      update purchase_orders set doc_language = p_lang where id = p_id and org_id = v_org;
    else
      raise exception 'unknown document type: %', p_doc;
  end case;
  get diagnostics n = row_count;
  if n = 0 then raise exception '% not found', replace(p_doc, '_', ' '); end if;
end $$;

-- 0031 record_org + the purchasing documents (a direct link switches to the record's company)
create or replace function record_org(p_table text, p_id uuid)
returns table (org_id uuid, name_ar text, name_en text)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid;
begin
  if p_table is null or p_table not in (
       'invoices', 'quotations', 'projects', 'progress_billings', 'bills', 'payments',
       'payroll_runs', 'journal_entries', 'employees', 'customers', 'vendors',
       'purchase_requests', 'purchase_rfqs', 'purchase_orders') then
    raise exception 'unknown record type: %', p_table using errcode = '22023';
  end if;
  if auth.uid() is null or p_id is null then return; end if;
  execute format('select org_id from public.%I where id = $1', p_table) into v_org using p_id;
  return query
    select o.id, o.name_ar, o.name_en
      from organizations o join org_members m on m.org_id = o.id
     where o.id = v_org and o.status = 'active'
       and m.user_id = auth.uid() and m.active;
end $$;

-- vendor names for purchasing forms (purchasing users need not hold finance.view)
create or replace function lookup_vendors()
returns table (id uuid, code text, name_ar text, name_en text, vat_number text, payment_terms_days int, phone text, email text,
               city text, address text)
language sql stable security definer set search_path = public as $$
  select v.id, v.code, v.name_ar, v.name_en, v.vat_number, v.payment_terms_days, v.phone, v.email, v.city, v.address
    from vendors v
   where v.org_id = current_org_id() and v.active and (has_perm('purchasing.view') or has_perm('finance.view'))
   order by v.name_ar
$$;

-- ── 15. grants ──────────────────────────────────────────────────────────
revoke execute on function _purchase_tolerance(uuid, text), _pr_branch(uuid), _rfq_branch(uuid), _quote_branch(uuid), _po_branch(uuid),
  _receipt_branch(uuid), _purchase_member_name(), _purchase_request_perm(), _purchase_cost_account(uuid, text),
  _purchase_tax_code(uuid, numeric), _po_totals(uuid), _pr_refresh(uuid, boolean), _po_requests(uuid), _po_approve(uuid),
  purchase_approval_sync(), bill_lines_po_fill(), _bill_po_variances(uuid), _bill_po_match(uuid), _project_committed(uuid)
  from public, anon, authenticated;
-- the policies call the parent-branch helpers as the signed-in user (as 0043)
grant execute on function _pr_branch(uuid), _rfq_branch(uuid), _quote_branch(uuid), _po_branch(uuid), _receipt_branch(uuid)
  to authenticated, service_role;
revoke execute on function set_purchase_settings(numeric, numeric, numeric), save_purchase_request(jsonb), submit_purchase_request(uuid, text),
  cancel_purchase_request(uuid, text), create_rfq(uuid, uuid[], date, text), add_rfq_vendor(uuid, uuid), save_rfq_quote(jsonb),
  award_rfq(uuid, jsonb), cancel_rfq(uuid), save_purchase_order(jsonb), po_from_request(uuid, uuid), submit_purchase_order(uuid, text),
  mark_purchase_order_sent(uuid), close_purchase_order(uuid, text), cancel_purchase_order(uuid, text), delete_purchase_draft(text, uuid),
  create_purchase_receipt(jsonb), bill_from_po(uuid), bill_match_check(uuid), approve_bill_variance(uuid, text),
  project_commitments(uuid), lookup_vendors(), _bill_variance_covered(jsonb, uuid, text, numeric, numeric)
  from public, anon;
grant execute on function set_purchase_settings(numeric, numeric, numeric), save_purchase_request(jsonb), submit_purchase_request(uuid, text),
  cancel_purchase_request(uuid, text), create_rfq(uuid, uuid[], date, text), add_rfq_vendor(uuid, uuid), save_rfq_quote(jsonb),
  award_rfq(uuid, jsonb), cancel_rfq(uuid), save_purchase_order(jsonb), po_from_request(uuid, uuid), submit_purchase_order(uuid, text),
  mark_purchase_order_sent(uuid), close_purchase_order(uuid, text), cancel_purchase_order(uuid, text), delete_purchase_draft(text, uuid),
  create_purchase_receipt(jsonb), bill_from_po(uuid), bill_match_check(uuid), approve_bill_variance(uuid, text),
  project_commitments(uuid), lookup_vendors(), _bill_variance_covered(jsonb, uuid, text, numeric, numeric)
  to authenticated, service_role;
