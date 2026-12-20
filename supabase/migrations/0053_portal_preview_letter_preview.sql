-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0053 — Employee portal: «معاينة كموظف» (preview as employee) and
--                 the letter preview before issuing (معاينة الخطاب قبل الإصدار)
-- ════════════════════════════════════════════════════════════════════════
-- 1. portal_preview(employee) — what that employee would see in the portal:
--    home cards, enabled services, leave balance, payslips, letters, requests,
--    advances, announcements. For HR, before or after activation.
--    • No impersonation: the caller's session is unchanged, no token or login
--      is created for the employee, and nothing is written (the employee's
--      «last visit» is NOT touched — my_portal_home() does that, this does not).
--    • Access rule: hr.view, the employee in the caller's company and in the
--      caller's branch scope (branch_allowed). A self-service member (role
--      employee: ess.self only) never passes require_perm('hr.view').
--    • Salaries follow the admin screens: payslips (list, the last net pay on
--      the home card) only with hr.salaries — as payslip_document() for HR;
--      letters stating the salary only with hr.salaries — as the ess_letters
--      policy and letter_document(); a requested IBAN masked without
--      hr.salaries — as ess_inbox(). Advance amounts are shown with hr.view,
--      as in the HR inbox (ess_inbox).
--    • Each part mirrors the self-service function that feeds the portal page
--      (my_portal_home, my_leave_overview, my_payslips, my_letters, my_requests,
--      my_advances, my_announcements — 0048 / 0051), keyed on the given
--      employee instead of my_employee_id(), with the same service switches.
-- 2. The letter preview: _ess_letter_draft() builds exactly the letter row
--    _ess_issue_letter() inserts (employee snapshot, salary, branch, template,
--    signer, signature / stamp versions, attestation start) without a number,
--    token or insert. _ess_issue_letter() now inserts that draft, so the
--    preview and the issued letter cannot drift apart; checks, numbering,
--    audit and the attestation history are unchanged.
--    • hr_letter_preview(...) — the same arguments and checks as
--      hr_issue_letter() (hr.manage, branch, hr.salaries for a salary letter).
--    • ess_request_letter_preview(request) — a pending letter request, for an
--      approver of its current step or HR (hr.view + branch); the salary part
--      is left out without hr.salaries (salary_hidden), and final_step says
--      whether approving now issues the letter.
-- Functions redefined (latest definition copied, change marked «0053»):
--   _ess_issue_letter (latest: 0051_letter_sign_attest.sql).
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. preview as employee ──────────────────────────────────────────────
create or replace function portal_preview(p_employee uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.view'); v_sal boolean := has_perm('hr.salaries');
        e employees%rowtype; s ess_settings; a employee_portal_accounts%rowtype; v_branch uuid; b branches%rowtype;
        v_last_id uuid; v_last_period text; v_last_net numeric; v_bal jsonb; v_pending numeric;
        on_pay boolean; on_leave boolean; on_letters boolean; on_adv boolean; on_ann boolean;
begin
  select * into e from employees where id = p_employee and org_id = v_org;
  if not found then raise exception 'employee not found'; end if;
  v_branch := _employee_branch(e.id);
  if not branch_allowed(v_branch) then raise exception 'employee not found'; end if;
  s := _ess_settings(v_org);
  select * into a from employee_portal_accounts where employee_id = e.id;
  select * into b from branches where id = v_branch;
  on_pay     := coalesce((s.services ->> 'payslips')::boolean, true);
  on_leave   := coalesce((s.services ->> 'leave')::boolean, true);
  on_letters := coalesce((s.services ->> 'letters')::boolean, true);
  on_adv     := coalesce((s.services ->> 'advances')::boolean, true);
  on_ann     := coalesce((s.services ->> 'announcements')::boolean, true);

  if on_pay and v_sal then
    select r.period, l.net, l.id into v_last_period, v_last_net, v_last_id from payroll_lines l join payroll_runs r on r.id = l.run_id
     where l.employee_id = e.id and r.status = 'posted'
     order by r.period desc, r.created_at desc limit 1;
  end if;
  if on_leave then
    v_bal := leave_balance(e.id, local_today());
    select coalesce(sum(days), 0) into v_pending from leave_requests where employee_id = e.id and leave_type = 'annual' and status = 'pending';
  end if;

  return jsonb_build_object(
    'preview', true,
    'salaries_visible', v_sal,
    'employee', jsonb_build_object('id', e.id, 'code', e.code, 'first_name_ar', e.first_name_ar, 'first_name_en', e.first_name_en,
                                   'name_ar', e.first_name_ar || ' ' || e.last_name_ar,
                                   'name_en', nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), ''),
                                   'job_title', e.job_title, 'gender', e.gender, 'status', e.status, 'has_email', nullif(trim(coalesce(e.email, '')), '') is not null,
                                   'branch_id', v_branch, 'branch_name_ar', b.name_ar, 'branch_name_en', b.name_en),
    'account', jsonb_build_object('status', coalesce(a.status, 'inactive'), 'activated_at', a.activated_at, 'last_seen_at', a.last_seen_at),
    'enabled', s.enabled,
    'services', s.services,
    -- my_portal_home
    'home', jsonb_build_object(
      'next_payday', _ess_next_payday(v_org), 'payday_set', s.payday is not null,
      'last_payslip', case when v_last_id is not null then jsonb_build_object('line_id', v_last_id, 'period', v_last_period, 'net', v_last_net) end,
      'leave', case when on_leave then v_bal || jsonb_build_object('pending', v_pending) end,
      'pending', coalesce((select jsonb_agg(x) from (
          select jsonb_build_object('source', i.source, 'id', i.id, 'kind', i.kind, 'subtype', i.subtype, 'label_ar', i.label_ar,
                                    'status', i.status, 'created_at', i.created_at, 'step_name_ar', i.step_name_ar, 'step_name_en', i.step_name_en,
                                    'start_date', i.start_date, 'end_date', i.end_date) x
            from _ess_items(v_org) i where i.employee_id = e.id and (i.status = 'pending' or i.decided_at >= now() - interval '7 days')
           order by i.created_at desc limit 5) y), '[]'::jsonb),
      'is_manager', exists (select 1 from employees t where t.org_id = v_org and t.id <> e.id and t.status <> 'terminated' and _ess_manager(t.id) = e.id)),
    -- my_leave_overview (balance + the latest history)
    'leave', case when on_leave then jsonb_build_object(
      'annual', v_bal || jsonb_build_object('pending', v_pending, 'available', (v_bal ->> 'balance')::numeric - v_pending, 'yearly_days', e.annual_leave_days),
      'history', coalesce((select jsonb_agg(x order by (x ->> 'start_date') desc) from (
          select jsonb_build_object('id', l.id, 'leave_type', l.leave_type, 'start_date', l.start_date, 'end_date', l.end_date,
                                    'days', l.days, 'status', l.status) x
            from leave_requests l where l.employee_id = e.id order by l.start_date desc limit 10) y), '[]'::jsonb)) end,
    -- my_payslips (hr.salaries only)
    'payslips', case when on_pay and v_sal then coalesce((select jsonb_agg(x) from (
          select jsonb_build_object('line_id', l.id, 'number', r.number, 'period', r.period, 'run_type', r.run_type, 'title', r.title,
                                    'gross', l.gross, 'deductions', l.gosi_employee + l.advance_deduction + l.other_deductions, 'net', l.net) x
            from payroll_lines l join payroll_runs r on r.id = l.run_id
           where l.employee_id = e.id and r.status = 'posted'
           order by r.period desc, r.created_at desc limit 12) y), '[]'::jsonb) end,
    -- my_letters (a letter stating the salary only with hr.salaries)
    'letters', case when on_letters then coalesce((select jsonb_agg(x) from (
          select jsonb_build_object('id', l.id, 'number', l.number, 'letter_type', l.letter_type, 'lang', l.lang, 'issue_date', l.issue_date,
                                    'status', l.status, 'attestation', l.attestation, 'attest_status', l.attest_status,
                                    'has_attested_file', exists (select 1 from ess_letter_files f where f.letter_id = l.id)) x
            from ess_letters l where l.employee_id = e.id and (l.salary is null or v_sal)
           order by l.issued_at desc limit 20) y), '[]'::jsonb) end,
    'letters_hidden', case when on_letters and not v_sal then (select count(*) from ess_letters l where l.employee_id = e.id and l.salary is not null) else 0 end,
    -- my_requests (a requested IBAN masked without hr.salaries)
    'requests', coalesce((select jsonb_agg(x) from (
          select jsonb_build_object('source', i.source, 'id', i.id, 'kind', i.kind, 'subtype', i.subtype, 'label_ar', i.label_ar,
                   'payload', case when i.payload ? 'iban' and not v_sal then jsonb_set(i.payload, '{iban}', to_jsonb(_ess_mask_iban(i.payload ->> 'iban'))) else i.payload end,
                   'start_date', i.start_date, 'end_date', i.end_date, 'days', i.days, 'status', i.status, 'created_at', i.created_at,
                   'decision_note', i.decision_note, 'result_id', i.result_id, 'step_name_ar', i.step_name_ar, 'step_name_en', i.step_name_en) x
            from _ess_items(v_org) i where i.employee_id = e.id order by i.created_at desc limit 20) y), '[]'::jsonb),
    -- my_advances
    'advances', case when on_adv then coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'amount', x.amount, 'months', x.months,
            'installment', x.installment, 'start_period', x.start_period, 'status', x.status,
            'recovered', _advance_recovered(x.id), 'remaining', x.amount - _advance_recovered(x.id)) order by x.created_at desc)
          from employee_advances x where x.employee_id = e.id), '[]'::jsonb) end,
    -- my_announcements (the employee's branch and unit chain)
    'announcements', case when on_ann then coalesce((select jsonb_agg(to_jsonb(z)) from (
          with recursive up(id, depth) as (
            select d.id, 0 from departments d where d.id = e.department_id
            union all
            select d.parent_id, up.depth + 1 from up join departments d on d.id = up.id where d.parent_id is not null and up.depth < 50)
          select n.id, n.title, n.body, n.publish_on, n.pinned
            from announcements n
           where n.org_id = v_org and n.publish_on <= local_today() and (n.expire_on is null or n.expire_on >= local_today())
             and (n.branch_id is null or n.branch_id = v_branch)
             and (n.unit_id is null or n.unit_id in (select up.id from up))
           order by n.pinned desc, n.publish_on desc, n.created_at desc limit 3) z), '[]'::jsonb) end);
