-- GDXora · 0057 — Permissions before the SaaS launch, self-approval policy, timesheet clarity and the
-- payroll allocation formula (QA retest 2026-12-26)
-- ════════════════════════════════════════════════════════════════════════
-- 1. Granular permissions (enforced in the functions, not only the buttons):
--    • purchasing.receive  «استلام البضائع (سندات الاستلام)» — create_purchase_receipt (was purchasing.manage)
--    • assets.capitalize   «رسملة الأصول» — capitalize_bill_line, import_opening_assets (were assets.manage)
--    • assets.dispose      «بيع الأصول وشطبها» — dispose_asset (was assets.manage)
--    purchasing.manage now reads «إنشاء طلبات الشراء وطلبات العروض والأوامر», assets.manage «إدارة سجل الأصول».
--    Backfill: every role (built-in or custom, every company) holding purchasing.manage gets
--    purchasing.receive; holding assets.manage gets assets.capitalize and assets.dispose — nobody loses a
--    capability. Defaults for new companies (default_role_permissions, from 0047): the accountant keeps
--    view / manage / depreciate and gains capitalize, not dispose (a write-off is the finance manager's,
--    who holds assets.%); the administrator has '%'; viewers '%.view'.
--    submit_purchase_request (0044): with the workflow off, submitting approves the request at once, so it
--    now needs purchasing.approve (as purchase orders already did) — a preparer cannot approve their own
--    request just because the company has no workflow. The write policies of purchase_receipts / lines and
--    asset_disposals follow the new permissions (writes go through the functions; defence in depth).
--    attention_items (0052): «bill lines to capitalise» for holders of assets.capitalize.
-- 2. «منع اعتماد المنشئ لمستنده» — approval_policies.block_self_approval (off by default: the 0028 rule
--    stands — nobody decides their own submission except the owner, flagged as a self-approval). On:
--    the owner is blocked too, directly and on behalf. _approval_self (0028) and my_approvals (0054)
--    read it; set_approval_policy() needs settings.manage and is audited. Documents whose workflow is
--    off are approved when submitted (timesheets, purchase requests: audit details {workflow: false});
--    the policy governs the requests of the approval engine.
-- 3. Timesheets: timesheet_week (0046) + the day's in / out / punches / expected minutes and whether the
--    workflow is on; submit_timesheet (0046) records why a timesheet was approved on submit.
-- 4. Payroll cost by timesheet hours — the rule (0046 _payroll_line_shares, unchanged by default): a line
--    is split by each project's share of the employee's APPROVED timesheet hours in the period (the base
--    is the approved hours), so 4 approved hours on one project put 100% of the month there. New opt-in
--    setting attendance_settings.timesheet_unlogged_overhead «الساعات غير المسجّلة على المصروفات العامة»:
--    the base becomes the attended (net worked) hours of the period, and the attended hours without an
--    approved timesheet go to general expense (no project). payroll_run_allocation_detail() returns, per
--    employee and project, the hours, the base and the share so the payroll screen shows the formula.
-- Redefined, each from its latest definition: default_role_permissions (0047), submit_purchase_request (0044),
-- create_purchase_receipt (0044), capitalize_bill_line (0047), import_opening_assets (0047), dispose_asset (0047),
-- attention_items (0052), _approval_self (0028), my_approvals (0054), timesheet_week (0046), submit_timesheet (0046),
-- set_attendance_settings (0046), _payroll_line_shares (0046). New: _perm_split_backfill_0057, approval_policies,
-- _approval_block_self, set_approval_policy, _payroll_attended_hours, _payroll_hours_base, payroll_run_allocation_detail.
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. permissions ──────────────────────────────────────────────────────
insert into permissions (key, module, name_ar, name_en) values
  ('purchasing.receive', 'purchasing', 'استلام البضائع (سندات الاستلام)',            'Receive goods (goods receipts)'),
  ('assets.capitalize',  'assets',     'رسملة الأصول (من فواتير الموردين والأرصدة الافتتاحية)', 'Capitalise assets (from vendor bills and opening balances)'),
  ('assets.dispose',     'assets',     'بيع الأصول وشطبها',                           'Sell or write off assets')
