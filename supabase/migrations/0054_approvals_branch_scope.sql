-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0054 — Approvals follow the branch of their document
--                 (الاعتمادات تتبع فرع المستند)
-- ════════════════════════════════════════════════════════════════════════
-- The approval engine (0028; document types 0044 / 0046 / 0048) assigned a
-- step by permission (finance, purchasing, HR …) and never by branch, so a
-- branch-restricted user (0043) saw — and could decide — requests of branches
-- outside their access in «الاعتمادات المطلوبة مني», the bell, the attention
-- items and by reading approval_requests directly.
--
-- 1. approval_requests.branch_id — the branch of the document, set on every
--    insert (BEFORE INSERT trigger: submit_for_approval and the portal's
--    _ess_submit both pass through it) and backfilled for existing rows:
--      progress_billing  the project's branch (NULL project branch → default
--                        branch, as 0043 _billing_branch)
--      payroll_run       the branch of its employees when they all share one
--                        branch (employee NULL branch → default, as 0043
--                        _employee_branch); a run spanning branches → NULL
--      purchase_request  purchase_requests.branch_id
--      purchase_order    purchase_orders.branch_id
--      timesheet         the employee's branch (0046 policy on timesheets)
--      leave_request     the employee's branch (0043 policy on leave_requests)
--      ess_request       the employee's branch
--    NULL = company-wide: like a NULL branch on the 0043 document tables
--    (`branch_id = any(scope)` is never true for NULL), it is visible to and
--    decided by unrestricted users only (owner, branches.all, no list).
-- 2. Reads: RESTRICTIVE policies on approval_requests / approval_steps /
--    approval_events (steps and events through their request), the 0043 /
--    0045 pattern with `(select branch_scope())` evaluated once per statement.
-- 3. Who may decide (_approval_can_decide, used by my_approvals → bell,
--    attention_items «approvals_pending» / timesheets waiting, the portal
--    team counters, decide_approval_step, decide_approval and
--    approval_step_details):
--      • a permission step (approvals.billing, purchasing.approve, hr.manage,
--        finance.approve …) — the permission AND the request's branch in the
--        caller's scope;
--      • on behalf (approvals.override) — the same branch rule;
--      • a person step whose approver is NAMED by the organisation structure
--        (the employee's direct manager, the unit head, the project manager)
--        — unchanged: that person decides wherever the document sits (a
--        manager in HQ of an employee in a branch). Assignment, not scope.
--    decide_approval_step / decide_approval / cancel_approval refuse a request
--    outside the scope with a bilingual «branch access denied» error;
--    self-approval and on-behalf rules are unchanged.
--    submit_for_approval refuses a document whose branch is outside the
--    caller's scope (progress billings and payroll runs had no other guard:
--    the purchasing / timesheet submit paths were already confined by the
--    zzscope triggers and policies on their own tables). The portal path
--    (_ess_submit: the employee's own leave / request) is unchanged.
-- 4. E-mail (0039 _notif_step_recipients): permission holders and override
--    holders outside the request's branch are not e-mailed; when nobody in
--    the branch can decide, the owner is asked (as before when nobody could).
--    A named person is still e-mailed.
-- 5. my_approvals() also returns branch_id / branch_code / branch_name_ar /
--    branch_name_en (the badge in /approvals).
-- Functions redefined (latest definition copied, change marked «0054»):
--   _approval_can_decide, submit_for_approval, decide_approval_step,
--   decide_approval, cancel_approval, my_approvals (latest: 0028_approvals.sql);
--   approval_step_details (latest: 0048_employee_portal.sql);
--   _notif_step_recipients (latest: 0039_notifications.sql).
-- attention_items (latest: 0052) and my_approvals_count (0028) read
-- my_approvals() and are therefore confined without being redefined.
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. the branch of a request ──────────────────────────────────────────
alter table approval_requests add column branch_id uuid;
alter table approval_requests add constraint approval_requests_branch_fk
  foreign key (org_id, branch_id) references branches(org_id, id) on delete set null (branch_id);
create index approval_requests_org_branch on approval_requests(org_id, branch_id);

-- the branch of a document in the engine; NULL = company-wide (one branch per type)
create or replace function _approval_doc_branch(p_doc_type text, p_doc_id uuid)
returns uuid language sql stable security definer set search_path = public as $$
  select case p_doc_type
    when 'progress_billing' then _billing_branch(p_doc_id)
    when 'payroll_run'      then (select case when count(distinct x.b) = 1 and bool_and(x.b is not null) then min(x.b::text)::uuid end
                                    from (select _employee_branch(l.employee_id) as b from payroll_lines l where l.run_id = p_doc_id) x)
    when 'purchase_request' then (select branch_id from purchase_requests where id = p_doc_id)
    when 'purchase_order'   then (select branch_id from purchase_orders where id = p_doc_id)
    when 'timesheet'        then (select _employee_branch(employee_id) from timesheets where id = p_doc_id)
    when 'leave_request'    then (select _employee_branch(employee_id) from leave_requests where id = p_doc_id)
    when 'ess_request'      then (select _employee_branch(employee_id) from ess_requests where id = p_doc_id)
  end
$$;

create or replace function approval_requests_branch_fill()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.branch_id := _approval_doc_branch(new.doc_type, new.doc_id);
  return new;
end $$;
create trigger approval_requests_branch before insert on approval_requests
  for each row execute function approval_requests_branch_fill();

-- backfill (history included: a decided request takes the branch its document has now); returns the rows filled
create or replace function _approval_backfill_branches()
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update approval_requests set branch_id = _approval_doc_branch(doc_type, doc_id)
   where branch_id is null and _approval_doc_branch(doc_type, doc_id) is not null;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function _approval_backfill_branches() from public, anon, authenticated;
select _approval_backfill_branches();

-- branch of a request (steps / events policies: one indexed lookup, no nested RLS)
create or replace function _approval_request_branch(p uuid)
returns uuid language sql stable security definer set search_path = public as $$
  select branch_id from approval_requests where id = p
$$;

-- is the request inside the caller's branch scope? unrestricted → yes; NULL branch → unrestricted only
create or replace function _approval_scope_ok(p_request uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare sc uuid[] := branch_scope();
begin
  if sc is null then return true; end if;
  return coalesce((select branch_id from approval_requests where id = p_request) = any(sc), false);
end $$;

-- is the caller the person a step names (not a permission, not on behalf)?
create or replace function _approval_named(s approval_steps)
returns boolean language sql stable security definer set search_path = public as $$
  select s.approver_perm is null and auth.uid() is not null
     and (s.approver_user_id = auth.uid()
          or (s.approver_employee_id is not null and _employee_login(s.approver_employee_id) = auth.uid()))
$$;

-- the branch scope of any member (0043 branch_scope for another user); NULL = unrestricted
create or replace function _member_branch_scope(p_org uuid, p_user uuid)
returns uuid[] language sql stable security definer set search_path = public as $$
  select case when m.is_owner or m.branch_ids is null
                   or exists (select 1 from role_permissions rp
                               where rp.org_id = m.org_id and rp.role_key = m.role_key and rp.perm_key = 'branches.all')
              then null::uuid[] else m.branch_ids end
    from org_members m where m.org_id = p_org and m.user_id = p_user
$$;

create or replace function _approval_branch_denied()
returns void language plpgsql as $$
begin
  raise exception 'branch access denied: this approval belongs to a branch outside your access — هذا الاعتماد يتبع فرعاً خارج الفروع المسموحة لك'
    using errcode = '42501';
end $$;

revoke execute on function _approval_doc_branch(text, uuid), approval_requests_branch_fill(), _approval_request_branch(uuid),
                           _approval_scope_ok(uuid), _approval_named(approval_steps), _member_branch_scope(uuid, uuid),
                           _approval_branch_denied()
  from public, anon, authenticated;
-- the policies call _approval_request_branch as the reader
grant execute on function _approval_request_branch(uuid) to authenticated;

-- ── 2. reads: restrictive branch policies (0043 / 0045 pattern) ─────────
create policy approval_requests_branch_scope on approval_requests as restrictive for select to authenticated
  using ((select branch_scope()) is null or branch_id = any((select branch_scope())::uuid[]));
create policy approval_steps_branch_scope on approval_steps as restrictive for select to authenticated
  using ((select branch_scope()) is null or _approval_request_branch(request_id) = any((select branch_scope())::uuid[]));
create policy approval_events_branch_scope on approval_events as restrictive for select to authenticated
  using ((select branch_scope()) is null or _approval_request_branch(request_id) = any((select branch_scope())::uuid[]));

-- ── 3. who may decide ───────────────────────────────────────────────────
-- 0028 _approval_can_decide — «0054»: a permission step and on behalf need the request's branch in scope;
-- a named person keeps deciding their step wherever the document sits
create or replace function _approval_can_decide(s approval_steps)
returns text language plpgsql stable security definer set search_path = public as $$
begin
  if s.approver_perm is not null then
    return case when has_perm(s.approver_perm) and _approval_scope_ok(s.request_id) then 'direct' end;   -- 0054
  end if;
  if auth.uid() is not null and (s.approver_user_id = auth.uid()
     or (s.approver_employee_id is not null and _employee_login(s.approver_employee_id) = auth.uid())) then
    return 'direct';
  end if;
  return case when has_perm('approvals.override') and _approval_scope_ok(s.request_id) then 'behalf' end;   -- 0054
end $$;
revoke execute on function _approval_can_decide(approval_steps) from public, anon, authenticated;

-- 0028 submit_for_approval — «0054»: the document's branch must be in the caller's scope
create or replace function submit_for_approval(p_doc_type text, p_doc_id uuid, p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare d record; v_org uuid := current_org_id(); r approval_requests%rowtype; v_sc uuid[];
begin
  if v_org is null then raise exception 'no active organization' using errcode = '42501'; end if;
  select * into d from _approval_doc(p_doc_type, p_doc_id);
  if d.org_id is distinct from v_org then raise exception 'document not found'; end if;
  perform require_perm(d.manage_perm);
  v_sc := branch_scope();                                                                         -- 0054
  if v_sc is not null and not coalesce(_approval_doc_branch(p_doc_type, p_doc_id) = any(v_sc), false) then
    perform _approval_branch_denied();
  end if;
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

-- 0028 decide_approval_step — «0054»: a request outside the caller's branches is refused (a named person excepted)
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
  if not _approval_named(s) and not _approval_scope_ok(r.id) then perform _approval_branch_denied(); end if;   -- 0054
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

-- 0028 decide_approval — «0054»: a request outside the caller's branches is refused (unless they are named on a pending step)
create or replace function decide_approval(p_request uuid, p_approve boolean, p_note text default null)
returns text language plpgsql security definer set search_path = public as $$
declare v_org uuid := current_org_id(); s approval_steps%rowtype; n int := 0; v_status text; r approval_requests%rowtype;
begin
  select * into r from approval_requests where id = p_request and org_id = v_org and status = 'pending';
  if not found then raise exception 'pending approval request not found'; end if;
  if not _approval_scope_ok(r.id)                                                                 -- 0054
     and not exists (select 1 from approval_steps x where x.request_id = r.id and x.status = 'pending' and _approval_named(x)) then
    perform _approval_branch_denied();
  end if;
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

-- 0028 cancel_approval — «0054»: withdrawing someone else's request needs its branch in scope
create or replace function cancel_approval(p_request uuid, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := current_org_id(); r approval_requests%rowtype; d record;
begin
  select * into r from approval_requests where id = p_request and org_id = v_org for update;
  if not found or r.status not in ('pending','approved') then raise exception 'live approval request not found'; end if;
  if r.submitted_by is distinct from auth.uid() and not _approval_scope_ok(r.id) then perform _approval_branch_denied(); end if;   -- 0054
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

-- 0028 my_approvals — «0054»: + the request's branch, and the caller's context evaluated once per call.
-- The same rules as _approval_can_decide / _approval_self (the decide functions keep using those), written
-- set-based: the company, user, branch scope, override and owner flag once; has_perm once per distinct
-- permission and _employee_login once per distinct named employee of the pending steps (before: several
-- calls of each per row — ≈0.8 ms a row, 1.6 s for 2,000 pending requests).
drop function my_approvals();
create function my_approvals()
returns table (step_id uuid, request_id uuid, doc_type text, doc_id uuid, doc_label text, link text,
               step_name_ar text, step_name_en text, approver_name text, amount numeric, on_behalf boolean,
               submitted_name text, submitted_at timestamptz, submit_note text,
               branch_id uuid, branch_code text, branch_name_ar text, branch_name_en text)
language sql stable security definer set search_path = public as $$
  with me as materialized (
    select o.org, auth.uid() as uid, branch_scope() as sc, has_perm('approvals.override') as ovr,
           exists (select 1 from org_members m where m.org_id = o.org and m.user_id = auth.uid() and m.is_owner and m.active) as owner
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
     and (me.uid is null or d.submitted_by is distinct from me.uid or me.owner)   -- _approval_self: not your own (the owner excepted)
   order by d.submitted_at, d.name_ar
$$;

-- 0048 approval_step_details — «0054»: reading with the module permission needs the request's branch in scope
create or replace function approval_step_details(p_step uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s approval_steps%rowtype; r approval_requests%rowtype;
begin
  select * into s from approval_steps where id = p_step and org_id = current_org_id();
  if not found then raise exception 'approval step not found'; end if;
  select * into r from approval_requests where id = s.request_id;
  if _approval_can_decide(s) is null then                                                          -- 0054
    if not has_perm(_approval_doc_view_perm(r.doc_type)) then
      raise exception 'permission denied: %', _approval_doc_view_perm(r.doc_type) using errcode = '42501';
    end if;
    if not _approval_scope_ok(r.id) then perform _approval_branch_denied(); end if;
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
  elsif r.doc_type = 'timesheet' then
    return coalesce((select jsonb_agg(jsonb_build_object('work_date', t.work_date, 'project', coalesce(p.code || ' — ', '') || p.name_ar,
                     'boq_item', b.item_no, 'cost_code', t.cost_code, 'hours', t.hours, 'note', t.note) order by t.work_date, p.code)
                       from timesheet_entries t join projects p on p.id = t.project_id left join project_boq_items b on b.id = t.boq_item_id
                      where t.timesheet_id = r.doc_id and (cardinality(s.scope_ids) = 0 or t.project_id = any(s.scope_ids))), '[]'::jsonb);
  elsif r.doc_type in ('leave_request', 'ess_request') then              -- 0048 ESS: label / value pairs
    return _ess_approval_details(r.doc_type, r.doc_id);
  end if;
  return '[]'::jsonb;
end $$;

-- ── 4. e-mail only approvers inside the request's branch ────────────────
-- 0039 _notif_step_recipients — «0054»: permission / override holders outside the request's branch are
-- left out (NULL branch: unrestricted members only); the named person and the owner are unchanged
create or replace function _notif_step_recipients(p_step uuid)
returns table (user_id uuid, email text, full_name text)
language plpgsql stable security definer set search_path = public as $$
declare s approval_steps%rowtype; r approval_requests%rowtype; v_login uuid;
begin
  select * into s from approval_steps where id = p_step;
  select * into r from approval_requests where id = s.request_id;
  if s.approver_perm is null then
    v_login := coalesce(s.approver_user_id, _employee_login(s.approver_employee_id));
  end if;
  return query
  with cand as (
    select m.user_id, m.email, m.full_name, m.is_owner, 1 as pri, s.approver_perm is null as named
      from org_members m
     where m.org_id = s.org_id and m.active
       and ((s.approver_perm is not null and not m.is_owner
             and exists (select 1 from role_permissions rp where rp.org_id = m.org_id
                            and rp.role_key = m.role_key and rp.perm_key = s.approver_perm))
            or (s.approver_perm is null and m.user_id = v_login))
    union all
    select m.user_id, m.email, m.full_name, m.is_owner, 2, false
      from org_members m
     where m.org_id = s.org_id and m.active and s.approver_perm is null and not m.is_owner
       and exists (select 1 from role_permissions rp where rp.org_id = m.org_id and rp.role_key = m.role_key
                      and rp.perm_key = 'approvals.override')
    union all
    select m.user_id, m.email, m.full_name, m.is_owner, 3, false
      from org_members m where m.org_id = s.org_id and m.active and m.is_owner),
  ok as (select * from cand c
          where (c.user_id is distinct from r.submitted_by or c.is_owner)
            and (c.named or c.is_owner                                                              -- 0054
                 or coalesce((select x.sc is null or r.branch_id = any(x.sc)
                                from (select _member_branch_scope(s.org_id, c.user_id) as sc) x), false))),
  best as (select min(pri) as pri from ok)
  select distinct ok.user_id, ok.email, ok.full_name from ok, best where ok.pri = best.pri;
end $$;
revoke execute on function _notif_step_recipients(uuid) from public, anon, authenticated;
