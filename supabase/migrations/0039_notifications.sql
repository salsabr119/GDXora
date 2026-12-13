-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0039 — Outbound notifications (e-mail)
--  «تذكير تحصيل تلقائي» · «تنبيهات انتهاء الإقامات والوثائق والعقود»
--
--  • notification_settings: one row per company (no row = everything off).
--    A master switch, then per kind: customer payment reminders (days before
--    / after the due date), a daily internal digest of attention_items(),
--    document expiry alerts (ID / iqama, passport, fixed-term contract, Ajeer)
--    and approval requests. Sender display name, reply-to, BCC, language.
--  • notification_outbox: one row per message. SQL decides WHO gets WHAT and
--    WHEN (to_address, kind, data); the sender (api/cron/notifications.js)
--    renders subject / text / HTML from `data` with one template module
--    (src/lib/notifyTemplates.js — also used by the UI preview), stores the
--    rendered copy on the row and delivers it through a provider adapter
--    (api/_mail.js). status: queued → sent | failed | skipped.
--  • generators are idempotent: every message has a dedupe_key, unique per
--    company, and inserts use ON CONFLICT DO NOTHING. "today" is the Riyadh
--    date (local_today()); generators take an as-of date for tests / re-runs.
--  • a scheduled stage that was missed (the job did not run that day) is
--    still sent for two more days, then dropped — only the latest stage of a
--    document is sent in one run, so a late run never sends two reminders.
--  • security: the outbox and the settings are read by settings.manage
--    holders of the company only; nobody writes them directly (functions
--    only); generators, claim and mark are for the service role (the cron).
-- ════════════════════════════════════════════════════════════════════════

-- ── customers may opt out of reminders («إيقاف التذكيرات») ─────────────
alter table customers add column no_reminders boolean not null default false;

-- ── settings ────────────────────────────────────────────────────────────
create table notification_settings (
  org_id            uuid primary key references organizations(id) on delete cascade,
  enabled           boolean not null default false,              -- master switch
  ar_enabled        boolean not null default true,               -- customer payment reminders
  ar_days_before    int[]   not null default '{3}',              -- days before the due date (0 = on the due date)
  ar_days_after     int[]   not null default '{1,7,15,30}',      -- days after the due date
  digest_enabled    boolean not null default true,
  digest_recipients text[]  not null default '{}',
  expiry_enabled    boolean not null default true,
  expiry_days       int[]   not null default '{30,14,7,0}',      -- days before a document / contract ends
  hr_recipients     text[]  not null default '{}',
  approvals_enabled boolean not null default true,
  sender_name       text,                                        -- default: the company's Arabic name
  reply_to          text,                                        -- default: the company e-mail
  bcc_address       text,                                        -- copy of every customer reminder
  language          text    not null default 'both' check (language in ('ar','en','both')),
  updated_at        timestamptz not null default now(),
  updated_by        uuid
);
alter table notification_settings enable row level security;
create policy notification_settings_read on notification_settings for select to authenticated
  using (org_id = (select current_org_id()) and has_perm('settings.manage'));
revoke insert, update, delete on notification_settings from authenticated, anon;   -- save_notification_settings()

-- ── outbox ──────────────────────────────────────────────────────────────
create table notification_outbox (
  id                  bigint generated always as identity primary key,
  org_id              uuid not null references organizations(id) on delete cascade,
  kind                text not null check (kind in ('ar_reminder','digest','doc_expiry','approval_request','test')),
  channel             text not null default 'email' check (channel = 'email'),
  to_address          text not null,
  to_name             text,
  sender_name         text,
  reply_to            text,
  bcc                 text,
  subject             text,                     -- rendered by the sender (src/lib/notifyTemplates.js)
  body_text           text,
  body_html           text,
  data                jsonb not null default '{}'::jsonb,   -- what the templates need, snapshotted when queued
  related_type        text,                     -- invoice | employee | temp_worker | approval_step | …
  related_id          uuid,
  status              text not null default 'queued' check (status in ('queued','sent','failed','skipped')),
  attempts            int not null default 0,
  last_error          text,
  provider            text,
  provider_message_id text,
  scheduled_for       timestamptz not null default now(),   -- also the next attempt / the claim lease
  sent_at             timestamptz,
  dedupe_key          text not null,
  created_by          uuid default auth.uid(),
  created_at          timestamptz not null default now(),
  unique (org_id, dedupe_key)
);
create index notification_outbox_due on notification_outbox(scheduled_for, id) where status = 'queued';
create index on notification_outbox(org_id, created_at desc);
create index on notification_outbox(related_id) where related_id is not null;
alter table notification_outbox enable row level security;
create policy notification_outbox_read on notification_outbox for select to authenticated
  using (org_id = (select current_org_id()) and has_perm('settings.manage'));
