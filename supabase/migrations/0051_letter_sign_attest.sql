-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0051 — Letters: e-signature and stamp, and chamber-attested letters
--                 (التوقيع والختم في الخطابات، والخطاب المصدّق من الغرفة التجارية)
-- ════════════════════════════════════════════════════════════════════════
-- 1. Signature and stamp images (ess_letter_seals)
--   • Stored like the company letterhead (0023 org_letterhead / 0037
--     branch_letterhead): a PNG / JPEG data URL in a Postgres table, private to
--     the company by RLS, with a branch override (a branch's own image wins
--     over the company's). No Supabase Storage bucket is involved.
--   • One table, versioned: kind signature | stamp, branch_id null = company.
--     Upload = a new version (the previous current one is retired); remove =
--     retire (or delete, when no letter ever used that version). The image of
--     a version never changes (trigger).
--   • Snapshot rule: a letter references the exact versions it was issued with
--     (ess_letters.signature_id / stamp_id). Replacing or removing an image, or
--     switching «إظهار التوقيع والختم في الخطابات» off, changes future letters
--     only — an issued letter always renders as issued. The signer name and
--     title were already copied onto the letter at issue (0048).
--   • HR (hr.view) reads the current images; writes only through
--     ess_seal_upload / ess_seal_remove (hr.manage, audited, image bytes
--     checked to be PNG / JPEG). A branch-restricted HR user manages only the
--     images of their branches; the company-wide images need all branches.
--   • The employee gets the images only inside letter_document() of their own
--     letter; verify_letter() (public) is unchanged and never returns them.
-- 2. Normal vs chamber-attested letter
--   • The employee picks «عادي» or «مصدّق من الغرفة التجارية» for salary,
--     employment and to-whom letters (request payload attestation: normal |
--     chamber); the company can switch the attested option off and show
--     instructions (fees, pickup) and an expected number of days.
--   • On issue a chamber letter starts at «صدر — بانتظار التصديق» (awaiting) →
--     «أُرسل للغرفة التجارية» (sent) → «تم التصديق» (attested, with the attested
--     PDF / scan uploaded). The attestation itself is done outside the system
--     (the chamber's e-service). HR may also start tracking a letter issued
--     directly. Every change: history row, audit log, e-mail to the employee
--     (kind ess_letter_attest, company notification settings like decisions).
--   • ess_letters stays the letter record (status columns added);
--     ess_letter_attest_events (history) and ess_letter_files (the attested
--     copy) carry the branch scope (RESTRICTIVE policy + zzscope trigger, 0043).
--   • Attention items for hr.manage: attested letters not yet sent, and letters
--     sent more than N days ago (ess_settings.attest_remind_days, default 7).
-- Functions redefined (latest definition copied, change marked «0051»):
--   _ess_settings, save_ess_settings, _ess_issue_letter, my_request_create,
--   letter_document (latest: 0048) · my_letters (0048; dropped and recreated —
--   the result columns grow) · attention_items (latest: 0048; the addition is
--   delimited by «0051 LETTERS») · notification_outbox_kind_check (latest: 0048).
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. settings ─────────────────────────────────────────────────────────
alter table ess_settings
  add column show_seal              boolean not null default true,
  add column attest_enabled         boolean not null default true,
  add column attest_instructions    text check (length(attest_instructions) <= 2000),
  add column attest_instructions_en text check (length(attest_instructions_en) <= 2000),
  add column attest_expected_days   int check (attest_expected_days between 1 and 90),
  add column attest_remind_days     int not null default 7 check (attest_remind_days between 1 and 90);

-- 0048 _ess_settings — the defaults row carries the 0051 columns
create or replace function _ess_settings(p_org uuid)
returns ess_settings language sql stable security definer set search_path = public as $$
  select coalesce((select s from ess_settings s where s.org_id = p_org), row(p_org, true,
    '{"payslips":true,"leave":true,"letters":true,"advances":true,"data_change":true,"other":true,"announcements":true,"attendance":true}'::jsonb,
    '{}'::jsonb, null, null, null, null, null, 5, 12, 3, now(), null,
    true, true, null, null, null, 7)::ess_settings)                                  -- 0051
$$;

-- 0048 save_ess_settings + the 0051 keys (show_seal, attest_*)
create or replace function save_ess_settings(p jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.manage'); s ess_settings;
begin
  s := _ess_settings(v_org);
  insert into ess_settings (org_id, enabled, services, letter_templates, signer_name, signer_title, signer_name_en, signer_title_en,
                            payday, max_pending_letters, advance_max_months, advance_max_salaries, updated_at, updated_by,
                            show_seal, attest_enabled, attest_instructions, attest_instructions_en, attest_expected_days, attest_remind_days)
  values (v_org,
          coalesce((p ->> 'enabled')::boolean, s.enabled),
          case when jsonb_typeof(p -> 'services') = 'object' then s.services || (p -> 'services') else s.services end,
          case when jsonb_typeof(p -> 'letter_templates') = 'object' then p -> 'letter_templates' else s.letter_templates end,
          case when p ? 'signer_name' then nullif(trim(p ->> 'signer_name'), '') else s.signer_name end,
          case when p ? 'signer_title' then nullif(trim(p ->> 'signer_title'), '') else s.signer_title end,
          case when p ? 'signer_name_en' then nullif(trim(p ->> 'signer_name_en'), '') else s.signer_name_en end,
          case when p ? 'signer_title_en' then nullif(trim(p ->> 'signer_title_en'), '') else s.signer_title_en end,
          case when p ? 'payday' then nullif(p ->> 'payday', '')::int else s.payday end,
          coalesce(nullif(p ->> 'max_pending_letters', '')::int, s.max_pending_letters),
          coalesce(nullif(p ->> 'advance_max_months', '')::int, s.advance_max_months),
          coalesce(nullif(p ->> 'advance_max_salaries', '')::numeric, s.advance_max_salaries),
          now(), auth.uid(),
          -- 0051
          coalesce((p ->> 'show_seal')::boolean, s.show_seal),
          coalesce((p ->> 'attest_enabled')::boolean, s.attest_enabled),
          case when p ? 'attest_instructions' then nullif(trim(p ->> 'attest_instructions'), '') else s.attest_instructions end,
          case when p ? 'attest_instructions_en' then nullif(trim(p ->> 'attest_instructions_en'), '') else s.attest_instructions_en end,
          case when p ? 'attest_expected_days' then nullif(p ->> 'attest_expected_days', '')::int else s.attest_expected_days end,
          coalesce(nullif(p ->> 'attest_remind_days', '')::int, s.attest_remind_days))
  on conflict (org_id) do update set enabled = excluded.enabled, services = excluded.services, letter_templates = excluded.letter_templates,
    signer_name = excluded.signer_name, signer_title = excluded.signer_title, signer_name_en = excluded.signer_name_en,
    signer_title_en = excluded.signer_title_en, payday = excluded.payday, max_pending_letters = excluded.max_pending_letters,
    advance_max_months = excluded.advance_max_months, advance_max_salaries = excluded.advance_max_salaries,
    show_seal = excluded.show_seal, attest_enabled = excluded.attest_enabled, attest_instructions = excluded.attest_instructions,
    attest_instructions_en = excluded.attest_instructions_en, attest_expected_days = excluded.attest_expected_days,
    attest_remind_days = excluded.attest_remind_days,
    updated_at = now(), updated_by = auth.uid();
  perform log_audit(v_org, 'ess.settings', 'ess_settings', v_org::text, p - 'letter_templates');
end $$;

-- ── 2. signature and stamp images (versioned) ───────────────────────────
create table ess_letter_seals (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  branch_id   uuid,                                       -- null: the company's; else that branch's own (override)
  kind        text not null check (kind in ('signature', 'stamp')),
  image_data  text not null constraint ess_letter_seals_image
                check (image_data ~ '^data:image/(png|jpeg);base64,' and length(image_data) <= 700000),
  width       int check (width between 1 and 4000),
  height      int check (height between 1 and 4000),
  created_at  timestamptz not null default now(),
  created_by  uuid default auth.uid(),
  retired_at  timestamptz,                                -- replaced or removed: kept for the letters that used it
  retired_by  uuid,
  foreign key (org_id, branch_id) references branches(org_id, id)
);
-- one current image of each kind per company and per branch
create unique index ess_letter_seals_current on ess_letter_seals (org_id, coalesce(branch_id, '00000000-0000-0000-0000-000000000000'::uuid), kind)
  where retired_at is null;
alter table ess_letter_seals enable row level security;
create policy ess_letter_seals_read on ess_letter_seals for select to authenticated
  using (org_id = (select current_org_id()) and (select has_perm('hr.view')));
create policy ess_letter_seals_branch_scope on ess_letter_seals as restrictive for all to authenticated
  using (branch_id is null or (select branch_scope()) is null or branch_id = any((select branch_scope())::uuid[]))
  with check (branch_id is null or (select branch_scope()) is null or branch_id = any((select branch_scope())::uuid[]));
revoke all on ess_letter_seals from anon;
revoke insert, update, delete on ess_letter_seals from authenticated, anon;   -- ess_seal_upload() / ess_seal_remove()
-- a branch image: the branch scope guard of 0043 (company images: the functions require access to all branches)
create trigger ess_letter_seals_zzscope before insert or update on ess_letter_seals
  for each row when (new.branch_id is not null) execute function branch_scope_guard('self');
create trigger ess_letter_seals_zzscope_del before delete on ess_letter_seals
  for each row when (old.branch_id is not null) execute function branch_scope_guard('self');

-- a version is immutable: only its retirement is recorded
create or replace function _ess_seal_immutable()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.image_data is distinct from old.image_data or new.kind <> old.kind or new.org_id <> old.org_id
     or new.branch_id is distinct from old.branch_id or new.created_at <> old.created_at then
    raise exception 'a signature / stamp version cannot be changed — upload a new one';
  end if;
  if old.retired_at is not null and new.retired_at is distinct from old.retired_at then
    raise exception 'a retired signature / stamp version stays retired';
  end if;
  return new;
end $$;
create trigger ess_letter_seals_immutable before update on ess_letter_seals for each row execute function _ess_seal_immutable();

-- the image a new letter uses: the branch's own, otherwise the company's
create or replace function _ess_current_seal(p_org uuid, p_branch uuid, p_kind text)
returns uuid language sql stable security definer set search_path = public as $$
  select coalesce(
    (select id from ess_letter_seals where org_id = p_org and branch_id = p_branch and kind = p_kind and retired_at is null),
    (select id from ess_letter_seals where org_id = p_org and branch_id is null and kind = p_kind and retired_at is null))
$$;

-- who may manage the images of a scope: hr.manage; a branch in the caller's scope; the company's only with every branch
create or replace function _ess_seal_scope(p_branch uuid)
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.manage');
begin
  if p_branch is null then
    if branch_scope() is not null then
      raise exception 'branch access denied: the company-wide signature and stamp need access to all branches' using errcode = '42501';
    end if;
  elsif not exists (select 1 from branches where id = p_branch and org_id = v_org) or not branch_allowed(p_branch) then
    raise exception 'branch not found';
  end if;
  return v_org;
end $$;

-- upload (or replace) the signature / stamp of the company or of a branch: PNG or JPEG, ~500 KB at most
create or replace function ess_seal_upload(p_kind text, p_image text, p_branch uuid default null, p_width int default null, p_height int default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := _ess_seal_scope(p_branch); v_bytes bytea; v_mime text; v_old uuid; v_id uuid;
begin
  if p_kind is null or p_kind not in ('signature', 'stamp') then raise exception 'the image is a signature or a stamp'; end if;
  v_mime := substring(coalesce(p_image, '') from '^data:(image/(?:png|jpeg));base64,');
  if v_mime is null then raise exception 'the image must be PNG or JPEG'; end if;
  if length(p_image) > 700000 then raise exception 'the image is too large — 500 KB at most'; end if;
  begin
    v_bytes := decode(substring(p_image from position(',' in p_image) + 1 for 16), 'base64');
  exception when others then raise exception 'the image must be PNG or JPEG';
  end;
  if not ((v_mime = 'image/png' and substring(v_bytes from 1 for 8) = '\x89504e470d0a1a0a'::bytea)
       or (v_mime = 'image/jpeg' and substring(v_bytes from 1 for 3) = '\xffd8ff'::bytea)) then
    raise exception 'the image must be PNG or JPEG';
  end if;
  select id into v_old from ess_letter_seals
   where org_id = v_org and branch_id is not distinct from p_branch and kind = p_kind and retired_at is null for update;
  if v_old is not null then
    update ess_letter_seals set retired_at = now(), retired_by = auth.uid() where id = v_old;
  end if;
  insert into ess_letter_seals (org_id, branch_id, kind, image_data, width, height)
  values (v_org, p_branch, p_kind, p_image, p_width, p_height)
  returning id into v_id;
  perform log_audit(v_org, 'ess.seal.upload', 'ess_letter_seal', v_id::text,
                    jsonb_build_object('kind', p_kind, 'branch_id', p_branch, 'replaces', v_old, 'mime', v_mime, 'size', length(p_image)));
  return v_id;
end $$;

-- remove the current signature / stamp: retired (kept for the letters issued with it) or deleted when no letter used it
create or replace function ess_seal_remove(p_kind text, p_branch uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := _ess_seal_scope(p_branch); v_id uuid; v_used boolean;
begin
  select id into v_id from ess_letter_seals
   where org_id = v_org and branch_id is not distinct from p_branch and kind = p_kind and retired_at is null for update;
  if v_id is null then raise exception 'no current % to remove', coalesce(p_kind, 'image'); end if;
  v_used := exists (select 1 from ess_letters where signature_id = v_id or stamp_id = v_id);
  if v_used then
    update ess_letter_seals set retired_at = now(), retired_by = auth.uid() where id = v_id;
  else
    delete from ess_letter_seals where id = v_id;
  end if;
  perform log_audit(v_org, 'ess.seal.remove', 'ess_letter_seal', v_id::text,
                    jsonb_build_object('kind', p_kind, 'branch_id', p_branch, 'kept_for_issued_letters', v_used));
end $$;

-- ── 3. letters: the images used, attestation ────────────────────────────
alter table ess_letters
  add column signature_id       uuid references ess_letter_seals(id),
  add column stamp_id           uuid references ess_letter_seals(id),
  add column attestation        text not null default 'none' check (attestation in ('none', 'chamber')),
  add column attest_status      text check (attest_status in ('awaiting', 'sent', 'attested')),
  add column attest_status_at   timestamptz,
  add column attest_expected_on date,
  add column attest_note        text check (length(attest_note) <= 1000),
  add constraint ess_letters_attest_status check ((attestation = 'none') = (attest_status is null));
create index on ess_letters(org_id, attest_status) where attest_status is not null;

-- the attestation history of a letter
create table ess_letter_attest_events (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  letter_id   uuid not null references ess_letters(id) on delete cascade,
  employee_id uuid not null references employees(id) on delete cascade,
  status      text not null check (status in ('awaiting', 'sent', 'attested')),
  note        text,
  file_name   text,                                       -- when an attested copy was uploaded with this step
  actor_id    uuid default auth.uid(),
  actor_name  text,
  created_at  timestamptz not null default now()
);
create index on ess_letter_attest_events(letter_id, created_at);
alter table ess_letter_attest_events enable row level security;
create policy ess_letter_attest_events_read on ess_letter_attest_events for select to authenticated
  using (org_id = (select current_org_id()) and (select has_perm('hr.view')));
create policy ess_letter_attest_events_branch_scope on ess_letter_attest_events as restrictive for all to authenticated
  using ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]))
  with check ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]));