end $$;

-- ── 2. the letter draft (one builder for the preview and the issue) ─────
-- 0053: the checks and the row of 0051 _ess_issue_letter, returned instead of inserted
create or replace function _ess_letter_draft(p_employee uuid, p_type text, p_lang text, p_include_salary boolean,
                                             p_addressee text, p_request uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype; s ess_settings; p employee_pay%rowtype; v_sal jsonb; v_lang text := coalesce(nullif(p_lang, ''), 'ar');
        v_incl boolean := coalesce(p_include_salary, false) and p_type in ('salary', 'to_whom');
        v_branch uuid; v_chamber boolean;
begin
  select * into e from employees where id = p_employee;
  if not found then raise exception 'employee not found'; end if;
  if p_type is null or p_type not in ('salary','employment','to_whom','experience') then raise exception 'unknown letter type'; end if;
  if v_lang not in ('ar', 'en') then raise exception 'letter language is ar or en'; end if;
  if p_type = 'experience' and e.status <> 'terminated' and e.termination_date is null then
    raise exception 'an experience letter is for an employee whose service has ended';
  end if;
  s := _ess_settings(e.org_id);
  if v_incl then
    select * into p from employee_pay where employee_id = e.id;
    v_sal := jsonb_build_object('basic', coalesce(p.basic_salary, 0), 'housing', coalesce(p.housing_allowance, 0),
                                'transport', coalesce(p.transport_allowance, 0), 'other', coalesce(p.other_allowances, 0),
                                'total', coalesce(p.basic_salary, 0) + coalesce(p.housing_allowance, 0) + coalesce(p.transport_allowance, 0) + coalesce(p.other_allowances, 0));
  end if;
  v_branch := _employee_branch(e.id);
  v_chamber := p_request is not null and p_type in ('salary', 'employment', 'to_whom')
               and (select payload ->> 'attestation' from ess_requests where id = p_request) = 'chamber';
  return jsonb_build_object(
    'org_id', e.org_id, 'employee_id', e.id, 'request_id', p_request, 'letter_type', p_type, 'lang', v_lang, 'include_salary', v_incl,
    'addressee', nullif(trim(p_addressee), ''),
    'employee', jsonb_build_object('code', e.code, 'name_ar', e.first_name_ar || ' ' || e.last_name_ar,
                             'name_en', nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), ''),
                             'national_id', e.national_id, 'nationality', e.nationality, 'gender', e.gender, 'job_title', e.job_title,
                             'hire_date', e.hire_date, 'termination_date', e.termination_date,
                             'department_ar', (select name_ar from departments where id = e.department_id),
                             'department_en', (select coalesce(name_en, name_ar) from departments where id = e.department_id)),
    'salary', v_sal, 'branch_id', v_branch, 'template', nullif(s.letter_templates ->> (p_type || '_' || v_lang), ''),
    'signer_name', coalesce(case when v_lang = 'en' then s.signer_name_en end, s.signer_name,
                            (select full_name from org_members where org_id = e.org_id and user_id = auth.uid())),
    'signer_title', coalesce(case when v_lang = 'en' then s.signer_title_en end, s.signer_title, case when v_lang = 'en' then 'Human Resources' else 'الموارد البشرية' end),
    'signature_id', case when s.show_seal then _ess_current_seal(e.org_id, v_branch, 'signature') end,
    'stamp_id', case when s.show_seal then _ess_current_seal(e.org_id, v_branch, 'stamp') end,
    'show_seal', s.show_seal,
    'attestation', case when v_chamber then 'chamber' else 'none' end,
    'attest_status', case when v_chamber then 'awaiting' end,
    'attest_expected_on', case when v_chamber and s.attest_expected_days is not null then local_today() + s.attest_expected_days end);