revoke insert, update, delete on notification_outbox from authenticated, anon;

-- ── helpers ─────────────────────────────────────────────────────────────
-- one plain address; no spaces / CR / LF / separators (no header injection)
create or replace function _notif_email_ok(p text)
returns boolean language sql immutable as $$
  select p is not null and length(p) <= 254 and p ~ '^[^@\s<>,;:"()\[\]\\]+@[^@\s<>,;:"()\[\]\\]+\.[^@\s<>,;:"()\[\]\\]+$'
$$;

-- what every template shows about the company (snapshotted into data.org)
create or replace function _notif_org_json(p_org uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('name_ar', coalesce(o.legal_name, o.name_ar), 'name_en', o.name_en, 'phone', o.phone, 'email', o.email,
                            'bank_name', o.bank_name, 'iban', o.iban, 'vat_number', o.vat_number, 'currency', o.currency)
    from organizations o where o.id = p_org
$$;

-- queue one message; null when the address is unusable or the message exists (dedupe)
create or replace function _notif_queue(p_org uuid, p_kind text, p_to text, p_to_name text, p_related_type text, p_related_id uuid,
                                        p_dedupe text, p_data jsonb, p_bcc boolean default false)
returns bigint language plpgsql security definer set search_path = public as $$
declare s notification_settings%rowtype; o organizations%rowtype; v_id bigint;
begin
  if not _notif_email_ok(trim(p_to)) then return null; end if;
  select * into s from notification_settings where org_id = p_org;
  select * into o from organizations where id = p_org;
  insert into notification_outbox (org_id, kind, to_address, to_name, sender_name, reply_to, bcc,
                                   related_type, related_id, dedupe_key, data)
  values (p_org, p_kind, lower(trim(p_to)), nullif(trim(p_to_name), ''),
          coalesce(nullif(trim(s.sender_name), ''), o.name_ar),
          coalesce(nullif(trim(s.reply_to), ''), case when _notif_email_ok(o.email) then o.email end),
          case when p_bcc and _notif_email_ok(s.bcc_address) then s.bcc_address end,
          p_related_type, p_related_id, p_dedupe,
          jsonb_build_object('org', _notif_org_json(p_org), 'lang', coalesce(s.language, 'both')) || coalesce(p_data, '{}'::jsonb))
  on conflict (org_id, dedupe_key) do nothing
  returning id into v_id;
  return v_id;
end $$;

-- the stage of a schedule to send on p_as_of: the latest stage whose day is
-- today or up to two days ago (a missed run catches up, never sends twice)
create or replace function _notif_stage_after(p_base date, p_offsets int[], p_as_of date)
returns int language sql immutable as $$
  select max(o) from unnest(p_offsets) o where p_base + o between p_as_of - 2 and p_as_of
$$;

-- ── (a) customer payment reminders ──────────────────────────────────────
-- issued invoices / debit notes with an open balance, to the customer's e-mail;
-- stage = days from the due date (negative = before). Customers without an
-- e-mail or with «إيقاف التذكيرات» get nothing.
create or replace function _notif_ar_data(p_invoice uuid, p_as_of date)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
           'invoice', jsonb_build_object('id', i.id, 'number', i.number, 'doc_type', i.doc_type, 'issue_date', i.issue_date,
                                         'due_date', coalesce(i.due_date, i.issue_date), 'total', i.total,
                                         'net_payable', i.net_payable, 'amount_paid', i.amount_paid,
                                         'balance', i.net_payable - i.amount_paid, 'currency', i.currency),
           'customer', jsonb_build_object('name_ar', c.name_ar, 'name_en', c.name_en),
           'as_of', p_as_of, 'days_overdue', p_as_of - coalesce(i.due_date, i.issue_date))
    from invoices i join customers c on c.id = i.customer_id where i.id = p_invoice
