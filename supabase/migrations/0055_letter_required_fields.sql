-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0055 — Letters: the employee data a letter states is required
--                 to issue it (بيانات الخطاب الإلزامية)
-- ════════════════════════════════════════════════════════════════════════
-- A letter used to be issued with «—» in place of a missing national ID (or
-- job title, hire date …). Saudi banks and embassies reject such a letter, so
-- the rule is now: every employee field the letter's template actually uses
-- must be filled before the letter is issued.
--
-- 1. _ess_letter_missing(draft) — the missing fields of a letter draft
--    (0053 _ess_letter_draft), derived from the template in use: the
--    company's own text if set, else the built-in text for that type and
--    language (src/lib/ess.js DEFAULT_LETTER_TEMPLATES — all of them use the
--    name, nationality, ID type and number, job title and hire date; the
--    experience letter also the end date; the [salary] part only when the
--    letter states the salary). Placeholder → field:
--      employee_name → employee_name (Arabic letter) | name_en (English letter)
--      nationality, id_type → nationality      national_id → national_id
--      job_title → job_title    hire_date → hire_date    end_date → end_date
--      salary_total, salary_words, salary_breakdown, basic, housing,
--      transport, other → salary (only when the letter states the salary;
--      missing = no pay record or a zero total)
--    department, title, addressee, company_name … are never required (they
--    are optional or have a default). Mirrored in JS: requiredLetterFields /
--    missingLetterFields (src/lib/ess.js) — keep both in step.
-- 2. _ess_issue_letter() refuses a draft with missing fields:
--    «لا يمكن إصدار الخطاب — بيانات ناقصة في ملف الموظف: رقم الهوية / Cannot
--    issue the letter — missing in the employee file: ID number». This covers
--    HR's direct issue (hr_issue_letter) and the final approval of an
--    employee's letter request: the trigger ess_approval_sync() issues the
--    letter inside decide_approval_step()'s transaction, so the error rolls
--    the whole approval back (the step stays pending, no audit / event / notice
--    is left) — approve-and-issue is atomic. Earlier steps approve as before;
--    HR completes the file before the last one.
-- 3. The previews (hr_letter_preview, ess_request_letter_preview) return
--    missing: [keys]. The request preview computes it before the salary is
--    hidden from an approver without hr.salaries.
-- 4. my_letter_missing(type, lang, include_salary) — the employee, at request
--    time, sees which of their fields are missing (they may still submit).
-- Functions redefined (latest definition copied, change marked «0055»):
--   _ess_issue_letter, _ess_letter_draft_doc, ess_request_letter_preview
--   (latest: 0053_portal_preview_letter_preview.sql).
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. the missing fields of a draft ────────────────────────────────────
create or replace function _ess_letter_missing(d jsonb)
returns text[] language plpgsql immutable set search_path = public as $$
declare v_tpl text := nullif(d ->> 'template', ''); v_incl boolean := coalesce((d ->> 'include_salary')::boolean, false);
        v_type text := d ->> 'letter_type'; v_en boolean := d ->> 'lang' = 'en'; e jsonb := coalesce(d -> 'employee', '{}'::jsonb);
        ph text[]; v_out text[] := '{}';
        v_sal text[] := array['salary_total','salary_words','salary_breakdown','basic','housing','transport','other'];
begin
  if v_tpl is null then                                   -- the built-in texts (src/lib/ess.js DEFAULT_LETTER_TEMPLATES)
    ph := array['employee_name','nationality','id_type','national_id','job_title','hire_date'];
    if v_type = 'experience' then ph := ph || 'end_date'::text; end if;
    if v_incl and v_type in ('salary', 'to_whom') then ph := ph || array['salary_total','salary_words']; end if;
  else
    if not v_incl then v_tpl := regexp_replace(v_tpl, '\[salary\].*?\[/salary\]', '', 'g'); end if;
    select coalesce(array_agg(distinct m[1]), '{}') into ph from regexp_matches(v_tpl, '\{([a-z_]+)\}', 'g') m;
  end if;
  if 'employee_name' = any(ph) and nullif(trim(coalesce(e ->> case when v_en then 'name_en' else 'name_ar' end, '')), '') is null then
    v_out := v_out || (case when v_en then 'name_en' else 'employee_name' end)::text;
  end if;
  if ph && array['nationality','id_type'] and nullif(trim(coalesce(e ->> 'nationality', '')), '') is null then v_out := v_out || 'nationality'::text; end if;
  if 'national_id' = any(ph) and nullif(trim(coalesce(e ->> 'national_id', '')), '') is null then v_out := v_out || 'national_id'::text; end if;
  if 'job_title' = any(ph) and nullif(trim(coalesce(e ->> 'job_title', '')), '') is null then v_out := v_out || 'job_title'::text; end if;
  if 'hire_date' = any(ph) and nullif(e ->> 'hire_date', '') is null then v_out := v_out || 'hire_date'::text; end if;
  if 'end_date' = any(ph) and nullif(e ->> 'termination_date', '') is null then v_out := v_out || 'end_date'::text; end if;
  if v_incl and ph && v_sal
     and (jsonb_typeof(d -> 'salary') is distinct from 'object' or coalesce((d -> 'salary' ->> 'total')::numeric, 0) <= 0) then
    v_out := v_out || 'salary'::text;
  end if;
  return v_out;
