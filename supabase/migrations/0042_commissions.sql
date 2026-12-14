-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0042 — Referral commissions (عمولات الوسطاء)
-- ════════════════════════════════════════════════════════════════════════
-- Contracting work is often won through an introducer / broker / partner
-- company that earns a commission. This module replaces the spreadsheet:
--   • the agent is a vendor flagged «وسيط» (vendors.is_broker); an agreement
--     may split the commission with a second party (its share in % of the
--     commission, e.g. 5 % split 50/50 = 2.5 % + 2.5 %)
--   • basis × trigger (the basis follows the trigger):
--       on_award        contract value, once, when the project is created /
--                       awarded (quotation → project, import, manual)
--       on_advance      contract value, once, when the customer's advance
--                       payment for the project is received
--       milestones      contract value split in milestones {label, pct, on}
--                       with on = award | advance | completion | manual
--       per_invoice     each issued invoice / debit note of the project
--                       (net of VAT); credit notes reverse proportionally
--       per_collection  each receipt against a project invoice (its VAT-free
--                       share: amount × taxable ÷ total)
--   • scope: listed projects, or else every project of the agreement's
--     customer; validity valid_from … valid_to (null = open), cut short by a
--     termination — a document accrues only when its own date is inside it
--   • accrual is automatic: an AFTER INSERT trigger on the outbox reacts to
--     invoice.issued / payment.received (no posting function is redefined),
--     a trigger on projects handles award and completion, and activating an
--     agreement catches up on documents already inside its window. Every
--     accrual is idempotent: one entry per (agreement, party, source,
--     milestone) — replays and back-fills never double count
--   • ledger per entry: Dr commission_expense / Cr commission_payable with
--     the project and branch dimension (the payable line names the agent);
--     a credit note or a cancellation posts the mirror image
--   • accrued → approved (commissions.approve) → paid. Paying goes through a
--     normal document linked to the entries: a payment voucher against the
--     commissions payable account, or a vendor bill whose line clears that
--     account (brokers who charge VAT). Posting the voucher / bill marks the
--     entries paid; its amount must equal the linked entries
--   • attention_items(): agreements expiring within 30 days and approved
--     commissions not yet paid
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. permissions ──────────────────────────────────────────────────────
insert into permissions (key, module, name_ar, name_en) values
  ('commissions.view',    'commissions', 'عرض عمولات الوسطاء',              'View referral commissions'),
  ('commissions.manage',  'commissions', 'إدارة اتفاقيات العمولات وصرفها',  'Manage commission agreements & payouts'),
  ('commissions.approve', 'commissions', 'اعتماد العمولات للصرف',           'Approve commissions for payment')
on conflict do nothing;

-- 0028 default_role_permissions + finance_manager → commissions.% (admin has '%', viewers '%.view')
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
    ('sales', 'sales.view'), ('sales', 'sales.manage'), ('sales', 'sales.issue'),
    ('project_manager', 'projects.%'),
    ('hr', 'hr.%'), ('hr', 'payroll.view'), ('hr', 'payroll.manage'),
    ('viewer', '%.view')
$$;
-- existing companies: the same grants on their existing roles
insert into role_permissions (org_id, role_key, perm_key)
select r.org_id, r.key, p.perm from roles r
  join (values ('admin', 'commissions.view'), ('admin', 'commissions.manage'), ('admin', 'commissions.approve'),
               ('finance_manager', 'commissions.view'), ('finance_manager', 'commissions.manage'), ('finance_manager', 'commissions.approve'),
               ('viewer', 'commissions.view')) p(role_key, perm)
    on p.role_key = r.key
on conflict do nothing;

