-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0040 — A dashboard for each role
--  The dashboard keeps «نظرة عامة» (overview) and adds role views picked
--  from the user's permissions. Each view reads one function here — one
--  round trip, the same figures for the web, the API and mobile:
--  • dashboard_finance(weeks)  — cash, a 13-week cash forecast, AR / AP
--    aging, revenue vs expenses by month (12 months), the VAT estimate for
--    the current quarter and the top 5 overdue customers.
--  • dashboard_projects()      — per project: contract, billed, collected,
--    cost, margin, the next billing date; progress billings still in draft.
--  • dashboard_hr()            — headcount and Saudization, joiners and
--    leavers this month, leave today / this week, documents expiring within
--    30 days, the last 6 payroll runs, employees missing a unit or manager.
--  Security definer with explicit has_perm() checks per section: a section
--  the caller may not see comes back null (never someone else's data);
--  everything is scoped to current_org_id(); "today" is local_today().
--
--  Forecast (dashboard_finance → forecast): week k covers
--  [today + 7k, today + 7k + 6], k = 0..weeks−1.
--    in      = open receivables (issued invoices, credit notes excluded —
--              as ar_aging) by due date; already overdue → week 0
--    out     = open payables (posted bills — as ap_aging) by due date;
--              already overdue → week 0
--    payroll = the net of the latest approved / posted regular payroll run,
--              paid on the last day of each month in the horizon
--  Needs sales.view and finance.view (in and out); payroll is included for
--  payroll.view or accounting.view (payroll totals are in the ledger anyway).
--  The running balance starts from cash (accounting.view) in the browser.
-- ════════════════════════════════════════════════════════════════════════

-- ── finance ─────────────────────────────────────────────────────────────
create or replace function dashboard_finance(p_weeks int default 13)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_org uuid := current_org_id();
  v_today date := local_today();
  v_weeks int := least(greatest(coalesce(p_weeks, 13), 1), 26);
  v_end date;
  v_acc boolean; v_sales boolean; v_fin boolean; v_pay boolean;
  v_qfrom date; v_qto date;
  v_payroll numeric; v_payroll_period text;
  r jsonb := '{}'::jsonb;
begin
  if v_org is null then return null; end if;
  v_acc := has_perm('accounting.view'); v_sales := has_perm('sales.view'); v_fin := has_perm('finance.view');
  if not (v_acc or v_fin) then return null; end if;
  v_pay := has_perm('payroll.view') or v_acc;
  v_end := v_today + 7 * v_weeks - 1;
  r := jsonb_build_object('as_of', v_today, 'weeks', v_weeks);

  -- cash & bank now (ledger balance of the cash accounts)
  if v_acc then
    r := r || jsonb_build_object('cash', (
      select coalesce(sum(l.debit - l.credit), 0)
        from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
       where e.org_id = v_org and a.org_id = v_org and a.is_cash and e.status in ('posted','reversed') and e.entry_date <= v_today));

    -- revenue and expenses by month, the last 12 months (this one included)
    r := r || jsonb_build_object('months', (
      with m as (
        select generate_series(date_trunc('month', v_today) - interval '11 months', date_trunc('month', v_today), interval '1 month')::date as ms),
      g as (
        select date_trunc('month', e.entry_date)::date as ms,
               sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end) as revenue,
               sum(case when a.type = 'expense' then l.debit - l.credit else 0 end) as expenses
          from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
         where e.org_id = v_org and e.status in ('posted','reversed')
           and e.entry_date between (date_trunc('month', v_today) - interval '11 months')::date and v_today
         group by 1)
      select jsonb_agg(jsonb_build_object('month', to_char(m.ms, 'YYYY-MM'),
                                          'revenue', round(coalesce(g.revenue, 0), 2), 'expenses', round(coalesce(g.expenses, 0), 2))
                       order by m.ms)
        from m left join g on g.ms = m.ms));
  end if;

  -- receivables: aging buckets (as ar_aging) and the top 5 overdue customers
  if v_sales then
    r := r || jsonb_build_object('ar', (
      select jsonb_build_object(
               'current', round(coalesce(sum(bal) filter (where late <= 0), 0), 2),
               'd30',     round(coalesce(sum(bal) filter (where late between 1 and 30), 0), 2),
               'd60',     round(coalesce(sum(bal) filter (where late between 31 and 60), 0), 2),
               'd90',     round(coalesce(sum(bal) filter (where late between 61 and 90), 0), 2),
               'over90',  round(coalesce(sum(bal) filter (where late > 90), 0), 2),
               'total',   round(coalesce(sum(bal), 0), 2))
        from (select net_payable - amount_paid as bal, v_today - coalesce(due_date, issue_date) as late
                from invoices where org_id = v_org and status = 'issued' and doc_type <> 'credit_note'
                 and issue_date <= v_today and net_payable - amount_paid > 0) i));
    r := r || jsonb_build_object('top_overdue', coalesce((
      select jsonb_agg(x order by (x ->> 'amount')::numeric desc, x ->> 'name_ar')
        from (select jsonb_build_object('customer_id', c.id, 'name_ar', c.name_ar, 'name_en', c.name_en,
                                        'amount', round(sum(i.net_payable - i.amount_paid), 2), 'invoices', count(*),
                                        'oldest_days', max(v_today - coalesce(i.due_date, i.issue_date))) as x
                from invoices i join customers c on c.id = i.customer_id
               where i.org_id = v_org and i.status = 'issued' and i.doc_type <> 'credit_note'
                 and i.net_payable - i.amount_paid > 0 and coalesce(i.due_date, i.issue_date) < v_today
               group by c.id, c.name_ar, c.name_en
               order by sum(i.net_payable - i.amount_paid) desc, c.name_ar
               limit 5) t), '[]'::jsonb));
  end if;

  -- payables: aging buckets (as ap_aging)
  if v_fin then
    r := r || jsonb_build_object('ap', (
      select jsonb_build_object(
               'current', round(coalesce(sum(bal) filter (where late <= 0), 0), 2),
               'd30',     round(coalesce(sum(bal) filter (where late between 1 and 30), 0), 2),
               'd60',     round(coalesce(sum(bal) filter (where late between 31 and 60), 0), 2),
               'd90',     round(coalesce(sum(bal) filter (where late between 61 and 90), 0), 2),
               'over90',  round(coalesce(sum(bal) filter (where late > 90), 0), 2),
               'total',   round(coalesce(sum(bal), 0), 2))
        from (select net_payable - amount_paid as bal, v_today - coalesce(due_date, bill_date) as late
                from bills where org_id = v_org and status = 'posted' and bill_date <= v_today
                 and net_payable - amount_paid > 0) b));
  end if;

  -- VAT for the current quarter (ZATCA quarterly filing): output on issued invoices − input on posted bills
  if v_acc or (v_sales and v_fin) then
    v_qfrom := date_trunc('quarter', v_today)::date;
    v_qto := (date_trunc('quarter', v_today) + interval '3 months - 1 day')::date;
    r := r || jsonb_build_object('vat', (
      select jsonb_build_object('from', v_qfrom, 'to', v_qto, 'output', o.v, 'input', i.v, 'payable', o.v - i.v)
        from (select round(coalesce(sum(case when doc_type = 'credit_note' then -vat_amount else vat_amount end), 0), 2) as v
                from invoices where org_id = v_org and status = 'issued' and issue_date between v_qfrom and v_today) o,
             (select round(coalesce(sum(vat_amount), 0), 2) as v
                from bills where org_id = v_org and status = 'posted' and bill_date between v_qfrom and v_today) i));
  end if;

  -- the payroll estimate: net of the latest approved / posted regular run
  if v_pay then
    select total_net, period into v_payroll, v_payroll_period
      from payroll_runs where org_id = v_org and run_type = 'regular' and status in ('approved','posted')
     order by period desc limit 1;
    r := r || jsonb_build_object('payroll', jsonb_build_object('amount', coalesce(v_payroll, 0), 'period', v_payroll_period));
  end if;

  -- the weekly forecast
  if v_sales and v_fin then
    r := r || jsonb_build_object('forecast', (
      with w as (select k, v_today + 7 * k as ws from generate_series(0, v_weeks - 1) k),
      ar as (
        select greatest(0, (coalesce(due_date, issue_date) - v_today) / 7) as k, sum(net_payable - amount_paid) as amt
          from invoices where org_id = v_org and status = 'issued' and doc_type <> 'credit_note'
           and net_payable - amount_paid > 0 and coalesce(due_date, issue_date) <= v_end
         group by 1),
      ap as (
        select greatest(0, (coalesce(due_date, bill_date) - v_today) / 7) as k, sum(net_payable - amount_paid) as amt
          from bills where org_id = v_org and status = 'posted'
           and net_payable - amount_paid > 0 and coalesce(due_date, bill_date) <= v_end
         group by 1),
      pd as (   -- month ends inside the horizon
        select (me - v_today) / 7 as k, count(*) as n
          from (select (date_trunc('month', d) + interval '1 month - 1 day')::date as me
                  from generate_series(date_trunc('month', v_today), date_trunc('month', v_end), interval '1 month') d) x
         where me between v_today and v_end
         group by 1)
      select jsonb_agg(jsonb_build_object('week', w.k, 'start', w.ws, 'end', w.ws + 6,
                                          'in', round(coalesce(ar.amt, 0), 2), 'out', round(coalesce(ap.amt, 0), 2),
                                          'payroll', case when v_pay then round(coalesce(pd.n, 0) * coalesce(v_payroll, 0), 2) else 0 end)
                       order by w.k)
        from w left join ar on ar.k = w.k left join ap on ap.k = w.k left join pd on pd.k = w.k));
  end if;
  return r;
