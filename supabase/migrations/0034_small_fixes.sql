-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0034 — Small fixes
--  1. "today" in Saudi time: local_today() = the calendar date in Riyadh.
--     The database runs in UTC, so current_date is still "yesterday" between
--     00:00 and 03:00 Riyadh time. New code uses local_today(); here it
--     replaces current_date where the result is shown to the user (overdue
--     days in project health, Ajeer days left, defaults of aging / leave
--     balance and of document dates). Functions are copied from their latest
--     definition with only the date expression changed.
--  2. Two-factor recovery codes (Supabase Auth has none): ten one-time codes
--     per user, stored only as bcrypt hashes; a code removes the user's
--     authenticator through /api/mfa-recover (service role) so they can sign
--     in and enrol again. Max 5 wrong codes per user per hour.
--  3. Project health also answers for accounting.view (as project_summary).
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. today in Riyadh ──────────────────────────────────────────────────
-- Saudi Arabia is UTC+3 all year (no daylight saving)
create or replace function local_today()
returns date language sql stable as $$
  select (now() at time zone 'Asia/Riyadh')::date
$$;
grant execute on function local_today() to anon, authenticated, service_role;

-- dates a document gets when the caller leaves them out (API, imports)
alter table journal_entries              alter column entry_date   set default local_today();
alter table bills                        alter column bill_date    set default local_today();
alter table payments                     alter column payment_date set default local_today();
alter table quotations                   alter column issue_date   set default local_today();
alter table quotations                   alter column valid_until  set default (local_today() + 30);
alter table retention_releases           alter column release_date set default local_today();
alter table progress_billings            alter column period_to    set default local_today();
alter table employee_project_allocations alter column valid_from   set default date_trunc('month', local_today())::date;

-- receivables / payables aging and leave balance: default "as of" date
create or replace function ar_aging(p_as_of date default local_today())
returns table (customer_id uuid, customer text, current_amt numeric, d30 numeric, d60 numeric, d90 numeric, over90 numeric, total numeric)
language sql stable security invoker set search_path = public as $$
  select c.id, c.name_ar,
         sum(case when p_as_of - coalesce(i.due_date, i.issue_date) <= 0 then bal else 0 end),
         sum(case when p_as_of - coalesce(i.due_date, i.issue_date) between 1 and 30 then bal else 0 end),
         sum(case when p_as_of - coalesce(i.due_date, i.issue_date) between 31 and 60 then bal else 0 end),
         sum(case when p_as_of - coalesce(i.due_date, i.issue_date) between 61 and 90 then bal else 0 end),
         sum(case when p_as_of - coalesce(i.due_date, i.issue_date) > 90 then bal else 0 end),
         sum(bal)
    from (select *, net_payable - amount_paid as bal from invoices
           where org_id = current_org_id() and status = 'issued' and doc_type <> 'credit_note'
             and issue_date <= p_as_of) i
    join customers c on c.id = i.customer_id
   where i.bal > 0
   group by c.id, c.name_ar
   order by 8 desc
$$;

create or replace function ap_aging(p_as_of date default local_today())
returns table (vendor_id uuid, vendor text, current_amt numeric, d30 numeric, d60 numeric, d90 numeric, over90 numeric, total numeric)
language sql stable security invoker set search_path = public as $$
  select v.id, v.name_ar,
         sum(case when p_as_of - coalesce(b.due_date, b.bill_date) <= 0 then bal else 0 end),
         sum(case when p_as_of - coalesce(b.due_date, b.bill_date) between 1 and 30 then bal else 0 end),
         sum(case when p_as_of - coalesce(b.due_date, b.bill_date) between 31 and 60 then bal else 0 end),
         sum(case when p_as_of - coalesce(b.due_date, b.bill_date) between 61 and 90 then bal else 0 end),
         sum(case when p_as_of - coalesce(b.due_date, b.bill_date) > 90 then bal else 0 end),
         sum(bal)
    from (select *, net_payable - amount_paid as bal from bills
           where org_id = current_org_id() and status = 'posted' and bill_date <= p_as_of) b
    join vendors v on v.id = b.vendor_id
   where b.bal > 0
   group by v.id, v.name_ar
   order by 8 desc
$$;

create or replace function leave_balance(p_employee uuid, p_as_of date default local_today())
returns jsonb language sql stable security invoker set search_path = public as $$
  with e as (select * from employees where id = p_employee and org_id = current_org_id()),
  acc as (
    select e.id,
           round(least((p_as_of - e.hire_date + 1), 5 * 365) / 365.0 * e.annual_leave_days
                 + greatest((p_as_of - e.hire_date + 1) - 5 * 365, 0) / 365.0 * greatest(e.annual_leave_days, 30), 1) as accrued
      from e)
  select jsonb_build_object(
    'accrued', acc.accrued,
    'taken', coalesce((select sum(days) from leave_requests l where l.employee_id = acc.id
                        and l.leave_type = 'annual' and l.status = 'approved' and l.start_date <= p_as_of), 0),
    'balance', acc.accrued - coalesce((select sum(days) from leave_requests l where l.employee_id = acc.id
                        and l.leave_type = 'annual' and l.status = 'approved' and l.start_date <= p_as_of), 0))
  from acc
