-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0043 — Branch-restricted users, inter-branch accounts, payroll by branch
-- ════════════════════════════════════════════════════════════════════════
-- 1. Branch-restricted users (المستخدم المقيّد بفروع)
--   • org_members.branch_ids uuid[]: NULL = every branch (all existing members
--     stay unrestricted). The owner, the service role and holders of the new
--     permission branches.all are always unrestricted, whatever branch_ids says.
--   • branch_scope() → the caller's allowed branches (NULL = unrestricted). It
--     is stable and evaluated once per statement in the policies through
--     `(select branch_scope())` (an InitPlan), so a policy costs one array test
--     per row: `branch_id = any(<scope>)`.
--   • branch_allowed(branch) → true for unrestricted callers, otherwise when the
--     branch is in the scope. NULL branch = the company's default branch: only
--     projects and employees may have no branch (documents, journal entries and
--     ledger lines are always filled by 0037), and 0037 already treats such a
--     project / employee as belonging to the default branch.
--   • reads — a RESTRICTIVE policy (ANDed with the existing permission
--     policies, which stay untouched) on every branch-bearing table:
--       own branch_id:      invoices, quotations, payments, bills, journal_lines,
--                           commission_entries, payroll_line_allocations
--                           (+ projects, employees with NULL = default branch)
--       journal_entries:    its branch, or any of its lines in the scope (an
--                           inter-branch voucher is visible to both branches;
--                           each sees only its own lines)
--       through the parent: invoice_lines, quotation_lines, bill_lines;
--                           project children (BOQ, progress, progress billings
--                           + their lines, budget lines, budget change requests,
--                           retention releases, temporary workers with a
--                           project); employee children (pay, leave, payroll
--                           lines, cost allocations)
--     The invoker reports (trial_balance, account_ledger, ar_aging, ap_aging,
--     the new branch reports) are therefore already confined: asking for
--     another branch returns nothing, asking for «all» returns the sum of the
--     caller's branches. The security-definer aggregates are redefined here
--     with the same filter: dashboard_finance / dashboard_projects /
--     dashboard_hr, attention_items, global_search, projects_health_summary,
--     lookup_projects, lookup_employees.
--   • writes — a BEFORE trigger (*_zzscope, after the 0037 branch fill) on the
--     same tables refuses to create, change or delete a row whose branch (old
--     or new) is outside the scope. It runs inside every security-definer
--     function too (issue_invoice, post_bill, post_payment, save_quotation,
--     quotation_to_project, progress billing → invoice, gl_post through the
--     journal-line trigger …), so no path can write into another branch.
--     A restricted user's new project / employee without a branch gets their
--     own default branch; _resolve_branch never proposes a branch outside the
--     scope when there is an allowed one.
--   • members: set_member_branches(user, branches[]) (users.manage, and only
--     an unrestricted caller); the default branch must be one of the allowed
--     branches; deleting a branch removes it from the scopes (never leaving a
--     member with none).
-- 2. Inter-branch account (جاري الفروع, system key inter_branch, 1109)
--   • a receipt / payment voucher whose branch differs from the branch of the
--     invoice / bill it settles is posted through inter_branch, one pair per
--     settled document, so that each branch balances on its own:
--       receipt in A for an invoice of B → A: Dr cash / Cr inter_branch (↔B)
--                                          B: Dr inter_branch (↔A) / Cr AR
--       payment in A for a bill of B     → A: Dr inter_branch (↔B) / Cr cash
--                                          B: Dr AP / Cr inter_branch (↔A)
--     journal_lines.counter_branch_id names the other branch; company-wide the
--     account nets to zero. inter_branch_balances() is the branch × branch
--     matrix, branch_balance_check() proves every branch balances.
-- 3. Payroll by employee branch: post_payroll tags every expense line with the
--   employee's branch (the snapshot keeps it, fallback: the default branch) and
--   splits the payable / GOSI / advances credits per branch, so each branch
--   balances; the totals are unchanged. Redistribution keeps each line's branch.
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. the permission and the member's scope ────────────────────────────
insert into permissions (key, module, name_ar, name_en) values
  ('branches.all', 'core', 'الوصول إلى كل الفروع', 'Access every branch')
on conflict do nothing;
-- admins hold every permission (default_role_permissions: admin '%'): existing companies too
insert into role_permissions (org_id, role_key, perm_key)
select r.org_id, r.key, 'branches.all' from roles r where r.key = 'admin'
on conflict do nothing;

alter table org_members add column branch_ids uuid[];      -- null = every branch
alter table org_members add constraint org_members_branch_ids_nonempty
  check (branch_ids is null or cardinality(branch_ids) > 0);

-- the caller's allowed branches in the current company; NULL = unrestricted
create or replace function branch_scope()
returns uuid[] language sql stable security definer set search_path = public as $$
  select case when public.request_role() = 'service_role' then null::uuid[]
    else (select case when m.is_owner or m.branch_ids is null
                        or exists (select 1 from role_permissions rp
                                    where rp.org_id = m.org_id and rp.role_key = m.role_key and rp.perm_key = 'branches.all')
                      then null::uuid[] else m.branch_ids end
            from org_members m
           where m.org_id = public.current_org_id() and m.user_id = auth.uid() and m.active)
  end
$$;

-- the company's default branch (policies on projects / employees: NULL branch = default branch)
create or replace function current_default_branch()
returns uuid language sql stable security definer set search_path = public as $$
  select id from branches where org_id = public.current_org_id() and is_default
$$;