on conflict do nothing;
update permissions set name_ar = 'إنشاء طلبات الشراء وطلبات العروض والأوامر', name_en = 'Create purchase requests, RFQs and orders'
 where key = 'purchasing.manage';
update permissions set name_ar = 'إدارة سجل الأصول (إضافة، تشغيل، نقل، تعديل التقدير)', name_en = 'Manage the asset register (add, place in service, transfer, re-estimate)'
 where key = 'assets.manage';

-- backfill: the old «manage» maps to the new permissions on every existing role (built-in and custom, every
-- company) — nobody loses a capability. A function so the test can prove it on a role made after the migration.
create or replace function _perm_split_backfill_0057()
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into role_permissions (org_id, role_key, perm_key)
  select rp.org_id, rp.role_key, m.perm
    from role_permissions rp
    join (values ('purchasing.manage', 'purchasing.receive'), ('assets.manage', 'assets.capitalize'), ('assets.manage', 'assets.dispose')) m(old, perm)
      on m.old = rp.perm_key
  on conflict do nothing;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function _perm_split_backfill_0057() from public, anon, authenticated;
select _perm_split_backfill_0057();

-- 0047 default_role_permissions — «0057»: the accountant's assets.% becomes view / manage / depreciate / capitalize
-- (a disposal or write-off stays with the finance manager, assets.%); everything else unchanged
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
    ('accountant', 'assets.view'), ('accountant', 'assets.manage'), ('accountant', 'assets.depreciate'),   -- 0057
    ('accountant', 'assets.capitalize'), ('finance_manager', 'assets.%'),                                 -- 0057
    ('sales', 'sales.view'), ('sales', 'sales.manage'), ('sales', 'sales.issue'),
    ('project_manager', 'projects.%'),
    ('hr', 'hr.%'), ('hr', 'payroll.view'), ('hr', 'payroll.manage'),
    ('hr', 'attendance.view'), ('hr', 'attendance.manage'),
    ('viewer', '%.view')
$$;

-- write policies follow the new permissions (writes are revoked from authenticated: the functions decide)
alter policy purchase_receipts_ins on purchase_receipts with check (org_id = (select current_org_id()) and (select has_perm('purchasing.receive')));
alter policy purchase_receipts_upd on purchase_receipts using (org_id = (select current_org_id()) and (select has_perm('purchasing.receive')))
  with check (org_id = (select current_org_id()) and (select has_perm('purchasing.receive')));
alter policy purchase_receipts_del on purchase_receipts using (org_id = (select current_org_id()) and (select has_perm('purchasing.receive')));
alter policy purchase_receipt_lines_ins on purchase_receipt_lines with check (org_id = (select current_org_id()) and (select has_perm('purchasing.receive')));
alter policy purchase_receipt_lines_upd on purchase_receipt_lines using (org_id = (select current_org_id()) and (select has_perm('purchasing.receive')))
  with check (org_id = (select current_org_id()) and (select has_perm('purchasing.receive')));
alter policy purchase_receipt_lines_del on purchase_receipt_lines using (org_id = (select current_org_id()) and (select has_perm('purchasing.receive')));
alter policy asset_disposals_ins on asset_disposals with check (org_id = (select current_org_id()) and (select has_perm('assets.dispose')));
alter policy asset_disposals_upd on asset_disposals using (org_id = (select current_org_id()) and (select has_perm('assets.dispose')))
  with check (org_id = (select current_org_id()) and (select has_perm('assets.dispose')));
alter policy asset_disposals_del on asset_disposals using (org_id = (select current_org_id()) and (select has_perm('assets.dispose')));

-- 0044 submit_purchase_request — «0057»: with the workflow off, submitting (= approving) needs purchasing.approve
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
  -- «0057» no workflow: submitting approves at once, so it needs the approver's permission (as purchase orders, 0044)
  if not has_perm('purchasing.approve') then
    raise exception 'no approval workflow for purchase requests: submitting approves the request at once and needs the purchasing approval permission — لا يوجد مسار اعتماد لطلبات الشراء: الرفع يعتمد الطلب مباشرة ويحتاج صلاحية «اعتماد طلبات وأوامر الشراء». فعّل مسار الاعتماد من الإعدادات ليعتمده غيرك'
      using errcode = '42501';
  end if;
  update purchase_requests set status = 'approved', submitted_at = now(), approved_at = now(), approved_by = auth.uid(),
         approved_name = _purchase_member_name(), decision_note = null
   where id = p_id returning * into r;
  perform log_audit(v_org, 'purchase_request.approve', 'purchase_request', p_id::text, jsonb_build_object('number', r.number, 'workflow', false));
  perform emit_event(v_org, 'purchase_request.approved', 'purchase_request', p_id, jsonb_build_object('number', r.number));
  return 'approved';
