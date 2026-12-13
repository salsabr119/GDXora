-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0041 — Quotation revisions & document language
-- ════════════════════════════════════════════════════════════════════════
-- Contracting and services firms reissue quotations many times before award,
-- and send documents to Arabic- and English-speaking clients.
--
-- Revisions (مراجعات عرض السعر)
--   • revise_quotation(id) on a sent / rejected / expired quotation creates a
--     new draft that keeps the SAME base number with a suffix:
--     QUO-00012 → QUO-00012-R01 → QUO-00012-R02 (branch series alike:
--     QUO-RYD-00012-R01). Lines, terms, notes, customer / prospect, branch
--     and print language are copied; validity keeps its length from today.
--   • revision_of → the revision it replaces, root_id → the original
--     (both null on an original), revision_no 0, 1, 2 … (unique per chain;
--     one successor per quotation — the history is a straight line)
--   • the replaced quotation becomes «مستبدَل» (status superseded) and is
--     read-only: no edit, no status change, no project, no language change,
--     no delete. Only the latest revision can be accepted / turned into a
--     project. Deleting the new draft revision gives the previous one back its
--     status (superseded_status keeps it).
--   • numbers stay unique per company (unique (org_id, number) unchanged); a
--     suffix number can never come out of a sequence (sequences end in digits)
--   • quotation_history(id) lists the whole chain, oldest first
--   • the 0024 in-place revision counter (sent → draft, `revision`) still works
--     for old data and callers; the app now issues revisions instead
--
-- Document language (لغة المستندات)
--   • organizations.doc_language: the company default — 'ar' | 'en' | 'bi'
--     (bilingual, the look documents had so far — hence the default)
--   • doc_language on quotations, invoices, progress billings and retention
--     release claims: a per-document override (null = the company default),
--     set with set_document_language(). The print language is presentation
--     only, so it may change after a document was issued (the invoice guard
--     exempts it; the ZATCA XML / hash / QR are untouched)
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. columns ──────────────────────────────────────────────────────────
alter table organizations
  add column doc_language text not null default 'bi',
  add constraint org_doc_language check (doc_language in ('ar', 'en', 'bi'));

alter table quotations drop constraint quotations_status_check;
alter table quotations
  add column revision_no       int not null default 0,
  add column revision_of       uuid references quotations(id),
  add column root_id           uuid references quotations(id),
  add column superseded_status text,
  add column doc_language      text,
  add constraint quotations_status_check check (status in ('draft', 'sent', 'accepted', 'rejected', 'superseded')),
  add constraint quotations_doc_language check (doc_language is null or doc_language in ('ar', 'en', 'bi')),
  add constraint quotations_revision_link check (
        revision_no >= 0 and (revision_no = 0) = (revision_of is null) and (revision_of is null) = (root_id is null)),
  add constraint quotations_superseded check (
        (status = 'superseded') = (superseded_status is not null)
        and (superseded_status is null or superseded_status in ('sent', 'rejected')));
create unique index quotations_one_successor on quotations(revision_of) where revision_of is not null;
create unique index quotations_revision_no on quotations(org_id, coalesce(root_id, id), revision_no);
create index on quotations(root_id) where root_id is not null;

alter table invoices           add column doc_language text constraint invoices_doc_language check (doc_language is null or doc_language in ('ar', 'en', 'bi'));
alter table progress_billings  add column doc_language text constraint progress_billings_doc_language check (doc_language is null or doc_language in ('ar', 'en', 'bi'));
alter table retention_releases add column doc_language text constraint retention_releases_doc_language check (doc_language is null or doc_language in ('ar', 'en', 'bi'));
-- (quotations, invoices, progress_billings, retention_releases keep their column grants: the new
--  columns are written only through the functions below)

-- ── 2. numbering ────────────────────────────────────────────────────────
-- QUO-00012 + 1 → QUO-00012-R01 (two digits, more when needed)
create or replace function quotation_revision_number(p_base text, p_no int)
returns text language sql immutable set search_path = public as $$
  select p_base || '-R' || case when p_no < 100 then lpad(p_no::text, 2, '0') else p_no::text end
$$;