revoke all on ess_letter_attest_events from anon;
revoke insert, update, delete on ess_letter_attest_events from authenticated;
create trigger ess_letter_attest_events_zzscope before insert or update or delete on ess_letter_attest_events
  for each row execute function branch_scope_guard('employee');

-- the attested copy (PDF or a scan), one per letter; read through letter_attested_file()
create table ess_letter_files (
  letter_id   uuid primary key references ess_letters(id) on delete cascade,
  org_id      uuid not null references organizations(id) on delete cascade,
  employee_id uuid not null references employees(id) on delete cascade,
  file_name   text not null check (length(file_name) between 1 and 200),
  file_data   text not null constraint ess_letter_files_data
                check (file_data ~ '^data:(application/pdf|image/png|image/jpeg);base64,' and length(file_data) <= 7000000),
  uploaded_at timestamptz not null default now(),
  uploaded_by uuid default auth.uid()
);
alter table ess_letter_files enable row level security;
-- no select policy: the file is fetched by letter_attested_file() (the employee or HR, with the letter's rules)
create policy ess_letter_files_branch_scope on ess_letter_files as restrictive for all to authenticated
  using ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]))
  with check ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]));
revoke all on ess_letter_files from anon, authenticated;
create trigger ess_letter_files_zzscope before insert or update or delete on ess_letter_files
  for each row execute function branch_scope_guard('employee');