end $$;

-- 0044 create_purchase_receipt — «0057»: purchasing.receive (was purchasing.manage)
create or replace function create_purchase_receipt(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('purchasing.receive'); o purchase_orders%rowtype; l purchase_order_lines%rowtype; x record;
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

-- 0047 capitalize_bill_line — «0057»: assets.capitalize (was assets.manage)
create or replace function capitalize_bill_line(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('assets.capitalize'); l bill_lines%rowtype; b bills%rowtype; c asset_categories%rowtype;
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

-- 0047 import_opening_assets — «0057»: assets.capitalize (was assets.manage)
create or replace function import_opening_assets(p_as_of date, p_rows jsonb, p_offset_account uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('assets.capitalize'); r jsonb; i int := 0; v_err text[] := '{}'; c asset_categories%rowtype;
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

-- 0047 dispose_asset — «0057»: assets.dispose (was assets.manage)
create or replace function dispose_asset(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('assets.dispose'); a fixed_assets%rowtype; c asset_categories%rowtype; v_date date; v_kind text;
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

-- 0052 attention_items — «0057»: «bill lines to capitalise» for holders of assets.capitalize (was assets.manage)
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
             where b.org_id = current_org_id() and b.status = 'posted' and has_perm('assets.capitalize')   -- 0057
               and l.account_id in (select c.asset_account_id from asset_categories c where c.org_id = b.org_id)
               and ((select s from sc) is null or b.branch_id = any((select s from sc)::uuid[]))) y
     where y.rem > 0),
  -- ── end 0047 ──
  -- ── 0048 ESS: portal requests and leave waiting for HR (begin) ────────
  ess as (
    select count(*)::int as n, max(local_today() - i.created_at::date)::int as oldest
      from _ess_items(current_org_id()) i
     where i.status = 'pending' and has_perm('hr.manage')
       and ((select s from sc) is null or _employee_branch(i.employee_id) = any((select s from sc)::uuid[]))),
  -- ── 0048 ESS (end) ────────────────────────────────────────────────────
  -- ── 0051 LETTERS: chamber-attested letters waiting for HR (begin) ─────
  lat as (
    select count(*) filter (where l.attest_status = 'awaiting')::int as n_wait,
           count(*) filter (where l.attest_status = 'sent'
                              and l.attest_status_at::date <= local_today() - (_ess_settings(l.org_id)).attest_remind_days)::int as n_late
      from ess_letters l
     where l.org_id = current_org_id() and l.status = 'valid' and l.attest_status in ('awaiting', 'sent') and has_perm('hr.manage')
       and ((select s from sc) is null or _employee_branch(l.employee_id) = any((select s from sc)::uuid[]))),
  -- ── 0051 LETTERS (end) ────────────────────────────────────────────────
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
           amt, n, '/finance/bills?status=due7', 'سداد', 'Pay'   -- 0052: the bills list on the alert's 7-day chip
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
           null::numeric, n, '/reports/expiry?days=30&docs=ids&from=documents_expiring', 'تجديد', 'Renew'   -- 0052: the alert's window and documents
      from doc_n where n > 0
    union all
    select 6, 'contracts_expiring', case when c_expired > 0 then 'danger' else 'warning' end,
           'عقود عمل منتهية أو تنتهي خلال 30 يوماً: ' || cn || case when c_expired > 0 then ' (منها ' || c_expired || ' منتهية)' else '' end,
           'Employment contracts expired or ending within 30 days: ' || cn || case when c_expired > 0 then ' (' || c_expired || ' expired)' else '' end,
           null::numeric, cn, '/reports/expiry?days=30&docs=contracts&from=contracts_expiring', 'تجديد', 'Renew'   -- 0052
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
    -- 0048 ESS (begin)
    union all
    select 9048, 'ess_requests_pending', case when oldest > 3 then 'warning' else 'info' end,
           'طلبات موظفين بانتظار المعالجة: ' || n, 'Employee requests awaiting processing: ' || n,
           null::numeric, n, '/hr/ess?status=pending', 'معالجة', 'Process'
      from ess where n > 0
    -- 0048 ESS (end)
    -- 0051 LETTERS (begin)
    union all
    select 9051, 'ess_letters_attest_waiting', 'info',
           'خطابات بانتظار إرسالها للتصديق من الغرفة التجارية: ' || n_wait, 'Letters waiting to be sent for chamber attestation: ' || n_wait,
           null::numeric, n_wait, '/hr/portal?tab=letters&attest=awaiting', 'متابعة', 'Follow up'
      from lat where n_wait > 0
    union all
    select 9052, 'ess_letters_attest_late', 'warning',
           'خطابات لدى الغرفة التجارية منذ مدة طويلة: ' || n_late, 'Letters at the chamber of commerce for too long: ' || n_late,
           null::numeric, n_late, '/hr/portal?tab=letters&attest=sent', 'متابعة', 'Follow up'
      from lat where n_late > 0
    -- 0051 LETTERS (end)
    )
  select r.kind, r.severity, r.title_ar, r.title_en, round(r.amount, 2), r.count, r.link, r.action_ar, r.action_en
    from x r
   where current_org_id() is not null
   order by case r.severity when 'danger' then 0 when 'warning' then 1 when 'info' then 2 else 3 end, r.ord
$$;

-- ── 2. «منع اعتماد المنشئ لمستنده» ─────────────────────────────────────────
create table approval_policies (
  org_id              uuid primary key references organizations(id) on delete cascade,
  block_self_approval boolean not null default false,     -- on: nobody, the owner included, decides a request they submitted
  updated_at          timestamptz not null default now()
);
alter table approval_policies enable row level security;
create policy approval_policies_read on approval_policies for select to authenticated
  using (org_id = (select current_org_id()));
revoke insert, update, delete on approval_policies from anon, authenticated;   -- set_approval_policy()

create or replace function _approval_block_self(p_org uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select block_self_approval from approval_policies where org_id = p_org), false)
$$;
revoke execute on function _approval_block_self(uuid) from public, anon, authenticated;