end $$;

-- ── projects ────────────────────────────────────────────────────────────
create or replace function dashboard_projects()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id(); v_today date := local_today();
begin
  if v_org is null or not (has_perm('projects.view') or has_perm('accounting.view')) then return null; end if;
  return jsonb_build_object('as_of', v_today,
    'projects', coalesce((
      with p as (select * from projects where org_id = v_org and status <> 'closed'),
      boq as (
        select project_id, coalesce(sum(amount) filter (where variation_no is not null), 0) as var,
               coalesce(sum(round(opening_billed_qty * unit_price, 2)), 0) as opening
          from project_boq_items where project_id in (select id from p) group by project_id),
      inv as (
        select project_id,
               sum(case when doc_type = 'credit_note' then -subtotal else subtotal end) as invoiced,
               sum(case when doc_type = 'credit_note' then 0 else amount_paid end) as collected,
               sum(case when doc_type = 'credit_note' then 0 else greatest(net_payable - amount_paid, 0) end) as receivable
          from invoices where org_id = v_org and status = 'issued' and project_id in (select id from p) group by project_id),
      gl as (
        select l.project_id,
               sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end) as revenue,
               sum(case when a.type = 'expense' then l.debit - l.credit else 0 end) as cost
          from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
         where e.org_id = v_org and e.status in ('posted','reversed') and l.project_id in (select id from p)
         group by l.project_id),
      pb as (
        select project_id, max(period_to) filter (where status = 'invoiced') as last_invoiced,
               min(period_to) filter (where status = 'draft') as draft_to, count(*) filter (where status = 'draft') as drafts
          from progress_billings where org_id = v_org and project_id in (select id from p) group by project_id),
      x as (
        select p.id, p.code, p.name_ar, p.name_en, p.status, c.name_ar as customer_ar, c.name_en as customer_en,
               p.contract_value + coalesce(boq.var, 0) as contract,
               coalesce(boq.opening, 0) + coalesce(inv.invoiced, 0) as billed,
               coalesce(inv.collected, 0) as collected, coalesce(inv.receivable, 0) as receivable,
               coalesce(gl.revenue, 0) as revenue, coalesce(gl.cost, 0) as cost,
               coalesce(pb.drafts, 0) as drafts,
               case when p.status <> 'active' then null
                    when pb.draft_to is not null then pb.draft_to
                    when pb.last_invoiced is not null then (pb.last_invoiced + interval '1 month')::date
                    when p.start_date is not null and p.contract_value > 0 then (p.start_date + interval '1 month')::date
               end as next_billing
          from p left join customers c on c.id = p.customer_id
          left join boq on boq.project_id = p.id left join inv on inv.project_id = p.id
          left join gl on gl.project_id = p.id left join pb on pb.project_id = p.id)
      select jsonb_agg(jsonb_build_object(
               'project_id', id, 'code', code, 'name_ar', name_ar, 'name_en', name_en, 'status', status,
               'customer_ar', customer_ar, 'customer_en', customer_en,
               'contract', round(contract, 2), 'billed', round(billed, 2),
               'billed_pct', case when contract > 0 then round(billed / contract * 100, 1) end,
               'collected', round(collected, 2), 'receivable', round(receivable, 2),
               'revenue', round(revenue, 2), 'cost', round(cost, 2), 'margin', round(revenue - cost, 2),
               'margin_pct', case when revenue > 0 then round((revenue - cost) / revenue * 100, 1) end,
               'drafts', drafts, 'next_billing', next_billing,
               'billing_overdue', next_billing is not null and next_billing < v_today)
             order by code nulls last, name_ar)
        from x), '[]'::jsonb),
    'drafts', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', b.id, 'project_id', p.id, 'code', p.code, 'name_ar', p.name_ar, 'name_en', p.name_en,
               'billing_no', b.billing_no, 'period_to', b.period_to, 'amount', b.current_gross,
               'approval', coalesce((select ar.status from approval_requests ar
                                      where ar.org_id = v_org and ar.doc_type = 'progress_billing' and ar.doc_id = b.id
                                        and ar.status in ('pending','approved')
                                      order by ar.submitted_at desc limit 1), 'not_submitted'))
             order by b.period_to, p.code, b.billing_no)
        from progress_billings b join projects p on p.id = b.project_id
       where b.org_id = v_org and b.status = 'draft'), '[]'::jsonb));