alter table notification_outbox drop constraint notification_outbox_kind_check;
alter table notification_outbox add constraint notification_outbox_kind_check
  check (kind in ('ar_reminder','digest','doc_expiry','approval_request','test','ess_decision','ess_letter_attest'));   -- 0048 list + 0051

-- e-mail to the employee on each attestation step (same switch as the portal decisions: notifications + approvals on)
create or replace function _ess_notify_attest(p_letter uuid, p_status text, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare s notification_settings%rowtype; l ess_letters%rowtype; e employees%rowtype; v_to text;
begin
  select * into l from ess_letters where id = p_letter;
  select * into s from notification_settings where org_id = l.org_id;
  if not coalesce(s.enabled and s.approvals_enabled, false) then return; end if;
  select * into e from employees where id = l.employee_id;
  v_to := coalesce((select m.email from org_members m where m.org_id = l.org_id and m.user_id = e.user_id), e.email);
  perform _notif_queue(l.org_id, 'ess_letter_attest', v_to, e.first_name_ar || ' ' || e.last_name_ar, 'ess_letter', l.id,
                       'ltr-attest:' || l.id || ':' || p_status,
                       jsonb_build_object('employee_name', e.first_name_ar || ' ' || e.last_name_ar, 'letter_number', l.number,
                                          'letter_type', l.letter_type, 'status', p_status, 'note', p_note,
                                          'expected_on', l.attest_expected_on, 'link', '/me/letters/' || l.id));
exception when others then
  raise warning 'letter attestation e-mail not queued: %', sqlerrm;
end $$;

-- record one attestation step (internal): letter columns, history, notification
create or replace function _ess_attest_step(p_letter uuid, p_status text, p_note text, p_file_name text)
returns void language plpgsql security definer set search_path = public as $$
declare l ess_letters%rowtype;
begin
  update ess_letters set attestation = 'chamber', attest_status = p_status, attest_status_at = now(),
         attest_note = coalesce(nullif(left(trim(coalesce(p_note, '')), 1000), ''), attest_note)
   where id = p_letter returning * into l;
  insert into ess_letter_attest_events (org_id, letter_id, employee_id, status, note, file_name, actor_name)
  values (l.org_id, l.id, l.employee_id, p_status, nullif(left(trim(coalesce(p_note, '')), 1000), ''), p_file_name,
          (select full_name from org_members where org_id = l.org_id and user_id = auth.uid()));
  perform _ess_notify_attest(l.id, p_status, nullif(trim(coalesce(p_note, '')), ''));
end $$;

-- ── 4. issuing: freeze the images, start the attestation ────────────────
-- 0048 _ess_issue_letter + 0051: the signature / stamp versions in use (when shown) and, for a
-- request asking for chamber attestation, the status «صدر — بانتظار التصديق»
create or replace function _ess_issue_letter(p_employee uuid, p_type text, p_lang text, p_include_salary boolean,
                                             p_addressee text, p_request uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare e employees%rowtype; s ess_settings; p employee_pay%rowtype; v_id uuid; v_sal jsonb; v_lang text := coalesce(nullif(p_lang, ''), 'ar');
        v_incl boolean := coalesce(p_include_salary, false) and p_type in ('salary', 'to_whom');
        v_branch uuid; v_chamber boolean;                                                                       -- 0051
begin
  select * into e from employees where id = p_employee;
  if p_type not in ('salary','employment','to_whom','experience') then raise exception 'unknown letter type'; end if;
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
  v_branch := _employee_branch(e.id);                                                                         -- 0051
  v_chamber := p_request is not null and p_type in ('salary', 'employment', 'to_whom')
               and (select payload ->> 'attestation' from ess_requests where id = p_request) = 'chamber';
  insert into ess_letters (org_id, employee_id, request_id, letter_type, lang, include_salary, addressee, number, token,
                           employee, salary, branch_id, template, signer_name, signer_title,
                           signature_id, stamp_id, attestation, attest_status, attest_status_at, attest_expected_on)      -- 0051
  values (e.org_id, e.id, p_request, p_type, v_lang, v_incl, nullif(trim(p_addressee), ''), next_doc_number(e.org_id, 'LTR'),
          encode(extensions.gen_random_bytes(16), 'hex'),
          jsonb_build_object('code', e.code, 'name_ar', e.first_name_ar || ' ' || e.last_name_ar,
                             'name_en', nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), ''),
                             'national_id', e.national_id, 'nationality', e.nationality, 'gender', e.gender, 'job_title', e.job_title,
                             'hire_date', e.hire_date, 'termination_date', e.termination_date,
                             'department_ar', (select name_ar from departments where id = e.department_id),
                             'department_en', (select coalesce(name_en, name_ar) from departments where id = e.department_id)),
          v_sal, v_branch, nullif(s.letter_templates ->> (p_type || '_' || v_lang), ''),
          coalesce(case when v_lang = 'en' then s.signer_name_en end, s.signer_name,
                   (select full_name from org_members where org_id = e.org_id and user_id = auth.uid())),
          coalesce(case when v_lang = 'en' then s.signer_title_en end, s.signer_title, case when v_lang = 'en' then 'Human Resources' else 'الموارد البشرية' end),
          -- 0051: the versions in use now (never changed later), the attestation start
          case when s.show_seal then _ess_current_seal(e.org_id, v_branch, 'signature') end,
          case when s.show_seal then _ess_current_seal(e.org_id, v_branch, 'stamp') end,
          case when v_chamber then 'chamber' else 'none' end,
          case when v_chamber then 'awaiting' end,
          case when v_chamber then now() end,
          case when v_chamber and s.attest_expected_days is not null then local_today() + s.attest_expected_days end)
  returning id into v_id;
  if v_chamber then                                                                                           -- 0051
    insert into ess_letter_attest_events (org_id, letter_id, employee_id, status, actor_name)
    values (e.org_id, v_id, e.id, 'awaiting', (select full_name from org_members where org_id = e.org_id and user_id = auth.uid()));
  end if;
  perform log_audit(e.org_id, 'ess.letter.issue', 'ess_letter', v_id::text,
                    jsonb_build_object('employee_id', e.id, 'type', p_type, 'number', (select number from ess_letters where id = v_id), 'salary', v_incl,
                                       'attestation', case when v_chamber then 'chamber' else 'none' end,                     -- 0051
                                       'signature_id', (select signature_id from ess_letters where id = v_id),
                                       'stamp_id', (select stamp_id from ess_letters where id = v_id)));
  return v_id;