$$;

create or replace function _notif_gen_ar(p_org uuid, p_as_of date)
returns int language plpgsql security definer set search_path = public as $$
declare s notification_settings%rowtype; r record; n int := 0;
begin
  select * into s from notification_settings where org_id = p_org;
  if not coalesce(s.enabled and s.ar_enabled, false) then return 0; end if;
  for r in
    select i.id, c.email, c.name_ar,
           _notif_stage_after(coalesce(i.due_date, i.issue_date),
                              array(select -d from unnest(s.ar_days_before) d) || s.ar_days_after, p_as_of) as stage
      from invoices i join customers c on c.id = i.customer_id
     where i.org_id = p_org and i.status = 'issued' and i.doc_type <> 'credit_note'
       and i.net_payable - i.amount_paid > 0 and not c.no_reminders and _notif_email_ok(trim(c.email))
  loop
    continue when r.stage is null;
    if _notif_queue(p_org, 'ar_reminder', r.email, r.name_ar, 'invoice', r.id, 'ar:' || r.id || ':' || r.stage,
                    _notif_ar_data(r.id, p_as_of) || jsonb_build_object('stage', r.stage), true) is not null then
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- ── (b) daily internal digest of attention_items() ──────────────────────
-- attention_items() answers for the signed-in user's permissions. The digest
-- is computed in the company's service context (service_role + x-org-id,
-- as the public API — migration 0009): it sees every module, i.e. the owner's
-- view. This is deliberate: the recipients are chosen by a settings.manage
-- holder, and the digest carries only titles, counts and totals (no names,
-- no salaries). The request settings are restored afterwards.
create or replace function _notif_attention(p_org uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_h text := current_setting('request.headers', true); v_r text := current_setting('request.jwt.claim.role', true);
        v_u text := current_setting('request.jwt.claim.sub', true); v jsonb;
begin
  perform set_config('request.headers', json_build_object('x-org-id', p_org)::text, true),
          set_config('request.jwt.claim.role', 'service_role', true),
          set_config('request.jwt.claim.sub', '', true);
  select coalesce(jsonb_agg(jsonb_build_object('kind', a.kind, 'severity', a.severity, 'title_ar', a.title_ar, 'title_en', a.title_en,
                                               'amount', a.amount, 'count', a.count, 'link', a.link)), '[]'::jsonb)
    into v from attention_items() a;
  perform set_config('request.headers', coalesce(v_h, ''), true),
          set_config('request.jwt.claim.role', coalesce(v_r, ''), true),
          set_config('request.jwt.claim.sub', coalesce(v_u, ''), true);
  return v;
end $$;

create or replace function _notif_gen_digest(p_org uuid, p_as_of date)
returns int language plpgsql security definer set search_path = public as $$
declare s notification_settings%rowtype; v_items jsonb; v_to text; n int := 0;
begin
  select * into s from notification_settings where org_id = p_org;
  if not coalesce(s.enabled and s.digest_enabled, false) or cardinality(s.digest_recipients) = 0 then return 0; end if;
  if not exists (select 1 from unnest(s.digest_recipients) x
                  where not exists (select 1 from notification_outbox where org_id = p_org
                                       and dedupe_key = 'digest:' || p_as_of || ':' || lower(trim(x)))) then
    return 0;                                              -- everyone already has today's digest (hourly runs)
  end if;
  v_items := _notif_attention(p_org);
  if jsonb_array_length(v_items) = 0 then return 0; end if;   -- nothing needs attention: no e-mail
  foreach v_to in array s.digest_recipients loop
    if _notif_queue(p_org, 'digest', v_to, null, null, null, 'digest:' || p_as_of || ':' || lower(trim(v_to)),
                    jsonb_build_object('as_of', p_as_of, 'items', v_items)) is not null then
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- ── (c) document / contract expiry alerts to HR ─────────────────────────
-- ID / iqama, passport, fixed-term contract (active employees) and Ajeer
-- contracts; one message per document, threshold and recipient. The expiry
-- date is part of the key, so a renewed document is alerted again.
create or replace function _notif_gen_expiry(p_org uuid, p_as_of date)
returns int language plpgsql security definer set search_path = public as $$
declare s notification_settings%rowtype; r record; v_to text; n int := 0;
begin
  select * into s from notification_settings where org_id = p_org;
  if not coalesce(s.enabled and s.expiry_enabled, false) or cardinality(s.hr_recipients) = 0 then return 0; end if;
  for r in
    with d as (
      select 'employee'::text as rel, e.id, x.doc, x.exp, e.code,
             e.first_name_ar || ' ' || e.last_name_ar as name_ar,
             nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), '') as name_en,
             '/hr/employees?open=' || e.id as link
        from employees e
       cross join lateral (values ('id', e.id_expiry), ('passport', e.passport_expiry),
                                  ('contract', case when e.contract_type = 'limited' then e.contract_end_date end)) x(doc, exp)
       where e.org_id = p_org and e.status <> 'terminated' and x.exp is not null
      union all
      select 'temp_worker', w.id, 'ajeer', w.end_date, w.permit_no, w.worker_name, null, '/hr/ajeer'
        from temp_workers w
       where w.org_id = p_org and w.end_reason is null)
    select d.*, (select min(t) from unnest(s.expiry_days) t where d.exp - t between p_as_of - 2 and p_as_of) as stage
      from d
  loop
    continue when r.stage is null;
    foreach v_to in array s.hr_recipients loop
      if _notif_queue(p_org, 'doc_expiry', v_to, null, r.rel, r.id,
                      'exp:' || r.doc || ':' || r.id || ':' || r.exp || ':' || r.stage || ':' || lower(trim(v_to)),
                      jsonb_build_object('doc', r.doc, 'person', jsonb_build_object('name_ar', r.name_ar, 'name_en', r.name_en, 'code', r.code),
                                         'expiry_date', r.exp, 'days_left', r.exp - p_as_of, 'threshold', r.stage,
                                         'as_of', p_as_of, 'link', r.link)) is not null then
        n := n + 1;
      end if;
    end loop;
  end loop;
  return n;