$$;

-- Ajeer contracts ending soon: days left from today in Riyadh
create or replace function ajeer_expiring(p_days int default 30)
returns table (id uuid, worker_name text, iqama_no text, provider_name text, project text, end_date date, days_left int)
language sql stable security definer set search_path = public as $$
  -- definer: HR sees the project's name without opening the projects module
  select w.id, w.worker_name, w.iqama_no, w.provider_name, p.name_ar, w.end_date, (w.end_date - local_today())::int
    from temp_workers w left join projects p on p.id = w.project_id
   where w.org_id = current_org_id() and has_perm('hr.view') and w.start_date <= local_today() + p_days
     and w.end_date between local_today() - 7 and local_today() + p_days
   order by w.end_date, w.worker_name
$$;

-- ── 3. project health (+ 1: overdue days from today in Riyadh) ──────────
-- same as 0029; accounting.view also sees the warnings (as project_summary)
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
  if v_org is null or not (has_perm('projects.view') or has_perm('accounting.view')) then return; end if;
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
   where p.org_id = current_org_id() and (has_perm('projects.view') or has_perm('accounting.view'))
   group by p.id
$$;

-- same as 0025 + accounting.view: the retention figures feed the health check
-- (retention_held), and the ledger already shows the retention account to accountants
create or replace function project_retention(p_project uuid)
returns table (held numeric, claimed numeric, received numeric, available numeric, outstanding numeric)
language sql stable security definer set search_path = public as $$
  with h as (
    select coalesce(sum(case when doc_type = 'credit_note' then -retention_amount else retention_amount end), 0) as v
      from invoices where project_id = p_project and org_id = current_org_id() and status = 'issued'),
  c as (select coalesce(sum(amount), 0) as v from retention_releases where project_id = p_project and org_id = current_org_id()),
  r as (
    select coalesce(sum(l.credit), 0) as v
      from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
     where e.org_id = current_org_id() and e.status in ('posted','reversed') and a.system_key = 'retention_receivable'
       and l.project_id = p_project and e.source_type = 'payment')
  select h.v, c.v, r.v, h.v - c.v, h.v - r.v from h, c, r
   where has_perm('projects.view') or has_perm('sales.view') or has_perm('finance.view') or has_perm('accounting.view')
$$;

-- ── 2. two-factor recovery codes ────────────────────────────────────────
-- one row per code; only a bcrypt hash of the code is kept. Clients have no
-- access to the table at all: the signed-in user reads the number of unused
-- codes through my_mfa_recovery_status(), codes are created by
-- regenerate_mfa_recovery_codes() and checked by the service role
-- (/api/mfa-recover) through mfa_recovery_consume().
create table mfa_recovery_codes (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  code_hash  text not null,
  used_at    timestamptz,
  created_at timestamptz not null default now()
);
create index on mfa_recovery_codes (user_id) where used_at is null;
alter table mfa_recovery_codes enable row level security;          -- no policies: clients get nothing
revoke all on mfa_recovery_codes from public, anon, authenticated;
grant all on mfa_recovery_codes to service_role;

-- every recovery attempt, for the rate limit (5 wrong codes per user per hour)
create table mfa_recovery_attempts (
  id      bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  at      timestamptz not null default now(),
  ok      boolean not null
);
create index on mfa_recovery_attempts (user_id, at desc);
alter table mfa_recovery_attempts enable row level security;
revoke all on mfa_recovery_attempts from public, anon, authenticated;
grant all on mfa_recovery_attempts to service_role;

-- codes are 8 characters of base32 without look-alikes (no 0 O 1 I), shown
-- as XXXX-XXXX; input is forgiving: case, spaces, dashes, Arabic-Indic digits
-- (same rules as src/lib/recoveryCodes.js)
create or replace function mfa_recovery_normalise(p text)
returns text language sql immutable as $$
  select upper(regexp_replace(translate(coalesce(p, ''), '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789'), '[\s\-_]', '', 'g'))
$$;

-- an audit entry in every company the user belongs to (audit_log is per company)
create or replace function _audit_user(p_user uuid, p_action text, p_details jsonb default null)
returns void language sql security definer set search_path = public as $$
  insert into audit_log (org_id, actor_id, actor_name, action, entity, entity_id, details)
  select m.org_id, p_user, m.full_name, p_action, 'user', p_user::text, p_details
    from org_members m where m.user_id = p_user and m.active
$$;