-- ── 3. issuing a revision ───────────────────────────────────────────────
create or replace function revise_quotation(p_id uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('sales.manage'); q quotations%rowtype; v_root uuid; v_base text; v_no int; v_id uuid;
begin
  -- the row lock makes concurrent revisions of the same quotation wait, then fail as superseded
  select * into q from quotations where id = p_id and org_id = v_org for update;
  if not found then raise exception 'quotation not found'; end if;
  if q.status = 'superseded' or exists (select 1 from quotations where revision_of = p_id) then
    raise exception 'only the latest revision can be revised — % was superseded by a newer revision', q.number;
  end if;
  if q.status not in ('sent', 'rejected') then
    raise exception 'only a sent, rejected or expired quotation gets a new revision (this one is %)', q.status;
  end if;
  v_root := coalesce(q.root_id, q.id);
  select number into v_base from quotations where id = v_root;
  select coalesce(max(revision_no), 0) + 1 into v_no from quotations where org_id = v_org and coalesce(root_id, id) = v_root;

  insert into quotations (org_id, number, revision_no, revision_of, root_id, customer_id, prospect_name, prospect_vat, prospect_phone,
                          prospect_email, title, issue_date, valid_until, notes, terms, branch_id, doc_language)
  values (v_org, quotation_revision_number(v_base, v_no), v_no, q.id, v_root, q.customer_id, q.prospect_name, q.prospect_vat, q.prospect_phone,
          q.prospect_email, q.title, local_today(), local_today() + greatest(q.valid_until - q.issue_date, 0), q.notes, q.terms, q.branch_id,
          q.doc_language)
  returning id into v_id;
  insert into quotation_lines (org_id, quotation_id, line_no, item_no, description, unit, quantity, unit_price, vat_rate)
  select v_org, v_id, line_no, item_no, description, unit, quantity, unit_price, vat_rate
    from quotation_lines where quotation_id = p_id;
  perform _quotation_totals(v_id);

  update quotations set superseded_status = status, status = 'superseded' where id = p_id;
  perform log_audit(v_org, 'quotation.revise', 'quotation', v_id::text,
                    jsonb_build_object('number', quotation_revision_number(v_base, v_no), 'revision_of', q.number));
  perform emit_event(v_org, 'quotation.revised', 'quotation', v_id,
                     jsonb_build_object('number', quotation_revision_number(v_base, v_no), 'revision_of', p_id, 'revision_no', v_no));
  return v_id;
end $$;

-- deleting a draft revision gives the quotation it replaced its status back
create or replace function quotation_revision_deleted()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.revision_of is not null then
    update quotations set status = superseded_status, superseded_status = null
     where id = old.revision_of and status = 'superseded';
  end if;
  return old;
end $$;
create trigger quotations_revision_deleted after delete on quotations
  for each row execute function quotation_revision_deleted();

-- the whole chain of a quotation (any revision of it), oldest first
create or replace function quotation_history(p_id uuid)
returns setof quotations language sql stable security invoker set search_path = public as $$
  select h.* from quotations q
    join quotations h on h.org_id = q.org_id and coalesce(h.root_id, h.id) = coalesce(q.root_id, q.id)
   where q.id = p_id and q.org_id = current_org_id()
   order by h.revision_no
$$;

-- ── 4. the 0024 / 0037 functions, aware of revisions ────────────────────
-- 0037 save_quotation + p.doc_language (left as is when the key is missing);
-- a revision keeps its branch (its number is the original's + suffix)
create or replace function save_quotation(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('sales.manage'); v_id uuid := nullif(p ->> 'id', '')::uuid; v_cust uuid := nullif(p ->> 'customer_id', '')::uuid;
        v_branch uuid := nullif(p ->> 'branch_id', '')::uuid; v_old uuid; v_rev int;
begin
  if coalesce(trim(p ->> 'title'), '') = '' then raise exception 'the quotation needs a title'; end if;
  if v_cust is null and coalesce(trim(p ->> 'prospect_name'), '') = '' then raise exception 'choose a customer or enter the prospect''s name'; end if;
  if jsonb_array_length(coalesce(p -> 'lines', '[]'::jsonb)) = 0 then raise exception 'a quotation needs at least one line'; end if;
  if v_cust is not null and not exists (select 1 from customers where id = v_cust and org_id = v_org) then raise exception 'customer not found'; end if;
  if v_branch is not null and not exists (select 1 from branches where id = v_branch and org_id = v_org and active) then raise exception 'branch not found or inactive'; end if;
  if nullif(p ->> 'doc_language', '') is not null and p ->> 'doc_language' not in ('ar', 'en', 'bi') then raise exception 'unknown document language'; end if;
  if v_id is null then
    -- the number comes from the QUO sequence of the branch (created on first use)
    v_branch := coalesce(v_branch, _resolve_branch(v_org));
    insert into quotations (org_id, number, customer_id, prospect_name, title, branch_id)
    values (v_org, next_doc_number(v_org, 'QUO', v_branch), v_cust, trim(p ->> 'prospect_name'), trim(p ->> 'title'), v_branch)
    returning id into v_id;
  else
    select branch_id, revision_no into v_old, v_rev from quotations where id = v_id and org_id = v_org and status = 'draft';
    if not found then raise exception 'draft quotation not found'; end if;
    if v_branch is not null and v_branch is distinct from v_old then
      if v_rev > 0 then raise exception 'a revision keeps the branch of the original quotation'; end if;
      update quotations set branch_id = v_branch,
             number = case when (select doc_prefix from branches where id = v_branch) is not distinct from (select doc_prefix from branches where id = v_old)
                           then number else next_doc_number(v_org, 'QUO', v_branch) end
       where id = v_id;
    end if;
  end if;
  update quotations set
    customer_id = v_cust,
    prospect_name = case when v_cust is null then nullif(trim(p ->> 'prospect_name'), '') end,
    prospect_vat = case when v_cust is null then nullif(trim(p ->> 'prospect_vat'), '') end,
    prospect_phone = case when v_cust is null then nullif(trim(p ->> 'prospect_phone'), '') end,
    prospect_email = case when v_cust is null then nullif(trim(p ->> 'prospect_email'), '') end,
    title = trim(p ->> 'title'),
    issue_date = coalesce(nullif(p ->> 'issue_date', '')::date, issue_date),
    valid_until = coalesce(nullif(p ->> 'valid_until', '')::date, valid_until),
    notes = nullif(p ->> 'notes', ''), terms = nullif(p ->> 'terms', ''),
    doc_language = case when p ? 'doc_language' then nullif(p ->> 'doc_language', '') else doc_language end
   where id = v_id;

  delete from quotation_lines where quotation_id = v_id;
  insert into quotation_lines (org_id, quotation_id, line_no, item_no, description, unit, quantity, unit_price, vat_rate)
  select v_org, v_id, ord, nullif(trim(l ->> 'item_no'), ''), trim(l ->> 'description'), nullif(trim(l ->> 'unit'), ''),
         (l ->> 'quantity')::numeric, (l ->> 'unit_price')::numeric, coalesce(nullif(l ->> 'vat_rate', '')::numeric, 15)
    from jsonb_array_elements(p -> 'lines') with ordinality as x(l, ord);
  if exists (select 1 from quotation_lines where quotation_id = v_id and description = '') then raise exception 'every line needs a description'; end if;
  perform _quotation_totals(v_id);
  return v_id;
end $$;

-- 0024 set_quotation_status — a superseded quotation is read-only
create or replace function set_quotation_status(p_id uuid, p_status text, p_reason text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('sales.manage'); q quotations%rowtype;
begin
  select * into q from quotations where id = p_id and org_id = v_org for update;
  if not found then raise exception 'quotation not found'; end if;
  if q.status = 'superseded' or exists (select 1 from quotations where revision_of = p_id) then
    raise exception 'only the latest revision can change — % was superseded by a newer revision', q.number;
  end if;
  if (q.status, p_status) = ('draft', 'sent') then
    update quotations set status = 'sent', sent_at = now() where id = p_id;
  elsif (q.status, p_status) = ('sent', 'draft') then
    update quotations set status = 'draft', revision = revision + 1, sent_at = null where id = p_id;
  elsif q.status = 'sent' and p_status = 'accepted' then
    update quotations set status = 'accepted', decided_at = now(), reject_reason = null where id = p_id;
  elsif q.status = 'sent' and p_status = 'rejected' then
    if coalesce(trim(p_reason), '') = '' then raise exception 'a rejection reason is required'; end if;
    update quotations set status = 'rejected', decided_at = now(), reject_reason = trim(p_reason) where id = p_id;
  else
    raise exception 'cannot change a % quotation to %', q.status, p_status;
  end if;
  perform log_audit(v_org, 'quotation.' || p_status, 'quotation', p_id::text, jsonb_build_object('number', q.number, 'reason', p_reason));
  perform emit_event(v_org, 'quotation.' || p_status, 'quotation', p_id, jsonb_build_object('number', q.number, 'total', q.total));
end $$;

-- 0037 quotation_to_project — only the latest revision becomes a project
create or replace function quotation_to_project(p_id uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('projects.manage'); q quotations%rowtype; v_cust uuid; v_prj uuid;
begin
  select * into q from quotations where id = p_id and org_id = v_org for update;
  if not found then raise exception 'quotation not found'; end if;
  if q.status = 'superseded' or exists (select 1 from quotations where revision_of = p_id) then
    raise exception 'only the latest revision becomes a project — % was superseded by a newer revision', q.number;
  end if;
  if q.status <> 'accepted' then raise exception 'only an accepted quotation becomes a project'; end if;
  if q.project_id is not null then raise exception 'this quotation is already a project'; end if;
  v_cust := q.customer_id;
  if v_cust is null then
    if not has_perm('sales.manage') then raise exception 'permission denied: sales.manage (adding the customer)' using errcode = '42501'; end if;
    insert into customers (org_id, name_ar, vat_number, phone, email)
    values (v_org, q.prospect_name, case when q.prospect_vat ~ '^3[0-9]{13}3$' then q.prospect_vat end, q.prospect_phone, q.prospect_email)
    returning id into v_cust;
    update quotations set customer_id = v_cust where id = p_id;
  end if;
  insert into projects (org_id, name_ar, customer_id, contract_no, contract_value, start_date, status, notes, branch_id)
  values (v_org, q.title, v_cust, q.number, q.subtotal, current_date, 'active', 'من عرض السعر ' || q.number, q.branch_id)
  returning id into v_prj;
  insert into project_boq_items (org_id, project_id, item_no, description, unit, quantity, unit_price, sort)
  select v_org, v_prj, coalesce(item_no, line_no::text), description, unit, quantity, unit_price, line_no
    from quotation_lines where quotation_id = p_id;
  update quotations set project_id = v_prj where id = p_id;
  perform log_audit(v_org, 'quotation.to_project', 'quotation', p_id::text, jsonb_build_object('project_id', v_prj));
  return v_prj;
end $$;

-- ── 5. document language ────────────────────────────────────────────────
-- 0004 guard_issued_invoice — the print language of an issued invoice may change
-- (presentation only: the ZATCA XML, hash and QR are not touched)
create or replace function guard_issued_invoice()
returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    if old.status = 'issued' then raise exception 'issued invoices cannot be deleted — issue a credit note'; end if;
    return old;
  end if;
  if old.status = 'issued' then
    -- journal_entry_id may be set once (right after issue); the rest is bookkeeping
    if (to_jsonb(new) - array['zatca_hash','zatca_qr','zatca_xml','zatca_status','zatca_response','amount_paid','updated_at','doc_language']
                      - case when old.journal_entry_id is null then 'journal_entry_id' else '' end)
       is distinct from
       (to_jsonb(old) - array['zatca_hash','zatca_qr','zatca_xml','zatca_status','zatca_response','amount_paid','updated_at','doc_language']
                      - case when old.journal_entry_id is null then 'journal_entry_id' else '' end) then
      raise exception 'issued invoices are immutable — issue a credit/debit note';
    end if;
  end if;
  return new;
end $$;

-- the print language of one document: 'ar' | 'en' | 'bi', null = the company default
--   p_doc: quotation | invoice (incl. credit / debit notes) | progress_billing | retention_release
create or replace function set_document_language(p_doc text, p_id uuid, p_lang text)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid; n int;
begin
  p_lang := nullif(p_lang, '');
  if p_lang is not null and p_lang not in ('ar', 'en', 'bi') then raise exception 'unknown document language: %', p_lang; end if;
  case p_doc
    when 'quotation' then
      v_org := require_perm('sales.manage');
      if exists (select 1 from quotations where id = p_id and org_id = v_org and status = 'superseded') then
        raise exception 'a superseded quotation is read-only';
      end if;
      update quotations set doc_language = p_lang where id = p_id and org_id = v_org;
    when 'invoice' then
      v_org := require_perm('sales.manage');
      update invoices set doc_language = p_lang where id = p_id and org_id = v_org;
    when 'progress_billing' then
      v_org := require_perm('projects.manage');
      update progress_billings set doc_language = p_lang where id = p_id and org_id = v_org;
    when 'retention_release' then
      v_org := require_perm('projects.manage');
      update retention_releases set doc_language = p_lang where id = p_id and org_id = v_org;
    else
      raise exception 'unknown document type: %', p_doc;
  end case;
  get diagnostics n = row_count;
  if n = 0 then raise exception '% not found', replace(p_doc, '_', ' '); end if;
end $$;

revoke execute on function quotation_revision_deleted() from public, anon, authenticated;