end $$;

-- ── HR ──────────────────────────────────────────────────────────────────
create or replace function dashboard_hr()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_org uuid := current_org_id(); v_today date := local_today();
  v_ms date; v_me date; v_ws date; v_we date;
  r jsonb;
begin
  if v_org is null or not has_perm('hr.view') then return null; end if;
  v_ms := date_trunc('month', v_today)::date;
  v_me := (v_ms + interval '1 month - 1 day')::date;
  v_ws := v_today - extract(dow from v_today)::int;      -- the Saudi week: Sunday … Saturday
  v_we := v_ws + 6;

  with e as (
    select * from employees where org_id = v_org and status <> 'terminated' and hire_date <= v_today
       and (termination_date is null or termination_date >= v_today))
  select jsonb_build_object(
           'as_of', v_today, 'month_from', v_ms, 'month_to', v_me, 'week_from', v_ws, 'week_to', v_we,
           'headcount', count(*), 'saudi', count(*) filter (where is_saudi),
           'saudi_pct', case when count(*) > 0 then round(count(*) filter (where is_saudi) * 100.0 / count(*), 1) end,
           'uses_units', exists (select 1 from departments d where d.org_id = v_org),
           'no_unit', count(*) filter (where department_id is null),
           'no_manager', count(*) filter (where manager_id is null
                              and not exists (select 1 from departments d where d.org_id = v_org and d.head_employee_id = e.id
                                                 and d.parent_id is null)))
    into r from e;

  r := r || jsonb_build_object(
    'joiners', (select count(*) from employees where org_id = v_org and hire_date between v_ms and v_me),
    'leavers', (select count(*) from employees where org_id = v_org and termination_date between v_ms and v_me),
    'leave_today', (select count(distinct employee_id) from leave_requests
                     where org_id = v_org and status = 'approved' and v_today between start_date and end_date),
    'leave_week', (select count(distinct employee_id) from leave_requests
                    where org_id = v_org and status = 'approved' and start_date <= v_we and end_date >= v_ws),
    'on_leave', coalesce((
      select jsonb_agg(jsonb_build_object('employee_id', e.id, 'name_ar', e.first_name_ar || ' ' || e.last_name_ar,
                                          'name_en', nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), ''),
                                          'leave_type', l.leave_type, 'start_date', l.start_date, 'end_date', l.end_date,
                                          'today', v_today between l.start_date and l.end_date)
                       order by l.start_date, e.first_name_ar)
        from leave_requests l join employees e on e.id = l.employee_id
       where l.org_id = v_org and l.status = 'approved' and l.start_date <= v_we and l.end_date >= v_ws), '[]'::jsonb),
    'documents', coalesce((
      select jsonb_agg(x order by (x ->> 'expiry')::date, x ->> 'name_ar')
        from (select jsonb_build_object('employee_id', e.id, 'name_ar', e.first_name_ar || ' ' || e.last_name_ar,
                                        'name_en', nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), ''),
                                        'doc', d.doc, 'expiry', d.exp, 'days_left', d.exp - v_today) as x
                from employees e
               cross join lateral (values ('id', e.id_expiry), ('passport', e.passport_expiry),
                                          ('contract', case when e.contract_type = 'limited' then e.contract_end_date end)) d(doc, exp)
               where e.org_id = v_org and e.status <> 'terminated' and d.exp is not null and d.exp <= v_today + 30) t), '[]'::jsonb));

  -- payroll cost: the last 6 regular runs (payroll.view)
  if has_perm('payroll.view') then
    r := r || jsonb_build_object('payroll', coalesce((
      select jsonb_agg(jsonb_build_object('period', period, 'status', status, 'employees', employees_count,
                                          'gross', total_gross, 'net', total_net, 'gosi_employer', total_gosi_employer,
                                          'cost', total_gross + total_gosi_employer)
                       order by period)
        from (select * from payroll_runs where org_id = v_org and run_type = 'regular' order by period desc limit 6) x), '[]'::jsonb));
  end if;
  return r;
end $$;

revoke execute on function dashboard_finance(int) from public, anon;
revoke execute on function dashboard_projects() from public, anon;
revoke execute on function dashboard_hr() from public, anon;
grant  execute on function dashboard_finance(int) to authenticated, service_role;
grant  execute on function dashboard_projects() to authenticated, service_role;
grant  execute on function dashboard_hr() to authenticated, service_role;