end $$;

-- the bilingual list of missing fields («رقم الهوية، المسمى الوظيفي / ID number, Job title»)
create or replace function _ess_letter_missing_labels(p text[], p_en boolean)
returns text language sql immutable set search_path = public as $$
  select string_agg(case k
           when 'employee_name' then case when p_en then 'Employee name' else 'اسم الموظف' end
           when 'name_en' then case when p_en then 'Name in English' else 'الاسم بالإنجليزية' end
           when 'nationality' then case when p_en then 'Nationality' else 'الجنسية' end
           when 'national_id' then case when p_en then 'ID number' else 'رقم الهوية' end
           when 'job_title' then case when p_en then 'Job title' else 'المسمى الوظيفي' end
           when 'hire_date' then case when p_en then 'Hire date' else 'تاريخ التعيين' end
           when 'end_date' then case when p_en then 'End of service date' else 'تاريخ انتهاء الخدمة' end
           when 'salary' then case when p_en then 'Salary details' else 'بيانات الراتب' end
           else k end, case when p_en then ', ' else '، ' end order by o)
    from unnest(p) with ordinality as u(k, o)
$$;

-- ── 2. issuing refuses missing fields ───────────────────────────────────
-- 0053 _ess_issue_letter + 0055: the draft's missing fields stop the issue (HR direct issue and the final approval)
create or replace function _ess_issue_letter(p_employee uuid, p_type text, p_lang text, p_include_salary boolean,
                                             p_addressee text, p_request uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare d jsonb; v_id uuid; v_org uuid; v_emp uuid; v_chamber boolean; v_missing text[];
begin
  d := _ess_letter_draft(p_employee, p_type, p_lang, p_include_salary, p_addressee, p_request);          -- 0053
  v_missing := _ess_letter_missing(d);                                                                  -- 0055
  if cardinality(v_missing) > 0 then
    raise exception 'لا يمكن إصدار الخطاب — بيانات ناقصة في ملف الموظف: % / Cannot issue the letter — missing in the employee file: %',
      _ess_letter_missing_labels(v_missing, false), _ess_letter_missing_labels(v_missing, true)
      using errcode = 'P0001', hint = 'missing: ' || array_to_string(v_missing, ',');
  end if;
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

-- ── 3. the previews say what is missing ─────────────────────────────────
-- 0053 _ess_letter_draft_doc + 0055: missing (kept when the caller computed it already)
create or replace function _ess_letter_draft_doc(d jsonb)
returns jsonb language sql stable security definer set search_path = public as $$
  select (d - 'org_id' - 'signature_id' - 'stamp_id')
    || jsonb_build_object('id', null, 'number', null, 'token', null, 'status', 'valid', 'issue_date', local_today(), 'preview', true,
                          'signature_image', (select image_data from ess_letter_seals where id = (d ->> 'signature_id')::uuid),
                          'stamp_image', (select image_data from ess_letter_seals where id = (d ->> 'stamp_id')::uuid),
                          'attest_history', '[]'::jsonb,
                          'missing', coalesce(d -> 'missing', to_jsonb(_ess_letter_missing(d))))            -- 0055
$$;

-- 0053 ess_request_letter_preview + 0055: missing is computed before the salary is hidden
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
  d := d || jsonb_build_object('missing', to_jsonb(_ess_letter_missing(d)));                               -- 0055
  v_hide := jsonb_typeof(d -> 'salary') = 'object' and not has_perm('hr.salaries');
  if v_hide then d := jsonb_set(d, '{salary}', 'null'::jsonb); end if;
  select count(*) into v_left from approval_steps where request_id = v_req and status = 'pending';
  return _ess_letter_draft_doc(d) || jsonb_build_object('salary_hidden', v_hide, 'final_step', v_left <= 1);
end $$;

-- ── 4. the employee, at request time ────────────────────────────────────
-- the fields of my file that a letter of this kind needs and that are empty (the request is still allowed; HR completes
-- the file before the letter is issued). Same normalisation of include_salary as my_request_create (0051).
create or replace function my_letter_missing(p_type text, p_lang text default 'ar', p_include_salary boolean default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype; v_incl boolean;
begin
  e := _ess_me('letters');
  if p_type is null or p_type not in ('salary','employment','to_whom','experience') then raise exception 'unknown letter type'; end if;
  if coalesce(p_lang, 'ar') not in ('ar','en') then raise exception 'letter language is ar or en'; end if;
  if p_type = 'experience' and e.status <> 'terminated' and e.termination_date is null then return '[]'::jsonb; end if;
  v_incl := p_type in ('salary','to_whom') and coalesce(p_include_salary, p_type = 'salary');
  return to_jsonb(_ess_letter_missing(_ess_letter_draft(e.id, p_type, coalesce(p_lang, 'ar'), v_incl, null, null)));
end $$;

-- ── 5. who may call what ────────────────────────────────────────────────
revoke execute on function _ess_letter_missing(jsonb), _ess_letter_missing_labels(text[], boolean) from public, anon, authenticated;
revoke execute on function my_letter_missing(text, text, boolean) from public, anon;
grant execute on function my_letter_missing(text, text, boolean) to authenticated, service_role;
