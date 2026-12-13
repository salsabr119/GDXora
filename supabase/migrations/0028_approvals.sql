-- GDXora · 0028 — Approval workflow: prepare → review → approve → post
--  • one generic engine for any document: approval_requests (one per
--    submission of a document) made of approval_steps (who must decide),
--    with every action kept in approval_events; nothing is ever deleted, so
--    a document's approval history survives rejections and resubmissions
--  • a step is decided by the holder of a permission (approver_perm) or by a
--    named employee's login (approver_employee_id → employees.user_id, or the
--    company member with the employee's e-mail). Steps with the same step_no
--    run in parallel; a later step_no waits for the earlier ones. Holders of
--    approvals.override (the owner always) decide person steps on anyone's
--    behalf — needed where a department has no manager yet
--  • nobody decides a request they submitted themselves (they withdraw it
--    instead) — except the company owner, whose own approvals are flagged
--    self_approval in the steps and the history (small companies where the
--    owner both prepares and approves)
--  • per company and per document type the workflow is on or off
--    (approval_settings; off unless the company turns it on in Settings)
--  • wired now: progress billings (one finance step) and payroll runs (one
--    parallel step per department, decided by that department's manager);
--    invoices and vendor bills only need a branch in _approval_doc() and
--    _approval_build_steps() plus their guards
--  • the document stays a draft throughout: while a request is pending (or
--    approved and not yet carried out) the draft is locked; a rejection with
--    its reason unlocks it; invoicing a billing / approving a payroll run is
--    refused until the request is approved

-- ── permissions ─────────────────────────────────────────────────────────
insert into permissions (key, module, name_ar, name_en) values
  ('approvals.view',     'approvals', 'عرض الاعتمادات المطلوبة مني',          'View approvals waiting for me'),
  ('approvals.billing',  'approvals', 'اعتماد المستخلصات (المالية)',           'Approve progress billings (finance)'),
  ('approvals.override', 'approvals', 'الاعتماد نيابةً عن مديري الأقسام',      'Approve on behalf of department managers')
on conflict do nothing;

-- default roles: finance approves billings; the administrator (pattern '%') and the
-- owner (bypasses roles) hold all three; viewers get approvals.view from '%.view'.
-- Department managers need no role: their approvals reach them as people, and the
-- inbox shows for anyone with something waiting
create or replace function default_role_permissions()
returns table (role_key text, pattern text) language sql immutable as $$
  values ('admin', '%'),
    ('accountant', 'accounting.view'), ('accountant', 'accounting.manage'), ('accountant', 'accounting.post'),
    ('accountant', 'sales.view'), ('accountant', 'sales.manage'), ('accountant', 'sales.issue'),
    ('accountant', 'finance.view'), ('accountant', 'finance.manage'),
    ('finance_manager', 'accounting.%'), ('finance_manager', 'sales.%'), ('finance_manager', 'finance.%'),
    ('finance_manager', 'payroll.view'), ('finance_manager', 'payroll.approve'), ('finance_manager', 'audit.view'),
    ('finance_manager', 'approvals.view'), ('finance_manager', 'approvals.billing'),
    ('sales', 'sales.view'), ('sales', 'sales.manage'), ('sales', 'sales.issue'),
    ('project_manager', 'projects.%'),
    ('hr', 'hr.%'), ('hr', 'payroll.view'), ('hr', 'payroll.manage'),
    ('viewer', '%.view')
$$;
-- existing companies: the same grants on their existing roles
insert into role_permissions (org_id, role_key, perm_key)
select r.org_id, r.key, p.perm from roles r
  join (values ('admin', 'approvals.view'), ('admin', 'approvals.billing'), ('admin', 'approvals.override'),
               ('finance_manager', 'approvals.view'), ('finance_manager', 'approvals.billing'), ('viewer', 'approvals.view')) p(role_key, perm)
    on p.role_key = r.key
on conflict do nothing;

-- ── settings: the workflow per company and document type ────────────────
create table approval_settings (
  org_id     uuid not null references organizations(id) on delete cascade,
  doc_type   text not null check (doc_type in ('progress_billing','payroll_run')),
  enabled    boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (org_id, doc_type)
);
alter table approval_settings enable row level security;
create policy approval_settings_read on approval_settings for select to authenticated
  using (org_id = (select current_org_id()));
revoke insert, update, delete on approval_settings from authenticated;   -- through set_approval_workflow()

create or replace function approval_enabled(p_org uuid, p_doc_type text)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select enabled from approval_settings where org_id = p_org and doc_type = p_doc_type), false)
$$;