end $$;

-- ── (d) approval requests: e-mail the approver of a step that is now pending ──
-- a step is pending for its approver when its request is pending and every
-- earlier step_no is approved (as my_approvals()). Recipients: a permission
-- step → active members whose role holds the permission (else the owner — the
-- owner holds every permission, so is asked only when nobody else can decide);
-- a person step → that person's login (else approvals.override holders, else
-- the owner). The submitter is never asked (the owner excepted, as 0028).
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
    select m.user_id, m.email, m.full_name, m.is_owner, 1 as pri
      from org_members m
     where m.org_id = s.org_id and m.active
       and ((s.approver_perm is not null and not m.is_owner
             and exists (select 1 from role_permissions rp where rp.org_id = m.org_id
                            and rp.role_key = m.role_key and rp.perm_key = s.approver_perm))
            or (s.approver_perm is null and m.user_id = v_login))
    union all
    select m.user_id, m.email, m.full_name, m.is_owner, 2
      from org_members m
     where m.org_id = s.org_id and m.active and s.approver_perm is null and not m.is_owner
       and exists (select 1 from role_permissions rp where rp.org_id = m.org_id and rp.role_key = m.role_key
                      and rp.perm_key = 'approvals.override')
    union all
    select m.user_id, m.email, m.full_name, m.is_owner, 3
      from org_members m where m.org_id = s.org_id and m.active and m.is_owner),
  ok as (select * from cand c where c.user_id is distinct from r.submitted_by or c.is_owner),
  best as (select min(pri) as pri from ok)
  select distinct ok.user_id, ok.email, ok.full_name from ok, best where ok.pri = best.pri;