-- may the caller work in this branch? (NULL = the company's default branch)
create or replace function branch_allowed(p_branch uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select x.s is null or coalesce(p_branch, public.current_default_branch()) = any(x.s)
    from (select public.branch_scope() as s) x
$$;

-- branch of a parent row (security definer: one indexed lookup, no nested RLS)
create or replace function _invoice_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select branch_id from invoices where id = p $$;
create or replace function _quotation_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select branch_id from quotations where id = p $$;
create or replace function _bill_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select branch_id from bills where id = p $$;
create or replace function _project_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select coalesce(x.branch_id, (select b.id from branches b where b.org_id = x.org_id and b.is_default)) from projects x where x.id = p $$;
create or replace function _employee_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select coalesce(x.branch_id, (select b.id from branches b where b.org_id = x.org_id and b.is_default)) from employees x where x.id = p $$;
create or replace function _billing_branch(p uuid) returns uuid language sql stable security definer set search_path = public as $$
  select public._project_branch(project_id) from progress_billings where id = p $$;

-- ── 2. members: who may see which branches ──────────────────────────────
-- the default branch must be one of the allowed branches; the scope lists this company's branches
create or replace function org_members_branch_check()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.branch_ids is not null then
    if exists (select 1 from unnest(new.branch_ids) x where not exists (select 1 from branches b where b.id = x and b.org_id = new.org_id)) then
      raise exception 'allowed branches must be branches of this company';
    end if;
    if new.default_branch_id is not null and not (new.default_branch_id = any(new.branch_ids)) then
      raise exception 'the default branch must be one of the allowed branches';
    end if;
  end if;
  if tg_op = 'UPDATE' and new.branch_ids is distinct from old.branch_ids and public.branch_scope() is not null then
    raise exception 'only a user with access to every branch can change branch access' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger org_members_branch_scope before insert or update on org_members
  for each row execute function org_members_branch_check();

-- Settings → Users: «الفروع المسموحة». null / empty = every branch
create or replace function set_member_branches(p_user uuid, p_branches uuid[])
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('users.manage'); m org_members%rowtype; v uuid[];
begin
  if branch_scope() is not null then
    raise exception 'only a user with access to every branch can change branch access' using errcode = '42501';
  end if;
  select * into m from org_members where org_id = v_org and user_id = p_user;
  if not found then raise exception 'member not found'; end if;
  if cardinality(p_branches) > 0 then
    select array_agg(distinct x order by x) into v from unnest(p_branches) x;
    if exists (select 1 from unnest(v) x where not exists (select 1 from branches b where b.id = x and b.org_id = v_org)) then
      raise exception 'branch not found or inactive';
    end if;
    if m.is_owner then raise exception 'the owner always has access to every branch'; end if;
  end if;
  update org_members
     set branch_ids = v,
         default_branch_id = case when v is null or default_branch_id = any(v) then default_branch_id
                                  else (select b.id from branches b where b.id = any(v) and b.active
                                         order by b.is_default desc, b.code limit 1) end
   where org_id = v_org and user_id = p_user;
  perform log_audit(v_org, 'member.branches', 'member', p_user::text, jsonb_build_object('branch_ids', v));
end $$;

-- a deleted branch leaves the scopes (a member is never left without a branch)
create or replace function branches_scope_cleanup()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from organizations where id = old.org_id) then return old; end if;   -- the company is being deleted
  if exists (select 1 from org_members where org_id = old.org_id and branch_ids = array[old.id]) then
    raise exception 'a user is limited to this branch only — change their allowed branches first';
  end if;
  update org_members set branch_ids = array_remove(branch_ids, old.id),
                         default_branch_id = nullif(default_branch_id, old.id)
   where org_id = old.org_id and old.id = any(branch_ids);
  return old;
end $$;
create trigger branches_zscope before delete on branches for each row execute function branches_scope_cleanup();

-- 0037 _resolve_branch — a restricted user's new document never falls outside their branches:
-- the project's branch → the user's default branch → the company default (if allowed) → the first allowed branch
create or replace function _resolve_branch(p_org uuid, p_project uuid default null)
returns uuid language sql stable security definer set search_path = public as $$
  select coalesce(
    (select p.branch_id from projects p join branches b on b.id = p.branch_id and b.active
      where p.id = p_project and p.org_id = p_org),
    (select m.default_branch_id from org_members m join branches b on b.id = m.default_branch_id and b.active
      where m.org_id = p_org and m.user_id = auth.uid() and m.active),
    (select d from (select default_branch_id(p_org) as d, branch_scope() as s) x where x.s is null or x.d = any(x.s)),
    (select b.id from branches b where b.org_id = p_org and b.active and b.id = any(branch_scope())
      order by b.code limit 1),
    default_branch_id(p_org))
$$;

-- ── 3. reads: a restrictive policy on every branch-bearing table ────────
-- payroll snapshots carry the branch the line was posted to (backfilled: the run's journal branch)
alter table payroll_line_allocations add column branch_id uuid;
update payroll_line_allocations a
   set branch_id = coalesce((select je.branch_id from payroll_allocation_snapshots s join journal_entries je on je.id = s.journal_entry_id
                              where s.id = a.snapshot_id),
                            (select je.branch_id from payroll_runs r join journal_entries je on je.id = r.journal_entry_id where r.id = a.run_id),
                            (select b.id from branches b where b.org_id = a.org_id and b.is_default));
alter table payroll_line_allocations alter column branch_id set not null;
alter table payroll_line_allocations add constraint payroll_line_allocations_branch_fk
  foreign key (org_id, branch_id) references branches(org_id, id);

create index if not exists projects_org_branch on projects(org_id, branch_id);
create index if not exists employees_org_branch on employees(org_id, branch_id);
create index if not exists commission_entries_org_branch on commission_entries(org_id, branch_id);
create index if not exists payroll_line_allocations_org_branch on payroll_line_allocations(org_id, branch_id);

do $$
declare r record;
begin
  for r in select * from (values
    -- table,                         row's branch expression
    ('invoices',                      'branch_id'),
    ('quotations',                    'branch_id'),
    ('payments',                      'branch_id'),
    ('bills',                         'branch_id'),
    ('journal_lines',                 'branch_id'),
    ('commission_entries',            'branch_id'),
    ('payroll_line_allocations',      'branch_id'),
    ('projects',                      'coalesce(branch_id, (select current_default_branch()))'),
    ('employees',                     'coalesce(branch_id, (select current_default_branch()))'),
    ('invoice_lines',                 '_invoice_branch(invoice_id)'),
    ('quotation_lines',               '_quotation_branch(quotation_id)'),
    ('bill_lines',                    '_bill_branch(bill_id)'),
    ('project_boq_items',             '_project_branch(project_id)'),
    ('boq_progress',                  '_project_branch(project_id)'),
    ('progress_billings',             '_project_branch(project_id)'),
    ('progress_billing_lines',        '_billing_branch(billing_id)'),
    ('project_budget_lines',          '_project_branch(project_id)'),
    ('budget_change_requests',        '_project_branch(project_id)'),
    ('retention_releases',            '_project_branch(project_id)'),
    ('temp_workers',                  'coalesce(_project_branch(project_id), (select current_default_branch()))'),
    ('employee_pay',                  '_employee_branch(employee_id)'),
    ('leave_requests',                '_employee_branch(employee_id)'),
    ('payroll_lines',                 '_employee_branch(employee_id)'),
    ('employee_project_allocations',  '_employee_branch(employee_id)')
  ) as t(tbl, expr) loop
    execute format('create policy %1$s_branch_scope on %1$I as restrictive for all to authenticated
                      using ((select branch_scope()) is null or %2$s = any((select branch_scope())::uuid[]))
                      with check ((select branch_scope()) is null or %2$s = any((select branch_scope())::uuid[]))', r.tbl, r.expr);
  end loop;
end $$;

-- an entry is visible when it or one of its lines is in the scope (lines stay filtered by their own policy)
create policy journal_entries_branch_scope on journal_entries as restrictive for all to authenticated
  using ((select branch_scope()) is null or branch_id = any((select branch_scope())::uuid[])
         or exists (select 1 from journal_lines l where l.entry_id = journal_entries.id and l.branch_id = any((select branch_scope())::uuid[])))
  with check ((select branch_scope()) is null or branch_id = any((select branch_scope())::uuid[]));

-- ── 4. writes: refuse rows of another branch (also inside definer functions) ─
-- kind (trigger argument): self | self_default (NULL → default branch, a restricted
-- user's new row gets their branch) | invoice | quotation | bill | project | billing | employee
create or replace function _scope_row_branch(p_kind text, j jsonb)
returns uuid language sql stable security definer set search_path = public as $$
  select case p_kind
    when 'self'         then nullif(j ->> 'branch_id', '')::uuid
    when 'self_default' then coalesce(nullif(j ->> 'branch_id', '')::uuid, default_branch_id((j ->> 'org_id')::uuid))
    when 'invoice'      then _invoice_branch(nullif(j ->> 'invoice_id', '')::uuid)
    when 'quotation'    then _quotation_branch(nullif(j ->> 'quotation_id', '')::uuid)
    when 'bill'         then _bill_branch(nullif(j ->> 'bill_id', '')::uuid)
    when 'project'      then _project_branch(nullif(j ->> 'project_id', '')::uuid)
    when 'billing'      then _billing_branch(nullif(j ->> 'billing_id', '')::uuid)
    when 'employee'     then _employee_branch(nullif(j ->> 'employee_id', '')::uuid)
  end
$$;

create or replace function branch_scope_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare s uuid[]; k text := tg_argv[0]; b uuid;
begin
  -- fast path: a company where nobody is restricted (the usual case) skips the member lookup
  if not exists (select 1 from org_members m
                  where m.org_id = case when tg_op = 'DELETE' then old.org_id else new.org_id end and m.branch_ids is not null) then
    s := null;
  else
    s := branch_scope();
  end if;
  if s is null then
    if tg_op = 'DELETE' then return old; end if;
    return new;
  end if;
  if tg_op in ('UPDATE', 'DELETE') then
    b := _scope_row_branch(k, to_jsonb(old));
    -- a child whose parent is already gone (cascade) has no branch left to check
    if (b is null and k in ('self', 'self_default')) or (b is not null and not (b = any(s))) then
      raise exception 'branch access denied: this record belongs to a branch outside your access' using errcode = '42501';
    end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  if k = 'self_default' and tg_op = 'INSERT' then        -- projects / employees only (they have branch_id)
    if new.branch_id is null then new.branch_id := _resolve_branch(new.org_id); end if;
  end if;
  b := _scope_row_branch(k, to_jsonb(new));
  if (b is null and k in ('self', 'self_default')) or (b is not null and not (b = any(s))) then
    raise exception 'branch access denied: this record belongs to a branch outside your access' using errcode = '42501';
  end if;
  return new;
end $$;

do $$
declare r record;
begin
  for r in select * from (values
    ('invoices', 'self'), ('quotations', 'self'), ('payments', 'self'), ('bills', 'self'),
    ('journal_entries', 'self'), ('journal_lines', 'self'),
    ('projects', 'self_default'), ('employees', 'self_default'),
    ('invoice_lines', 'invoice'), ('quotation_lines', 'quotation'), ('bill_lines', 'bill'),
    ('project_boq_items', 'project'), ('boq_progress', 'project'), ('progress_billings', 'project'),
    ('progress_billing_lines', 'billing'), ('project_budget_lines', 'project'), ('budget_change_requests', 'project'),
    ('retention_releases', 'project'), ('temp_workers', 'project'),
    ('employee_pay', 'employee'), ('leave_requests', 'employee'), ('employee_project_allocations', 'employee')
  ) as t(tbl, kind) loop
    -- *_zzscope: after enforce_org_id (*_org) and the 0037 branch fill (*_zbranch)
    execute format('create trigger %1$s_zzscope before insert or update or delete on %1$I
                      for each row execute function branch_scope_guard(%2$L)', r.tbl, r.kind);
  end loop;
end $$;

-- ── 5. inter-branch account ─────────────────────────────────────────────
-- like add_commission_accounts (0042): skipped when the key exists; a taken code moves to the next free number
create or replace function add_inter_branch_account(p_org uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_parent uuid; v_code int := 1109;
begin
  if not exists (select 1 from accounts where org_id = p_org) then return; end if;   -- no chart yet
  if exists (select 1 from accounts where org_id = p_org and system_key = 'inter_branch') then return; end if;
  select id into v_parent from accounts where org_id = p_org and code = '11' and is_group;
  while exists (select 1 from accounts where org_id = p_org and code = v_code::text) loop v_code := v_code + 1; end loop;
  insert into accounts (org_id, code, parent_id, name_ar, name_en, type, system_key)
  values (p_org, v_code::text, v_parent, 'جاري الفروع', 'Inter-branch current account', 'asset', 'inter_branch');
end $$;
revoke execute on function add_inter_branch_account(uuid) from public, anon, authenticated;
select add_inter_branch_account(id) from organizations;

-- 0042 seed_org_defaults — new companies also get the inter-branch account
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

-- the other branch of an inter-branch line
alter table journal_lines add column counter_branch_id uuid;
alter table journal_lines add constraint journal_lines_counter_branch_fk
  foreign key (org_id, counter_branch_id) references branches(org_id, id);

-- 0037 gl_post — a line may also name its counter branch (inter-branch lines)
create or replace function gl_post(p_org uuid, p_date date, p_memo text,
                                   p_source_type text, p_source_id uuid, p_lines jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; l jsonb; v_acc uuid; i int := 0;
begin
  insert into journal_entries (org_id, entry_date, memo, source_type, source_id)
  values (p_org, p_date, p_memo, p_source_type, p_source_id) returning id into v_id;

  for l in select * from jsonb_array_elements(p_lines) loop
    if coalesce((l->>'debit')::numeric, 0) = 0 and coalesce((l->>'credit')::numeric, 0) = 0 then
      continue;
    end if;
    v_acc := nullif(l->>'account_id', '')::uuid;
    if v_acc is null then
      select id into v_acc from accounts where org_id = p_org and system_key = l->>'account_key';
      if v_acc is null then raise exception 'system account "%" is not configured', l->>'account_key'; end if;
    end if;
    i := i + 1;
    insert into journal_lines (entry_id, org_id, line_no, account_id, debit, credit, description, project_id, party_type, party_id, branch_id,
                               counter_branch_id)
    values (v_id, p_org, i, v_acc,
            round(coalesce((l->>'debit')::numeric, 0), 2), round(coalesce((l->>'credit')::numeric, 0), 2),
            l->>'description', nullif(l->>'project_id','')::uuid, l->>'party_type', nullif(l->>'party_id','')::uuid,
            nullif(l->>'branch_id','')::uuid, nullif(l->>'counter_branch_id','')::uuid);
  end loop;

  perform _post_entry(v_id);
  return v_id;
end $$;

-- 0037 _reverse_entry — the reversal keeps the counter branch too
create or replace function _reverse_entry(p_entry uuid, p_date date, p_memo text)
returns uuid language plpgsql security definer set search_path = public as $$
declare e journal_entries%rowtype; v_id uuid;
begin
  select * into e from journal_entries where id = p_entry for update;
  if e.status <> 'posted' then raise exception 'only posted entries can be reversed'; end if;

  insert into journal_entries (org_id, entry_date, memo, source_type, source_id, reversal_of, branch_id)
  values (e.org_id, coalesce(p_date, e.entry_date),
          coalesce(p_memo, 'عكس القيد ' || e.number), 'reversal', e.id, e.id, e.branch_id)
  returning id into v_id;

  insert into journal_lines (entry_id, org_id, line_no, account_id, debit, credit, description, project_id, party_type, party_id, branch_id,
                             counter_branch_id)
  select v_id, org_id, line_no, account_id, credit, debit, description, project_id, party_type, party_id, branch_id, counter_branch_id
    from journal_lines where entry_id = p_entry;

  perform _post_entry(v_id);
  update journal_entries set status = 'reversed', reversed_by = v_id where id = p_entry;
  return v_id;
end $$;

-- 0037 _journal_lines_insert — manual lines may name a counter branch (a manual inter-branch transfer)
create or replace function _journal_lines_insert(p_org uuid, p_entry uuid, p_lines jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare l jsonb; i int := 0; v_type text; v_party uuid;
begin
  for l in select * from jsonb_array_elements(p_lines) loop
    i := i + 1;
    v_type := nullif(l->>'party_type', ''); v_party := nullif(l->>'party_id', '')::uuid;
    if (v_type is null) <> (v_party is null) then raise exception 'line %: party type and party go together', i; end if;
    if v_party is not null and not (
         (v_type = 'customer' and exists (select 1 from customers where id = v_party and org_id = p_org)) or
         (v_type = 'vendor'   and exists (select 1 from vendors   where id = v_party and org_id = p_org)) or
         (v_type = 'employee' and exists (select 1 from employees where id = v_party and org_id = p_org))) then
      raise exception 'line %: party not found', i;
    end if;
    insert into journal_lines (entry_id, org_id, line_no, account_id, debit, credit, description, project_id, party_type, party_id, branch_id,
                               counter_branch_id)
    values (p_entry, p_org, i, (l->>'account_id')::uuid,
            round(coalesce((l->>'debit')::numeric,0),2), round(coalesce((l->>'credit')::numeric,0),2),
            l->>'description', nullif(l->>'project_id','')::uuid, v_type, v_party, nullif(l->>'branch_id','')::uuid,
            nullif(l->>'counter_branch_id','')::uuid);
  end loop;
end $$;
revoke execute on function _journal_lines_insert(uuid, uuid, jsonb) from public, anon, authenticated;

-- the pair of inter-branch lines moving p_amount between the voucher's branch (p_from) and
-- the settled document's branch (p_to): a receipt leaves p_from owing p_to, a payment the opposite
create or replace function _inter_branch_pair(p_from uuid, p_to uuid, p_amount numeric, p_receipt boolean, p_desc text)
returns jsonb language sql immutable as $$
  select jsonb_build_array(
    jsonb_build_object('account_key', 'inter_branch', 'branch_id', p_from, 'counter_branch_id', p_to, 'description', p_desc,
                       case when p_receipt then 'credit' else 'debit' end, p_amount),
    jsonb_build_object('account_key', 'inter_branch', 'branch_id', p_to, 'counter_branch_id', p_from, 'description', p_desc,
                       case when p_receipt then 'debit' else 'credit' end, p_amount))
$$;
revoke execute on function _inter_branch_pair(uuid, uuid, numeric, boolean, text) from public, anon, authenticated;

-- 0037 post_payment — a voucher settling an invoice / bill of another branch goes through «جاري الفروع»
-- (cash in the voucher's branch, the receivable / payable in the document's branch, one pair per document)
create or replace function post_payment(p_payment uuid)
returns text language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('finance.approve');
  p payments%rowtype; inv invoices%rowtype; b bills%rowtype;
  v_counter jsonb; v_cash jsonb; v_je uuid; v_memo text;
  v_target uuid; v_pairs jsonb := '[]'::jsonb;
begin
  select * into p from payments where id = p_payment and org_id = v_org for update;
  if not found or p.status <> 'draft' then raise exception 'draft voucher not found'; end if;
  if not exists (select 1 from accounts where id = p.account_id and org_id = v_org and is_cash) then
    raise exception 'voucher account must be a cash/bank account';
  end if;

  -- counter line (the non-cash side)
  case p.purpose
    when 'invoice' then
      select * into inv from invoices where id = p.invoice_id and org_id = v_org for update;
      if not found or inv.status <> 'issued' or inv.doc_type = 'credit_note' then raise exception 'issued invoice required'; end if;
      if p.direction <> 'receipt' then raise exception 'invoice settlement must be a receipt'; end if;
      if p.amount > inv.net_payable - inv.amount_paid then raise exception 'amount exceeds invoice balance (%)', inv.net_payable - inv.amount_paid; end if;
      update invoices set amount_paid = amount_paid + p.amount where id = inv.id;
      v_counter := jsonb_build_object('account_key','ar','party_type','customer','party_id', inv.customer_id,
                                      'project_id', coalesce(p.project_id, inv.project_id));
      v_memo := 'تحصيل فاتورة ' || inv.number;
      v_target := inv.branch_id;
    when 'bill' then
      select * into b from bills where id = p.bill_id and org_id = v_org for update;
      if not found or b.status <> 'posted' then raise exception 'posted bill required'; end if;
      if p.direction <> 'payment' then raise exception 'bill settlement must be a payment'; end if;
      if p.amount > b.net_payable - b.amount_paid then raise exception 'amount exceeds bill balance (%)', b.net_payable - b.amount_paid; end if;
      update bills set amount_paid = amount_paid + p.amount where id = b.id;
      v_counter := jsonb_build_object('account_key','ap','party_type','vendor','party_id', b.vendor_id,
                                      'project_id', coalesce(p.project_id, b.project_id));
      v_memo := 'سداد فاتورة مورد ' || b.number;
      v_target := b.branch_id;
    when 'customer_on_account' then
      if p.customer_id is null then raise exception 'customer required'; end if;
      v_counter := jsonb_build_object('account_key','ar','party_type','customer','party_id', p.customer_id, 'project_id', p.project_id);
      v_memo := 'دفعة على الحساب';
    when 'customer_advance' then
      if p.customer_id is null then raise exception 'customer required'; end if;
      v_counter := jsonb_build_object('account_key','customer_advances','party_type','customer','party_id', p.customer_id, 'project_id', p.project_id);
      v_memo := 'دفعة مقدمة من عميل';
    when 'vendor_on_account' then
      if p.vendor_id is null then raise exception 'vendor required'; end if;
      v_counter := jsonb_build_object('account_key','ap','party_type','vendor','party_id', p.vendor_id, 'project_id', p.project_id);
      v_memo := 'دفعة لمورد على الحساب';
    when 'salaries' then
      v_counter := jsonb_build_object('account_key','salaries_payable');
      v_memo := 'صرف رواتب';
    when 'gosi' then
      v_counter := jsonb_build_object('account_key','gosi_payable');
      v_memo := 'سداد التأمينات الاجتماعية';
    else
      if p.counter_account_id is null then raise exception 'counter account required'; end if;
      v_counter := jsonb_build_object('account_id', p.counter_account_id, 'project_id', p.project_id);
      v_memo := coalesce(p.memo, 'سند');
  end case;

  v_cash := jsonb_build_object('account_id', p.account_id);
  if p.direction = 'receipt' then
    v_cash := v_cash || jsonb_build_object('debit', p.amount);
    v_counter := v_counter || jsonb_build_object('credit', p.amount);
  else
    v_cash := v_cash || jsonb_build_object('credit', p.amount);
    v_counter := v_counter || jsonb_build_object('debit', p.amount);
  end if;

  update payments set number = next_doc_number(v_org, case when p.direction = 'receipt' then 'RV' else 'PV' end, p.branch_id),
                      status = 'posted'
   where id = p_payment returning * into p;
  v_memo := v_memo || ' — ' || p.number || coalesce(' — ' || p.memo, '');

  -- another branch's document: the cash stays in the voucher's branch, the receivable / payable
  -- is cleared in the document's branch, and «جاري الفروع» balances both
  if v_target is not null and v_target is distinct from p.branch_id then
    v_cash := v_cash || jsonb_build_object('branch_id', p.branch_id);
    v_counter := v_counter || jsonb_build_object('branch_id', v_target);
    v_pairs := _inter_branch_pair(p.branch_id, v_target, p.amount, p.direction = 'receipt', v_memo);
  end if;

  v_je := gl_post(v_org, p.payment_date, v_memo, 'payment', p.id,
                  jsonb_build_array(v_cash || jsonb_build_object('description', v_memo))
                  || v_pairs
                  || jsonb_build_array(v_counter || jsonb_build_object('description', v_memo)));
  update payments set journal_entry_id = v_je where id = p_payment;

  perform log_audit(v_org, 'payment.post', 'payment', p_payment::text, jsonb_build_object('number', p.number, 'amount', p.amount));
  perform emit_event(v_org, case when p.direction = 'receipt' then 'payment.received' else 'payment.made' end,
                     'payment', p_payment, jsonb_build_object('number', p.number, 'amount', p.amount, 'purpose', p.purpose,
                                                              'invoice_id', p.invoice_id, 'bill_id', p.bill_id));
  return p.number;
end $$;

-- «أرصدة جاري الفروع»: branch × counter branch (posted, up to p_to). balance > 0: the counter
-- branch owes this branch. Every pair (A, B) mirrors (B, A); the whole matrix nets to zero.
create or replace function inter_branch_balances(p_to date default null)
returns table (branch_id uuid, branch_code text, branch_name_ar text, branch_name_en text,
               counter_branch_id uuid, counter_code text, counter_name_ar text, counter_name_en text, balance numeric)
language sql stable security invoker set search_path = public as $$
  select l.branch_id, b.code, b.name_ar, b.name_en, l.counter_branch_id, c.code, c.name_ar, c.name_en, sum(l.debit - l.credit)
    from journal_lines l
    join journal_entries e on e.id = l.entry_id
    join accounts a on a.id = l.account_id and a.system_key = 'inter_branch'
    left join branches b on b.id = l.branch_id
    left join branches c on c.id = l.counter_branch_id
   where e.org_id = current_org_id() and e.status in ('posted','reversed')
     and e.entry_date <= coalesce(p_to, '9999-12-31')
   group by 1, 2, 3, 4, 5, 6, 7, 8
  having sum(l.debit - l.credit) <> 0
   order by 2, 6
$$;

-- every branch's books balance on their own: debit = credit per branch (posted, up to p_to)
create or replace function branch_balance_check(p_to date default null)
returns table (branch_id uuid, code text, name_ar text, name_en text, debit numeric, credit numeric, difference numeric, balanced boolean)
language sql stable security invoker set search_path = public as $$
  select b.id, b.code, b.name_ar, b.name_en, sum(l.debit), sum(l.credit), sum(l.debit) - sum(l.credit), sum(l.debit) = sum(l.credit)
    from journal_lines l
    join journal_entries e on e.id = l.entry_id
    join branches b on b.id = l.branch_id
   where e.org_id = current_org_id() and e.status in ('posted','reversed')
     and e.entry_date <= coalesce(p_to, '9999-12-31')
   group by b.id, b.code, b.name_ar, b.name_en
   order by b.is_default desc, b.code
$$;

-- ── 6. payroll by employee branch ───────────────────────────────────────
-- 0033 _payroll_write_snapshot — every share keeps the branch it is posted to: the previous
-- snapshot's (redistribution), the run's journal branch (legacy runs, posted on one branch),
-- else the employee's branch, else the company default
create or replace function _payroll_write_snapshot(p_run uuid, p_kind text, p_je uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare r payroll_runs%rowtype; v_flag boolean; v_id uuid; v_ver int; v_prev uuid; v_legacy uuid; v_def uuid;
begin
  select * into r from payroll_runs where id = p_run;
  select labour_cost_to_projects into v_flag from payroll_settings where org_id = r.org_id;
  select coalesce(max(version), 0) + 1 into v_ver from payroll_allocation_snapshots where run_id = p_run;
  select id into v_prev from payroll_allocation_snapshots where run_id = p_run and is_current;
  if p_kind = 'legacy' then
    select branch_id into v_legacy from journal_entries where id = coalesce(p_je, r.journal_entry_id);
  end if;
  v_def := default_branch_id(r.org_id);
  update payroll_allocation_snapshots set is_current = false where run_id = p_run and is_current;
  insert into payroll_allocation_snapshots (org_id, run_id, version, kind, alloc_date, journal_entry_id)
  values (r.org_id, p_run, v_ver, p_kind, r.period_end, p_je) returning id into v_id;
  insert into payroll_line_allocations (org_id, snapshot_id, run_id, line_id, employee_id, project_id, account_key, pct, amount, gosi_amount, branch_id)
  select r.org_id, v_id, p_run, l.id, l.employee_id, s.share_project, s.share_account, s.share_pct, s.share_amount, s.share_gosi,
         coalesce((select a.branch_id from payroll_line_allocations a where a.snapshot_id = v_prev and a.line_id = l.id limit 1),
                  v_legacy, e.branch_id, v_def)
    from payroll_lines l
    join employees e on e.id = l.employee_id
   cross join lateral _payroll_line_shares(l.id, r.period_end, p_kind <> 'legacy', v_flag) s
   where l.run_id = p_run;
  return v_id;
end $$;
revoke execute on function _payroll_write_snapshot(uuid, text, uuid) from public, anon, authenticated;

-- 0033 post_payroll — expense lines per (account, project, branch); the payable / GOSI / advance
-- credits per branch from the lines of that branch's employees. Same totals as before.
create or replace function post_payroll(p_run uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('payroll.approve');
  r payroll_runs%rowtype; v_lines jsonb := '[]'::jsonb; x record; v_je uuid; v_kind text; v_snap uuid;
begin
  select * into r from payroll_runs where id = p_run and org_id = v_org for update;
  if not found or r.status <> 'approved' then raise exception 'approved payroll run not found'; end if;
  v_kind := case r.run_type when 'overtime' then 'عمل إضافي' when 'bonus' then 'مكافآت' when 'other' then coalesce(r.title, 'مسيّر إضافي') else 'رواتب' end;

  v_snap := _payroll_write_snapshot(p_run, 'post', null);
  for x in select a.account_key as acc, a.project_id, a.branch_id, sum(a.amount) amt, sum(a.gosi_amount) gosi
             from payroll_line_allocations a join branches b on b.id = a.branch_id
            where a.snapshot_id = v_snap
            group by 1, 2, 3, b.is_default, b.code order by 1, 2, b.is_default desc, b.code loop
    v_lines := v_lines
      || jsonb_build_object('account_key', x.acc, 'debit', x.amt, 'project_id', x.project_id, 'branch_id', x.branch_id, 'description', v_kind || ' ' || r.period)
      || jsonb_build_object('account_key', 'gosi_expense', 'debit', x.gosi, 'project_id', x.project_id, 'branch_id', x.branch_id, 'description', 'تأمينات ' || r.period);
  end loop;
  for x in select a.branch_id, sum(l.gosi_employee + l.gosi_employer) gosi, sum(l.advance_deduction) adv, sum(l.net) net
             from payroll_lines l
             join (select distinct line_id, branch_id from payroll_line_allocations where snapshot_id = v_snap) a on a.line_id = l.id
             join branches b on b.id = a.branch_id
            where l.run_id = p_run
            group by a.branch_id, b.is_default, b.code order by b.is_default desc, b.code loop
    v_lines := v_lines
      || jsonb_build_object('account_key','gosi_payable','credit', x.gosi, 'branch_id', x.branch_id, 'description', 'تأمينات ' || r.period)
      || jsonb_build_object('account_key','employee_advances','credit', x.adv, 'branch_id', x.branch_id, 'description', 'استرداد سلف ' || r.period)
      || jsonb_build_object('account_key','salaries_payable','credit', x.net, 'branch_id', x.branch_id, 'description', 'صافي ' || v_kind || ' ' || r.period);
  end loop;

  v_je := gl_post(v_org, r.period_end, 'مسيّر ' || v_kind || ' ' || r.period || ' — ' || r.number, 'payroll', r.id, v_lines);
  update payroll_allocation_snapshots set journal_entry_id = v_je where id = v_snap;
  update payroll_runs set status = 'posted', journal_entry_id = v_je where id = p_run;
  perform log_audit(v_org, 'payroll.post', 'payroll_run', p_run::text, jsonb_build_object('net', r.total_net));
  perform emit_event(v_org, 'payroll.posted', 'payroll_run', p_run,
                     jsonb_build_object('period', r.period, 'net', r.total_net, 'employees', r.employees_count));
  return v_je;
end $$;

-- 0033 redistribute_payroll_run — the difference per (account, project, branch); a line keeps the
-- branch it was posted to (current snapshot, else the run's journal branch), so each branch nets to zero
create or replace function redistribute_payroll_run(p_run uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('payroll.approve');
  r payroll_runs%rowtype; v_flag boolean; v_lines jsonb := '[]'::jsonb; x record; v_je uuid; v_n int := 0;
  v_nil constant uuid := '00000000-0000-0000-0000-000000000000';
  v_jb uuid;
begin
  select * into r from payroll_runs where id = p_run and org_id = v_org for update;
  if not found or r.status <> 'posted' then raise exception 'posted payroll run not found'; end if;
  select labour_cost_to_projects into v_flag from payroll_settings where org_id = v_org;
  select branch_id into v_jb from journal_entries where id = r.journal_entry_id;

  for x in
    with lb as (
      select l.id as line_id,
             coalesce((select a.branch_id from payroll_line_allocations a join payroll_allocation_snapshots s on s.id = a.snapshot_id
                        where s.run_id = p_run and s.is_current and a.line_id = l.id limit 1), v_jb) as br
        from payroll_lines l where l.run_id = p_run),
    split as (
      select s.*, lb.br from payroll_lines l
        join lb on lb.line_id = l.id
       cross join lateral _payroll_line_shares(l.id, r.period_end, true, v_flag) s
       where l.run_id = p_run),
    target as (
      select acc, prj, br, sum(v) v from (
        select share_account acc, share_project prj, br, share_amount v from split
        union all
        select 'gosi_expense', share_project, br, share_gosi from split) t
       group by 1, 2, 3),
    posted as (
      select a.system_key acc, jl.project_id prj, jl.branch_id br, sum(jl.debit - jl.credit) v
        from journal_entries je
        join journal_lines jl on jl.entry_id = je.id
        join accounts a on a.id = jl.account_id
       where je.org_id = v_org and je.source_type = 'payroll' and je.source_id = p_run
         and je.status in ('posted', 'reversed')
         and a.system_key in ('salaries_expense', 'cost_labour', 'gosi_expense')
       group by 1, 2, 3)
    select coalesce(t.acc, p.acc) acc, coalesce(t.prj, p.prj) prj, coalesce(t.br, p.br) br, coalesce(t.v, 0) - coalesce(p.v, 0) d
      from target t
      full join posted p on p.acc = t.acc and coalesce(p.prj, v_nil) = coalesce(t.prj, v_nil) and p.br = t.br
     order by 1, 2, 3
  loop
    if x.d = 0 then continue; end if;
    v_n := v_n + 1;
    v_lines := v_lines || jsonb_build_object('account_key', x.acc, 'project_id', x.prj, 'branch_id', x.br,
                 'debit', greatest(x.d, 0), 'credit', greatest(-x.d, 0),
                 'description', 'إعادة توزيع ' || case when x.acc = 'gosi_expense' then 'تأمينات ' else 'رواتب ' end || r.period);
  end loop;
  if v_n = 0 then return null; end if;

  if exists (select 1 from fiscal_periods where org_id = v_org and status = 'closed'
              and r.period_end between start_date and end_date) then
    raise exception 'payroll cost cannot be redistributed: the period is closed for %', r.period_end;
  end if;

  -- runs posted before allocations existed: keep what was posted as version 1
  if not exists (select 1 from payroll_allocation_snapshots where run_id = p_run) then
    perform _payroll_write_snapshot(p_run, 'legacy', r.journal_entry_id);
  end if;
  v_je := gl_post(v_org, r.period_end, 'إعادة توزيع تكلفة مسيّر ' || r.period || ' — ' || r.number, 'payroll', r.id, v_lines);
  perform _payroll_write_snapshot(p_run, 'redistribution', v_je);
  perform log_audit(v_org, 'payroll.redistribute', 'payroll_run', p_run::text, jsonb_build_object('journal', v_je));
  perform emit_event(v_org, 'payroll.redistributed', 'payroll_run', p_run, jsonb_build_object('period', r.period, 'journal', v_je));
  return v_je;
end $$;

-- ── 7. security-definer reads, confined to the caller's branches ─────────
-- 0037 lookup_projects + the scope
create or replace function lookup_projects()
returns table (id uuid, code text, name_ar text, name_en text, customer_id uuid, status text, retention_pct numeric, branch_id uuid)
language sql stable security definer set search_path = public as $$
  select p.id, p.code, p.name_ar, p.name_en, p.customer_id, p.status, p.retention_pct, p.branch_id from projects p
   where p.org_id = current_org_id()
     and (has_perm('projects.view') or has_perm('sales.view') or has_perm('finance.view') or has_perm('accounting.view')
          or has_perm('hr.view') or has_perm('payroll.view'))
     and ((select branch_scope()) is null or coalesce(p.branch_id, (select current_default_branch())) = any((select branch_scope())::uuid[]))
   order by p.code
$$;

-- 0014 lookup_employees + the scope
create or replace function lookup_employees()
returns table (id uuid, code text, first_name_ar text, last_name_ar text, status text)
language sql stable security definer set search_path = public as $$
  select e.id, e.code, e.first_name_ar, e.last_name_ar, e.status from employees e
   where e.org_id = current_org_id()
     and (has_perm('hr.view') or has_perm('payroll.view') or has_perm('accounting.view') or has_perm('finance.view'))
     and ((select branch_scope()) is null or coalesce(e.branch_id, (select current_default_branch())) = any((select branch_scope())::uuid[]))
   order by e.code
$$;

-- 0034 projects_health_summary + the scope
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
     and ((select branch_scope()) is null or coalesce(p.branch_id, (select current_default_branch())) = any((select branch_scope())::uuid[]))
   group by p.id
$$;

-- 0040 dashboard_finance — every figure from the caller's branches (v_scope null = the whole company);
-- for a restricted user the payroll estimate is the net of their branches' employees in that run
create or replace function dashboard_finance(p_weeks int default 13)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_org uuid := current_org_id();
  v_today date := local_today();
  v_weeks int := least(greatest(coalesce(p_weeks, 13), 1), 26);
  v_end date;
  v_acc boolean; v_sales boolean; v_fin boolean; v_pay boolean;
  v_qfrom date; v_qto date;
  v_payroll numeric; v_payroll_period text; v_run uuid;
  v_scope uuid[] := branch_scope(); v_def uuid;
  r jsonb := '{}'::jsonb;
begin
  if v_org is null then return null; end if;
  v_def := default_branch_id(v_org);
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
       where e.org_id = v_org and a.org_id = v_org and a.is_cash and e.status in ('posted','reversed') and e.entry_date <= v_today
         and (v_scope is null or l.branch_id = any(v_scope))));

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
           and (v_scope is null or l.branch_id = any(v_scope))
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
                 and issue_date <= v_today and net_payable - amount_paid > 0
                 and (v_scope is null or branch_id = any(v_scope))) i));
    r := r || jsonb_build_object('top_overdue', coalesce((
      select jsonb_agg(x order by (x ->> 'amount')::numeric desc, x ->> 'name_ar')
        from (select jsonb_build_object('customer_id', c.id, 'name_ar', c.name_ar, 'name_en', c.name_en,
                                        'amount', round(sum(i.net_payable - i.amount_paid), 2), 'invoices', count(*),
                                        'oldest_days', max(v_today - coalesce(i.due_date, i.issue_date))) as x
                from invoices i join customers c on c.id = i.customer_id
               where i.org_id = v_org and i.status = 'issued' and i.doc_type <> 'credit_note'
                 and i.net_payable - i.amount_paid > 0 and coalesce(i.due_date, i.issue_date) < v_today
                 and (v_scope is null or i.branch_id = any(v_scope))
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
                 and net_payable - amount_paid > 0
                 and (v_scope is null or branch_id = any(v_scope))) b));
  end if;

  -- VAT for the current quarter (ZATCA quarterly filing): output on issued invoices − input on posted bills
  if v_acc or (v_sales and v_fin) then
    v_qfrom := date_trunc('quarter', v_today)::date;
    v_qto := (date_trunc('quarter', v_today) + interval '3 months - 1 day')::date;
    r := r || jsonb_build_object('vat', (
      select jsonb_build_object('from', v_qfrom, 'to', v_qto, 'output', o.v, 'input', i.v, 'payable', o.v - i.v)
        from (select round(coalesce(sum(case when doc_type = 'credit_note' then -vat_amount else vat_amount end), 0), 2) as v
                from invoices where org_id = v_org and status = 'issued' and issue_date between v_qfrom and v_today
                 and (v_scope is null or branch_id = any(v_scope))) o,
             (select round(coalesce(sum(vat_amount), 0), 2) as v
                from bills where org_id = v_org and status = 'posted' and bill_date between v_qfrom and v_today
                 and (v_scope is null or branch_id = any(v_scope))) i));
  end if;

  -- the payroll estimate: net of the latest approved / posted regular run
  if v_pay then
    select id, total_net, period into v_run, v_payroll, v_payroll_period
      from payroll_runs where org_id = v_org and run_type = 'regular' and status in ('approved','posted')
     order by period desc limit 1;
    if v_scope is not null and v_run is not null then
      select coalesce(sum(l.net), 0) into v_payroll
        from payroll_lines l join employees e on e.id = l.employee_id
       where l.run_id = v_run and coalesce(e.branch_id, v_def) = any(v_scope);
    end if;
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
           and (v_scope is null or branch_id = any(v_scope))
         group by 1),
      ap as (
        select greatest(0, (coalesce(due_date, bill_date) - v_today) / 7) as k, sum(net_payable - amount_paid) as amt
          from bills where org_id = v_org and status = 'posted'
           and net_payable - amount_paid > 0 and coalesce(due_date, bill_date) <= v_end
           and (v_scope is null or branch_id = any(v_scope))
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

-- 0040 dashboard_projects — the caller's branches' projects, and only their branches' invoices,
-- ledger lines and draft billings
create or replace function dashboard_projects()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id(); v_today date := local_today(); v_scope uuid[] := branch_scope(); v_def uuid;
begin
  if v_org is null or not (has_perm('projects.view') or has_perm('accounting.view')) then return null; end if;
  v_def := default_branch_id(v_org);
  return jsonb_build_object('as_of', v_today,
    'projects', coalesce((
      with p as (select * from projects where org_id = v_org and status <> 'closed'
                   and (v_scope is null or coalesce(branch_id, v_def) = any(v_scope))),
      boq as (
        select project_id, coalesce(sum(amount) filter (where variation_no is not null), 0) as var,
               coalesce(sum(round(opening_billed_qty * unit_price, 2)), 0) as opening
          from project_boq_items where project_id in (select id from p) group by project_id),
      inv as (
        select project_id,
               sum(case when doc_type = 'credit_note' then -subtotal else subtotal end) as invoiced,
               sum(case when doc_type = 'credit_note' then 0 else amount_paid end) as collected,
               sum(case when doc_type = 'credit_note' then 0 else greatest(net_payable - amount_paid, 0) end) as receivable
          from invoices where org_id = v_org and status = 'issued' and project_id in (select id from p)
           and (v_scope is null or branch_id = any(v_scope)) group by project_id),
      gl as (
        select l.project_id,
               sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end) as revenue,
               sum(case when a.type = 'expense' then l.debit - l.credit else 0 end) as cost
          from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
         where e.org_id = v_org and e.status in ('posted','reversed') and l.project_id in (select id from p)
           and (v_scope is null or l.branch_id = any(v_scope))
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
       where b.org_id = v_org and b.status = 'draft'
         and (v_scope is null or coalesce(p.branch_id, v_def) = any(v_scope))), '[]'::jsonb));
end $$;

-- 0040 dashboard_hr — the caller's branches' employees (NULL branch = default branch); for a
-- restricted user the payroll cost of each run is the sum of their branches' lines
create or replace function dashboard_hr()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_org uuid := current_org_id(); v_today date := local_today();
  v_ms date; v_me date; v_ws date; v_we date;
  v_scope uuid[] := branch_scope(); v_def uuid;
  r jsonb;
begin
  if v_org is null or not has_perm('hr.view') then return null; end if;
  v_def := default_branch_id(v_org);
  v_ms := date_trunc('month', v_today)::date;
  v_me := (v_ms + interval '1 month - 1 day')::date;
  v_ws := v_today - extract(dow from v_today)::int;      -- the Saudi week: Sunday … Saturday
  v_we := v_ws + 6;

  with e as (
    select * from employees where org_id = v_org and status <> 'terminated' and hire_date <= v_today
       and (termination_date is null or termination_date >= v_today)
       and (v_scope is null or coalesce(branch_id, v_def) = any(v_scope)))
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
    'joiners', (select count(*) from employees where org_id = v_org and hire_date between v_ms and v_me
                  and (v_scope is null or coalesce(branch_id, v_def) = any(v_scope))),
    'leavers', (select count(*) from employees where org_id = v_org and termination_date between v_ms and v_me
                  and (v_scope is null or coalesce(branch_id, v_def) = any(v_scope))),
    'leave_today', (select count(distinct l.employee_id) from leave_requests l join employees e on e.id = l.employee_id
                     where l.org_id = v_org and l.status = 'approved' and v_today between l.start_date and l.end_date
                       and (v_scope is null or coalesce(e.branch_id, v_def) = any(v_scope))),
    'leave_week', (select count(distinct l.employee_id) from leave_requests l join employees e on e.id = l.employee_id
                    where l.org_id = v_org and l.status = 'approved' and l.start_date <= v_we and l.end_date >= v_ws
                      and (v_scope is null or coalesce(e.branch_id, v_def) = any(v_scope))),
    'on_leave', coalesce((
      select jsonb_agg(jsonb_build_object('employee_id', e.id, 'name_ar', e.first_name_ar || ' ' || e.last_name_ar,
                                          'name_en', nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), ''),
                                          'leave_type', l.leave_type, 'start_date', l.start_date, 'end_date', l.end_date,
                                          'today', v_today between l.start_date and l.end_date)
                       order by l.start_date, e.first_name_ar)
        from leave_requests l join employees e on e.id = l.employee_id
       where l.org_id = v_org and l.status = 'approved' and l.start_date <= v_we and l.end_date >= v_ws
         and (v_scope is null or coalesce(e.branch_id, v_def) = any(v_scope))), '[]'::jsonb),
    'documents', coalesce((
      select jsonb_agg(x order by (x ->> 'expiry')::date, x ->> 'name_ar')
        from (select jsonb_build_object('employee_id', e.id, 'name_ar', e.first_name_ar || ' ' || e.last_name_ar,
                                        'name_en', nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), ''),
                                        'doc', d.doc, 'expiry', d.exp, 'days_left', d.exp - v_today) as x
                from employees e
               cross join lateral (values ('id', e.id_expiry), ('passport', e.passport_expiry),
                                          ('contract', case when e.contract_type = 'limited' then e.contract_end_date end)) d(doc, exp)
               where e.org_id = v_org and e.status <> 'terminated' and d.exp is not null and d.exp <= v_today + 30
                 and (v_scope is null or coalesce(e.branch_id, v_def) = any(v_scope))) t), '[]'::jsonb));

  -- payroll cost: the last 6 regular runs (payroll.view)
  if has_perm('payroll.view') then
    if v_scope is null then
      r := r || jsonb_build_object('payroll', coalesce((
        select jsonb_agg(jsonb_build_object('period', period, 'status', status, 'employees', employees_count,
                                            'gross', total_gross, 'net', total_net, 'gosi_employer', total_gosi_employer,
                                            'cost', total_gross + total_gosi_employer)
                         order by period)
          from (select * from payroll_runs where org_id = v_org and run_type = 'regular' order by period desc limit 6) x), '[]'::jsonb));
    else
      r := r || jsonb_build_object('payroll', coalesce((
        select jsonb_agg(jsonb_build_object('period', x.period, 'status', x.status, 'employees', s.n,
                                            'gross', s.gross, 'net', s.net, 'gosi_employer', s.gosi,
                                            'cost', s.gross + s.gosi)
                         order by x.period)
          from (select * from payroll_runs where org_id = v_org and run_type = 'regular' order by period desc limit 6) x
          cross join lateral (
            select count(*)::int as n, coalesce(sum(l.gross), 0) as gross, coalesce(sum(l.net), 0) as net,
                   coalesce(sum(l.gosi_employer), 0) as gosi
              from payroll_lines l join employees e on e.id = l.employee_id
             where l.run_id = x.id and coalesce(e.branch_id, v_def) = any(v_scope)) s), '[]'::jsonb));
    end if;
  end if;
  return r;
end $$;

-- 0042 attention_items — counts and amounts from the caller's branches only; the company-wide
-- «payroll not allocated» item is left out for a restricted user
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

-- 0036 global_search — every kind is confined to the caller's branches ($6 = scope, null = all;
-- $7 = the default branch for projects / employees without one); payroll runs (company totals) are
-- searched by unrestricted users only
create or replace function global_search(p_q text, p_limit int default 20)
returns table (kind text, id uuid, title text, subtitle text, link text, rank numeric)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_org  uuid := current_org_id();
  v_lim  int := least(greatest(coalesce(p_limit, 20), 1), 50);
  v_q    text := btrim(regexp_replace(public.ar_norm(coalesce(p_q, '')), '\s+', ' ', 'g'));
  v_esc  text;
  v_all  text[];        -- every word must appear (words under 3 letters: as a word start)
  v_p2   text;          -- short number typed without zeros: "2" → "%00002%"
  v_word text;          -- the whole query as whole words: "% inv-00002 %"
  v_mods text[];
  v_sql  text := '';
  v_scope uuid[] := public.branch_scope();
  v_def  uuid := public.current_default_branch();
  k      record;
begin
  if v_org is null or v_q = '' then return; end if;
  v_esc := replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_');
  if length(v_q) >= 2 then                           -- a single character: document numbers only
    select array_agg(case when length(w) < 3 then '% ' || w || '%' else '%' || w || '%' end)
      into v_all from unnest(string_to_array(v_esc, ' ')) w;
  end if;
  if v_q ~ '^[0-9]{1,4}$' then v_p2 := '%' || lpad(v_q, 5, '0') || '%'; end if;
  if length(v_q) >= 2 then v_word := '% ' || v_esc || ' %'; end if;
  if v_all is null and v_p2 is null then return; end if;

  select coalesce(array_agg(module_key), '{}') into v_mods from org_modules where org_id = v_org and enabled;

  for k in
    select * from (values
      ('customer', 'sales', 'sales.view', 'customers y',
       'gs_hay(y.code, y.name_ar, y.name_en, y.vat_number, y.phone, y.cr_number)',
       'customers x',
       'x.name_ar', $s$concat_ws(' · ', x.code, x.name_en, x.vat_number, x.phone)$s$,
       $s$'/sales/customers?open=' || x.id$s$,
       $s$gs_rank($1, array[x.code, x.vat_number, x.phone, x.cr_number], gs_tail(x.code), x.name_ar || ' ' || coalesce(x.name_en, ''))$s$,
       'true'),
      ('vendor', 'finance', 'finance.view', 'vendors y',
       'gs_hay(y.code, y.name_ar, y.name_en, y.vat_number, y.phone, y.cr_number)',
       'vendors x',
       'x.name_ar', $s$concat_ws(' · ', x.code, x.name_en, x.vat_number, x.phone)$s$,
       $s$'/finance/vendors?open=' || x.id$s$,
       $s$gs_rank($1, array[x.code, x.vat_number, x.phone, x.cr_number], gs_tail(x.code), x.name_ar || ' ' || coalesce(x.name_en, ''))$s$,
       'true'),
      ('project', 'projects', 'projects.view', 'projects y',
       'gs_hay(y.code, y.name_ar, y.name_en, y.contract_no)',
       'projects x',
       'x.name_ar', $s$concat_ws(' · ', x.code, x.name_en, x.contract_no)$s$,
       $s$'/projects/' || x.id$s$,
       $s$gs_rank($1, array[x.code, x.contract_no], gs_tail(x.code), x.name_ar || ' ' || coalesce(x.name_en, ''))$s$,
       '($6::uuid[] is null or coalesce(y.branch_id, $7) = any($6))'),
      ('progress_billing', 'projects', 'projects.view', 'progress_billings y join projects yp on yp.id = y.project_id',
       $s$gs_hay('مستخلص ' || y.billing_no, yp.code, yp.name_ar, yp.name_en)$s$,
       'progress_billings x join projects p on p.id = x.project_id',
       $s$'مستخلص ' || x.billing_no || ' — ' || p.name_ar$s$, $s$concat_ws(' · ', p.code, x.period_to::text)$s$,
       $s$'/projects/' || p.id || '/billing/' || x.id$s$,
       $s$gs_rank($1, array['مستخلص ' || x.billing_no], x.billing_no::text, 'مستخلص ' || x.billing_no || ' ' || p.name_ar)$s$,
       '($6::uuid[] is null or coalesce(yp.branch_id, $7) = any($6))'),
      ('invoice', 'sales', 'sales.view', 'invoices y',
       'gs_hay(y.number)',
       'invoices x left join customers cu on cu.id = x.customer_id',
       'x.number',
       $s$concat_ws(' · ', case x.doc_type when 'credit_note' then 'إشعار دائن' when 'debit_note' then 'إشعار مدين' else 'فاتورة' end,
                   cu.name_ar, x.issue_date::text, to_char(x.total, 'FM999,999,999,990.00'))$s$,
       $s$'/sales/invoices/' || x.id$s$,
       $s$gs_rank($1, array[x.number], gs_tail(x.number), x.number)$s$,
       '($6::uuid[] is null or y.branch_id = any($6))'),
      ('quotation', 'sales', 'sales.view', 'quotations y',
       'gs_hay(y.number, y.title, y.prospect_name, y.prospect_vat, y.prospect_phone)',
       'quotations x left join customers cu on cu.id = x.customer_id',
       $s$coalesce(x.number || ' — ', '') || x.title$s$,
       $s$concat_ws(' · ', coalesce(cu.name_ar, x.prospect_name), x.issue_date::text, to_char(x.total, 'FM999,999,999,990.00'))$s$,
       $s$'/sales/quotations/' || x.id$s$,
       $s$gs_rank($1, array[x.number, x.prospect_vat, x.prospect_phone], gs_tail(x.number), x.title)$s$,
       '($6::uuid[] is null or y.branch_id = any($6))'),
      ('bill', 'finance', 'finance.view', 'bills y',
       'gs_hay(y.number, y.vendor_ref)',
       'bills x join vendors ve on ve.id = x.vendor_id',
       $s$coalesce(x.number, 'مسودة') || coalesce(' (' || x.vendor_ref || ')', '')$s$,
       $s$concat_ws(' · ', ve.name_ar, x.bill_date::text, to_char(x.total, 'FM999,999,999,990.00'))$s$,
       $s$'/finance/bills/' || x.id$s$,
       $s$gs_rank($1, array[x.number, x.vendor_ref], gs_tail(x.number), coalesce(x.number, x.vendor_ref))$s$,
       '($6::uuid[] is null or y.branch_id = any($6))'),
      ('journal', 'accounting', 'accounting.view', 'journal_entries y',
       'gs_hay(y.number, y.memo)',
       'journal_entries x',
       $s$coalesce(x.number, 'مسودة') || coalesce(' — ' || x.memo, '')$s$,
       $s$concat_ws(' · ', x.entry_date::text, to_char(x.total, 'FM999,999,999,990.00'))$s$,
       $s$'/accounting/journals/' || x.id$s$,
       $s$gs_rank($1, array[x.number], gs_tail(x.number), coalesce(x.memo, x.number))$s$,
       '($6::uuid[] is null or y.branch_id = any($6) or exists (select 1 from journal_lines yl where yl.entry_id = y.id and yl.branch_id = any($6)))'),
      ('payroll_run', 'payroll', 'payroll.view', 'payroll_runs y',
       'gs_hay(y.number, y.period)',
       'payroll_runs x',
       $s$coalesce(x.number, 'مسودة') || ' — ' || x.period$s$,
       $s$concat_ws(' · ', x.employees_count || ' موظف', to_char(x.total_net, 'FM999,999,999,990.00'))$s$,
       $s$'/payroll/' || x.id$s$,
       $s$gs_rank($1, array[x.number, x.period], gs_tail(x.number), x.period)$s$,
       '$6::uuid[] is null'),
      ('employee', 'hr', 'hr.view', 'employees y',
       'gs_hay(y.code, y.first_name_ar, y.last_name_ar, y.first_name_en, y.last_name_en, y.national_id, y.phone)',
       'employees x',
       $s$x.first_name_ar || ' ' || x.last_name_ar$s$,
       $s$concat_ws(' · ', x.code, nullif(concat_ws(' ', x.first_name_en, x.last_name_en), ''), x.job_title)$s$,
       $s$'/hr/employees?open=' || x.id$s$,
       $s$gs_rank($1, array[x.code, x.national_id, x.phone], gs_tail(x.code),
                  x.first_name_ar || ' ' || x.last_name_ar || ' ' || coalesce(x.first_name_en, '') || ' ' || coalesce(x.last_name_en, ''))$s$,
       '($6::uuid[] is null or coalesce(y.branch_id, $7) = any($6))')
    ) as c(kind, module, perm, src, hay, rel, title, subtitle, link, rank, scope)
  loop
    continue when not (k.module = any (v_mods) and has_perm(k.perm));
    v_sql := v_sql || case when v_sql = '' then '' else ' union all ' end || format(
      $f$(select %L::text, x.id, %s, %s, %s, %s
            from %s
           where x.id in ((select y.id from %s where y.org_id = $4 and %s and (%s or %s like $2) limit 300)
                          union
                          (select y.id from %s where y.org_id = $4 and %s and %s like $3 limit 300))
           order by 6 desc, 3 limit $5)$f$,
      k.kind, k.title, k.subtitle, k.link, k.rank, k.rel,
      k.src, k.scope, coalesce((select string_agg(format('%s like %L', k.hay, w), ' and ') from unnest(v_all) w), 'false'), k.hay,
      k.src, k.scope, k.hay);
  end loop;
  if v_sql = '' then return; end if;

  return query execute 'select * from (' || v_sql || ') r(kind, id, title, subtitle, link, rank) order by 6 desc, 3 limit $5'
    using v_q, v_p2, v_word, v_org, v_lim, v_scope, v_def;
end $$;

-- ── 8. grants ───────────────────────────────────────────────────────────
revoke execute on function _scope_row_branch(text, jsonb) from public, anon, authenticated;
revoke execute on function branch_scope_guard() from public, anon, authenticated;
revoke execute on function org_members_branch_check() from public, anon, authenticated;
revoke execute on function branches_scope_cleanup() from public, anon, authenticated;
-- the policies call these as the signed-in user
revoke execute on function branch_scope() from public, anon;
revoke execute on function branch_allowed(uuid) from public, anon;
revoke execute on function current_default_branch() from public, anon;
revoke execute on function _invoice_branch(uuid) from public, anon;
revoke execute on function _quotation_branch(uuid) from public, anon;
revoke execute on function _bill_branch(uuid) from public, anon;
revoke execute on function _project_branch(uuid) from public, anon;
revoke execute on function _employee_branch(uuid) from public, anon;
revoke execute on function _billing_branch(uuid) from public, anon;
revoke execute on function set_member_branches(uuid, uuid[]) from public, anon;
revoke execute on function inter_branch_balances(date) from public, anon;
revoke execute on function branch_balance_check(date) from public, anon;
grant execute on function branch_scope(), branch_allowed(uuid), current_default_branch(),
  _invoice_branch(uuid), _quotation_branch(uuid), _bill_branch(uuid), _project_branch(uuid), _employee_branch(uuid), _billing_branch(uuid),
  set_member_branches(uuid, uuid[]), inter_branch_balances(date), branch_balance_check(date)
  to authenticated, service_role;