create or replace function set_approval_policy(p_block_self boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('settings.manage');
begin
  insert into approval_policies (org_id, block_self_approval) values (v_org, coalesce(p_block_self, false))
  on conflict (org_id) do update set block_self_approval = excluded.block_self_approval, updated_at = now();
  perform log_audit(v_org, 'approval.policy', 'approval_policies', v_org::text, jsonb_build_object('block_self_approval', coalesce(p_block_self, false)));
end $$;
revoke execute on function set_approval_policy(boolean) from public, anon;
grant execute on function set_approval_policy(boolean) to authenticated, service_role;

-- 0028 _approval_self — «0057»: the owner may decide their own submission only while the policy is off
create or replace function _approval_self(r approval_requests)
returns text language sql stable security definer set search_path = public as $$
  select case when auth.uid() is null or r.submitted_by is distinct from auth.uid() then null
              when exists (select 1 from org_members where org_id = r.org_id and user_id = auth.uid() and is_owner and active)
                   and not _approval_block_self(r.org_id) then 'owner'                                   -- 0057
              else 'blocked' end
$$;
revoke execute on function _approval_self(approval_requests) from public, anon, authenticated;

-- 0054 my_approvals — «0057»: the owner's own submissions leave the inbox when the policy is on
create or replace function my_approvals()
returns table (step_id uuid, request_id uuid, doc_type text, doc_id uuid, doc_label text, link text,
               step_name_ar text, step_name_en text, approver_name text, amount numeric, on_behalf boolean,
               submitted_name text, submitted_at timestamptz, submit_note text,
               branch_id uuid, branch_code text, branch_name_ar text, branch_name_en text)
language sql stable security definer set search_path = public as $$
  with me as materialized (
    select o.org, auth.uid() as uid, branch_scope() as sc, has_perm('approvals.override') as ovr,
           exists (select 1 from org_members m where m.org_id = o.org and m.user_id = auth.uid() and m.is_owner and m.active)
             and not _approval_block_self(o.org) as owner                                         -- 0057
      from (select current_org_id() as org) o),
  cand as materialized (                                 -- pending steps whose earlier steps are all approved
    select s.id as sid, s.approver_perm, s.approver_user_id, s.approver_employee_id, s.name_ar, s.name_en, s.approver_name, s.amount,
           r.id as rid, r.doc_type, r.doc_id, r.doc_label, r.submitted_by, r.submitted_name, r.submitted_at, r.submit_note, r.branch_id
      from me join approval_requests r on r.org_id = me.org and r.status = 'pending'
      join approval_steps s on s.request_id = r.id and s.status = 'pending'
     where not exists (select 1 from approval_steps p where p.request_id = r.id and p.step_no < s.step_no and p.status <> 'approved')),
  perms as materialized (select k, has_perm(k) as ok from (select distinct approver_perm as k from cand where approver_perm is not null) x),
  emps as materialized (select e, _employee_login(e) as login from (select distinct approver_employee_id as e from cand
                                                                     where approver_perm is null and approver_employee_id is not null) x),
  dec as (                                               -- _approval_can_decide (0054)
    select c.*, case
             when c.approver_perm is not null then
               case when p.ok and (me.sc is null or c.branch_id = any(me.sc)) then 'direct' end
             when me.uid is not null and (c.approver_user_id = me.uid or em.login = me.uid) then 'direct'
             when me.ovr and (me.sc is null or c.branch_id = any(me.sc)) then 'behalf'
           end as how
      from cand c cross join me
      left join perms p on p.k = c.approver_perm
      left join emps em on em.e = c.approver_employee_id)
  select d.sid, d.rid, d.doc_type, d.doc_id, d.doc_label, (_approval_doc(d.doc_type, d.doc_id)).link,
         d.name_ar, d.name_en, d.approver_name, d.amount, d.how = 'behalf',
         d.submitted_name, d.submitted_at, d.submit_note,
         d.branch_id, b.code, b.name_ar, b.name_en
    from dec d cross join me
    left join branches b on b.id = d.branch_id
   where d.how is not null
     and (me.uid is null or d.submitted_by is distinct from me.uid or me.owner)   -- _approval_self: not your own (the owner excepted unless 0057 blocks it)
   order by d.submitted_at, d.name_ar
$$;

-- ── 3. timesheets ───────────────────────────────────────────────────────
-- 0046 timesheet_week — «0057»: + workflow on / off, and each day's in / out / punches / expected minutes
create or replace function timesheet_week(p_employee uuid, p_week date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id(); v_scope uuid[] := _timesheet_scope(p_employee, false); ts timesheets%rowtype;
begin
  if extract(dow from p_week) <> 0 then raise exception 'a timesheet week starts on Sunday'; end if;
  select * into ts from timesheets where employee_id = p_employee and week_start = p_week;
  return jsonb_build_object(
    'timesheet', case when ts.id is not null then to_jsonb(ts) end,
    'scope', to_jsonb(v_scope),
    'workflow', approval_enabled(v_org, 'timesheet'),                                         -- 0057
    'entries', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'work_date', t.work_date, 'project_id', t.project_id,
                     'boq_item_id', t.boq_item_id, 'cost_code', t.cost_code, 'hours', t.hours, 'note', t.note,
                     'editable', v_scope is null or t.project_id = any(v_scope)) order by t.project_id, t.work_date)
                   from timesheet_entries t where t.timesheet_id = ts.id), '[]'::jsonb),
    'days', coalesce((select jsonb_agg(jsonb_build_object('work_date', a.work_date, 'status', a.status, 'code', a.code,
                     'worked_minutes', a.worked_minutes, 'overtime_minutes', a.overtime_minutes, 'day_type', a.day_type,
                     'first_in', a.first_in, 'last_out', a.last_out, 'punches', a.punches, 'expected_minutes', a.expected_minutes) order by a.work_date)
                   from _attendance_days(v_org, p_week, p_week + 6, array[p_employee]) a), '[]'::jsonb));