-- a new set of ten codes for the signed-in user; the old set stops working.
-- Needs a session that passed the second factor (aal2): a stolen password
-- alone cannot mint codes. Returns the codes in clear — the only time they exist.
create or replace function regenerate_mfa_recovery_codes()
returns setof text language plpgsql volatile security definer set search_path = public as $$
declare
  v_user uuid := auth.uid();
  v_alpha constant text := '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';    -- 32 symbols: 5 bits each, no bias
  v_code text; b bytea;
begin
  if v_user is null then raise exception 'authentication required' using errcode = '42501'; end if;
  if not auth_aal_ok() then
    raise exception 'sign in with two-step verification first (aal2 session required)' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mfa_recovery:' || v_user::text, 0));
  delete from mfa_recovery_codes where user_id = v_user;
  for i in 1..10 loop
    b := extensions.gen_random_bytes(8);
    v_code := '';
    for j in 0..7 loop
      v_code := v_code || substr(v_alpha, (get_byte(b, j) & 31) + 1, 1);
    end loop;
    insert into mfa_recovery_codes (user_id, code_hash) values (v_user, extensions.crypt(v_code, extensions.gen_salt('bf', 10)));
    return next substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4);
  end loop;
  perform _audit_user(v_user, 'security.mfa_recovery_codes', jsonb_build_object('count', 10));
end $$;

-- how many unused codes the signed-in user has (never the codes or hashes)
create or replace function my_mfa_recovery_status()
returns table (remaining int, generated_at timestamptz)
language sql stable security definer set search_path = public as $$
  select (count(*) filter (where used_at is null))::int, max(created_at)
    from mfa_recovery_codes where user_id = auth.uid()
$$;

-- check a code for a user and use it up (service role: /api/mfa-recover).
-- status: ok (code_id = the code, now used) · invalid · rate_limited
create or replace function mfa_recovery_consume(p_user uuid, p_code text)
returns table (status text, code_id bigint)
language plpgsql volatile security definer set search_path = public as $$
#variable_conflict use_column
declare v_code text := mfa_recovery_normalise(p_code); v_fails int; r record;
begin
  if p_user is null then raise exception 'user required'; end if;
  -- one check at a time per user: the count and the use below cannot race
  perform pg_advisory_xact_lock(hashtextextended('mfa_recovery:' || p_user::text, 0));
  delete from mfa_recovery_attempts a where a.user_id = p_user and a.at < now() - interval '1 day';
  select count(*) into v_fails from mfa_recovery_attempts a
   where a.user_id = p_user and not a.ok and a.at > now() - interval '1 hour';
  if v_fails >= 5 then
    return query select 'rate_limited'::text, null::bigint;
    return;
  end if;
  if v_code ~ '^[2-9A-HJ-NP-Z]{8}$' then
    for r in select c.id, c.code_hash from mfa_recovery_codes c where c.user_id = p_user and c.used_at is null loop
      if extensions.crypt(v_code, r.code_hash) = r.code_hash then
        update mfa_recovery_codes c set used_at = now() where c.id = r.id and c.used_at is null;
        if found then
          insert into mfa_recovery_attempts (user_id, ok) values (p_user, true);
          return query select 'ok'::text, r.id;
          return;
        end if;
      end if;
    end loop;
  end if;
  insert into mfa_recovery_attempts (user_id, ok) values (p_user, false);
  return query select 'invalid'::text, null::bigint;
end $$;

-- after /api/mfa-recover removed (p_ok) or failed to remove the authenticator:
-- audit it, or give the code back so the user can try again
create or replace function mfa_recovery_finish(p_user uuid, p_code_id bigint, p_ok boolean, p_factors_removed int default 0)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_ok then
    perform _audit_user(p_user, 'security.mfa_recovered', jsonb_build_object(
      'factors_removed', coalesce(p_factors_removed, 0),
      'codes_left', (select count(*) from mfa_recovery_codes where user_id = p_user and used_at is null)));
  else
    update mfa_recovery_codes set used_at = null where id = p_code_id and user_id = p_user;
  end if;
end $$;

revoke execute on function _audit_user(uuid, text, jsonb)                      from public, anon, authenticated;
revoke execute on function regenerate_mfa_recovery_codes()                     from public, anon;
revoke execute on function my_mfa_recovery_status()                            from public, anon;
grant  execute on function regenerate_mfa_recovery_codes()                     to authenticated;
grant  execute on function my_mfa_recovery_status()                            to authenticated;
revoke execute on function mfa_recovery_consume(uuid, text)                    from public, anon, authenticated;
revoke execute on function mfa_recovery_finish(uuid, bigint, boolean, int)     from public, anon, authenticated;
grant  execute on function mfa_recovery_consume(uuid, text)                    to service_role;
grant  execute on function mfa_recovery_finish(uuid, bigint, boolean, int)     to service_role;
