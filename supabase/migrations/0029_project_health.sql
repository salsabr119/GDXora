-- GDXora · 0029 — Project health: cross-module checks shown as warnings
--  • project_health(project) returns one row per problem found on a project,
--    read from the BOQ, the contract, progress billings, invoices, the ledger,
--    the budget and retention. Nothing is blocked: the hard checks stay where
--    they are (cumulative quantity ≤ BOQ quantity, payment ≤ balance); these
--    rows only tell the user what to look at, and the API / mobile see the same
--  • projects_health_summary() gives one row per project (counts by severity +
--    the codes) for the projects list and the dashboard
--  • severity: danger (red) · warning (amber) · info (blue)
--  • action: a key the UI maps to a button (review_boq, add_boq, review_billings,
--    collect, review_budget, record_cost, retention)
--  • a user without projects.view gets no rows

-- 454250 → '454,250' · 1234.5 → '1,234.50' (messages carry the figures)
create or replace function _money_txt(v numeric)
returns text language sql immutable set search_path = public as $$
  select regexp_replace(to_char(round(coalesce(v, 0), 2), 'FM999,999,999,999,990.00'), '\.00$', '')
$$;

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
  v_revenue numeric; v_cost numeric; v_budget numeric;
  v_ret_out numeric; v_ret_avail numeric;
  m constant text := ' ر.س';
begin
  if v_org is null or not has_perm('projects.view') then return; end if;
  select * into p from projects where id = p_project and org_id = v_org;
  if not found then return; end if;

  -- contract and BOQ (variation orders are BOQ items with a variation number:
  -- they raise the contract value and the BOQ together)
  select count(*), coalesce(sum(amount) filter (where variation_no is null), 0),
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

  -- ── invoices overdue more than 30 days (same basis as ar_aging) ──────
  select count(*), coalesce(sum(net_payable - amount_paid), 0), max(current_date - coalesce(due_date, issue_date))
    into v_overdue_n, v_overdue, v_overdue_days
    from invoices
   where project_id = p.id and org_id = v_org and status = 'issued' and doc_type <> 'credit_note'
     and net_payable - amount_paid > 0 and current_date - coalesce(due_date, issue_date) > 30;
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

-- one row per project the user can see: counts by severity + the warnings in short form
create or replace function projects_health_summary()
returns table (project_id uuid, danger int, warning int, info int, items jsonb)
language sql stable security definer set search_path = public as $$
  select p.id,
         count(*) filter (where h.severity = 'danger')::int,
         count(*) filter (where h.severity = 'warning')::int,
         count(*) filter (where h.severity = 'info')::int,
         coalesce(jsonb_agg(jsonb_build_object('code', h.code, 'severity', h.severity, 'amount', h.amount,
                                               'difference', h.difference, 'days', h.days, 'message_ar', h.message_ar, 'message_en', h.message_en)
                            order by case h.severity when 'danger' then 0 when 'warning' then 1 else 2 end)
                    filter (where h.code is not null), '[]'::jsonb)
    from projects p
    left join lateral project_health(p.id) h on true
   where p.org_id = current_org_id() and has_perm('projects.view')
   group by p.id
$$;