end $$;

-- 0046 submit_timesheet — «0057»: the audit details say why it was approved on submit
create or replace function submit_timesheet(p_id uuid, p_note text default null)
returns text language plpgsql security definer set search_path = public as $$
declare ts timesheets%rowtype; v_org uuid := current_org_id();
begin
  select * into ts from timesheets where id = p_id and org_id = v_org;
  if not found then raise exception 'timesheet not found'; end if;
  perform _timesheet_scope(ts.employee_id, true);
  if ts.status not in ('draft', 'rejected') then raise exception 'only a draft or rejected timesheet can be submitted'; end if;
  if not exists (select 1 from timesheet_entries where timesheet_id = p_id) then raise exception 'the timesheet has no hours'; end if;
  perform _timesheet_cap_check(v_org, ts.employee_id, ts.week_start);
  if approval_enabled(v_org, 'timesheet') then
    perform submit_for_approval('timesheet', p_id, p_note);
  else
    update timesheets set status = 'approved', submitted_at = now(), approved_at = now(), approved_by = auth.uid(),
           approved_name = (select full_name from org_members where org_id = v_org and user_id = auth.uid()), decision_note = null
     where id = p_id;
    perform log_audit(v_org, 'timesheet.approve', 'timesheet', p_id::text, jsonb_build_object('workflow', false, 'direct', 'no approval workflow: approved on submit'));
  end if;
  return (select status from timesheets where id = p_id);