-- ── 2. accounts: commissions expense / commissions payable ──────────────
-- like add_qawaem_accounts (0020): skipped when the key exists; a code already
-- taken by the company's own account moves to the next free number
create or replace function add_commission_accounts(p_org uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r record; v_parent uuid; v_code int;
begin
  if not exists (select 1 from accounts where org_id = p_org) then return; end if;   -- no chart yet
  for r in select * from (values
    -- code,  parent, name_ar,                   name_en,                         type,        system_key
    (2110,   '21',   'عمولات وسطاء مستحقة',      'Referral commissions payable',  'liability', 'commission_payable'),
    (6111,   '6',    'عمولات الوسطاء',           'Referral commissions',          'expense',   'commission_expense')
  ) as t(code, parent, name_ar, name_en, type, system_key)
  loop
    if exists (select 1 from accounts where org_id = p_org and system_key = r.system_key) then continue; end if;
    select id into v_parent from accounts where org_id = p_org and code = r.parent and is_group;
    v_code := r.code;
    while exists (select 1 from accounts where org_id = p_org and code = v_code::text) loop v_code := v_code + 1; end loop;
    insert into accounts (org_id, code, parent_id, name_ar, name_en, type, system_key)
    values (p_org, v_code::text, v_parent, r.name_ar, r.name_en, r.type, r.system_key);
  end loop;
end $$;
revoke execute on function add_commission_accounts(uuid) from public, anon, authenticated;
select add_commission_accounts(id) from organizations;

-- 0020 seed_org_defaults — new companies also get the commission accounts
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

-- ── 3. agents, agreements, entries ──────────────────────────────────────
alter table vendors add column is_broker boolean not null default false;   -- «وسيط»

create table commission_agreements (
  id                 uuid primary key default gen_random_uuid(),
  org_id             uuid not null references organizations(id) on delete cascade,
  number             text,                                   -- COM-00001
  title              text not null,
  agent_id           uuid not null references vendors(id),
  second_party_id    uuid references vendors(id),            -- optional split
  second_party_share numeric(5,2) not null default 0,        -- % of the commission that goes to the second party
  basis              text not null check (basis in ('contract_value','invoiced','collected')),
  trigger_type       text not null check (trigger_type in ('on_award','on_advance','per_invoice','per_collection','milestones')),
  rate               numeric(7,4) not null check (rate > 0 and rate <= 100),   -- % of the basis (both parties together)
  milestones         jsonb not null default '[]'::jsonb,     -- [{label, pct, on: award|advance|completion|manual}]
  customer_id        uuid references customers(id),          -- scope: every project of this customer…
  valid_from         date not null,
  valid_to           date,                                   -- null = open-ended
  payment_days       int not null default 0 check (payment_days between 0 and 365),
  status             text not null default 'draft' check (status in ('draft','active','expired','terminated')),
  terminated_on      date,
  contract_ref       text,                                   -- the signed agreement's reference / file no.
  notes              text,
  activated_at       timestamptz,
  created_by         uuid default auth.uid(),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  unique (org_id, number),
  constraint commission_split_party check (
    (second_party_id is null and second_party_share = 0)
    or (second_party_id is not null and second_party_id <> agent_id and second_party_share > 0 and second_party_share < 100)),
  constraint commission_validity check (valid_to is null or valid_to >= valid_from),
  constraint commission_basis_trigger check (basis = case trigger_type when 'per_invoice' then 'invoiced'
                                                                       when 'per_collection' then 'collected'
                                                                       else 'contract_value' end),
  constraint commission_milestones check (jsonb_typeof(milestones) = 'array'
    and (trigger_type = 'milestones') = (jsonb_array_length(milestones) > 0)),
  constraint commission_terminated check ((status = 'terminated') = (terminated_on is not null))
);
create index on commission_agreements(org_id, status);

-- …or only these projects
create table commission_agreement_projects (
  org_id       uuid not null references organizations(id) on delete cascade,
  agreement_id uuid not null references commission_agreements(id) on delete cascade,
  project_id   uuid not null references projects(id) on delete cascade,
  primary key (agreement_id, project_id)
);
create index on commission_agreement_projects(project_id);

create table commission_entries (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references organizations(id) on delete cascade,
  agreement_id     uuid not null references commission_agreements(id),
  party_role       text not null check (party_role in ('agent','second')),
  payee_id         uuid not null references vendors(id),
  project_id       uuid references projects(id),
  branch_id        uuid,
  -- what earned it: award / advance / milestone → the project; invoice / debit / credit note → the invoice;
  -- collection → the receipt voucher
  source_type      text not null check (source_type in ('award','advance','milestone','invoice','debit_note','credit_note','collection')),
  source_id        uuid not null,
  milestone_no     int not null default 0,
  label            text,
  entry_date       date not null,
  base_amount      numeric(18,2) not null,
  rate             numeric(9,4) not null,                    -- this party's effective % of the base
  amount           numeric(18,2) not null check (amount <> 0),   -- negative: a credit-note reversal
  due_date         date,
  status           text not null default 'accrued' check (status in ('accrued','approved','paid','cancelled')),
  reverses_id      uuid references commission_entries(id),
  journal_entry_id uuid references journal_entries(id),
  cancel_journal_id uuid references journal_entries(id),
  approved_by      uuid,
  approved_name    text,
  approved_at      timestamptz,
  payment_id       uuid references payments(id) on delete set null,   -- payout voucher (draft until posted)
  bill_id          uuid references bills(id) on delete set null,      -- or the agent's bill
  paid_at          timestamptz,
  cancelled_at     timestamptz,
  cancel_reason    text,
  created_at       timestamptz not null default now(),
  unique (agreement_id, party_role, source_type, source_id, milestone_no),
  foreign key (org_id, branch_id) references branches(org_id, id)
);
create index on commission_entries(org_id, status);
create index on commission_entries(project_id);
create index on commission_entries(payee_id);
create index on commission_entries(payment_id) where payment_id is not null;
create index on commission_entries(bill_id) where bill_id is not null;

select apply_org_policies('commission_agreements',         'commissions.view', 'commissions.manage');
select apply_org_policies('commission_agreement_projects', 'commissions.view', 'commissions.manage');
select apply_org_policies('commission_entries',            'commissions.view', 'commissions.manage');
-- every write goes through the functions below
revoke insert, update, delete on commission_agreements, commission_agreement_projects, commission_entries from authenticated;
create trigger commission_agreements_upd before update on commission_agreements for each row execute function set_updated_at();

-- ── 4. helpers ──────────────────────────────────────────────────────────
-- the commission of a base and its split: total, second party, agent (agent takes the rounding)
create or replace function commission_split(p_base numeric, p_rate numeric, p_share numeric default 0,
                                            out total numeric, out second numeric, out agent numeric)
language sql immutable as $$
  select x.tot, x.sec, x.tot - x.sec
    from (select round(p_base * p_rate / 100, 2) as tot,
                 round(round(p_base * p_rate / 100, 2) * coalesce(p_share, 0) / 100, 2) as sec) x
$$;

-- active / expired (past valid_to) / terminated / draft — as shown and reported
create or replace function commission_agreement_state(a commission_agreements)
returns text language sql stable as $$
  select case when a.status = 'active' and a.valid_to is not null and a.valid_to < public.local_today() then 'expired' else a.status end
$$;

-- is the project covered by the agreement?
create or replace function _commission_in_scope(a commission_agreements, p_project uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select case when exists (select 1 from commission_agreement_projects where agreement_id = a.id)
              then exists (select 1 from commission_agreement_projects where agreement_id = a.id and project_id = p_project)
              else a.customer_id is not null
                   and exists (select 1 from projects where id = p_project and org_id = a.org_id and customer_id = a.customer_id) end
$$;

-- does the agreement apply to a document of this date?
create or replace function _commission_in_window(a commission_agreements, p_date date)
returns boolean language sql stable as $$
  select a.status <> 'draft' and p_date is not null and p_date >= a.valid_from
     and (a.valid_to is null or p_date <= a.valid_to)
     and (a.terminated_on is null or p_date <= a.terminated_on)
$$;

-- the ledger date: the document's date, or today when its period is already closed
create or replace function _commission_gl_date(p_org uuid, p_date date)
returns date language sql stable security definer set search_path = public as $$
  select case when exists (select 1 from fiscal_periods where org_id = p_org and status = 'closed' and p_date between start_date and end_date)
              then local_today() else p_date end
$$;

-- one entry + its journal (Dr commission expense / Cr commissions payable; mirrored when negative).
-- Idempotent: returns 0 when the entry already exists.
create or replace function _commission_insert_entry(a commission_agreements, p_role text, p_payee uuid, p_project uuid, p_branch uuid,
                                                    p_stype text, p_sid uuid, p_ms int, p_label text, p_date date,
                                                    p_base numeric, p_rate numeric, p_amount numeric, p_reverses uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare e commission_entries%rowtype; v_je uuid; v_dr text; v_cr text; v_memo text;
begin
  if coalesce(p_amount, 0) = 0 then return 0; end if;
  insert into commission_entries (org_id, agreement_id, party_role, payee_id, project_id, branch_id, source_type, source_id,
                                  milestone_no, label, entry_date, base_amount, rate, amount, due_date, reverses_id)
  values (a.org_id, a.id, p_role, p_payee, p_project, p_branch, p_stype, p_sid, coalesce(p_ms, 0), p_label, p_date,
          p_base, p_rate, p_amount, p_date + a.payment_days, p_reverses)
  on conflict (agreement_id, party_role, source_type, source_id, milestone_no) do nothing
  returning * into e;
  if not found then return 0; end if;

  v_dr := case when e.amount > 0 then 'debit' else 'credit' end;
  v_cr := case when e.amount > 0 then 'credit' else 'debit' end;
  v_memo := case when e.amount > 0 then 'عمولة وسيط ' else 'عكس عمولة وسيط ' end || a.number || coalesce(' — ' || e.label, '');
  v_je := gl_post(a.org_id, _commission_gl_date(a.org_id, e.entry_date), v_memo, 'commission', e.id, jsonb_build_array(
    jsonb_build_object('account_key', 'commission_expense', v_dr, abs(e.amount), 'description', v_memo,
                       'project_id', e.project_id, 'branch_id', e.branch_id),
    jsonb_build_object('account_key', 'commission_payable', v_cr, abs(e.amount), 'description', v_memo,
                       'project_id', e.project_id, 'branch_id', e.branch_id, 'party_type', 'vendor', 'party_id', e.payee_id)));
  update commission_entries set journal_entry_id = v_je where id = e.id;
  perform emit_event(a.org_id, 'commission.accrued', 'commission_entry', e.id,
                     jsonb_build_object('agreement', a.number, 'payee_id', e.payee_id, 'amount', e.amount, 'source_type', e.source_type));
  return 1;
end $$;

-- accrue the commission on a base: one entry for the agent, one for the second party (if any)
create or replace function _commission_accrue(a commission_agreements, p_project uuid, p_branch uuid, p_stype text, p_sid uuid,
                                              p_ms int, p_label text, p_date date, p_base numeric)
returns int language plpgsql security definer set search_path = public as $$
declare s record; v_branch uuid; n int := 0;
begin
  if coalesce(p_base, 0) = 0 then return 0; end if;
  v_branch := coalesce(p_branch, (select branch_id from projects where id = p_project), default_branch_id(a.org_id));
  select * into s from commission_split(p_base, a.rate, a.second_party_share);
  n := n + _commission_insert_entry(a, 'agent', a.agent_id, p_project, v_branch, p_stype, p_sid, p_ms, p_label, p_date, p_base,
                                    round(a.rate * (100 - a.second_party_share) / 100, 4), s.agent);
  if a.second_party_id is not null then
    n := n + _commission_insert_entry(a, 'second', a.second_party_id, p_project, v_branch, p_stype, p_sid, p_ms, p_label, p_date, p_base,
                                      round(a.rate * a.second_party_share / 100, 4), s.second);
  end if;
  return n;
end $$;

-- ── 5. the accrual rules, per agreement and document ────────────────────
-- award, advance and completion of a project (contract-value agreements)
create or replace function _commission_project_for(a commission_agreements, p_project uuid, p_advance_payment uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare p projects%rowtype; pay payments%rowtype; m jsonb; i int := 0; n int := 0; v_award date; v_on text;
begin
  select * into p from projects where id = p_project and org_id = a.org_id;
  if not found or p.contract_value <= 0 or a.trigger_type not in ('on_award','on_advance','milestones') then return 0; end if;
  if not _commission_in_scope(a, p.id) then return 0; end if;
  v_award := coalesce(p.start_date, p.created_at::date);
  -- the first advance received for the project (a given voucher, or the earliest posted one)
  if p_advance_payment is not null then
    select * into pay from payments where id = p_advance_payment;
  else
    select * into pay from payments where org_id = a.org_id and project_id = p.id and status = 'posted' and direction = 'receipt'
       and purpose = 'customer_advance' and _commission_in_window(a, payment_date) order by payment_date, created_at limit 1;
  end if;

  if a.trigger_type = 'on_award' and _commission_in_window(a, v_award) then
    n := n + _commission_accrue(a, p.id, null, 'award', p.id, 0, coalesce(p.code, p.name_ar), v_award, p.contract_value);
  elsif a.trigger_type = 'on_advance' and pay.id is not null and _commission_in_window(a, pay.payment_date) then
    n := n + _commission_accrue(a, p.id, pay.branch_id, 'advance', p.id, 0, pay.number, pay.payment_date, p.contract_value);
  elsif a.trigger_type = 'milestones' then
    for m in select * from jsonb_array_elements(a.milestones) loop
      i := i + 1; v_on := m ->> 'on';
      if v_on = 'award' and _commission_in_window(a, v_award) then
        n := n + _commission_accrue(a, p.id, null, 'milestone', p.id, i, m ->> 'label', v_award,
                                    round(p.contract_value * (m ->> 'pct')::numeric / 100, 2));
      elsif v_on = 'advance' and pay.id is not null and _commission_in_window(a, pay.payment_date) then
        n := n + _commission_accrue(a, p.id, pay.branch_id, 'milestone', p.id, i, m ->> 'label', pay.payment_date,
                                    round(p.contract_value * (m ->> 'pct')::numeric / 100, 2));
      elsif v_on = 'completion' and p.status in ('completed','closed') and _commission_in_window(a, coalesce(least(p.end_date, local_today()), local_today())) then
        n := n + _commission_accrue(a, p.id, null, 'milestone', p.id, i, m ->> 'label', coalesce(least(p.end_date, local_today()), local_today()),
                                    round(p.contract_value * (m ->> 'pct')::numeric / 100, 2));
      end if;
    end loop;
  end if;
  return n;
end $$;

-- an issued invoice / debit note of a project (per_invoice agreements)
create or replace function _commission_invoice_for(a commission_agreements, p_invoice uuid)
returns int language plpgsql security definer set search_path = public as $$
declare inv invoices%rowtype;
begin
  if a.trigger_type <> 'per_invoice' then return 0; end if;
  select * into inv from invoices where id = p_invoice and org_id = a.org_id;
  if not found or inv.status <> 'issued' or inv.doc_type not in ('invoice','debit_note') or inv.project_id is null then return 0; end if;
  if not (_commission_in_scope(a, inv.project_id) and _commission_in_window(a, inv.issue_date)) then return 0; end if;
  return _commission_accrue(a, inv.project_id, inv.branch_id, inv.doc_type, inv.id, 0, inv.number, inv.issue_date, inv.subtotal);
end $$;

-- a receipt against a project invoice (per_collection agreements): its VAT-free share
create or replace function _commission_collection_for(a commission_agreements, p_payment uuid)
returns int language plpgsql security definer set search_path = public as $$
declare p payments%rowtype; inv invoices%rowtype; v_project uuid;
begin
  if a.trigger_type <> 'per_collection' then return 0; end if;
  select * into p from payments where id = p_payment and org_id = a.org_id;
  if not found or p.status <> 'posted' or p.direction <> 'receipt' or p.purpose <> 'invoice' then return 0; end if;
  select * into inv from invoices where id = p.invoice_id;
  v_project := coalesce(p.project_id, inv.project_id);
  if v_project is null or inv.total <= 0 then return 0; end if;
  if not (_commission_in_scope(a, v_project) and _commission_in_window(a, p.payment_date)) then return 0; end if;
  return _commission_accrue(a, v_project, p.branch_id, 'collection', p.id, 0, p.number || ' / ' || inv.number, p.payment_date,
                            round(p.amount * inv.taxable_amount / inv.total, 2));
end $$;

-- a credit note reverses the commissions of its invoice in proportion (the last one takes the remainder).
-- It follows the original entries — whatever the agreement's validity is today.
create or replace function _commission_credit_note(p_note uuid)
returns int language plpgsql security definer set search_path = public as $$
declare cn invoices%rowtype; ref invoices%rowtype; e commission_entries%rowtype; a commission_agreements%rowtype;
        v_left numeric; v_rev numeric; v_credited numeric; n int := 0;
begin
  select * into cn from invoices where id = p_note;
  if not found or cn.status <> 'issued' or cn.doc_type <> 'credit_note' then return 0; end if;
  select * into ref from invoices where id = cn.ref_invoice_id;
  if not found or ref.subtotal <= 0 then return 0; end if;
  -- everything credited on the invoice so far, this note included
  select coalesce(sum(subtotal), 0) into v_credited from invoices
   where ref_invoice_id = ref.id and doc_type = 'credit_note' and status = 'issued' and issued_at <= cn.issued_at;
  for e in select * from commission_entries where source_type = 'invoice' and source_id = ref.id and status <> 'cancelled' and amount > 0
            order by agreement_id, party_role loop
    select * into a from commission_agreements where id = e.agreement_id;
    select e.amount + coalesce(sum(r.amount), 0) into v_left from commission_entries r where r.reverses_id = e.id and r.status <> 'cancelled';
    v_rev := case when v_credited >= ref.subtotal then v_left else least(round(e.amount * cn.subtotal / ref.subtotal, 2), v_left) end;
    if v_rev > 0 then
      n := n + _commission_insert_entry(a, e.party_role, e.payee_id, e.project_id, coalesce(cn.branch_id, e.branch_id), 'credit_note', cn.id, 0,
                                        cn.number, cn.issue_date, -cn.subtotal, e.rate, -v_rev, e.id);
    end if;
  end loop;
  return n;
end $$;

-- ── 6. hooks: the outbox (documents) and projects ───────────────────────
-- settle the entries linked to a payout voucher / agent bill being posted (amount must match)
create or replace function _commission_settle(p_kind text, p_doc uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_sum numeric; v_n int; v_bad int; v_payees int; v_payee uuid; v_acc uuid; v_doc numeric; p payments%rowtype; b bills%rowtype;
begin
  select coalesce(sum(amount), 0), count(*), count(*) filter (where status <> 'approved'), count(distinct payee_id), min(payee_id::text)::uuid
    into v_sum, v_n, v_bad, v_payees, v_payee
    from commission_entries where case when p_kind = 'payment' then payment_id else bill_id end = p_doc;
  if v_n = 0 then return; end if;
  if v_bad > 0 then raise exception 'the document is linked to commissions that are not approved'; end if;
  if p_kind = 'payment' then
    select * into p from payments where id = p_doc;
    v_acc := (select id from accounts where org_id = p.org_id and system_key = 'commission_payable');
    if p.direction <> 'payment' or p.purpose <> 'other' or p.counter_account_id is distinct from v_acc then
      raise exception 'a commission payout must be a payment voucher against the commissions payable account';
    end if;
    if p.vendor_id is distinct from v_payee or v_payees <> 1 then raise exception 'the payout voucher must name the commission agent'; end if;
    if p.amount <> v_sum then raise exception 'voucher amount (%) differs from the linked commissions (%)', p.amount, v_sum; end if;
  else
    select * into b from bills where id = p_doc;
    v_acc := (select id from accounts where org_id = b.org_id and system_key = 'commission_payable');
    select coalesce(sum(line_net), 0) into v_doc from bill_lines where bill_id = p_doc and account_id = v_acc;
    if b.vendor_id is distinct from v_payee or v_payees <> 1 then raise exception 'the bill must be from the commission agent'; end if;
    if v_doc <> v_sum then raise exception 'bill commission lines (%) differ from the linked commissions (%)', v_doc, v_sum; end if;
  end if;
  update commission_entries set status = 'paid', paid_at = now()
   where case when p_kind = 'payment' then payment_id else bill_id end = p_doc;
end $$;

create or replace function commission_outbox_hook()
returns trigger language plpgsql security definer set search_path = public as $$
declare a commission_agreements%rowtype; inv invoices%rowtype; p payments%rowtype;
begin
  if new.event_type = 'invoice.issued' then
    select * into inv from invoices where id = new.entity_id;
    if inv.doc_type = 'credit_note' then
      perform _commission_credit_note(inv.id);
    elsif inv.project_id is not null then
      for a in select * from commission_agreements where org_id = new.org_id and status <> 'draft' and trigger_type = 'per_invoice' loop
        perform _commission_invoice_for(a, inv.id);
      end loop;
    end if;
  elsif new.event_type = 'payment.received' then
    select * into p from payments where id = new.entity_id;
    if p.purpose = 'invoice' then
      for a in select * from commission_agreements where org_id = new.org_id and status <> 'draft' and trigger_type = 'per_collection' loop
        perform _commission_collection_for(a, p.id);
      end loop;
    elsif p.purpose = 'customer_advance' and p.project_id is not null then
      for a in select * from commission_agreements where org_id = new.org_id and status <> 'draft'
                  and (trigger_type = 'on_advance' or (trigger_type = 'milestones' and milestones @> '[{"on":"advance"}]')) loop
        perform _commission_project_for(a, p.project_id, p.id);
      end loop;
    end if;
  elsif new.event_type = 'payment.made' then
    perform _commission_settle('payment', new.entity_id);
  elsif new.event_type = 'bill.posted' then
    perform _commission_settle('bill', new.entity_id);
  end if;
  return null;
end $$;
create trigger outbox_commissions after insert on outbox for each row
  when (new.event_type in ('invoice.issued', 'payment.received', 'payment.made', 'bill.posted'))
  execute function commission_outbox_hook();

-- award (a new project, or its contract value / customer set later) and completion
create or replace function commission_project_hook()
returns trigger language plpgsql security definer set search_path = public as $$
declare a commission_agreements%rowtype;
begin
  for a in select * from commission_agreements where org_id = new.org_id and status <> 'draft'
              and (trigger_type = 'on_award' or (trigger_type = 'milestones'
                   and (milestones @> '[{"on":"award"}]' or (milestones @> '[{"on":"completion"}]' and new.status in ('completed','closed'))))) loop
    perform _commission_project_for(a, new.id);
  end loop;
  return null;
end $$;
create trigger projects_commissions after insert or update of contract_value, customer_id, status, start_date on projects
  for each row execute function commission_project_hook();

-- an agreement becoming active catches up on the documents already inside its window
create or replace function _commission_backfill(a commission_agreements)
returns int language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select id from projects where org_id = a.org_id and _commission_in_scope(a, id) order by created_at loop
    if a.trigger_type in ('on_award','on_advance','milestones') then
      n := n + _commission_project_for(a, r.id);
    end if;
  end loop;
  if a.trigger_type = 'per_invoice' then
    for r in select i.id, i.doc_type from invoices i where i.org_id = a.org_id and i.status = 'issued' and i.project_id is not null
                and i.doc_type in ('invoice','debit_note') and _commission_in_scope(a, i.project_id) order by i.issued_at loop
      n := n + _commission_invoice_for(a, r.id);
    end loop;
    for r in select c.id from invoices c join invoices i on i.id = c.ref_invoice_id
              where c.org_id = a.org_id and c.status = 'issued' and c.doc_type = 'credit_note'
                and exists (select 1 from commission_entries e where e.agreement_id = a.id and e.source_type = 'invoice' and e.source_id = i.id)
              order by c.issued_at loop
      n := n + _commission_credit_note(r.id);
    end loop;
  elsif a.trigger_type = 'per_collection' then
    for r in select p.id from payments p join invoices i on i.id = p.invoice_id
              where p.org_id = a.org_id and p.status = 'posted' and p.direction = 'receipt' and p.purpose = 'invoice'
                and _commission_in_scope(a, coalesce(p.project_id, i.project_id)) order by p.payment_date, p.created_at loop
      n := n + _commission_collection_for(a, r.id);
    end loop;
  end if;
  return n;
end $$;

-- 0037 journal_entry_branch — a commission journal takes its entry's branch
create or replace function journal_entry_branch()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.branch_id is null then
    new.branch_id := case new.source_type
      when 'invoice'    then (select branch_id from invoices where id = new.source_id and org_id = new.org_id)
      when 'bill'       then (select branch_id from bills where id = new.source_id and org_id = new.org_id)
      when 'payment'    then (select branch_id from payments where id = new.source_id and org_id = new.org_id)
      when 'reversal'   then (select branch_id from journal_entries where id = new.source_id and org_id = new.org_id)
      when 'commission' then (select branch_id from commission_entries where id = new.source_id and org_id = new.org_id)
    end;
  end if;
  if new.branch_id is null then
    new.branch_id := case when new.source_type in ('manual', 'opening') then _resolve_branch(new.org_id)
                          else default_branch_id(new.org_id) end;
  end if;
  return new;
end $$;

-- ── 7. user actions ─────────────────────────────────────────────────────
-- a new agent (vendor flagged «وسيط») from the commissions screen
create or replace function create_commission_agent(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('commissions.manage'); v_id uuid;
begin
  if coalesce(trim(p ->> 'name_ar'), '') = '' then raise exception 'the agent''s name is required'; end if;
  insert into vendors (org_id, name_ar, name_en, vendor_type, vat_number, cr_number, phone, email, iban, is_broker, notes)
  values (v_org, trim(p ->> 'name_ar'), nullif(trim(p ->> 'name_en'), ''), 'service', nullif(trim(p ->> 'vat_number'), ''),
          nullif(trim(p ->> 'cr_number'), ''), nullif(trim(p ->> 'phone'), ''), nullif(trim(p ->> 'email'), ''),
          nullif(replace(p ->> 'iban', ' ', ''), ''), true, nullif(trim(p ->> 'notes'), ''))
  returning id into v_id;
  perform log_audit(v_org, 'commission.agent', 'vendor', v_id::text, jsonb_build_object('name', p ->> 'name_ar'));
  return v_id;
end $$;

-- create / edit an agreement. Draft: everything. Active / expired: title, end date, payment days,
-- reference and notes only (the terms that produced entries stay). Terminated: notes only.
create or replace function save_commission_agreement(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('commissions.manage');
  v_id uuid := nullif(p ->> 'id', '')::uuid; old commission_agreements%rowtype;
  v_trigger text := p ->> 'trigger_type'; v_ms jsonb := coalesce(p -> 'milestones', '[]'::jsonb);
  v_agent uuid := nullif(p ->> 'agent_id', '')::uuid; v_second uuid := nullif(p ->> 'second_party_id', '')::uuid;
  v_cust uuid := nullif(p ->> 'customer_id', '')::uuid; v_projects uuid[];
  v_from date := nullif(p ->> 'valid_from', '')::date; v_to date := nullif(p ->> 'valid_to', '')::date;
  m jsonb; v_sum numeric := 0;
begin
  if coalesce(trim(p ->> 'title'), '') = '' then raise exception 'the agreement needs a title'; end if;
  select coalesce(array_agg(distinct x::uuid), '{}') into v_projects from jsonb_array_elements_text(coalesce(p -> 'project_ids', '[]'::jsonb)) x;

  if v_id is not null then
    select * into old from commission_agreements where id = v_id and org_id = v_org for update;
    if not found then raise exception 'agreement not found'; end if;
    if old.status = 'terminated' then
      update commission_agreements set notes = nullif(trim(p ->> 'notes'), '') where id = v_id;
      return v_id;
    elsif old.status in ('active','expired') then
      if v_to is not null and v_to < old.valid_from then raise exception 'the end date is before the start date'; end if;
      update commission_agreements set title = trim(p ->> 'title'), valid_to = v_to,
             payment_days = coalesce(nullif(p ->> 'payment_days', '')::int, payment_days),
             contract_ref = nullif(trim(p ->> 'contract_ref'), ''), notes = nullif(trim(p ->> 'notes'), ''),
             status = case when v_to is null or v_to >= local_today() then 'active' else status end
       where id = v_id;
      perform log_audit(v_org, 'commission.agreement.update', 'commission_agreement', v_id::text, jsonb_build_object('valid_to', v_to));
      return v_id;
    end if;
  end if;

  -- draft: validate the terms
  if v_agent is null or not exists (select 1 from vendors where id = v_agent and org_id = v_org) then raise exception 'choose the agent'; end if;
  if v_second is not null and not exists (select 1 from vendors where id = v_second and org_id = v_org) then raise exception 'second party not found'; end if;
  if v_second = v_agent then raise exception 'the second party must differ from the agent'; end if;
  if v_second is not null and not (coalesce((p ->> 'second_party_share')::numeric, 0) > 0 and (p ->> 'second_party_share')::numeric < 100) then
    raise exception 'the second party''s share must be between 0 and 100 %%';
  end if;
  if v_trigger is null or v_trigger not in ('on_award','on_advance','per_invoice','per_collection','milestones') then raise exception 'choose when the commission is due'; end if;
  if not (coalesce((p ->> 'rate')::numeric, 0) > 0 and (p ->> 'rate')::numeric <= 100) then raise exception 'the commission rate must be between 0 and 100 %%'; end if;
  if v_from is null then raise exception 'the agreement needs a start date'; end if;
  if v_to is not null and v_to < v_from then raise exception 'the end date is before the start date'; end if;
  if v_cust is not null and not exists (select 1 from customers where id = v_cust and org_id = v_org) then raise exception 'customer not found'; end if;
  if v_cust is null and cardinality(v_projects) = 0 then raise exception 'choose the customer or the projects the agreement covers'; end if;
  if exists (select 1 from unnest(v_projects) x where not exists (select 1 from projects where id = x and org_id = v_org
                                                                    and (v_cust is null or customer_id = v_cust))) then
    raise exception 'a chosen project is not found or belongs to another customer';
  end if;
  if v_trigger = 'milestones' then
    if jsonb_typeof(v_ms) <> 'array' or jsonb_array_length(v_ms) = 0 then raise exception 'add the milestones'; end if;
    for m in select * from jsonb_array_elements(v_ms) loop
      if coalesce(trim(m ->> 'label'), '') = '' then raise exception 'every milestone needs a name'; end if;
      if not (coalesce((m ->> 'pct')::numeric, 0) > 0) then raise exception 'every milestone needs a percentage above zero'; end if;
      if coalesce(m ->> 'on', '') not in ('award','advance','completion','manual') then raise exception 'choose when each milestone is due'; end if;
      v_sum := v_sum + (m ->> 'pct')::numeric;
    end loop;
    if v_sum <> 100 then raise exception 'the milestones must add up to 100 %% (now %)', v_sum; end if;
    select jsonb_agg(jsonb_build_object('label', trim(x ->> 'label'), 'pct', (x ->> 'pct')::numeric, 'on', x ->> 'on')) into v_ms
      from jsonb_array_elements(v_ms) x;
  else
    v_ms := '[]'::jsonb;
  end if;

  if v_id is null then
    insert into commission_agreements (org_id, number, title, agent_id, second_party_id, second_party_share, basis, trigger_type,
                                       rate, milestones, customer_id, valid_from, valid_to, payment_days, contract_ref, notes)
    values (v_org, next_doc_number(v_org, 'COM'), trim(p ->> 'title'), v_agent, v_second,
            case when v_second is null then 0 else (p ->> 'second_party_share')::numeric end,
            case v_trigger when 'per_invoice' then 'invoiced' when 'per_collection' then 'collected' else 'contract_value' end,
            v_trigger, (p ->> 'rate')::numeric, v_ms, v_cust, v_from, v_to, coalesce(nullif(p ->> 'payment_days', '')::int, 0),
            nullif(trim(p ->> 'contract_ref'), ''), nullif(trim(p ->> 'notes'), ''))
    returning id into v_id;
  else
    update commission_agreements set
      title = trim(p ->> 'title'), agent_id = v_agent, second_party_id = v_second,
      second_party_share = case when v_second is null then 0 else (p ->> 'second_party_share')::numeric end,
      trigger_type = v_trigger, milestones = v_ms,
      basis = case v_trigger when 'per_invoice' then 'invoiced' when 'per_collection' then 'collected' else 'contract_value' end,
      rate = (p ->> 'rate')::numeric, customer_id = v_cust, valid_from = v_from, valid_to = v_to,
      payment_days = coalesce(nullif(p ->> 'payment_days', '')::int, 0),
      contract_ref = nullif(trim(p ->> 'contract_ref'), ''), notes = nullif(trim(p ->> 'notes'), '')
     where id = v_id;
  end if;
  delete from commission_agreement_projects where agreement_id = v_id;
  insert into commission_agreement_projects (org_id, agreement_id, project_id) select v_org, v_id, unnest(v_projects);
  return v_id;
end $$;

-- draft → active (the agents become «وسيط»; documents already in the window accrue now);
-- active / expired → terminated (from a date: later documents no longer accrue)
create or replace function set_commission_agreement_status(p_id uuid, p_status text, p_date date default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('commissions.manage'); a commission_agreements%rowtype; n int := 0;
begin
  select * into a from commission_agreements where id = p_id and org_id = v_org for update;
  if not found then raise exception 'agreement not found'; end if;
  if p_status = 'active' then
    if a.status <> 'draft' then raise exception 'only a draft agreement can be activated'; end if;
    update commission_agreements set status = 'active', activated_at = now() where id = p_id returning * into a;
    update vendors set is_broker = true where id in (a.agent_id, a.second_party_id) and not is_broker;
    n := _commission_backfill(a);
  elsif p_status = 'terminated' then
    if a.status not in ('active','expired') then raise exception 'only an active agreement can be terminated'; end if;
    if coalesce(p_date, local_today()) < a.valid_from then raise exception 'the termination date is before the start date'; end if;
    update commission_agreements set status = 'terminated', terminated_on = coalesce(p_date, local_today()) where id = p_id;
  else
    raise exception 'unknown agreement status';
  end if;
  perform log_audit(v_org, 'commission.agreement.' || p_status, 'commission_agreement', p_id::text,
                    jsonb_build_object('number', a.number, 'accrued', n));
  return jsonb_build_object('status', p_status, 'accrued', n);
end $$;

create or replace function delete_commission_agreement(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('commissions.manage');
begin
  delete from commission_agreements where id = p_id and org_id = v_org and status = 'draft';
  if not found then raise exception 'only a draft agreement can be deleted'; end if;
end $$;

-- a «manual» milestone reached (e.g. handover certificate)
create or replace function record_commission_milestone(p_agreement uuid, p_project uuid, p_milestone int, p_date date default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('commissions.manage'); a commission_agreements%rowtype; p projects%rowtype; m jsonb;
        v_date date := coalesce(p_date, local_today());
begin
  select * into a from commission_agreements where id = p_agreement and org_id = v_org;
  if not found or a.trigger_type <> 'milestones' then raise exception 'milestone agreement not found'; end if;
  m := a.milestones -> (p_milestone - 1);
  if m is null or m ->> 'on' <> 'manual' then raise exception 'this milestone is not recorded by hand'; end if;
  select * into p from projects where id = p_project and org_id = v_org;
  if not found or not _commission_in_scope(a, p.id) then raise exception 'the project is not covered by the agreement'; end if;
  if not _commission_in_window(a, v_date) then raise exception 'the date is outside the agreement''s validity'; end if;
  return _commission_accrue(a, p.id, null, 'milestone', p.id, p_milestone, m ->> 'label', v_date,
                            round(p.contract_value * (m ->> 'pct')::numeric / 100, 2));
end $$;

-- approval before payment
create or replace function approve_commission_entries(p_entries uuid[])
returns int language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('commissions.approve'); n int;
begin
  if exists (select 1 from unnest(p_entries) x where not exists (
               select 1 from commission_entries where id = x and org_id = v_org and status = 'accrued')) then
    raise exception 'only accrued commissions can be approved';
  end if;
  update commission_entries set status = 'approved', approved_by = auth.uid(), approved_at = now(),
         approved_name = (select full_name from org_members where org_id = v_org and user_id = auth.uid())
   where org_id = v_org and id = any(p_entries) and status = 'accrued';
  get diagnostics n = row_count;
  perform log_audit(v_org, 'commission.approve', 'commission_entry', null, jsonb_build_object('entries', n));
  return n;
end $$;

-- cancel an unpaid entry (wrong accrual): its journal is reversed; the source never accrues again
create or replace function cancel_commission_entry(p_entry uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('commissions.approve'); e commission_entries%rowtype; v_je uuid; v_date date;
begin
  select * into e from commission_entries where id = p_entry and org_id = v_org for update;
  if not found or e.status not in ('accrued','approved') then raise exception 'only an unpaid commission can be cancelled'; end if;
  if e.payment_id is not null or e.bill_id is not null then raise exception 'the commission is on a payout document — delete that draft first'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'a reason is required'; end if;
  if exists (select 1 from commission_entries where reverses_id = e.id and status <> 'cancelled') then
    raise exception 'cancel the credit-note reversals of this commission first';
  end if;
  v_date := _commission_gl_date(v_org, greatest(e.entry_date, (select entry_date from journal_entries where id = e.journal_entry_id)));
  v_je := _reverse_entry(e.journal_entry_id, v_date, 'إلغاء عمولة وسيط — ' || trim(p_reason));
  update commission_entries set status = 'cancelled', cancelled_at = now(), cancel_reason = trim(p_reason), cancel_journal_id = v_je
   where id = p_entry;
  perform log_audit(v_org, 'commission.cancel', 'commission_entry', p_entry::text, jsonb_build_object('reason', p_reason, 'amount', e.amount));
end $$;

-- the approved entries chosen for one payout: same agent, not on another payout, a positive total
create or replace function _commission_payout_check(p_org uuid, p_entries uuid[], out payee uuid, out total numeric, out project uuid)
language plpgsql stable security definer set search_path = public as $$
declare v_n int; v_payees int; v_projects int;
begin
  if coalesce(cardinality(p_entries), 0) = 0 then raise exception 'choose the commissions to pay'; end if;
  select count(*), count(distinct payee_id), min(payee_id::text)::uuid, coalesce(sum(amount), 0),
         count(distinct project_id), min(project_id::text)::uuid
    into v_n, v_payees, payee, total, v_projects, project
    from commission_entries where org_id = p_org and id = any(p_entries) and status = 'approved' and payment_id is null and bill_id is null;
  if v_n <> (select count(distinct x) from unnest(p_entries) x) then
    raise exception 'only approved commissions that are not on another payout can be paid';
  end if;
  if v_payees <> 1 then raise exception 'one payout pays one agent'; end if;
  if total <= 0 then raise exception 'the payout total must be above zero'; end if;
  if v_projects <> 1 then project := null; end if;
end $$;

-- pay through a payment voucher (draft; posting it marks the entries paid)
create or replace function commission_payout_voucher(p_entries uuid[], p_account uuid, p_date date default null,
                                                     p_method text default 'bank_transfer', p_reference text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('commissions.manage'); c record; v_pay uuid; v_acc uuid;
begin
  if not has_perm('finance.manage') then raise exception 'permission denied: finance.manage' using errcode = '42501'; end if;
  select * into c from _commission_payout_check(v_org, p_entries);
  if not exists (select 1 from accounts where id = p_account and org_id = v_org and is_cash and active) then
    raise exception 'choose a cash or bank account';
  end if;
  v_acc := (select id from accounts where org_id = v_org and system_key = 'commission_payable');
  insert into payments (org_id, direction, purpose, payment_date, account_id, amount, method, reference,
                        vendor_id, counter_account_id, project_id, memo)
  values (v_org, 'payment', 'other', coalesce(p_date, local_today()), p_account, c.total, coalesce(p_method, 'bank_transfer'),
          nullif(trim(p_reference), ''), c.payee, v_acc, c.project,
          'صرف عمولة وسيط — ' || (select name_ar from vendors where id = c.payee))
  returning id into v_pay;
  update commission_entries set payment_id = v_pay where org_id = v_org and id = any(p_entries);
  perform log_audit(v_org, 'commission.payout', 'payment', v_pay::text, jsonb_build_object('amount', c.total, 'entries', cardinality(p_entries)));
  return v_pay;
end $$;

-- or through the agent's own bill (VAT-registered brokers): a draft bill, one line per project on the payable account
create or replace function commission_payout_bill(p_entries uuid[], p_vendor_ref text default null, p_date date default null,
                                                  p_tax_code uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('commissions.manage'); c record; v_bill uuid; v_acc uuid;
begin
  if not has_perm('finance.manage') then raise exception 'permission denied: finance.manage' using errcode = '42501'; end if;
  select * into c from _commission_payout_check(v_org, p_entries);
  if p_tax_code is not null and not exists (select 1 from tax_codes where id = p_tax_code and org_id = v_org) then raise exception 'tax code not found'; end if;
  if exists (select 1 from commission_entries where id = any(p_entries) group by project_id having sum(amount) < 0) then
    raise exception 'the commissions of each project on a bill must not total below zero';
  end if;
  v_acc := (select id from accounts where org_id = v_org and system_key = 'commission_payable');
  insert into bills (org_id, vendor_id, vendor_ref, project_id, bill_date, notes)
  values (v_org, c.payee, nullif(trim(p_vendor_ref), ''), c.project, coalesce(p_date, local_today()), 'عمولة وسيط')
  returning id into v_bill;
  insert into bill_lines (org_id, bill_id, line_no, description, account_id, project_id, quantity, unit_price, tax_code_id)
  select v_org, v_bill, row_number() over (order by min(p.code)), 'عمولة وسيط' || coalesce(' — ' || min(p.name_ar), ''),
         v_acc, e.project_id, 1, sum(e.amount), p_tax_code
    from commission_entries e left join projects p on p.id = e.project_id
   where e.id = any(p_entries) group by e.project_id having sum(e.amount) > 0;
  update commission_entries set bill_id = v_bill where org_id = v_org and id = any(p_entries);
  perform log_audit(v_org, 'commission.payout', 'bill', v_bill::text, jsonb_build_object('amount', c.total, 'entries', cardinality(p_entries)));
  return v_bill;
end $$;

-- ── 8. reading ──────────────────────────────────────────────────────────
-- names for the screens (an agent / customer / project picker without the finance / sales modules)
create or replace function commission_lookups()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('commissions.view');
begin
  return jsonb_build_object(
    'agents', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name_ar', name_ar, 'name_en', name_en,
                                                             'is_broker', is_broker, 'vat_number', vat_number) order by not is_broker, name_ar)
                          from vendors where org_id = v_org and active), '[]'::jsonb),
    'customers', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name_ar', name_ar, 'name_en', name_en) order by name_ar)
                             from customers where org_id = v_org and active), '[]'::jsonb),
    'projects', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name_ar', name_ar, 'name_en', name_en,
                                                               'customer_id', customer_id, 'contract_value', contract_value, 'status', status) order by code)
                            from projects where org_id = v_org), '[]'::jsonb));
end $$;

create or replace function commission_agreements_list()
returns table (id uuid, number text, title text, agent_id uuid, agent_name text, second_party_id uuid, second_name text,
               second_party_share numeric, basis text, trigger_type text, rate numeric, milestones jsonb, customer_id uuid,
               customer_name text, project_ids uuid[], valid_from date, valid_to date, payment_days int, status text,
               state text, terminated_on date, contract_ref text, notes text, accrued numeric, paid numeric, balance numeric)
language sql stable security definer set search_path = public as $$
  select a.id, a.number, a.title, a.agent_id, ag.name_ar, a.second_party_id, sp.name_ar, a.second_party_share, a.basis, a.trigger_type,
         a.rate, a.milestones, a.customer_id, c.name_ar,
         coalesce((select array_agg(project_id) from commission_agreement_projects x where x.agreement_id = a.id), '{}'),
         a.valid_from, a.valid_to, a.payment_days, a.status, commission_agreement_state(a), a.terminated_on, a.contract_ref, a.notes,
         coalesce(e.accrued, 0), coalesce(e.paid, 0), coalesce(e.accrued, 0) - coalesce(e.paid, 0)
    from commission_agreements a
    join vendors ag on ag.id = a.agent_id
    left join vendors sp on sp.id = a.second_party_id
    left join customers c on c.id = a.customer_id
    left join lateral (select sum(amount) filter (where status <> 'cancelled') as accrued,
                              sum(amount) filter (where status = 'paid') as paid
                         from commission_entries where agreement_id = a.id) e on true
   where a.org_id = current_org_id() and has_perm('commissions.view')
   order by a.created_at desc
$$;

create or replace function commission_entries_list(p_project uuid default null, p_payee uuid default null, p_agreement uuid default null)
returns table (id uuid, agreement_id uuid, agreement_number text, agreement_title text, party_role text, payee_id uuid, payee_name text,
               project_id uuid, project_code text, project_name text, branch_id uuid, source_type text, source_id uuid, milestone_no int,
               label text, entry_date date, due_date date, base_amount numeric, rate numeric, amount numeric, status text,
               approved_name text, approved_at timestamptz, payment_id uuid, payment_number text, payment_status text,
               bill_id uuid, bill_number text, bill_status text, journal_entry_id uuid, cancel_reason text)
language sql stable security definer set search_path = public as $$
  select e.id, e.agreement_id, a.number, a.title, e.party_role, e.payee_id, v.name_ar, e.project_id, p.code, p.name_ar, e.branch_id,
         e.source_type, e.source_id, e.milestone_no, e.label, e.entry_date, e.due_date, e.base_amount, e.rate, e.amount, e.status,
         e.approved_name, e.approved_at, e.payment_id, py.number, py.status, e.bill_id, b.number, b.status, e.journal_entry_id, e.cancel_reason
    from commission_entries e
    join commission_agreements a on a.id = e.agreement_id
    join vendors v on v.id = e.payee_id
    left join projects p on p.id = e.project_id
    left join payments py on py.id = e.payment_id
    left join bills b on b.id = e.bill_id
   where e.org_id = current_org_id() and has_perm('commissions.view')
     and (p_project is null or e.project_id = p_project)
     and (p_payee is null or e.payee_id = p_payee)
     and (p_agreement is null or e.agreement_id = p_agreement)
   order by e.entry_date desc, e.created_at desc
$$;

-- the agent statement: accrued (awaiting approval) / approved (unpaid) / paid / balance still owed
create or replace function commission_statement()
returns table (payee_id uuid, payee_code text, payee_name text, accrued numeric, approved numeric, paid numeric,
               balance numeric, in_payout numeric, entries int)
language sql stable security definer set search_path = public as $$
  select v.id, v.code, v.name_ar,
         coalesce(sum(e.amount) filter (where e.status = 'accrued'), 0),
         coalesce(sum(e.amount) filter (where e.status = 'approved'), 0),
         coalesce(sum(e.amount) filter (where e.status = 'paid'), 0),
         coalesce(sum(e.amount) filter (where e.status in ('accrued','approved')), 0),
         coalesce(sum(e.amount) filter (where e.status = 'approved' and (e.payment_id is not null or e.bill_id is not null)), 0),
         count(*) filter (where e.status <> 'cancelled')::int
    from commission_entries e join vendors v on v.id = e.payee_id
   where e.org_id = current_org_id() and has_perm('commissions.view')
   group by v.id, v.code, v.name_ar
   order by v.name_ar
$$;

-- ── 9. «يحتاج انتباهك» ──────────────────────────────────────────────────
-- 0035 attention_items + agreements expiring within 30 days and approved commissions not paid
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
     where e.org_id = current_org_id() and e.status = 'approved' and has_perm('commissions.view')),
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
      from cu where n > 0)
  select r.kind, r.severity, r.title_ar, r.title_en, round(r.amount, 2), r.count, r.link, r.action_ar, r.action_en
    from x r
   where current_org_id() is not null
   order by case r.severity when 'danger' then 0 when 'warning' then 1 when 'info' then 2 else 3 end, r.ord
$$;

-- ── 10. grants ──────────────────────────────────────────────────────────
revoke execute on function _commission_in_scope(commission_agreements, uuid) from public, anon, authenticated;
revoke execute on function _commission_gl_date(uuid, date) from public, anon, authenticated;
revoke execute on function _commission_insert_entry(commission_agreements, text, uuid, uuid, uuid, text, uuid, int, text, date, numeric, numeric, numeric, uuid) from public, anon, authenticated;
revoke execute on function _commission_accrue(commission_agreements, uuid, uuid, text, uuid, int, text, date, numeric) from public, anon, authenticated;
revoke execute on function _commission_project_for(commission_agreements, uuid, uuid) from public, anon, authenticated;
revoke execute on function _commission_invoice_for(commission_agreements, uuid) from public, anon, authenticated;
revoke execute on function _commission_collection_for(commission_agreements, uuid) from public, anon, authenticated;
revoke execute on function _commission_credit_note(uuid) from public, anon, authenticated;
revoke execute on function _commission_settle(text, uuid) from public, anon, authenticated;
revoke execute on function _commission_backfill(commission_agreements) from public, anon, authenticated;
revoke execute on function _commission_payout_check(uuid, uuid[]) from public, anon, authenticated;
revoke execute on function commission_outbox_hook() from public, anon, authenticated;
revoke execute on function commission_project_hook() from public, anon, authenticated;
-- the screens' functions: signed-in users only (each checks its own permission)
revoke execute on function create_commission_agent(jsonb) from public, anon;
revoke execute on function save_commission_agreement(jsonb) from public, anon;
revoke execute on function set_commission_agreement_status(uuid, text, date) from public, anon;
revoke execute on function delete_commission_agreement(uuid) from public, anon;
revoke execute on function record_commission_milestone(uuid, uuid, int, date) from public, anon;
revoke execute on function approve_commission_entries(uuid[]) from public, anon;
revoke execute on function cancel_commission_entry(uuid, text) from public, anon;
revoke execute on function commission_payout_voucher(uuid[], uuid, date, text, text) from public, anon;
revoke execute on function commission_payout_bill(uuid[], text, date, uuid) from public, anon;
revoke execute on function commission_lookups() from public, anon;
revoke execute on function commission_agreements_list() from public, anon;
revoke execute on function commission_entries_list(uuid, uuid, uuid) from public, anon;
revoke execute on function commission_statement() from public, anon;
grant execute on function create_commission_agent(jsonb), save_commission_agreement(jsonb), set_commission_agreement_status(uuid, text, date),
  delete_commission_agreement(uuid), record_commission_milestone(uuid, uuid, int, date), approve_commission_entries(uuid[]),
  cancel_commission_entry(uuid, text), commission_payout_voucher(uuid[], uuid, date, text, text), commission_payout_bill(uuid[], text, date, uuid),
  commission_lookups(), commission_agreements_list(), commission_entries_list(uuid, uuid, uuid), commission_statement()
  to authenticated, service_role;
