-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0035 — «يحتاج انتباهك» (needs your attention)
--  • attention_items(): one row per thing the signed-in user should look at
--    now, gathered from the modules (receivables, payables, project health,
--    payroll cost allocation, organisation structure, documents, Ajeer,
--    approvals, fiscal periods, ZATCA). The dashboard panel and the bell in
--    the top bar both read it; the API / mobile see the same list.
--  • every row is shown only to holders of its module's view permission
--    (my approvals: to whoever has something waiting, as my_approvals()).
--  • severity: danger (red) · warning (amber) · info (blue). Rows come sorted
--    by severity, then in a fixed order of kinds.
--  • link: the app route that fixes it; action_ar/en: the button text.
--  • "today" is the Riyadh date (local_today()).
--  • attention_count(): the number of rows, for the bell.
-- ════════════════════════════════════════════════════════════════════════

create or replace function attention_items()
returns table (kind text, severity text, title_ar text, title_en text, amount numeric, count int,
               link text, action_ar text, action_en text)
language sql stable security definer set search_path = public as $$
  with
  -- ── customer invoices past due (same basis as ar_aging) ──────────────
  ar as (
    select count(*)::int as n, sum(i.net_payable - i.amount_paid) as amt,
           max(local_today() - coalesce(i.due_date, i.issue_date))::int as oldest
      from invoices i
     where i.org_id = current_org_id() and i.status = 'issued' and i.doc_type <> 'credit_note'
       and i.net_payable - i.amount_paid > 0 and coalesce(i.due_date, i.issue_date) < local_today()
       and has_perm('sales.view')),
  -- ── vendor bills overdue or due within 7 days (same basis as ap_aging) ─
  ap as (
    select count(*)::int as n, sum(b.bal) as amt,
           count(*) filter (where b.due < local_today())::int as late,
           count(*) filter (where b.due < local_today() - 30)::int as very_late
      from (select net_payable - amount_paid as bal, coalesce(due_date, bill_date) as due
              from bills where org_id = current_org_id() and status = 'posted' and has_perm('finance.view')) b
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
       and exists (select 1 from departments d where d.org_id = e.org_id)),
  -- ── ID / iqama, passport and fixed-term contracts: expired or ≤ 30 days ─
  docs as (
    select d.doc, d.exp
      from employees e
     cross join lateral (values ('id', e.id_expiry), ('passport', e.passport_expiry),
                                ('contract', case when e.contract_type = 'limited' then e.contract_end_date end)) d(doc, exp)
     where e.org_id = current_org_id() and e.status <> 'terminated' and has_perm('hr.view')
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
       and exists (select 1 from journal_entries j where j.org_id = f.org_id and j.entry_date between f.start_date and f.end_date)),
  -- ── ZATCA phase 2 active: issued invoices not reported / cleared ─────
  zt as (
    select count(*)::int as n, sum(i.total) as amt, count(*) filter (where i.zatca_status = 'rejected')::int as rejected
      from invoices i
      join zatca_egs g on g.org_id = i.org_id and g.status = 'active'
     where i.org_id = current_org_id() and i.status = 'issued' and has_perm('sales.view')
       and i.zatca_status in ('not_submitted', 'rejected')
       and coalesce(i.issued_at, i.created_at) >= coalesce(g.activated_at, g.created_at)),   -- issued once phase 2 was on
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
      from zt where n > 0)
  select r.kind, r.severity, r.title_ar, r.title_en, round(r.amount, 2), r.count, r.link, r.action_ar, r.action_en
    from x r
   where current_org_id() is not null
   order by case r.severity when 'danger' then 0 when 'warning' then 1 when 'info' then 2 else 3 end, r.ord
$$;

-- the number for the bell
create or replace function attention_count()
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from attention_items()
$$;

revoke execute on function attention_items() from public, anon;
revoke execute on function attention_count() from public, anon;
grant  execute on function attention_items() to authenticated, service_role;
grant  execute on function attention_count() to authenticated, service_role;