end $$;

-- ── 4. payroll cost by timesheet hours ──────────────────────────────────
alter table attendance_settings add column timesheet_unlogged_overhead boolean not null default false;

-- 0046 set_attendance_settings — «0057»: + timesheet_unlogged_overhead (changes payroll cost: payroll.manage)
create or replace function set_attendance_settings(p jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('attendance.manage'); s attendance_settings%rowtype;
begin
  if p ?| array['payroll_enabled', 'overtime_rate', 'hourly_month_days', 'hourly_day_hours', 'late_deduction',
                'timesheet_unlogged_overhead'] then   -- 0057
    perform require_perm('payroll.manage');       -- what changes pay needs the payroll permission too
  end if;
  if p ?| array['device_approval', 'geo_max_accuracy_m', 'mock_location', 'location_retention_months', 'allow_web_punch'] then
    perform require_perm('attendance.devices');
  end if;
  insert into attendance_settings (org_id) values (v_org) on conflict do nothing;
  select * into s from attendance_settings where org_id = v_org;
  s := jsonb_populate_record(s, p - 'org_id' - 'updated_at');
  update attendance_settings set
    payroll_enabled = s.payroll_enabled, overtime_rate = s.overtime_rate, hourly_month_days = s.hourly_month_days,
    hourly_day_hours = s.hourly_day_hours, late_deduction = s.late_deduction, overtime_auto_approve = s.overtime_auto_approve,
    geo_max_accuracy_m = s.geo_max_accuracy_m, device_approval = s.device_approval, mock_location = s.mock_location,
    punch_dedupe_minutes = s.punch_dedupe_minutes, location_retention_months = s.location_retention_months,
    allow_web_punch = s.allow_web_punch, timesheet_unlogged_overhead = s.timesheet_unlogged_overhead,   -- 0057
    updated_at = now()
   where org_id = v_org;
  perform log_audit(v_org, 'attendance.settings', 'attendance_settings', v_org::text, p);
end $$;

-- the attended (net worked) hours of an employee in a period (attendance, 0046 _attendance_days)
create or replace function _payroll_attended_hours(p_employee uuid, p_from date, p_to date)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(sum(a.worked_minutes), 0) / 60.0
    from employees e cross join lateral _attendance_days(e.org_id, p_from, p_to, array[e.id]) a
   where e.id = p_employee
$$;
-- the hours a timesheet split divides by: the approved hours, or (opt-in) the attended hours when more
create or replace function _payroll_hours_base(p_employee uuid, p_from date, p_to date, p_logged numeric)
returns numeric language sql stable security definer set search_path = public as $$
  select case when coalesce((select s.timesheet_unlogged_overhead from attendance_settings s join employees e on e.org_id = s.org_id
                              where e.id = p_employee), false)
              then greatest(p_logged, _payroll_attended_hours(p_employee, p_from, p_to))
              else p_logged end
$$;
revoke execute on function _payroll_attended_hours(uuid, date, date), _payroll_hours_base(uuid, date, date, numeric)
  from public, anon, authenticated;

-- 0046 _payroll_line_shares — «0057»: the base of a timesheet split is _payroll_hours_base (unchanged unless the
-- company turns timesheet_unlogged_overhead on; then the unlogged attended hours go to general expense)
create or replace function _payroll_line_shares(p_line uuid, p_on date, p_use_alloc boolean, p_to_projects boolean)
returns table (share_project uuid, share_pct numeric, share_account text, share_amount numeric, share_gosi numeric)
language plpgsql stable security definer set search_path = public as $$
declare
  l payroll_lines%rowtype; v_base numeric; v_gosi numeric; v_sum numeric;
  v_prj uuid[]; v_pct numeric[]; v_amt numeric[] := '{}'; v_gos numeric[] := '{}'; n int; i int; v_big int := 1;
  v_from date; v_to date; v_hrs numeric[]; v_tot numeric; v_hb numeric;
begin
  select * into l from payroll_lines where id = p_line;
  if not found then return; end if;
  v_base := l.gross - l.other_deductions;
  v_gosi := l.gosi_employer;
  if p_use_alloc then
    select period_start, period_end into v_from, v_to from payroll_runs where id = l.run_id;
    -- 0057: the base is the approved hours (default), or — attendance_settings.timesheet_unlogged_overhead —
    -- the attended hours of the period, the attended hours not on an approved timesheet going to general expense
    select array_agg(h.project_id order by h.hours desc, h.project_id), array_agg(h.hours order by h.hours desc, h.project_id), sum(h.hours)
      into v_prj, v_hrs, v_tot
      from _payroll_timesheet_hours(l.employee_id, v_from, v_to) h
     where h.hours > 0;
    if v_prj is not null then
      v_hb := _payroll_hours_base(l.employee_id, v_from, v_to, v_tot);
      select array_agg(x.h * 100 / v_hb order by x.o) into v_pct from unnest(v_hrs) with ordinality x(h, o);
      if v_hb > v_tot then
        v_prj := array_append(v_prj, null::uuid); v_pct := array_append(v_pct, (v_hb - v_tot) * 100 / v_hb);
      end if;
    end if;
    if v_prj is null then
      select array_agg(a.project_id order by a.pct desc, a.valid_from, a.id), array_agg(a.pct order by a.pct desc, a.valid_from, a.id)
        into v_prj, v_pct
        from employee_project_allocations a
       where a.employee_id = l.employee_id and a.org_id = l.org_id
         and a.valid_from <= p_on and (a.valid_to is null or a.valid_to >= p_on);
      if v_prj is not null then
        select sum(x) into v_sum from unnest(v_pct) x;
        if v_sum < 100 then v_prj := array_append(v_prj, null::uuid); v_pct := array_append(v_pct, 100 - v_sum); end if;
      end if;
    end if;
  end if;
  if v_prj is null then
    v_prj := array[l.project_id]; v_pct := array[100::numeric];
  end if;
  n := array_length(v_pct, 1);
  for i in 1..n loop
    v_amt := array_append(v_amt, round(v_base * v_pct[i] / 100, 2));
    v_gos := array_append(v_gos, round(v_gosi * v_pct[i] / 100, 2));
    if v_pct[i] > v_pct[v_big] then v_big := i; end if;
  end loop;
  -- the rounding difference goes to the largest share: the shares add up to the line exactly
  v_amt[v_big] := v_amt[v_big] + (v_base - (select sum(x) from unnest(v_amt) x));
  v_gos[v_big] := v_gos[v_big] + (v_gosi - (select sum(x) from unnest(v_gos) x));
  for i in 1..n loop
    share_project := v_prj[i];
    share_pct := round(v_pct[i], 2);
    share_account := case when coalesce(p_to_projects, false) and v_prj[i] is not null then 'cost_labour' else 'salaries_expense' end;
    share_amount := v_amt[i];
    share_gosi := v_gos[i];
    return next;
  end loop;
end $$;
revoke execute on function _payroll_line_shares(uuid, date, boolean, boolean) from public, anon, authenticated;

-- the split of a run per employee and project with its formula: hours on the project ÷ the base = the share
-- (timesheet basis); the % table / default project otherwise. Posted runs read the current snapshot.
create or replace function payroll_run_allocation_detail(p_run uuid)
returns table (employee_id uuid, employee_code text, employee_name text, basis text, project_id uuid, project_code text,
               project_name text, hours numeric, logged_hours numeric, attended_hours numeric, base_hours numeric,
               pct numeric, amount numeric, gosi_amount numeric, source text)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('payroll.view'); r payroll_runs%rowtype; v_flag boolean; v_snap uuid;
begin
  select * into r from payroll_runs pr where pr.id = p_run and pr.org_id = v_org;
  if not found then raise exception 'payroll run not found'; end if;
  select s.labour_cost_to_projects into v_flag from payroll_settings s where s.org_id = v_org;
  select s.id into v_snap from payroll_allocation_snapshots s where s.run_id = p_run and s.is_current;
  return query
  with sh as (
    select a.line_id, a.employee_id as emp, a.project_id as prj, a.pct as p, a.amount as amt, a.gosi_amount as gos,
           coalesce(a.basis, 'default') as bas, 'snapshot'::text as src
      from payroll_line_allocations a
     where v_snap is not null and a.snapshot_id = v_snap
    union all
    select l.id, l.employee_id, s.share_project, s.share_pct, s.share_amount, s.share_gosi,
           case when r.status = 'posted' then 'default'
                when exists (select 1 from _payroll_timesheet_hours(l.employee_id, r.period_start, r.period_end)) then 'timesheet'
                when exists (select 1 from employee_project_allocations x where x.employee_id = l.employee_id
                                and x.valid_from <= r.period_end and (x.valid_to is null or x.valid_to >= r.period_end)) then 'allocation'
                else 'default' end,
           case when r.status = 'posted' then 'legacy' else 'preview' end
      from payroll_lines l
     cross join lateral _payroll_line_shares(l.id, r.period_end, r.status <> 'posted', v_flag) s
     where v_snap is null and l.run_id = p_run),
  emp as (select distinct sh.emp, sh.bas from sh),
  hrs as (select e.emp, h.project_id as prj, h.hours as h
            from emp e cross join lateral _payroll_timesheet_hours(e.emp, r.period_start, r.period_end) h
           where e.bas = 'timesheet'),
  tot as (select e.emp, (select sum(h.h) from hrs h where h.emp = e.emp) as logged,
                 _payroll_attended_hours(e.emp, r.period_start, r.period_end) as attended
            from emp e where e.bas = 'timesheet')
  select x.emp, x.code, x.nm, x.bas, x.prj, x.pcode, x.pname,
         -- the overhead row of a timesheet split: the attended hours not on an approved timesheet (base − approved)
         case when x.bas = 'timesheet' and x.prj is null then x.base - x.logged else x.h end,
         x.logged, x.att, x.base, x.p, x.amt, x.gos, x.src
    from (select sh.emp, e.code, e.first_name_ar || ' ' || e.last_name_ar as nm, sh.bas, sh.prj, p.code as pcode, p.name_ar as pname,
                 case when sh.bas = 'timesheet' then coalesce((select h.h from hrs h where h.emp = sh.emp and h.prj is not distinct from sh.prj), 0) end as h,
                 t.logged, round(t.attended, 2) as att,
                 case when sh.bas = 'timesheet' then
                   round(t.logged * 100 / nullif(sum(sh.p) filter (where sh.prj is not null) over (partition by sh.line_id), 0), 2) end as base,
                 sh.p, sh.amt, sh.gos, sh.src
            from sh
            join employees e on e.id = sh.emp
            left join projects p on p.id = sh.prj
            left join tot t on t.emp = sh.emp) x
   order by x.code, (x.prj is null), x.pcode;
end $$;
revoke execute on function payroll_run_allocation_detail(uuid) from public, anon;
grant execute on function payroll_run_allocation_detail(uuid) to authenticated, service_role;
