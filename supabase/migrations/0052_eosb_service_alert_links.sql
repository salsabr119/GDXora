-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0052 — End-of-service service length on the calendar, and the
--                 expiring-documents alert links carry their window
--                 (مدة الخدمة لمكافأة نهاية الخدمة، وروابط تنبيه الوثائق)
-- ════════════════════════════════════════════════════════════════════════
-- 1. End of service (Labour Law art. 84 / 85)
--   • Before: years = (last day − start + 1) / 365. A span containing a
--     29 February counted one day too many (2021-12-14 → 2026-12-14 gave
--     5.005 years), and "exactly five years" was never exactly five.
--   • Now eosb_service(start, last_day): from the start date to the day AFTER
--     the last working day (the last working day counts as worked), on the
--     calendar — whole years, whole months, then the days after the last
--     monthly anniversary (an anniversary past a month's end lands on its last
--     day, as date + interval does). fraction = years + months/12 + days/365.
--     2021-12-14 → last day 2026-12-13 = exactly 5 years; → 2026-12-14 =
--     5 years 0 months 1 day.
--   • eosb_amount: half a month's wage per year for the first five years, a
--     month per year after, fractions pro rata (art. 84); resignation (art. 85)
--     none under 2 years, ⅓ for 2 to under 5, ⅔ for 5 to under 10, full at 10+;
--     article 80 none. Mirrored exactly by src/lib/payroll.js (serviceLength /
--     eosb) — the same numbers are in tests/payroll.test.js and
--     supabase/tests/99ze_eosb_service_test.sql.
--   • The day-count convention is to be confirmed by the company's HR.
--   • employee_eosb (latest: 0014) and report_eosb (latest: 0015) return the
--     same fraction and the years / months / days breakdown.
-- 2. attention_items (latest: 0051): the documents_expiring and
--    contracts_expiring links open the expiry report on the alert's own window
--    (30 days) and documents, and say which alert opened it (?from=…); the
--    bills_due link opens the bills list on its «due within 7 days» chip.
--    Nothing else in the function changes.
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. service length and the award ────────────────────────────────────
create or replace function eosb_service(p_start date, p_last_day date)
returns table (years int, months int, days int, total_days int, fraction numeric)
language plpgsql immutable set search_path = public as $$
declare v_end date := p_last_day + 1; v_m int;
begin
  if p_start is null or p_last_day is null or v_end <= p_start then
    return query select 0, 0, 0, 0, 0::numeric; return;
  end if;
  v_m := (extract(year from v_end)::int - extract(year from p_start)::int) * 12
       + (extract(month from v_end)::int - extract(month from p_start)::int);
  while v_m > 0 and (p_start + make_interval(months => v_m))::date > v_end loop
    v_m := v_m - 1;
  end loop;
  return query select v_m / 12, v_m % 12, v_end - (p_start + make_interval(months => v_m))::date, v_end - p_start,
                      (v_m / 12) + (v_m % 12) / 12.0 + (v_end - (p_start + make_interval(months => v_m))::date) / 365.0;
end $$;

-- 0006 eosb_amount — the service from eosb_service (0052). Computed on whole units so that JS and SQL round
-- the same way: u = months × 365 + days × 12 (= years × 4380); full award = wage × x / 8760 with
-- x = u (up to five years, half a month a year) or 2u − 21900 (beyond: a month a year); one rounding at the end.
create or replace function eosb_amount(p_monthly_wage numeric, p_start date, p_end date, p_reason text)
returns numeric language plpgsql immutable set search_path = public as $$
declare s record; v_u bigint; v_x bigint; v_num int := 1; v_den int := 1;
begin
  if p_end < p_start then return 0; end if;
  select * into s from eosb_service(p_start, p_end);
  v_u := (s.years * 12 + s.months)::bigint * 365 + s.days * 12;
  if v_u <= 0 then return 0; end if;
  v_x := case when v_u <= 21900 then v_u else 2 * v_u - 21900 end;
  if p_reason = 'resignation' then             -- art. 85: by whole service (2, 5, 10 years = 8760, 21900, 43800 units)
    select n, d into v_num, v_den from (values (case when v_u < 8760 then 0 when v_u < 21900 then 1 when v_u < 43800 then 2 else 1 end,
                                                case when v_u < 8760 then 1 when v_u < 43800 then 3 else 1 end)) f(n, d);
  elsif p_reason = 'article_80' then
    v_num := 0;                                -- dismissal for cause
  end if;
  return round(p_monthly_wage * v_x * v_num / (8760 * v_den), 2);
end $$;

-- 0014 employee_eosb — years from eosb_service, plus the breakdown (0052)
create or replace function employee_eosb(p_employee uuid, p_end date default current_date, p_reason text default null)
returns jsonb language plpgsql stable security invoker set search_path = public as $$
declare e employees%rowtype; p employee_pay%rowtype; v_wage numeric; v_reason text; s record;
begin
  select * into e from employees where id = p_employee and org_id = current_org_id();
  if not found then raise exception 'employee not found'; end if;
  select * into p from employee_pay where employee_id = p_employee;
  if not found then raise exception 'permission denied: hr.salaries' using errcode = '42501'; end if;
  v_wage := p.basic_salary + p.housing_allowance + p.transport_allowance + p.other_allowances;
  v_reason := coalesce(p_reason, e.termination_reason, 'employer_termination');
  select * into s from eosb_service(e.hire_date, coalesce(p_end, current_date));
  return jsonb_build_object(
    'wage', v_wage, 'years', round(s.fraction, 3),
    'service', jsonb_build_object('years', s.years, 'months', s.months, 'days', s.days),
    'reason', v_reason, 'amount', eosb_amount(v_wage, e.hire_date, coalesce(p_end, current_date), v_reason));
end $$;

-- 0015 report_eosb — years from eosb_service (0052); same columns
create or replace function report_eosb(p_as_of date default current_date)
returns table (employee_id uuid, code text, first_name_ar text, last_name_ar text, department text,
               hire_date date, years numeric, monthly_wage numeric, on_termination numeric, on_resignation numeric)
language sql stable security invoker set search_path = public as $$
  select e.id, e.code, e.first_name_ar, e.last_name_ar, d.name_ar, e.hire_date,
         round((select s.fraction from eosb_service(e.hire_date, p_as_of) s), 2),
         w.wage, eosb_amount(w.wage, e.hire_date, p_as_of, 'employer_termination'), eosb_amount(w.wage, e.hire_date, p_as_of, 'resignation')
    from employees e
    join employee_pay p on p.employee_id = e.id
    left join departments d on d.id = e.department_id
    cross join lateral (select p.basic_salary + p.housing_allowance + p.transport_allowance + p.other_allowances as wage) w
   where e.org_id = current_org_id() and e.hire_date <= p_as_of
     and (e.termination_date is null or e.termination_date >= p_as_of) and e.status <> 'terminated'
   order by e.code
$$;

-- ── 2. attention_items (latest: 0051) — only three links change («0052») ─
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