end $$;

-- 0048 my_request_create + 0051: a letter request chooses normal | chamber attestation
create or replace function my_request_create(p_kind text, p_subtype text, p_payload jsonb, p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare e employees%rowtype; s ess_settings; v_id uuid; v jsonb := '{}'::jsonb; k text; v_amt numeric; v_months int; v_pay numeric;
        v_service text := case p_kind when 'letter' then 'letters' when 'data_change' then 'data_change' when 'advance' then 'advances' else 'other' end;
        v_att text;                                                                                           -- 0051
begin
  if p_kind is null or p_kind not in ('letter','data_change','advance','other') then raise exception 'unknown request type'; end if;
  e := _ess_me(v_service);
  s := _ess_settings(e.org_id);
  p_payload := coalesce(p_payload, '{}'::jsonb);
  if (select count(*) from ess_requests where employee_id = e.id and status = 'pending') >= 10 then
    raise exception 'you already have 10 pending requests — wait for a decision first';
  end if;
  if p_kind = 'letter' then
    if p_subtype is null or p_subtype not in ('salary','employment','to_whom','experience') then raise exception 'unknown letter type'; end if;
    if coalesce(p_payload ->> 'lang', 'ar') not in ('ar','en') then raise exception 'letter language is ar or en'; end if;
    if p_subtype = 'experience' and e.status <> 'terminated' and e.termination_date is null then
      raise exception 'an experience letter is for an employee whose service has ended';
    end if;
    if (select count(*) from ess_requests where employee_id = e.id and kind = 'letter' and status = 'pending') >= s.max_pending_letters then
      raise exception 'you already have % pending letter requests', s.max_pending_letters;
    end if;
    -- 0051: attestation
    v_att := coalesce(nullif(p_payload ->> 'attestation', ''), 'normal');
    if v_att not in ('normal', 'chamber') then raise exception 'attestation is normal or chamber'; end if;
    if v_att = 'chamber' and not s.attest_enabled then raise exception 'chamber-attested letters are not offered by this company'; end if;
    if v_att = 'chamber' and p_subtype not in ('salary', 'employment', 'to_whom') then
      raise exception 'chamber attestation is for salary, employment and to-whom letters';
    end if;
    v := jsonb_build_object('lang', coalesce(p_payload ->> 'lang', 'ar'),
                            'include_salary', p_subtype in ('salary','to_whom') and coalesce((p_payload ->> 'include_salary')::boolean, p_subtype = 'salary'),
                            'addressee', nullif(left(trim(coalesce(p_payload ->> 'addressee', '')), 200), ''),
                            'attestation', v_att);                                                            -- 0051
  elsif p_kind = 'data_change' then
    p_subtype := null;
    foreach k in array array['phone','address','emergency_contact_name','emergency_contact_phone','emergency_contact_relation','bank_name','iban'] loop
      if p_payload ? k and nullif(trim(p_payload ->> k), '') is not null then
        v := v || jsonb_build_object(k, left(trim(p_payload ->> k), 300));
      end if;
    end loop;
    if v = '{}'::jsonb then raise exception 'nothing to change'; end if;
    if v ? 'iban' then
      v := jsonb_set(v, '{iban}', to_jsonb(upper(regexp_replace(v ->> 'iban', '\s', '', 'g'))));
      if (v ->> 'iban') !~ '^SA[0-9]{22}$' then raise exception 'invalid IBAN — SA followed by 22 digits'; end if;
    end if;
    if v ? 'phone' and (v ->> 'phone') !~ '^\+?[0-9 ()-]{7,20}$' then raise exception 'invalid phone number'; end if;
    if exists (select 1 from ess_requests where employee_id = e.id and kind = 'data_change' and status = 'pending') then
      raise exception 'you already have a pending data change request';
    end if;
  elsif p_kind = 'advance' then
    p_subtype := null;
    v_amt := round(nullif(p_payload ->> 'amount', '')::numeric, 2);
    v_months := nullif(p_payload ->> 'months', '')::int;
    if v_amt is null or v_amt <= 0 then raise exception 'the advance amount must be above zero'; end if;
    if v_months is null or v_months < 1 or v_months > s.advance_max_months then
      raise exception 'repay the advance in 1 to % months', s.advance_max_months;
    end if;
    select basic_salary + housing_allowance + transport_allowance + other_allowances into v_pay from employee_pay where employee_id = e.id;
    if v_pay is not null and v_pay > 0 and v_amt > v_pay * s.advance_max_salaries then
      raise exception 'the advance exceeds % monthly salaries', s.advance_max_salaries;
    end if;
    if exists (select 1 from ess_requests where employee_id = e.id and kind = 'advance' and status = 'pending')
       or exists (select 1 from employee_advances where employee_id = e.id and status in ('approved','active')) then
      raise exception 'you already have an open advance';
    end if;
    v := jsonb_build_object('amount', v_amt, 'months', v_months, 'installment', round(v_amt / v_months, 2),
                            'reason', nullif(left(trim(coalesce(p_payload ->> 'reason', '')), 500), ''));
  else
    p_subtype := coalesce(nullif(left(trim(coalesce(p_subtype, '')), 60), ''), 'أخرى');
    if nullif(trim(coalesce(p_payload ->> 'text', '')), '') is null then raise exception 'write what you need'; end if;
    v := jsonb_build_object('text', left(trim(p_payload ->> 'text'), 2000));
  end if;
  insert into ess_requests (org_id, employee_id, kind, subtype, payload, note)
  values (e.org_id, e.id, p_kind, p_subtype, v, nullif(left(trim(coalesce(p_note, '')), 1000), ''))
  returning id into v_id;
  perform _ess_submit('ess_request', v_id, p_note);
  perform log_audit(e.org_id, 'ess.request.create', 'ess_request', v_id::text, jsonb_build_object('kind', p_kind, 'subtype', p_subtype));
  return v_id;
end $$;

-- ── 5. HR: the attestation steps ────────────────────────────────────────
-- p_status: awaiting (start tracking a letter issued as normal) → sent → attested (needs the attested copy:
-- p_file = {"name": "…", "data": "data:application/pdf;base64,…"}; uploading again at attested replaces it)
create or replace function set_letter_attestation(p_letter uuid, p_status text, p_note text default null, p_file jsonb default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.manage'); l ess_letters%rowtype; v_rank int; v_cur int; v_name text; v_data text; v_mime text; v_bytes bytea;
begin
  select * into l from ess_letters where id = p_letter and org_id = v_org for update;
  if not found or not branch_allowed(_employee_branch(l.employee_id)) then raise exception 'letter not found'; end if;
  if l.salary is not null and not has_perm('hr.salaries') then raise exception 'letter not found'; end if;
  if l.status <> 'valid' then raise exception 'the letter is revoked'; end if;
  v_rank := case p_status when 'awaiting' then 1 when 'sent' then 2 when 'attested' then 3 end;
  if v_rank is null then raise exception 'attestation status is awaiting, sent or attested'; end if;
  v_cur := case l.attest_status when 'awaiting' then 1 when 'sent' then 2 when 'attested' then 3 else 0 end;
  if v_cur = 0 and l.letter_type not in ('salary', 'employment', 'to_whom') then
    raise exception 'chamber attestation is for salary, employment and to-whom letters';
  end if;
  if v_rank < v_cur or (v_rank = v_cur and v_rank <> 3) then
    raise exception 'the letter is already at this attestation step';
  end if;
  if v_cur = 0 and v_rank <> 1 then raise exception 'start the attestation first (awaiting)'; end if;
  -- the attested copy
  if p_file is not null and jsonb_typeof(p_file) = 'object' then
    if v_rank <> 3 then raise exception 'the attested copy is uploaded with «تم التصديق»'; end if;
    v_name := nullif(left(trim(coalesce(p_file ->> 'name', '')), 200), '');
    v_data := p_file ->> 'data';
    v_mime := substring(coalesce(v_data, '') from '^data:(application/pdf|image/png|image/jpeg);base64,');
    if v_mime is null then raise exception 'the attested copy must be a PDF, PNG or JPEG file'; end if;
    if length(v_data) > 7000000 then raise exception 'the attested copy is too large — 5 MB at most'; end if;
    begin
      v_bytes := decode(substring(v_data from position(',' in v_data) + 1 for 16), 'base64');
    exception when others then raise exception 'the attested copy must be a PDF, PNG or JPEG file';
    end;
    if not ((v_mime = 'application/pdf' and substring(v_bytes from 1 for 4) = '\x25504446'::bytea)
         or (v_mime = 'image/png' and substring(v_bytes from 1 for 8) = '\x89504e470d0a1a0a'::bytea)
         or (v_mime = 'image/jpeg' and substring(v_bytes from 1 for 3) = '\xffd8ff'::bytea)) then
      raise exception 'the attested copy must be a PDF, PNG or JPEG file';
    end if;
    v_name := coalesce(v_name, l.number || case v_mime when 'application/pdf' then '.pdf' when 'image/png' then '.png' else '.jpg' end);
    insert into ess_letter_files (letter_id, org_id, employee_id, file_name, file_data)
    values (l.id, l.org_id, l.employee_id, v_name, v_data)
    on conflict (letter_id) do update set file_name = excluded.file_name, file_data = excluded.file_data,
                                          uploaded_at = now(), uploaded_by = auth.uid();
  elsif v_rank = 3 and not exists (select 1 from ess_letter_files where letter_id = l.id) then
    raise exception 'upload the attested copy (PDF or a scan) to mark the letter attested';
  elsif v_rank = 3 and v_cur = 3 then
    raise exception 'the letter is already at this attestation step';
  end if;
  perform _ess_attest_step(l.id, p_status, p_note, v_name);
  perform log_audit(v_org, 'ess.letter.attest', 'ess_letter', l.id::text,
                    jsonb_build_object('number', l.number, 'from', l.attest_status, 'to', p_status,
                                       'file', v_name, 'file_size', length(v_data), 'note', nullif(trim(coalesce(p_note, '')), '')));
end $$;

-- the attested copy: the letter's employee, or HR (hr.view; a letter stating the salary needs hr.salaries), own branches
create or replace function letter_attested_file(p_letter uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l ess_letters%rowtype; f ess_letter_files%rowtype;
begin
  select * into l from ess_letters where id = p_letter and org_id = current_org_id();
  if not found then raise exception 'letter not found'; end if;
  if l.employee_id = my_employee_id() then
    perform _ess_me('letters');
  elsif not (has_perm('hr.view') and (l.salary is null or has_perm('hr.salaries')) and branch_allowed(_employee_branch(l.employee_id))) then
    raise exception 'letter not found';
  end if;
  select * into f from ess_letter_files where letter_id = l.id;
  if not found then raise exception 'the attested copy is not uploaded yet'; end if;
  return jsonb_build_object('file_name', f.file_name, 'data', f.file_data, 'uploaded_at', f.uploaded_at,
                            'mime', substring(f.file_data from '^data:([a-z/]+);'));
end $$;

-- ── 6. the letter as printed / listed ───────────────────────────────────
-- 0048 letter_document + 0051: the frozen signature / stamp images, the attestation history and the attested copy (name only)
create or replace function letter_document(p_letter uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l ess_letters%rowtype;
begin
  select * into l from ess_letters where id = p_letter and org_id = current_org_id();
  if not found then raise exception 'letter not found'; end if;
  if l.employee_id = my_employee_id() then
    perform _ess_me('letters');
  elsif not (has_perm('hr.view') and (l.salary is null or has_perm('hr.salaries')) and branch_allowed(_employee_branch(l.employee_id))) then
    raise exception 'letter not found';
  end if;
  return to_jsonb(l) - 'org_id'
    -- 0051
    || jsonb_build_object(
         'signature_image', (select image_data from ess_letter_seals where id = l.signature_id),
         'stamp_image', (select image_data from ess_letter_seals where id = l.stamp_id),
         'attest_history', coalesce((select jsonb_agg(jsonb_build_object('status', v.status, 'note', v.note, 'file_name', v.file_name,
                                                                         'actor_name', v.actor_name, 'at', v.created_at) order by v.created_at)
                                       from ess_letter_attest_events v where v.letter_id = l.id), '[]'::jsonb),
         'attest_file', (select jsonb_build_object('file_name', f.file_name, 'uploaded_at', f.uploaded_at)
                           from ess_letter_files f where f.letter_id = l.id));
end $$;

-- «خطاباتي» (0048) + 0051 columns: the request, the attestation and whether the attested copy is there
drop function my_letters();
create function my_letters()
returns table (id uuid, number text, letter_type text, lang text, include_salary boolean, addressee text, issue_date date, status text,
               request_id uuid, attestation text, attest_status text, attest_status_at timestamptz, attest_expected_on date,
               has_attested_file boolean)
language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype;
begin
  e := _ess_me('letters');
  return query select l.id, l.number, l.letter_type, l.lang, l.include_salary, l.addressee, l.issue_date, l.status,
                      l.request_id, l.attestation, l.attest_status, l.attest_status_at, l.attest_expected_on,
                      exists (select 1 from ess_letter_files f where f.letter_id = l.id)
                 from ess_letters l where l.employee_id = e.id order by l.issued_at desc;
end $$;

-- what the request form offers: is the attested option on, its instructions and expected days
create or replace function my_letter_options()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype; s ess_settings;
begin
  e := _ess_me('letters');
  s := _ess_settings(e.org_id);
  return jsonb_build_object('attest_enabled', s.attest_enabled, 'attest_instructions', s.attest_instructions,
                            'attest_instructions_en', s.attest_instructions_en, 'attest_expected_days', s.attest_expected_days,
                            'attest_types', jsonb_build_array('salary', 'employment', 'to_whom'));
end $$;

-- ── 7. attention items (0048 + chamber-attested letters, delimited by 0051 LETTERS) ──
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
  -- ── purchase requests waiting for approval (approvers) ────────────────
  prq as (
    select count(*)::int as n, sum((select sum(round(l.quantity * l.est_unit_price, 2)) from purchase_request_lines l where l.request_id = r.id)) as amt
      from purchase_requests r
     where r.org_id = current_org_id() and r.status = 'submitted' and has_perm('purchasing.approve')
       and ((select s from sc) is null or r.branch_id = any((select s from sc)::uuid[]))),
  -- ── purchase orders past their delivery date ──────────────────────────
  pod as (
    select count(*)::int as n, sum(o.total) as amt, max(local_today() - o.delivery_date)::int as oldest
      from purchase_orders o
     where o.org_id = current_org_id() and o.status in ('approved', 'sent', 'partially_received')
       and o.delivery_date < local_today() and has_perm('purchasing.view')
       and ((select s from sc) is null or o.branch_id = any((select s from sc)::uuid[]))),
  -- ── received more than 30 days ago and not billed (oldest receipts billed first) ─
  rnb as (
    select count(distinct x.order_id)::int as n, sum(round(x.q * x.unit_price, 2)) as amt
      from (select l.order_id, l.unit_price,
                   greatest(coalesce((select sum(rl.quantity) from purchase_receipt_lines rl join purchase_receipts rc on rc.id = rl.receipt_id
                                       where rl.order_line_id = l.id and rc.receipt_date < local_today() - 30), 0) - l.billed_qty, 0) as q
              from purchase_order_lines l join purchase_orders o on o.id = l.order_id
             where o.org_id = current_org_id() and o.status in ('approved', 'sent', 'partially_received', 'received')
               and l.received_qty > l.billed_qty and (has_perm('purchasing.view') or has_perm('finance.view'))
               and ((select s from sc) is null or o.branch_id = any((select s from sc)::uuid[]))) x
     where x.q > 0),
  -- ── timesheets waiting for my approval for more than 7 days ───────────
  tsw as (
    select count(distinct m.request_id)::int as n, sum(m.amount) as hrs
      from my_approvals() m
     where current_org_id() is not null and m.doc_type = 'timesheet' and m.submitted_at < now() - interval '7 days'),
  -- ── employees absent 3+ working days in a row up to yesterday, without leave ─
  --    (tracked employees only: those with at least one punch; weekends / holidays do not break a streak)
  abs3 as (
    select count(*)::int as n, max(z.streak)::int as longest
      from (select a.employee_id, count(*) as streak
              from (select d.employee_id, d.status, d.work_date,
                           row_number() over (partition by d.employee_id order by d.work_date desc) as rn,
                           row_number() over (partition by d.employee_id, d.status = 'absent' order by d.work_date desc) as rs
                      from _attendance_days(current_org_id(), local_today() - 21, local_today() - 1, null) d
                     where d.day_type = 'workday'
                       and ((select s from sc) is null or d.branch_id = any((select s from sc)::uuid[]))
                       and exists (select 1 from attendance_punches x where x.employee_id = d.employee_id)
                       and not exists (select 1 from employees ex where ex.id = d.employee_id and ex.attendance_exempt)) a
             where a.status = 'absent' and a.rn = a.rs        -- the run of absences that reaches the latest working day
             group by a.employee_id
            having count(*) >= 3) z
     where current_org_id() is not null and has_perm('attendance.view')),
  -- ── 0047: depreciation of last month not posted (assets in service that it would charge) ──
  fad as (
    select count(*)::int as n, to_char(date_trunc('month', local_today()) - interval '1 month', 'YYYY-MM') as period
      from fixed_assets a
     where a.org_id = current_org_id() and a.status = 'in_service' and a.method <> 'none' and has_perm('assets.view')
       and ((select s from sc) is null or a.branch_id = any((select s from sc)::uuid[]))
       and a.accum_depreciation < a.cost - a.residual_value
       and a.in_service_date <= case when a.proration = 'next_month' then (date_trunc('month', local_today()) - interval '1 month' - interval '1 day')::date
                                     else (date_trunc('month', local_today()) - interval '1 day')::date end
       and coalesce(a.base_date, '0001-01-01') < (date_trunc('month', local_today()) - interval '1 day')::date
       and not exists (select 1 from asset_depreciation_runs r where r.org_id = a.org_id and r.status = 'posted'
                          and r.period >= (date_trunc('month', local_today()) - interval '1 month')::date)),
  -- ── 0047: movable assets in service without a custodian ──
  fnc as (
    select count(*)::int as n
      from fixed_assets a join asset_categories c on c.id = a.category_id
     where a.org_id = current_org_id() and a.status in ('in_service', 'fully_depreciated') and a.custodian_id is null
       and c.track_custodian and has_perm('assets.view')
       and ((select s from sc) is null or a.branch_id = any((select s from sc)::uuid[]))),
  -- ── 0047: posted bill lines on an asset cost account not in the register ──
  fbl as (
    select count(*)::int as n, sum(y.rem) as amt
      from (select l.line_net - coalesce((select sum(fa.cost) from fixed_assets fa where fa.source_bill_line_id = l.id), 0) as rem
              from bill_lines l join bills b on b.id = l.bill_id
             where b.org_id = current_org_id() and b.status = 'posted' and has_perm('assets.manage')
               and l.account_id in (select c.asset_account_id from asset_categories c where c.org_id = b.org_id)
               and ((select s from sc) is null or b.branch_id = any((select s from sc)::uuid[]))) y
     where y.rem > 0),
  -- ── end 0047 ──
  -- ── 0048 ESS: portal requests and leave waiting for HR (begin) ────────
  ess as (
    select count(*)::int as n, max(local_today() - i.created_at::date)::int as oldest
      from _ess_items(current_org_id()) i
     where i.status = 'pending' and has_perm('hr.manage')
       and ((select s from sc) is null or _employee_branch(i.employee_id) = any((select s from sc)::uuid[]))),
  -- ── 0048 ESS (end) ────────────────────────────────────────────────────
  -- ── 0051 LETTERS: chamber-attested letters waiting for HR (begin) ─────
  lat as (
    select count(*) filter (where l.attest_status = 'awaiting')::int as n_wait,
           count(*) filter (where l.attest_status = 'sent'
                              and l.attest_status_at::date <= local_today() - (_ess_settings(l.org_id)).attest_remind_days)::int as n_late
      from ess_letters l
     where l.org_id = current_org_id() and l.status = 'valid' and l.attest_status in ('awaiting', 'sent') and has_perm('hr.manage')
       and ((select s from sc) is null or _employee_branch(l.employee_id) = any((select s from sc)::uuid[]))),
  -- ── 0051 LETTERS (end) ────────────────────────────────────────────────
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
             when 'committed_over_budget' then 'تكاليف ' || ph.code || ' مع أوامر الشراء تتجاوز الميزانية'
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
             when 'committed_over_budget' then ph.code || ' cost with purchase orders exceeds the budget'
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
      from cu where n > 0
    union all
    select 14, 'purchase_requests_pending', 'warning',
           'طلبات شراء بانتظار الاعتماد: ' || n, 'Purchase requests awaiting approval: ' || n,
           amt, n, '/purchasing/requests?status=submitted', 'اعتماد', 'Approve'
      from prq where n > 0
    union all
    select 15, 'purchase_orders_overdue', case when oldest > 14 then 'danger' else 'warning' end,
           'أوامر شراء تأخر توريدها: ' || n || ' — أقدمها متأخر ' || oldest || ' يوم',
           'Purchase orders past their delivery date: ' || n || ' — the oldest is ' || oldest || ' days late',
           amt, n, '/purchasing/orders?status=overdue', 'متابعة المورد', 'Chase the vendor'
      from pod where n > 0
    union all
    select 16, 'received_not_billed', 'warning',
           'مستلمات لم تصل فاتورتها منذ أكثر من 30 يوماً: ' || n || ' أمر شراء',
           'Received more than 30 days ago and not billed: ' || n || ' purchase order(s)',
           amt, n, '/purchasing/orders?status=unbilled', 'طلب الفاتورة', 'Get the bill'
      from rnb where n > 0
    union all
    select 17, 'timesheets_waiting', 'warning',
           'جداول ساعات بانتظار اعتمادك منذ أكثر من 7 أيام: ' || n,
           'Timesheets waiting for your approval for more than 7 days: ' || n,
           hrs, n, '/approvals?type=timesheet', 'اعتماد', 'Approve'
      from tsw where n > 0
    union all
    select 18, 'employees_absent', case when longest >= 10 then 'danger' else 'warning' end,
           'موظفون غائبون 3 أيام عمل متتالية أو أكثر دون إجازة: ' || n,
           'Employees absent 3 or more working days in a row without leave: ' || n,
           null::numeric, n, '/attendance/reports?tab=absence', 'متابعة', 'Follow up'
      from abs3 where n > 0
    -- ── 0047 ──
    union all
    select 19, 'depreciation_not_run', 'warning',
           'إهلاك شهر ' || period || ' لم يُرحّل بعد: ' || n || ' أصل',
           'Depreciation for ' || period || ' not posted yet: ' || n || ' asset(s)',
           null::numeric, n, '/assets/depreciation', 'تشغيل الإهلاك', 'Run depreciation'
      from fad where n > 0
    union all
    select 20, 'asset_bill_lines_unregistered', 'warning',
           'بنود فواتير موردين على حسابات الأصول لم تُسجّل في سجل الأصول: ' || n,
           'Vendor bill lines on asset accounts not in the asset register: ' || n,
           amt, n, '/assets?view=bills', 'رسملة', 'Capitalise'
      from fbl where n > 0
    union all
    select 21, 'assets_no_custodian', 'info',
           'أصول في الخدمة بلا عهدة (موظف مسؤول): ' || n, 'Assets in service without a custodian: ' || n,
           null::numeric, n, '/assets?status=no_custodian', 'تعيين العهدة', 'Assign'
      from fnc where n > 0
    -- ── end 0047 ──
    -- 0048 ESS (begin)
    union all
    select 9048, 'ess_requests_pending', case when oldest > 3 then 'warning' else 'info' end,
           'طلبات موظفين بانتظار المعالجة: ' || n, 'Employee requests awaiting processing: ' || n,
           null::numeric, n, '/hr/ess?status=pending', 'معالجة', 'Process'
      from ess where n > 0
    -- 0048 ESS (end)
    -- 0051 LETTERS (begin)
    union all
    select 9051, 'ess_letters_attest_waiting', 'info',
           'خطابات بانتظار إرسالها للتصديق من الغرفة التجارية: ' || n_wait, 'Letters waiting to be sent for chamber attestation: ' || n_wait,
           null::numeric, n_wait, '/hr/portal?tab=letters&attest=awaiting', 'متابعة', 'Follow up'
      from lat where n_wait > 0
    union all
    select 9052, 'ess_letters_attest_late', 'warning',
           'خطابات لدى الغرفة التجارية منذ مدة طويلة: ' || n_late, 'Letters at the chamber of commerce for too long: ' || n_late,
           null::numeric, n_late, '/hr/portal?tab=letters&attest=sent', 'متابعة', 'Follow up'
      from lat where n_late > 0
    -- 0051 LETTERS (end)
    )
  select r.kind, r.severity, r.title_ar, r.title_en, round(r.amount, 2), r.count, r.link, r.action_ar, r.action_en
    from x r
   where current_org_id() is not null
   order by case r.severity when 'danger' then 0 when 'warning' then 1 when 'info' then 2 else 3 end, r.ord
$$;


-- ── 8. who may call what ────────────────────────────────────────────────
revoke execute on function _ess_seal_immutable(), _ess_current_seal(uuid, uuid, text), _ess_seal_scope(uuid),
  _ess_notify_attest(uuid, text, text), _ess_attest_step(uuid, text, text, text)
  from public, anon, authenticated;
-- signed-in users (each checks its own rules)
revoke execute on function ess_seal_upload(text, text, uuid, int, int), ess_seal_remove(text, uuid),
  set_letter_attestation(uuid, text, text, jsonb), letter_attested_file(uuid), my_letters(), my_letter_options()
  from public, anon;
grant execute on function ess_seal_upload(text, text, uuid, int, int), ess_seal_remove(text, uuid),
  set_letter_attestation(uuid, text, text, jsonb), letter_attested_file(uuid), my_letters(), my_letter_options()
  to authenticated, service_role;