end $$;

-- 0051 _ess_issue_letter + 0053: the row comes from _ess_letter_draft() (same checks, same values); numbering,
-- token, the attestation history and the audit entry are unchanged
create or replace function _ess_issue_letter(p_employee uuid, p_type text, p_lang text, p_include_salary boolean,
                                             p_addressee text, p_request uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare d jsonb; v_id uuid; v_org uuid; v_emp uuid; v_chamber boolean;
begin
  d := _ess_letter_draft(p_employee, p_type, p_lang, p_include_salary, p_addressee, p_request);          -- 0053
  v_org := (d ->> 'org_id')::uuid; v_emp := (d ->> 'employee_id')::uuid; v_chamber := d ->> 'attestation' = 'chamber';
  insert into ess_letters (org_id, employee_id, request_id, letter_type, lang, include_salary, addressee, number, token,
                           employee, salary, branch_id, template, signer_name, signer_title,
                           signature_id, stamp_id, attestation, attest_status, attest_status_at, attest_expected_on)
  values (v_org, v_emp, p_request, d ->> 'letter_type', d ->> 'lang', (d ->> 'include_salary')::boolean, d ->> 'addressee',
          next_doc_number(v_org, 'LTR'), encode(extensions.gen_random_bytes(16), 'hex'),
          d -> 'employee', nullif(d -> 'salary', 'null'::jsonb), (d ->> 'branch_id')::uuid, d ->> 'template', d ->> 'signer_name', d ->> 'signer_title',
          (d ->> 'signature_id')::uuid, (d ->> 'stamp_id')::uuid, d ->> 'attestation', d ->> 'attest_status',
          case when v_chamber then now() end, (d ->> 'attest_expected_on')::date)
  returning id into v_id;
  if v_chamber then
    insert into ess_letter_attest_events (org_id, letter_id, employee_id, status, actor_name)
    values (v_org, v_id, v_emp, 'awaiting', (select full_name from org_members where org_id = v_org and user_id = auth.uid()));
  end if;
  perform log_audit(v_org, 'ess.letter.issue', 'ess_letter', v_id::text,
                    jsonb_build_object('employee_id', v_emp, 'type', p_type, 'number', (select number from ess_letters where id = v_id),
                                       'salary', (d ->> 'include_salary')::boolean,
                                       'attestation', case when v_chamber then 'chamber' else 'none' end,
                                       'signature_id', (select signature_id from ess_letters where id = v_id),
                                       'stamp_id', (select stamp_id from ess_letters where id = v_id)));
  return v_id;
end $$;

-- the draft as letter_document() would return it after issue: images resolved, no number / token yet
create or replace function _ess_letter_draft_doc(d jsonb)
returns jsonb language sql stable security definer set search_path = public as $$
  select (d - 'org_id' - 'signature_id' - 'stamp_id')
    || jsonb_build_object('id', null, 'number', null, 'token', null, 'status', 'valid', 'issue_date', local_today(), 'preview', true,
                          'signature_image', (select image_data from ess_letter_seals where id = (d ->> 'signature_id')::uuid),
                          'stamp_image', (select image_data from ess_letter_seals where id = (d ->> 'stamp_id')::uuid),
                          'attest_history', '[]'::jsonb)
$$;

-- HR issuing directly: the same arguments and checks as hr_issue_letter (0048)
create or replace function hr_letter_preview(p_employee uuid, p_type text, p_lang text default 'ar', p_include_salary boolean default false,
                                             p_addressee text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.manage');
begin
  if not exists (select 1 from employees where id = p_employee and org_id = v_org) or not branch_allowed(_employee_branch(p_employee)) then
    raise exception 'employee not found';
  end if;
  if coalesce(p_include_salary, false) and not has_perm('hr.salaries') then raise exception 'permission denied: hr.salaries' using errcode = '42501'; end if;
  return _ess_letter_draft_doc(_ess_letter_draft(p_employee, p_type, p_lang, p_include_salary, p_addressee, null));
end $$;

-- a pending letter request: the letter its approval would issue (an approver of the current step or HR — in both cases
-- the employee's branch must be in the caller's scope)
create or replace function ess_request_letter_preview(p_request uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id(); q ess_requests%rowtype; v_req uuid; v_mine boolean; v_left int; d jsonb; v_hide boolean;
begin
  select * into q from ess_requests where id = p_request and org_id = v_org and kind = 'letter';
  if not found then raise exception 'request not found'; end if;
  select id into v_req from approval_requests where doc_type = 'ess_request' and doc_id = q.id order by submitted_at desc limit 1;
  v_mine := exists (select 1 from my_approvals() m where m.request_id = v_req);
  if not ((v_mine or has_perm('hr.view')) and branch_allowed(_employee_branch(q.employee_id))) then
    raise exception 'request not found';
  end if;
  if q.status <> 'pending' then raise exception 'the request is no longer pending'; end if;
  d := _ess_letter_draft(q.employee_id, q.subtype, q.payload ->> 'lang', (q.payload ->> 'include_salary')::boolean, q.payload ->> 'addressee', q.id);
  v_hide := jsonb_typeof(d -> 'salary') = 'object' and not has_perm('hr.salaries');
  if v_hide then d := jsonb_set(d, '{salary}', 'null'::jsonb); end if;
  select count(*) into v_left from approval_steps where request_id = v_req and status = 'pending';
  return _ess_letter_draft_doc(d) || jsonb_build_object('salary_hidden', v_hide, 'final_step', v_left <= 1);
end $$;

-- ── 3. who may call what ────────────────────────────────────────────────
revoke execute on function _ess_letter_draft(uuid, text, text, boolean, text, uuid), _ess_letter_draft_doc(jsonb)
  from public, anon, authenticated;
revoke execute on function portal_preview(uuid), hr_letter_preview(uuid, text, text, boolean, text), ess_request_letter_preview(uuid)
  from public, anon;
grant execute on function portal_preview(uuid), hr_letter_preview(uuid, text, text, boolean, text), ess_request_letter_preview(uuid)
  to authenticated, service_role;