create or replace function set_approval_workflow(p_doc_type text, p_enabled boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('settings.manage');
begin
  if p_doc_type not in ('progress_billing','payroll_run') then raise exception 'unknown document type for approvals'; end if;
  insert into approval_settings (org_id, doc_type, enabled) values (v_org, p_doc_type, coalesce(p_enabled, false))
  on conflict (org_id, doc_type) do update set enabled = excluded.enabled, updated_at = now();
  perform log_audit(v_org, 'approval.settings', 'approval_settings', p_doc_type, jsonb_build_object('enabled', p_enabled));
end $$;

-- ── requests, steps, history ────────────────────────────────────────────
create table approval_requests (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references organizations(id) on delete cascade,
  doc_type       text not null,
  doc_id         uuid not null,
  doc_label      text,                     -- "مستخلص رقم 3 — مشروع …", "مسيّر رواتب 2026-11"
  doc_amount     numeric(18,2),
  status         text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  submitted_by   uuid default auth.uid(),
  submitted_name text,
  submitted_at   timestamptz not null default now(),
  submit_note    text,
  decided_at     timestamptz,
  decision_note  text                      -- the rejection / withdrawal reason
);
create index on approval_requests(org_id, doc_type, doc_id, submitted_at desc);
create index on approval_requests(org_id, status);
-- one live request per document
create unique index approval_requests_live on approval_requests(doc_type, doc_id) where status in ('pending','approved');

create table approval_steps (
  id                   uuid primary key default gen_random_uuid(),
  org_id               uuid not null references organizations(id) on delete cascade,
  request_id           uuid not null references approval_requests(id) on delete cascade,
  step_no              int not null default 1,
  name_ar              text not null,
  name_en              text,
  approver_perm        text references permissions(key),       -- any holder of this permission decides…
  approver_user_id     uuid,                                    -- …or this login
  approver_employee_id uuid references employees(id) on delete set null,   -- …or this employee's login
  approver_name        text,                                    -- as resolved when submitted (display)
  department_id        uuid references departments(id) on delete set null,
  scope_ids            uuid[] not null default '{}',            -- document lines this step covers (payroll lines)
  amount               numeric(18,2),
  status               text not null default 'pending' check (status in ('pending','approved','rejected','skipped')),
  decided_by           uuid,
  decided_name         text,
  decided_at           timestamptz,
  on_behalf            boolean not null default false,
  self_approval        boolean not null default false,          -- the owner decided their own submission
  note                 text
);
create index on approval_steps(request_id, step_no);

create table approval_events (
  id          bigint generated always as identity primary key,
  org_id      uuid not null references organizations(id) on delete cascade,
  request_id  uuid not null references approval_requests(id) on delete cascade,
  step_id     uuid references approval_steps(id) on delete cascade,
  doc_type    text not null,
  action      text not null check (action in ('submit','approve','reject','cancel')),
  actor_id    uuid default auth.uid(),
  actor_name  text,
  on_behalf   boolean not null default false,
  self_approval boolean not null default false,
  note        text,
  at          timestamptz not null default now()
);
create index on approval_events(request_id, at);

-- read: whoever may see the document; approvers outside the module use my_approvals()
create or replace function _approval_doc_view_perm(p_doc_type text)
returns text language sql immutable as $$
  select case p_doc_type when 'progress_billing' then 'projects.view' when 'payroll_run' then 'payroll.view' end
$$;
alter table approval_requests enable row level security;
alter table approval_steps    enable row level security;
alter table approval_events   enable row level security;
create policy approval_requests_read on approval_requests for select to authenticated
  using (org_id = (select current_org_id()) and has_perm(_approval_doc_view_perm(doc_type)));
create policy approval_steps_read on approval_steps for select to authenticated
  using (org_id = (select current_org_id())
         and exists (select 1 from approval_requests r where r.id = request_id and has_perm(_approval_doc_view_perm(r.doc_type))));
create policy approval_events_read on approval_events for select to authenticated
  using (org_id = (select current_org_id()) and has_perm(_approval_doc_view_perm(doc_type)));
revoke insert, update, delete on approval_requests, approval_steps, approval_events from authenticated;   -- functions only

-- ── helpers ─────────────────────────────────────────────────────────────
-- the login of an employee: the linked user, else the active member with the employee's e-mail
create or replace function _employee_login(p_employee uuid)
returns uuid language sql stable security definer set search_path = public as $$
  select coalesce(e.user_id,
         (select m.user_id from org_members m
           where m.org_id = e.org_id and m.active and e.email is not null
             and lower(m.email) = lower(trim(e.email)) limit 1))
    from employees e where e.id = p_employee
$$;
revoke execute on function _employee_login(uuid) from public, anon, authenticated;

-- the manager who approves an employee's payroll line: the head of the employee's
-- unit, else the nearest head above it (never the employee themself — a head's own
-- line goes one level up); employees without a unit go to their direct manager
create or replace function _payroll_line_approver(p_employee uuid)
returns uuid language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype; v_unit uuid; v_head uuid; n int := 0;
begin
  select * into e from employees where id = p_employee;
  if e.department_id is null then return e.manager_id; end if;
  v_unit := e.department_id;
  while v_unit is not null and v_head is null and n < 50 loop
    select case when head_employee_id is distinct from e.id then head_employee_id end, parent_id
      into v_head, v_unit from departments where id = v_unit;
    n := n + 1;
  end loop;
  return v_head;
end $$;
revoke execute on function _payroll_line_approver(uuid) from public, anon, authenticated;

-- a document's org, state and label — one branch per document type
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
  else
    raise exception 'unknown document type for approvals';
  end if;
end $$;
revoke execute on function _approval_doc(text, uuid) from public, anon, authenticated;

-- the live (pending / approved) request of a document
create or replace function _approval_live(p_doc_type text, p_doc_id uuid)
returns approval_requests language sql stable security definer set search_path = public as $$
  select * from approval_requests where doc_type = p_doc_type and doc_id = p_doc_id and status in ('pending','approved')
$$;
revoke execute on function _approval_live(text, uuid) from public, anon, authenticated;

-- may the caller decide this step? 'direct' (the named approver / permission holder),
-- 'behalf' (approvals.override on a person step), or null
create or replace function _approval_can_decide(s approval_steps)
returns text language plpgsql stable security definer set search_path = public as $$
begin
  if s.approver_perm is not null then
    return case when has_perm(s.approver_perm) then 'direct' end;
  end if;
  if auth.uid() is not null and (s.approver_user_id = auth.uid()
     or (s.approver_employee_id is not null and _employee_login(s.approver_employee_id) = auth.uid())) then
    return 'direct';
  end if;
  return case when has_perm('approvals.override') then 'behalf' end;
end $$;
revoke execute on function _approval_can_decide(approval_steps) from public, anon, authenticated;

-- the caller and their own submission: null (not theirs), 'owner' (the company owner may
-- still decide it, flagged), 'blocked' (anyone else must leave it to another approver)
create or replace function _approval_self(r approval_requests)
returns text language sql stable security definer set search_path = public as $$
  select case when auth.uid() is null or r.submitted_by is distinct from auth.uid() then null
              when exists (select 1 from org_members where org_id = r.org_id and user_id = auth.uid() and is_owner and active) then 'owner'
              else 'blocked' end
$$;
revoke execute on function _approval_self(approval_requests) from public, anon, authenticated;

-- the steps of a new request — one branch per document type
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
  end if;
end $$;
revoke execute on function _approval_build_steps(approval_requests) from public, anon, authenticated;

create or replace function _approval_event(r approval_requests, p_step uuid, p_action text, p_note text,
                                           p_behalf boolean default false, p_self boolean default false)
returns void language sql security definer set search_path = public as $$
  insert into approval_events (org_id, request_id, step_id, doc_type, action, actor_name, on_behalf, self_approval, note)
  values (r.org_id, r.id, p_step, r.doc_type, p_action,
          (select full_name from org_members where org_id = r.org_id and user_id = auth.uid()),
          coalesce(p_behalf, false), coalesce(p_self, false), p_note)
$$;
revoke execute on function _approval_event(approval_requests, uuid, text, text, boolean, boolean) from public, anon, authenticated;

-- ── actions ─────────────────────────────────────────────────────────────
-- submit a draft for approval (by whoever prepares the document)
create or replace function submit_for_approval(p_doc_type text, p_doc_id uuid, p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare d record; v_org uuid := current_org_id(); r approval_requests%rowtype;
begin
  if v_org is null then raise exception 'no active organization' using errcode = '42501'; end if;
  select * into d from _approval_doc(p_doc_type, p_doc_id);
  if d.org_id is distinct from v_org then raise exception 'document not found'; end if;
  perform require_perm(d.manage_perm);
  if not d.is_draft then raise exception 'only a draft can be submitted for approval'; end if;
  if not approval_enabled(v_org, p_doc_type) then raise exception 'the approval workflow is off for this document type'; end if;
  if (_approval_live(p_doc_type, p_doc_id)).id is not null then raise exception 'this document is already submitted for approval'; end if;

  if p_doc_type = 'progress_billing' then
    if exists (select 1 from progress_billing_lines where billing_id = p_doc_id and cumulative_qty < previous_qty) then
      raise exception 'cumulative quantity cannot be less than previous quantity';
    end if;
    if exists (select 1 from progress_billing_lines l join project_boq_items b on b.id = l.boq_item_id
                where l.billing_id = p_doc_id and l.cumulative_qty > b.quantity) then
      raise exception 'cumulative quantity exceeds the contract (BOQ) quantity';
    end if;
    if coalesce(d.amount, 0) <= 0 then raise exception 'nothing to bill in this period'; end if;
  elsif p_doc_type = 'payroll_run' then
    if not exists (select 1 from payroll_lines where run_id = p_doc_id) then raise exception 'payroll run has no lines'; end if;
  end if;

  insert into approval_requests (org_id, doc_type, doc_id, doc_label, doc_amount, submitted_name, submit_note)
  values (v_org, p_doc_type, p_doc_id, d.label, d.amount,
          (select full_name from org_members where org_id = v_org and user_id = auth.uid()), nullif(trim(p_note), ''))
  returning * into r;
  perform _approval_build_steps(r);
  perform _approval_event(r, null, 'submit', nullif(trim(p_note), ''));
  perform log_audit(v_org, 'approval.submit', p_doc_type, p_doc_id::text, jsonb_build_object('request_id', r.id));
  perform emit_event(v_org, 'approval.requested', p_doc_type, p_doc_id, jsonb_build_object('request_id', r.id, 'label', d.label));
  return r.id;
end $$;

-- approve or reject one step; a rejection needs a reason and sends the document back to its preparer
create or replace function decide_approval_step(p_step uuid, p_approve boolean, p_note text default null)
returns text language plpgsql security definer set search_path = public as $$
declare v_org uuid := current_org_id(); s approval_steps%rowtype; r approval_requests%rowtype; v_how text; v_self text;
        v_name text := (select full_name from org_members where org_id = current_org_id() and user_id = auth.uid());
begin
  if v_org is null then raise exception 'no active organization' using errcode = '42501'; end if;
  select * into s from approval_steps where id = p_step and org_id = v_org;
  if not found then raise exception 'approval step not found'; end if;
  select * into r from approval_requests where id = s.request_id for update;
  select * into s from approval_steps where id = p_step;           -- re-read under the request lock
  if r.status <> 'pending' or s.status <> 'pending' then raise exception 'this approval step is no longer pending'; end if;
  if exists (select 1 from approval_steps where request_id = r.id and step_no < s.step_no and status <> 'approved') then
    raise exception 'an earlier approval step is still pending';
  end if;
  v_how := _approval_can_decide(s);
  if v_how is null then raise exception 'you are not the approver of this step' using errcode = '42501'; end if;
  v_self := _approval_self(r);
  if v_self = 'blocked' then
    raise exception 'you cannot approve your own request — another approver must decide it (or withdraw it)' using errcode = '42501';
  end if;
  if not coalesce(p_approve, false) and coalesce(trim(p_note), '') = '' then raise exception 'a rejection needs a reason'; end if;

  update approval_steps set status = case when p_approve then 'approved' else 'rejected' end,
         decided_by = auth.uid(), decided_name = v_name, decided_at = now(), on_behalf = (v_how = 'behalf'),
         self_approval = coalesce(v_self = 'owner', false), note = nullif(trim(p_note), '')
   where id = p_step;
  perform _approval_event(r, p_step, case when p_approve then 'approve' else 'reject' end,
                          coalesce(nullif(trim(p_note), ''), case when v_self = 'owner' then 'اعتماد ذاتي من المالك' end),
                          v_how = 'behalf', coalesce(v_self = 'owner', false));

  if not p_approve then
    update approval_steps set status = 'skipped' where request_id = r.id and status = 'pending';
    update approval_requests set status = 'rejected', decided_at = now(), decision_note = trim(p_note) where id = r.id;
    perform emit_event(v_org, 'approval.rejected', r.doc_type, r.doc_id, jsonb_build_object('request_id', r.id, 'reason', trim(p_note)));
  elsif not exists (select 1 from approval_steps where request_id = r.id and status <> 'approved') then
    update approval_requests set status = 'approved', decided_at = now() where id = r.id;
    perform emit_event(v_org, 'approval.approved', r.doc_type, r.doc_id, jsonb_build_object('request_id', r.id));
  end if;
  perform log_audit(v_org, case when p_approve then 'approval.approve' else 'approval.reject' end, r.doc_type, r.doc_id::text,
                    jsonb_build_object('request_id', r.id, 'step', s.name_ar, 'on_behalf', v_how = 'behalf',
                                       'self_approval', coalesce(v_self = 'owner', false), 'note', nullif(trim(p_note), '')));
  return (select status from approval_requests where id = r.id);
end $$;

-- decide every open step of a request the caller may decide (e.g. the owner approving
-- all departments at once, or finance approving a billing); returns the request status
create or replace function decide_approval(p_request uuid, p_approve boolean, p_note text default null)
returns text language plpgsql security definer set search_path = public as $$
declare v_org uuid := current_org_id(); s approval_steps%rowtype; n int := 0; v_status text; r approval_requests%rowtype;
begin
  select * into r from approval_requests where id = p_request and org_id = v_org and status = 'pending';
  if not found then raise exception 'pending approval request not found'; end if;
  if _approval_self(r) = 'blocked' then
    raise exception 'you cannot approve your own request — another approver must decide it (or withdraw it)' using errcode = '42501';
  end if;
  if not coalesce(p_approve, false) and coalesce(trim(p_note), '') = '' then raise exception 'a rejection needs a reason'; end if;
  for s in select * from approval_steps where request_id = p_request and status = 'pending' order by step_no, name_ar loop
    exit when (select status from approval_requests where id = p_request) <> 'pending';
    continue when exists (select 1 from approval_steps where request_id = p_request and step_no < s.step_no and status <> 'approved');
    continue when _approval_can_decide(s) is null;
    v_status := decide_approval_step(s.id, p_approve, p_note);
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'you are not the approver of this step' using errcode = '42501'; end if;
  return (select status from approval_requests where id = p_request);
end $$;

-- withdraw a pending (or approved, not yet carried out) request so the draft can be edited again
create or replace function cancel_approval(p_request uuid, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := current_org_id(); r approval_requests%rowtype; d record;
begin
  select * into r from approval_requests where id = p_request and org_id = v_org for update;
  if not found or r.status not in ('pending','approved') then raise exception 'live approval request not found'; end if;
  select * into d from _approval_doc(r.doc_type, r.doc_id);
  if not coalesce(d.is_draft, false) then raise exception 'the document was already carried out — it cannot be withdrawn'; end if;
  if not (r.submitted_by = auth.uid() or has_perm(d.manage_perm)) then
    raise exception 'permission denied: %', d.manage_perm using errcode = '42501';
  end if;
  update approval_steps set status = 'skipped' where request_id = r.id and status = 'pending';
  update approval_requests set status = 'cancelled', decided_at = now(), decision_note = nullif(trim(p_note), '') where id = r.id;
  perform _approval_event(r, null, 'cancel', nullif(trim(p_note), ''));
  perform log_audit(v_org, 'approval.cancel', r.doc_type, r.doc_id::text, jsonb_build_object('request_id', r.id));
end $$;

-- ── inbox ───────────────────────────────────────────────────────────────
-- the steps waiting for the caller (directly, or on behalf as override holder)
create or replace function my_approvals()
returns table (step_id uuid, request_id uuid, doc_type text, doc_id uuid, doc_label text, link text,
               step_name_ar text, step_name_en text, approver_name text, amount numeric, on_behalf boolean,
               submitted_name text, submitted_at timestamptz, submit_note text)
language sql stable security definer set search_path = public as $$
  select s.id, r.id, r.doc_type, r.doc_id, r.doc_label, (_approval_doc(r.doc_type, r.doc_id)).link,
         s.name_ar, s.name_en, s.approver_name, s.amount, _approval_can_decide(s) = 'behalf',
         r.submitted_name, r.submitted_at, r.submit_note
    from approval_steps s join approval_requests r on r.id = s.request_id
   where r.org_id = current_org_id() and r.status = 'pending' and s.status = 'pending'
     and not exists (select 1 from approval_steps p where p.request_id = r.id and p.step_no < s.step_no and p.status <> 'approved')
     and _approval_can_decide(s) is not null
     and _approval_self(r) is distinct from 'blocked'          -- not your own submission (the owner excepted)
   order by r.submitted_at, s.name_ar
$$;

-- the count for the bell; managers deciding directly only (override holders see the inbox)
create or replace function my_approvals_count()
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from my_approvals()
$$;

-- what an approver needs to decide a step, even without access to the module:
-- the billing's items, or the payroll lines of the step's department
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
  end if;
  return '[]'::jsonb;
end $$;

-- ── guards on the documents ─────────────────────────────────────────────
-- a draft under a live request is locked; leaving draft needs an approved request when the workflow is on
create or replace function progress_billings_approval_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_live approval_requests;
begin
  if tg_op = 'DELETE' then
    if not exists (select 1 from projects where id = old.project_id)
       or not exists (select 1 from organizations where id = old.org_id) then return old; end if;   -- removed with its project / company
    if (_approval_live('progress_billing', old.id)).id is not null then
      raise exception 'this document is under approval — withdraw the approval request to change it';
    end if;
    return old;
  end if;
  v_live := _approval_live('progress_billing', old.id);
  if old.status = 'draft' and new.status = 'draft' then
    if v_live.id is not null and (new.period_to, new.notes) is distinct from (old.period_to, old.notes) then
      raise exception 'this document is under approval — withdraw the approval request to change it';
    end if;
  elsif old.status = 'draft' and new.status <> 'draft' then
    if approval_enabled(old.org_id, 'progress_billing') and v_live.status is distinct from 'approved' then
      raise exception 'this progress billing needs approval before it can be invoiced';
    end if;
  end if;
  return new;
end $$;
create trigger progress_billings_approval before update or delete on progress_billings
  for each row execute function progress_billings_approval_guard();

create or replace function progress_billing_lines_approval_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_billing uuid := coalesce(new.billing_id, old.billing_id);
begin
  if tg_op = 'DELETE' and (not exists (select 1 from progress_billings where id = v_billing)
                           or not exists (select 1 from organizations where id = old.org_id)) then return old; end if;
  if exists (select 1 from progress_billings where id = v_billing and status = 'draft')
     and (_approval_live('progress_billing', v_billing)).id is not null then
    raise exception 'this document is under approval — withdraw the approval request to change it';
  end if;
  return coalesce(new, old);
end $$;
create trigger progress_billing_lines_approval before insert or update or delete on progress_billing_lines
  for each row execute function progress_billing_lines_approval_guard();

create or replace function payroll_runs_approval_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_live approval_requests;
begin
  if tg_op = 'DELETE' then
    if not exists (select 1 from organizations where id = old.org_id) then return old; end if;   -- company removed
    if (_approval_live('payroll_run', old.id)).id is not null then
      raise exception 'this document is under approval — withdraw the approval request to change it';
    end if;
    return old;
  end if;
  if old.status = 'draft' and new.status <> 'draft' then
    v_live := _approval_live('payroll_run', old.id);
    if approval_enabled(old.org_id, 'payroll_run') and v_live.status is distinct from 'approved' then
      raise exception 'every department must approve this payroll run first';
    end if;
  end if;
  return new;
end $$;
create trigger payroll_runs_approval before update of status or delete on payroll_runs
  for each row execute function payroll_runs_approval_guard();

create or replace function payroll_lines_approval_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_run uuid := coalesce(new.run_id, old.run_id);
begin
  if tg_op = 'DELETE' and (not exists (select 1 from payroll_runs where id = v_run)
                           or not exists (select 1 from organizations where id = old.org_id)) then return old; end if;
  if exists (select 1 from payroll_runs where id = v_run and status = 'draft')
     and (_approval_live('payroll_run', v_run)).id is not null then
    raise exception 'this document is under approval — withdraw the approval request to change it';
  end if;
  return coalesce(new, old);
end $$;
create trigger payroll_lines_approval before insert or update or delete on payroll_lines
  for each row execute function payroll_lines_approval_guard();

revoke execute on function progress_billings_approval_guard(), progress_billing_lines_approval_guard(),
                           payroll_runs_approval_guard(), payroll_lines_approval_guard() from public, anon, authenticated;