end $$;

create or replace function _notif_queue_approvals(p_org uuid, p_request uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare s notification_settings%rowtype; x record; p record; n int := 0;
begin
  select * into s from notification_settings where org_id = p_org;
  if not coalesce(s.enabled and s.approvals_enabled, false) then return 0; end if;
  for x in
    select st.id, st.name_ar, st.name_en, st.amount, r.id as request_id, r.doc_type, r.doc_id, r.doc_label, r.doc_amount,
           r.submitted_name, r.submitted_at, r.submit_note
      from approval_steps st join approval_requests r on r.id = st.request_id
     where r.org_id = p_org and r.status = 'pending' and st.status = 'pending'
       and (p_request is null or r.id = p_request)
       and not exists (select 1 from approval_steps e where e.request_id = r.id and e.step_no < st.step_no and e.status <> 'approved')
  loop
    for p in select * from _notif_step_recipients(x.id) loop
      if _notif_queue(p_org, 'approval_request', p.email, p.full_name, 'approval_step', x.id,
                      'apr:' || x.id || ':' || p.user_id,
                      jsonb_build_object('doc_type', x.doc_type, 'doc_label', x.doc_label, 'amount', coalesce(x.amount, x.doc_amount),
                                         'step_name_ar', x.name_ar, 'step_name_en', x.name_en, 'submitted_name', x.submitted_name,
                                         'submitted_at', x.submitted_at, 'note', x.submit_note, 'link', '/approvals')) is not null then
        n := n + 1;
      end if;
    end loop;
  end loop;
  return n;
end $$;

-- right away when a request is submitted or a step approved (the next step
-- becomes pending); a failure here never blocks the approval itself
create or replace function approval_events_notify()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.action in ('submit', 'approve') then
    begin
      perform _notif_queue_approvals(new.org_id, new.request_id);
    exception when others then
      raise warning 'approval notification not queued: %', sqlerrm;
    end;
  end if;
  return null;
end $$;
create trigger approval_events_notify after insert on approval_events
  for each row execute function approval_events_notify();

-- ── the job: all generators for every company that turned notifications on ──
-- p_daily: run the once-a-day kinds (reminders, digest, expiry); the cron
-- passes false before 06:00 Riyadh so nothing reaches a customer at night.
create or replace function generate_notifications(p_as_of date default null, p_daily boolean default true, p_org uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d date := coalesce(p_as_of, local_today()); o record;
        n_ar int := 0; n_dg int := 0; n_ex int := 0; n_ap int := 0;
begin
  for o in select s.org_id from notification_settings s join organizations g on g.id = s.org_id
            where s.enabled and g.status = 'active' and (p_org is null or s.org_id = p_org)
            order by s.org_id loop
    if coalesce(p_daily, true) then
      n_ar := n_ar + _notif_gen_ar(o.org_id, d);
      n_dg := n_dg + _notif_gen_digest(o.org_id, d);
      n_ex := n_ex + _notif_gen_expiry(o.org_id, d);
    end if;
    n_ap := n_ap + _notif_queue_approvals(o.org_id, null);
  end loop;
  return jsonb_build_object('as_of', d, 'ar_reminder', n_ar, 'digest', n_dg, 'doc_expiry', n_ex, 'approval_request', n_ap);
end $$;

-- ── the sender (service role) ───────────────────────────────────────────
-- claim due messages (lease 10 minutes, overwritten by mark_notification);
-- a reminder whose invoice was paid — or whose customer opted out — since it
-- was queued is skipped instead of sent
create or replace function claim_notifications(p_limit int default 20)
returns table (id bigint, org_id uuid, kind text, to_address text, to_name text, sender_name text, reply_to text,
               bcc text, data jsonb, attempts int, related_type text, related_id uuid)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
begin
  update notification_outbox n
     set status = 'skipped', last_error = 'invoice settled or customer opted out'
   where n.status = 'queued' and n.kind = 'ar_reminder' and n.scheduled_for <= now()
     and not exists (select 1 from invoices i join customers c on c.id = i.customer_id
                      where i.id = n.related_id and i.status = 'issued' and i.net_payable - i.amount_paid > 0 and not c.no_reminders);
  return query
  with c as (
    select n.id from notification_outbox n join organizations o on o.id = n.org_id and o.status = 'active'
     where n.status = 'queued' and n.scheduled_for <= now()
     order by n.scheduled_for, n.id limit least(greatest(coalesce(p_limit, 20), 1), 200)
     for update of n skip locked)
  update notification_outbox n set attempts = n.attempts + 1, scheduled_for = now() + interval '10 minutes'
    from c where n.id = c.id
  returning n.id, n.org_id, n.kind, n.to_address, n.to_name, n.sender_name, n.reply_to, n.bcc, n.data, n.attempts,
            n.related_type, n.related_id;
end $$;

-- p_result: sent | retry (transient error: back off, give up after 5 attempts)
--           | failed (permanent error) | skipped (e.g. no provider configured)
create or replace function mark_notification(p_id bigint, p_result text, p_error text default null,
                                             p_subject text default null, p_text text default null, p_html text default null,
                                             p_provider text default null, p_provider_id text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_result not in ('sent','retry','failed','skipped') then raise exception 'unknown result: %', p_result; end if;
  update notification_outbox set
    status = case p_result when 'sent' then 'sent' when 'failed' then 'failed' when 'skipped' then 'skipped'
                           else case when attempts >= 5 then 'failed' else 'queued' end end,
    last_error = case when p_result = 'sent' then null else left(p_error, 500) end,
    sent_at = case when p_result = 'sent' then now() end,
    scheduled_for = case when p_result = 'retry'
                         then now() + (array['5 minutes','30 minutes','2 hours','12 hours','24 hours'])[least(greatest(attempts, 1), 5)]::interval
                         else scheduled_for end,
    subject = coalesce(p_subject, subject), body_text = coalesce(p_text, body_text), body_html = coalesce(p_html, body_html),
    provider = coalesce(p_provider, provider), provider_message_id = coalesce(p_provider_id, provider_message_id)
  where id = p_id;
end $$;

revoke execute on function _notif_org_json(uuid) from public, anon, authenticated;
revoke execute on function _notif_queue(uuid, text, text, text, text, uuid, text, jsonb, boolean) from public, anon, authenticated;
revoke execute on function _notif_ar_data(uuid, date) from public, anon, authenticated;
revoke execute on function _notif_gen_ar(uuid, date) from public, anon, authenticated;
revoke execute on function _notif_attention(uuid) from public, anon, authenticated;
revoke execute on function _notif_gen_digest(uuid, date) from public, anon, authenticated;
revoke execute on function _notif_gen_expiry(uuid, date) from public, anon, authenticated;
revoke execute on function _notif_step_recipients(uuid) from public, anon, authenticated;
revoke execute on function _notif_queue_approvals(uuid, uuid) from public, anon, authenticated;
revoke execute on function approval_events_notify() from public, anon, authenticated;
revoke execute on function generate_notifications(date, boolean, uuid) from public, anon, authenticated;
revoke execute on function claim_notifications(int) from public, anon, authenticated;
revoke execute on function mark_notification(bigint, text, text, text, text, text, text, text) from public, anon, authenticated;
grant  execute on function generate_notifications(date, boolean, uuid) to service_role;
grant  execute on function claim_notifications(int) to service_role;
grant  execute on function mark_notification(bigint, text, text, text, text, text, text, text) to service_role;

-- ── user actions ────────────────────────────────────────────────────────
-- save the company's settings (settings.manage); validates lists and addresses
create or replace function save_notification_settings(p jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('settings.manage'); v_before int[]; v_after int[]; v_exp int[];
        v_dig text[]; v_hr text[]; v_bad text;
begin
  select coalesce(array_agg(distinct x::int order by x::int), '{}') into v_before from jsonb_array_elements_text(coalesce(p -> 'ar_days_before', '[3]')) x;
  select coalesce(array_agg(distinct x::int order by x::int), '{}') into v_after  from jsonb_array_elements_text(coalesce(p -> 'ar_days_after', '[1,7,15,30]')) x;
  select coalesce(array_agg(distinct x::int order by x::int desc), '{}') into v_exp from jsonb_array_elements_text(coalesce(p -> 'expiry_days', '[30,14,7,0]')) x;
  if exists (select 1 from unnest(v_before) d where d < 0 or d > 60) then raise exception 'days before the due date must be between 0 and 60'; end if;
  if exists (select 1 from unnest(v_after) d where d < 1 or d > 365) then raise exception 'days after the due date must be between 1 and 365'; end if;
  if exists (select 1 from unnest(v_exp) d where d < 0 or d > 180) then raise exception 'expiry alert days must be between 0 and 180'; end if;
  if cardinality(v_before) + cardinality(v_after) > 12 or cardinality(v_exp) > 8 then raise exception 'too many reminder days'; end if;
  select coalesce(array_agg(distinct lower(trim(x))), '{}') into v_dig from jsonb_array_elements_text(coalesce(p -> 'digest_recipients', '[]')) x where trim(x) <> '';
  select coalesce(array_agg(distinct lower(trim(x))), '{}') into v_hr  from jsonb_array_elements_text(coalesce(p -> 'hr_recipients', '[]')) x where trim(x) <> '';
  if cardinality(v_dig) > 20 or cardinality(v_hr) > 20 then raise exception 'at most 20 recipients per list'; end if;
  select x into v_bad from unnest(v_dig || v_hr || array[nullif(trim(p ->> 'reply_to'), ''), nullif(trim(p ->> 'bcc_address'), '')]) x
   where x is not null and not _notif_email_ok(x) limit 1;
  if v_bad is not null then raise exception 'invalid e-mail address: %', v_bad; end if;
  if coalesce(p ->> 'language', 'both') not in ('ar','en','both') then raise exception 'unknown language'; end if;
  if length(coalesce(p ->> 'sender_name', '')) > 80 or coalesce(p ->> 'sender_name', '') ~ '[\r\n<>"]' then
    raise exception 'invalid sender name';
  end if;

  insert into notification_settings as s (org_id, enabled, ar_enabled, ar_days_before, ar_days_after, digest_enabled, digest_recipients,
                                          expiry_enabled, expiry_days, hr_recipients, approvals_enabled, sender_name, reply_to,
                                          bcc_address, language, updated_at, updated_by)
  values (v_org, coalesce((p ->> 'enabled')::boolean, false), coalesce((p ->> 'ar_enabled')::boolean, true), v_before, v_after,
          coalesce((p ->> 'digest_enabled')::boolean, true), v_dig, coalesce((p ->> 'expiry_enabled')::boolean, true), v_exp, v_hr,
          coalesce((p ->> 'approvals_enabled')::boolean, true), nullif(trim(p ->> 'sender_name'), ''),
          nullif(lower(trim(p ->> 'reply_to')), ''), nullif(lower(trim(p ->> 'bcc_address')), ''),
          coalesce(p ->> 'language', 'both'), now(), auth.uid())
  on conflict (org_id) do update set
    enabled = excluded.enabled, ar_enabled = excluded.ar_enabled, ar_days_before = excluded.ar_days_before,
    ar_days_after = excluded.ar_days_after, digest_enabled = excluded.digest_enabled, digest_recipients = excluded.digest_recipients,
    expiry_enabled = excluded.expiry_enabled, expiry_days = excluded.expiry_days, hr_recipients = excluded.hr_recipients,
    approvals_enabled = excluded.approvals_enabled, sender_name = excluded.sender_name, reply_to = excluded.reply_to,
    bcc_address = excluded.bcc_address, language = excluded.language, updated_at = now(), updated_by = auth.uid();
  perform log_audit(v_org, 'notifications.settings', 'notification_settings', v_org::text,
                    jsonb_build_object('enabled', coalesce((p ->> 'enabled')::boolean, false)));
end $$;

-- «إرسال رسالة تجريبية»: a test message to the signed-in user (max 10 an hour per company)
create or replace function queue_test_notification()
returns bigint language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('settings.manage'); v_email text; v_name text; v_id bigint;
begin
  select coalesce(m.email, u.email), m.full_name into v_email, v_name
    from org_members m left join auth.users u on u.id = m.user_id
   where m.org_id = v_org and m.user_id = auth.uid();
  if not _notif_email_ok(v_email) then raise exception 'your account has no usable e-mail address'; end if;
  if (select count(*) from notification_outbox where org_id = v_org and kind = 'test' and created_at > now() - interval '1 hour') >= 10 then
    raise exception 'too many test messages — try again later';
  end if;
  v_id := _notif_queue(v_org, 'test', v_email, v_name, null, null, 'test:' || gen_random_uuid(),
                       jsonb_build_object('user_name', v_name, 'as_of', local_today()));
  perform log_audit(v_org, 'notifications.test', 'notification_outbox', v_id::text);
  return v_id;
end $$;

-- «إرسال تذكير الآن» on an invoice: queued at once (one a day per invoice);
-- the customer's opt-out is respected here too
create or replace function queue_invoice_reminder(p_invoice uuid)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('sales.manage'); i invoices%rowtype; c customers%rowtype; v_id bigint;
begin
  select * into i from invoices where id = p_invoice and org_id = v_org;
  if not found then raise exception 'invoice not found'; end if;
  if i.status <> 'issued' or i.doc_type = 'credit_note' then raise exception 'only an issued invoice can be reminded'; end if;
  if i.net_payable - i.amount_paid <= 0 then raise exception 'this invoice has no open balance'; end if;
  select * into c from customers where id = i.customer_id;
  if not found then raise exception 'this invoice has no customer'; end if;
  if c.no_reminders then raise exception 'the customer has opted out of reminders'; end if;
  if not _notif_email_ok(trim(c.email)) then raise exception 'the customer has no e-mail address'; end if;
  v_id := _notif_queue(v_org, 'ar_reminder', c.email, c.name_ar, 'invoice', i.id, 'ar-now:' || i.id || ':' || local_today(),
                       _notif_ar_data(i.id, local_today()) || jsonb_build_object('manual', true), true);
  if v_id is null then raise exception 'a reminder for this invoice was already sent today'; end if;
  perform log_audit(v_org, 'notifications.reminder', 'invoice', i.id::text, jsonb_build_object('number', i.number));
  return v_id;
end $$;

-- «إعادة الإرسال» from the outbox log: a failed / skipped message goes back to the queue
create or replace function resend_notification(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('settings.manage');
begin
  update notification_outbox set status = 'queued', attempts = 0, scheduled_for = now(), last_error = null
   where id = p_id and org_id = v_org and status in ('failed','skipped');
  if not found then raise exception 'only a failed or skipped message can be sent again'; end if;
  perform log_audit(v_org, 'notifications.resend', 'notification_outbox', p_id::text);
end $$;

revoke execute on function save_notification_settings(jsonb) from public, anon;
revoke execute on function queue_test_notification() from public, anon;
revoke execute on function queue_invoice_reminder(uuid) from public, anon;
revoke execute on function resend_notification(bigint) from public, anon;
grant  execute on function save_notification_settings(jsonb) to authenticated;
grant  execute on function queue_test_notification() to authenticated;
grant  execute on function queue_invoice_reminder(uuid) to authenticated;
grant  execute on function resend_notification(bigint) to authenticated;
