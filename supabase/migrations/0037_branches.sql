-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0037 — Branches (الفروع) inside one legal entity
-- ════════════════════════════════════════════════════════════════════════
-- Many Saudi SMEs run a head office plus a branch, or a separately branded
-- office, under the same CR / VAT number. A branch is a dimension of the
-- company — never a separate taxpayer:
--   • every company has exactly one default branch (created here for the
--     existing companies and by a trigger for every new one)
--   • invoices (incl. credit/debit notes), quotations, vouchers, vendor bills,
--     journal entries and journal lines carry branch_id; when a document has
--     none it takes: the referenced document's branch (credit note → its
--     invoice, voucher → its invoice / bill), else the project's branch, else
--     the user's default branch, else the company's default branch
--   • journal lines follow project_id through gl_post(): a line may name its
--     own branch_id, otherwise it takes its entry's branch, and the entry takes
--     the branch of its source document — so the ledger reports per branch and
--     the branches always add up to the company
--   • numbering: a branch with a doc_prefix gets its own series per document
--     type (INV-RYD-00001, RV-RYD-00001 …), kept in doc_sequences under the
--     key '<type>:<prefix>'; branches without a prefix share the company
--     series exactly as before. Series are keyed by the prefix (not the branch)
--     so a prefix reused later continues its numbers — never a duplicate.
--     Journal entries (JV) keep one company series.
--   • ZATCA: the ICV / PIH chain stays ONE chain per company (zatca_state);
--     the branch only changes the human document number. Seller name, VAT
--     number and CR on a tax invoice stay the company's.
--   • documents print with the branch identity when set (logo, letterhead,
--     address, bank / IBAN, footer), falling back to the company's
--   • managing branches needs settings.manage; every member reads them
-- Out of scope (follow-up): users restricted to their own branch.
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. branches ─────────────────────────────────────────────────────────
create table branches (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references organizations(id) on delete cascade,
  code         text not null,
  name_ar      text not null,
  name_en      text,
  is_default   boolean not null default false,
  active       boolean not null default true,
  -- address printed on the branch's documents
  street       text,
  building_no  text,
  district     text,
  city         text,
  postal_code  text,
  phone        text,
  email        text,
  logo_data    text,                         -- overrides the company logo
  bank_name    text,
  iban         text,
  footer_text  text,                         -- overrides the company invoice footer
  doc_prefix   text,                         -- e.g. RYD → INV-RYD-00001; null = company series
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (org_id, code),
  unique (org_id, id),                       -- target of the (org_id, branch_id) foreign keys
  constraint branch_code_format check (length(trim(code)) between 1 and 20),
  constraint branch_name_format check (length(trim(name_ar)) > 0),
  constraint branch_logo_data_format check (logo_data is null or (logo_data ~ '^data:image/(png|jpeg|webp);base64,' and length(logo_data) <= 400000)),
  constraint branch_iban_format check (iban is null or iban ~ '^SA[0-9]{22}$'),
  constraint branch_doc_prefix_format check (doc_prefix is null or doc_prefix ~ '^[A-Z][A-Z0-9]{0,7}$'),
  constraint branch_default_active check (active or not is_default)
);
create unique index branches_one_default on branches(org_id) where is_default;
create unique index branches_doc_prefix on branches(org_id, doc_prefix) where doc_prefix is not null;

alter table branches enable row level security;
-- every member prints documents and picks a branch on forms; only company settings change branches
create policy branches_read on branches for select to authenticated
  using (org_id = (select current_org_id()));
create policy branches_ins on branches for insert to authenticated
  with check (org_id = (select current_org_id()) and has_perm('settings.manage'));
create policy branches_upd on branches for update to authenticated
  using (org_id = (select current_org_id()) and has_perm('settings.manage'))
  with check (org_id = (select current_org_id()) and has_perm('settings.manage'));
create policy branches_del on branches for delete to authenticated
  using (org_id = (select current_org_id()) and has_perm('settings.manage'));
create trigger branches_org before insert or update on branches for each row execute function enforce_org_id();
create trigger branches_upd_at before update on branches for each row execute function set_updated_at();
-- the default flag changes only through set_default_branch()
revoke insert, update on branches from authenticated;
grant insert (org_id, code, name_ar, name_en, active, street, building_no, district, city, postal_code, phone, email,
              logo_data, bank_name, iban, footer_text, doc_prefix) on branches to authenticated;
grant update (code, name_ar, name_en, active, street, building_no, district, city, postal_code, phone, email,
              logo_data, bank_name, iban, footer_text, doc_prefix) on branches to authenticated;

-- the default branch is never deleted (only together with its company)
create or replace function guard_default_branch()
returns trigger language plpgsql as $$
begin
  if old.is_default and exists (select 1 from organizations where id = old.org_id) then
    raise exception 'the default branch cannot be deleted — make another branch the default first';
  end if;
  return old;
end $$;
create trigger branches_default_guard before delete on branches for each row execute function guard_default_branch();

-- a branch's own letterhead (same rules as org_letterhead in 0023)
create table branch_letterhead (
  branch_id  uuid primary key,
  org_id     uuid not null references organizations(id) on delete cascade,
  image_data text not null constraint branch_letterhead_image check (image_data ~ '^data:image/(png|jpeg);base64,' and length(image_data) <= 3000000),
  top_mm     numeric(5,1) not null default 40 check (top_mm between 0 and 120),
  bottom_mm  numeric(5,1) not null default 25 check (bottom_mm between 0 and 120),
  side_mm    numeric(5,1) not null default 15 check (side_mm between 5 and 50),
  updated_at timestamptz not null default now(),
  foreign key (org_id, branch_id) references branches(org_id, id) on delete cascade
);
alter table branch_letterhead enable row level security;
create policy branch_letterhead_read on branch_letterhead for select to authenticated
  using (org_id = (select current_org_id()));
create policy branch_letterhead_write on branch_letterhead for all to authenticated
  using (org_id = (select current_org_id()) and has_perm('settings.manage'))
  with check (org_id = (select current_org_id()) and has_perm('settings.manage'));
create trigger branch_letterhead_org before insert or update on branch_letterhead for each row execute function enforce_org_id();
create trigger branch_letterhead_upd_at before update on branch_letterhead for each row execute function set_updated_at();

-- ── 2. one default branch per company ───────────────────────────────────
create or replace function default_branch_id(p_org uuid)
returns uuid language sql stable security definer set search_path = public as $$
  select id from branches where org_id = p_org and is_default
$$;

-- creates the company's default branch when it has none; returns it
create or replace function _ensure_default_branch(p_org uuid)
returns uuid language plpgsql security definer set search_path = public as $$
begin
  insert into branches (org_id, code, name_ar, name_en, is_default)
  select p_org, case when exists (select 1 from branches where org_id = p_org and code = 'HQ') then 'HQ-' || left(md5(random()::text), 4) else 'HQ' end,
         'المركز الرئيسي', 'Head office', true
   where not exists (select 1 from branches where org_id = p_org and is_default);
  return default_branch_id(p_org);
end $$;

-- existing companies now; new companies (create_organization or any other path) on insert
select _ensure_default_branch(id) from organizations;

create or replace function create_default_branch()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform _ensure_default_branch(new.id);
  return null;
end $$;
create trigger organizations_default_branch after insert on organizations
  for each row execute function create_default_branch();

-- ── 3. the branch dimension ─────────────────────────────────────────────
alter table invoices        add column branch_id uuid;
alter table quotations      add column branch_id uuid;
alter table payments        add column branch_id uuid;
alter table bills           add column branch_id uuid;
alter table journal_entries add column branch_id uuid;
alter table journal_lines   add column branch_id uuid;
alter table projects        add column branch_id uuid;    -- default branch of the project's documents
alter table employees       add column branch_id uuid;    -- optional
alter table org_members     add column default_branch_id uuid;

alter table invoices        add constraint invoices_branch_fk        foreign key (org_id, branch_id) references branches(org_id, id);
alter table quotations      add constraint quotations_branch_fk      foreign key (org_id, branch_id) references branches(org_id, id);
alter table payments        add constraint payments_branch_fk        foreign key (org_id, branch_id) references branches(org_id, id);
alter table bills           add constraint bills_branch_fk           foreign key (org_id, branch_id) references branches(org_id, id);
alter table journal_entries add constraint journal_entries_branch_fk foreign key (org_id, branch_id) references branches(org_id, id);
alter table journal_lines   add constraint journal_lines_branch_fk   foreign key (org_id, branch_id) references branches(org_id, id);
alter table projects        add constraint projects_branch_fk        foreign key (org_id, branch_id) references branches(org_id, id);
alter table employees       add constraint employees_branch_fk       foreign key (org_id, branch_id) references branches(org_id, id);
alter table org_members     add constraint org_members_branch_fk     foreign key (org_id, default_branch_id)
  references branches(org_id, id) on delete set null (default_branch_id);

create index on invoices(org_id, branch_id);
create index on quotations(org_id, branch_id);
create index on payments(org_id, branch_id);
create index on bills(org_id, branch_id);
create index on journal_entries(org_id, branch_id);
create index on journal_lines(org_id, branch_id);

-- existing documents and entries belong to the default branch (the guards
-- that keep issued / posted rows immutable are paused for this one update)
alter table invoices        disable trigger invoices_guard;
alter table invoices        disable trigger invoices_upd;
alter table bills           disable trigger bills_normalize;
alter table payments        disable trigger payments_normalize;
alter table quotations      disable trigger quotations_upd_at;
alter table journal_entries disable trigger je_guard;
alter table journal_lines   disable trigger jl_guard;
update invoices        x set branch_id = b.id from branches b where b.org_id = x.org_id and b.is_default and x.branch_id is null;
update bills           x set branch_id = b.id from branches b where b.org_id = x.org_id and b.is_default and x.branch_id is null;
update payments        x set branch_id = b.id from branches b where b.org_id = x.org_id and b.is_default and x.branch_id is null;
update quotations      x set branch_id = b.id from branches b where b.org_id = x.org_id and b.is_default and x.branch_id is null;
update journal_entries x set branch_id = b.id from branches b where b.org_id = x.org_id and b.is_default and x.branch_id is null;
update journal_lines   x set branch_id = b.id from branches b where b.org_id = x.org_id and b.is_default and x.branch_id is null;
alter table invoices        enable trigger invoices_guard;
alter table invoices        enable trigger invoices_upd;
alter table bills           enable trigger bills_normalize;
alter table payments        enable trigger payments_normalize;
alter table quotations      enable trigger quotations_upd_at;
alter table journal_entries enable trigger je_guard;
alter table journal_lines   enable trigger jl_guard;

-- the branch a new document falls into when none is given:
-- the project's branch → the user's default branch → the company's default branch
create or replace function _resolve_branch(p_org uuid, p_project uuid default null)
returns uuid language sql stable security definer set search_path = public as $$
  select coalesce(
    (select p.branch_id from projects p join branches b on b.id = p.branch_id and b.active
      where p.id = p_project and p.org_id = p_org),
    (select m.default_branch_id from org_members m join branches b on b.id = m.default_branch_id and b.active
      where m.org_id = p_org and m.user_id = auth.uid() and m.active),
    default_branch_id(p_org))
$$;

-- documents: fill the branch, refuse an inactive one for a new / moved document
-- (fires after enforce_org_id — triggers run alphabetically: *_org < *_zbranch)
create or replace function doc_branch_fill()
returns trigger language plpgsql security definer set search_path = public as $$
declare j jsonb := to_jsonb(new); v_active boolean;
begin
  if new.branch_id is null then
    new.branch_id := coalesce(
      case tg_table_name
        when 'invoices' then (select branch_id from invoices where id = nullif(j ->> 'ref_invoice_id', '')::uuid and org_id = new.org_id)
        when 'payments' then coalesce((select branch_id from invoices where id = nullif(j ->> 'invoice_id', '')::uuid and org_id = new.org_id),
                                      (select branch_id from bills where id = nullif(j ->> 'bill_id', '')::uuid and org_id = new.org_id))
      end,
      _resolve_branch(new.org_id, nullif(j ->> 'project_id', '')::uuid));
  elsif tg_op = 'INSERT' or new.branch_id is distinct from old.branch_id then
    select active into v_active from branches where id = new.branch_id and org_id = new.org_id;
    if v_active is false then raise exception 'branch is inactive'; end if;
  end if;
  return new;
end $$;
create trigger invoices_zbranch   before insert or update of branch_id on invoices   for each row execute function doc_branch_fill();
create trigger quotations_zbranch before insert or update of branch_id on quotations for each row execute function doc_branch_fill();
create trigger payments_zbranch   before insert or update of branch_id on payments   for each row execute function doc_branch_fill();
create trigger bills_zbranch      before insert or update of branch_id on bills      for each row execute function doc_branch_fill();

-- journal entries take the branch of their source document; lines take their entry's
create or replace function journal_entry_branch()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.branch_id is null then
    new.branch_id := case new.source_type
      when 'invoice'  then (select branch_id from invoices where id = new.source_id and org_id = new.org_id)
      when 'bill'     then (select branch_id from bills where id = new.source_id and org_id = new.org_id)
      when 'payment'  then (select branch_id from payments where id = new.source_id and org_id = new.org_id)
      when 'reversal' then (select branch_id from journal_entries where id = new.source_id and org_id = new.org_id)
    end;
  end if;
  if new.branch_id is null then
    new.branch_id := case when new.source_type in ('manual', 'opening') then _resolve_branch(new.org_id)
                          else default_branch_id(new.org_id) end;
  end if;
  return new;
end $$;
create trigger journal_entries_zbranch before insert on journal_entries for each row execute function journal_entry_branch();

create or replace function journal_line_branch()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.branch_id is null then
    new.branch_id := (select branch_id from journal_entries where id = new.entry_id);
  end if;
  return new;
end $$;
create trigger journal_lines_zbranch before insert on journal_lines for each row execute function journal_line_branch();

-- users may move a draft to another branch (issued / posted rows stay immutable through their guards)
grant update (branch_id) on invoices, payments, bills, projects, employees to authenticated;
grant update (default_branch_id) on org_members to authenticated;

-- ── 4. numbering per branch ─────────────────────────────────────────────
-- branch with a prefix → its own series '<type>:<prefix>' (prefix INV- + RYD- → INV-RYD-00001);
-- no branch / no prefix → the company series (next_doc_number(org, type), unchanged)
create or replace function next_doc_number(p_org uuid, p_type text, p_branch uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v_bp text; v_key text; v_base text;
begin
  if p_branch is not null then
    select doc_prefix into v_bp from branches where id = p_branch and org_id = p_org;
    if not found then raise exception 'branch not found'; end if;
  end if;
  if v_bp is null then return next_doc_number(p_org, p_type); end if;
  v_key := p_type || ':' || v_bp;
  if not exists (select 1 from doc_sequences where org_id = p_org and doc_type = v_key) then
    select prefix into v_base from doc_sequences where org_id = p_org and doc_type = p_type;
    insert into doc_sequences (org_id, doc_type, prefix)
    values (p_org, v_key, coalesce(v_base, upper(p_type) || '-') || v_bp || '-')
    on conflict do nothing;
  end if;
  return next_doc_number(p_org, v_key);
end $$;

-- 0004 issue_invoice — only the number now comes from the invoice's branch series
create or replace function issue_invoice(p_invoice uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('sales.issue');
  inv invoices%rowtype; c customers%rowtype; ref invoices%rowtype;
  st zatca_state%rowtype;
  v_lines jsonb := '[]'::jsonb; v_sign int; v_je uuid; v_type text; r record;
  v_default_rev text;
begin
  select * into inv from invoices where id = p_invoice and org_id = v_org for update;
  if not found then raise exception 'invoice not found'; end if;
  if inv.status <> 'draft' then raise exception 'invoice already issued'; end if;
  if not exists (select 1 from invoice_lines where invoice_id = p_invoice) then
    raise exception 'invoice has no lines';
  end if;

  perform recalc_invoice(p_invoice);
  select * into inv from invoices where id = p_invoice;
  if inv.total <= 0 then raise exception 'invoice total must be positive'; end if;

  -- standard (B2B) invoices need a fully identified buyer
  if inv.invoice_kind = 'standard' then
    select * into c from customers where id = inv.customer_id;
    if not found then raise exception 'standard invoice requires a customer'; end if;
    if c.customer_type = 'business' and c.vat_number is null then
      raise exception 'standard invoice requires the customer VAT number';
    end if;
    if c.street is null or c.building_no is null or c.city is null or c.postal_code is null or c.district is null then
      raise exception 'standard invoice requires the customer national address';
    end if;
  end if;

  if inv.doc_type <> 'invoice' then
    select * into ref from invoices where id = inv.ref_invoice_id and org_id = v_org;
    if not found or ref.status <> 'issued' or ref.doc_type <> 'invoice' then
      raise exception 'credit/debit notes must reference an issued invoice';
    end if;
    if coalesce(inv.reason, '') = '' then raise exception 'credit/debit notes require a reason'; end if;
    if inv.doc_type = 'credit_note' and inv.total > ref.total - coalesce((
         select sum(total) from invoices where ref_invoice_id = ref.id and doc_type = 'credit_note' and status = 'issued'), 0) then
      raise exception 'credit note exceeds the remaining value of the original invoice';
    end if;
  end if;

  -- ZATCA chain: lock state, previous invoice must be hashed
  insert into zatca_state (org_id) values (v_org) on conflict do nothing;
  select * into st from zatca_state where org_id = v_org for update;
  if st.last_icv > 0 and exists (select 1 from invoices where org_id = v_org and zatca_icv = st.last_icv and zatca_hash is null) then
    raise exception 'previous invoice is still pending ZATCA processing (hash)';
  end if;

  v_type := case inv.doc_type when 'invoice' then 'INV' when 'credit_note' then 'CN' else 'DN' end;
  update invoices set
      status = 'issued', issued_at = now(),
      number = next_doc_number(v_org, v_type, inv.branch_id),
      issue_date = coalesce(issue_date, (now() at time zone 'Asia/Riyadh')::date),
      issue_time = (now() at time zone 'Asia/Riyadh')::time(0),
      supply_date = coalesce(supply_date, issue_date, (now() at time zone 'Asia/Riyadh')::date),
      due_date = coalesce(due_date, coalesce(issue_date, current_date) + coalesce(
                   (select payment_terms_days from customers where id = inv.customer_id), 0)),
      zatca_icv = st.last_icv + 1,
      zatca_pih = st.last_hash
   where id = p_invoice;
  update zatca_state set last_icv = st.last_icv + 1, updated_at = now() where org_id = v_org;
  select * into inv from invoices where id = p_invoice;

  -- GL: invoice/debit note → Dr AR, Dr retention, Dr customer advances / Cr revenue, Cr VAT
  --     credit note        → mirror image
  v_sign := case when inv.doc_type = 'credit_note' then -1 else 1 end;
  v_default_rev := case when inv.project_id is not null then 'revenue_contracts' else 'revenue_services' end;

  v_lines := v_lines || jsonb_build_object('account_key','ar',
      case when v_sign > 0 then 'debit' else 'credit' end, inv.net_payable,
      'description', inv.number, 'party_type', case when inv.customer_id is not null then 'customer' end,
      'party_id', inv.customer_id, 'project_id', inv.project_id);
  v_lines := v_lines || jsonb_build_object('account_key','retention_receivable',
      case when v_sign > 0 then 'debit' else 'credit' end, inv.retention_amount,
      'description', inv.number, 'party_type', case when inv.customer_id is not null then 'customer' end,
      'party_id', inv.customer_id, 'project_id', inv.project_id);
  v_lines := v_lines || jsonb_build_object('account_key','customer_advances',
      case when v_sign > 0 then 'debit' else 'credit' end, inv.advance_deduction,
      'description', inv.number, 'party_type', case when inv.customer_id is not null then 'customer' end,
      'party_id', inv.customer_id, 'project_id', inv.project_id);
  for r in select coalesce(l.revenue_account_id, i.revenue_account_id) as acc, sum(l.line_net) as amt
             from invoice_lines l left join items i on i.id = l.item_id
            where l.invoice_id = p_invoice group by 1 loop
    v_lines := v_lines || jsonb_build_object(
      'account_id', r.acc, 'account_key', case when r.acc is null then v_default_rev end,
      case when v_sign > 0 then 'credit' else 'debit' end, r.amt,
      'description', inv.number, 'project_id', inv.project_id);
  end loop;
  v_lines := v_lines || jsonb_build_object('account_key','vat_output',
      case when v_sign > 0 then 'credit' else 'debit' end, inv.vat_amount,
      'description', inv.number);

  v_je := gl_post(v_org, inv.issue_date,
                  case inv.doc_type when 'invoice' then 'فاتورة مبيعات ' when 'credit_note' then 'إشعار دائن ' else 'إشعار مدين ' end || inv.number,
                  'invoice', inv.id, v_lines);
  update invoices set journal_entry_id = v_je where id = p_invoice;

  perform log_audit(v_org, 'invoice.issue', 'invoice', p_invoice::text,
                    jsonb_build_object('number', inv.number, 'total', inv.total));
  perform emit_event(v_org, 'invoice.issued', 'invoice', p_invoice,
                     jsonb_build_object('number', inv.number, 'doc_type', inv.doc_type, 'total', inv.total,
                                        'customer_id', inv.customer_id, 'project_id', inv.project_id));

  return jsonb_build_object('id', inv.id, 'number', inv.number, 'icv', inv.zatca_icv,
                            'pih', inv.zatca_pih, 'uuid', inv.zatca_uuid, 'journal_entry_id', v_je);
end $$;

-- 0005 post_bill — number from the bill's branch series
create or replace function post_bill(p_bill uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('finance.approve'); b bills%rowtype; v_lines jsonb := '[]'::jsonb; r record; v_je uuid;
begin
  select * into b from bills where id = p_bill and org_id = v_org for update;
  if not found or b.status <> 'draft' then raise exception 'draft bill not found'; end if;
  if b.total <= 0 then raise exception 'bill total must be positive'; end if;
  if b.retention_amount > b.total then raise exception 'retention exceeds bill total'; end if;

  update bills set number = next_doc_number(v_org, 'BIL', b.branch_id), status = 'posted',
         due_date = coalesce(due_date, bill_date + (select payment_terms_days from vendors where id = b.vendor_id))
   where id = p_bill returning * into b;

  for r in select account_id, coalesce(project_id, b.project_id) as project_id, sum(line_net) amt, string_agg(description, ' / ') d
             from bill_lines where bill_id = p_bill group by 1, 2 loop
    v_lines := v_lines || jsonb_build_object('account_id', r.account_id, 'debit', r.amt,
                                             'description', left(r.d, 200), 'project_id', r.project_id);
  end loop;
  v_lines := v_lines
    || jsonb_build_object('account_key','vat_input','debit', b.vat_amount, 'description', b.number)
    || jsonb_build_object('account_key','ap','credit', b.net_payable, 'description', b.number,
                          'party_type','vendor','party_id', b.vendor_id, 'project_id', b.project_id)
    || jsonb_build_object('account_key','retention_payable','credit', b.retention_amount, 'description', b.number,
                          'party_type','vendor','party_id', b.vendor_id, 'project_id', b.project_id);

  v_je := gl_post(v_org, b.bill_date, 'فاتورة مورد ' || b.number || coalesce(' (' || b.vendor_ref || ')', ''), 'bill', b.id, v_lines);
  update bills set journal_entry_id = v_je where id = p_bill;
  perform log_audit(v_org, 'bill.post', 'bill', p_bill::text, jsonb_build_object('number', b.number, 'total', b.total));
  perform emit_event(v_org, 'bill.posted', 'bill', p_bill, jsonb_build_object('number', b.number, 'total', b.total, 'vendor_id', b.vendor_id));
  return b.number;
end $$;

-- 0005 post_payment — number from the voucher's branch series
create or replace function post_payment(p_payment uuid)
returns text language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('finance.approve');
  p payments%rowtype; inv invoices%rowtype; b bills%rowtype;
  v_counter jsonb; v_cash jsonb; v_je uuid; v_memo text;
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
    when 'bill' then
      select * into b from bills where id = p.bill_id and org_id = v_org for update;
      if not found or b.status <> 'posted' then raise exception 'posted bill required'; end if;
      if p.direction <> 'payment' then raise exception 'bill settlement must be a payment'; end if;
      if p.amount > b.net_payable - b.amount_paid then raise exception 'amount exceeds bill balance (%)', b.net_payable - b.amount_paid; end if;
      update bills set amount_paid = amount_paid + p.amount where id = b.id;
      v_counter := jsonb_build_object('account_key','ap','party_type','vendor','party_id', b.vendor_id,
                                      'project_id', coalesce(p.project_id, b.project_id));
      v_memo := 'سداد فاتورة مورد ' || b.number;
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
  v_je := gl_post(v_org, p.payment_date, v_memo, 'payment', p.id,
                  jsonb_build_array(v_cash || jsonb_build_object('description', v_memo),
                                    v_counter || jsonb_build_object('description', v_memo)));
  update payments set journal_entry_id = v_je where id = p_payment;

  perform log_audit(v_org, 'payment.post', 'payment', p_payment::text, jsonb_build_object('number', p.number, 'amount', p.amount));
  perform emit_event(v_org, case when p.direction = 'receipt' then 'payment.received' else 'payment.made' end,
                     'payment', p_payment, jsonb_build_object('number', p.number, 'amount', p.amount, 'purpose', p.purpose,
                                                              'invoice_id', p.invoice_id, 'bill_id', p.bill_id));
  return p.number;
end $$;

-- 0024 save_quotation — p.branch_id; the number follows the branch series (a draft moved to a
-- branch with another series is renumbered — quotation numbers need not be gap-free)
create or replace function save_quotation(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('sales.manage'); v_id uuid := nullif(p ->> 'id', '')::uuid; v_cust uuid := nullif(p ->> 'customer_id', '')::uuid;
        v_branch uuid := nullif(p ->> 'branch_id', '')::uuid; v_old uuid;
begin
  if coalesce(trim(p ->> 'title'), '') = '' then raise exception 'the quotation needs a title'; end if;
  if v_cust is null and coalesce(trim(p ->> 'prospect_name'), '') = '' then raise exception 'choose a customer or enter the prospect''s name'; end if;
  if jsonb_array_length(coalesce(p -> 'lines', '[]'::jsonb)) = 0 then raise exception 'a quotation needs at least one line'; end if;
  if v_cust is not null and not exists (select 1 from customers where id = v_cust and org_id = v_org) then raise exception 'customer not found'; end if;
  if v_branch is not null and not exists (select 1 from branches where id = v_branch and org_id = v_org and active) then raise exception 'branch not found or inactive'; end if;
  if v_id is null then
    -- the number comes from the QUO sequence of the branch (created on first use)
    v_branch := coalesce(v_branch, _resolve_branch(v_org));
    insert into quotations (org_id, number, customer_id, prospect_name, title, branch_id)
    values (v_org, next_doc_number(v_org, 'QUO', v_branch), v_cust, trim(p ->> 'prospect_name'), trim(p ->> 'title'), v_branch)
    returning id into v_id;
  else
    select branch_id into v_old from quotations where id = v_id and org_id = v_org and status = 'draft';
    if not found then raise exception 'draft quotation not found'; end if;
    if v_branch is not null and v_branch is distinct from v_old then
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
    notes = nullif(p ->> 'notes', ''), terms = nullif(p ->> 'terms', '')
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

-- 0024 quotation_to_project — the project keeps the quotation's branch
create or replace function quotation_to_project(p_id uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('projects.manage'); q quotations%rowtype; v_cust uuid; v_prj uuid;
begin
  select * into q from quotations where id = p_id and org_id = v_org for update;
  if not found then raise exception 'quotation not found'; end if;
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

-- ── 5. the ledger: branch_id flows like project_id ──────────────────────
-- 0002 gl_post — a line may carry its own branch_id; otherwise it takes the entry's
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
    insert into journal_lines (entry_id, org_id, line_no, account_id, debit, credit, description, project_id, party_type, party_id, branch_id)
    values (v_id, p_org, i, v_acc,
            round(coalesce((l->>'debit')::numeric, 0), 2), round(coalesce((l->>'credit')::numeric, 0), 2),
            l->>'description', nullif(l->>'project_id','')::uuid, l->>'party_type', nullif(l->>'party_id','')::uuid,
            nullif(l->>'branch_id','')::uuid);
  end loop;

  perform _post_entry(v_id);
  return v_id;
end $$;

-- 0002 _reverse_entry — the reversal lands in the original entry's branches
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

  insert into journal_lines (entry_id, org_id, line_no, account_id, debit, credit, description, project_id, party_type, party_id, branch_id)
  select v_id, org_id, line_no, account_id, credit, debit, description, project_id, party_type, party_id, branch_id
    from journal_lines where entry_id = p_entry;

  perform _post_entry(v_id);
  update journal_entries set status = 'reversed', reversed_by = v_id where id = p_entry;
  return v_id;
end $$;

-- 0013 _journal_lines_insert — manual lines may name a branch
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
    insert into journal_lines (entry_id, org_id, line_no, account_id, debit, credit, description, project_id, party_type, party_id, branch_id)
    values (p_entry, p_org, i, (l->>'account_id')::uuid,
            round(coalesce((l->>'debit')::numeric,0),2), round(coalesce((l->>'credit')::numeric,0),2),
            l->>'description', nullif(l->>'project_id','')::uuid, v_type, v_party, nullif(l->>'branch_id','')::uuid);
  end loop;
end $$;
revoke execute on function _journal_lines_insert(uuid, uuid, jsonb) from public, anon, authenticated;

create or replace function _check_branch(p_org uuid, p_branch uuid)
returns void language plpgsql stable security definer set search_path = public as $$
begin
  if p_branch is not null and not exists (select 1 from branches where id = p_branch and org_id = p_org and active) then
    raise exception 'branch not found or inactive';
  end if;
end $$;

-- 0013 create_journal / update_journal_draft + p_branch (the entry's branch; null → the user's default)
drop function if exists create_journal(date, text, jsonb, boolean, text);
create or replace function create_journal(p_date date, p_memo text, p_lines jsonb, p_post boolean default false,
                                          p_source text default 'manual', p_branch uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('accounting.manage'); v_id uuid;
begin
  if p_source not in ('manual', 'opening') then raise exception 'invalid journal source'; end if;
  if p_post and not has_perm('accounting.post') then raise exception 'permission denied: accounting.post' using errcode='42501'; end if;
  perform _check_branch(v_org, p_branch);
  insert into journal_entries (org_id, entry_date, memo, source_type, branch_id)
  values (v_org, p_date, p_memo, p_source, p_branch) returning id into v_id;
  perform _journal_lines_insert(v_org, v_id, p_lines);
  if p_post then perform _post_entry(v_id); end if;
  perform log_audit(v_org, 'journal.create', 'journal_entry', v_id::text, jsonb_build_object('posted', p_post, 'source', p_source));
  return v_id;
end $$;

drop function if exists update_journal_draft(uuid, date, text, jsonb, boolean);
create or replace function update_journal_draft(p_entry uuid, p_date date, p_memo text, p_lines jsonb, p_post boolean default false,
                                                p_branch uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('accounting.manage');
begin
  if not exists (select 1 from journal_entries where id = p_entry and org_id = v_org and status = 'draft') then
    raise exception 'draft journal entry not found';
  end if;
  if p_post and not has_perm('accounting.post') then raise exception 'permission denied: accounting.post' using errcode='42501'; end if;
  perform _check_branch(v_org, p_branch);
  update journal_entries set entry_date = p_date, memo = p_memo, branch_id = coalesce(p_branch, branch_id) where id = p_entry;
  delete from journal_lines where entry_id = p_entry;
  perform _journal_lines_insert(v_org, p_entry, p_lines);
  if p_post then perform _post_entry(p_entry); end if;
end $$;

-- ── 6. reports with a branch filter (null = the whole company) ──────────
drop function if exists trial_balance(date, date);
create or replace function trial_balance(p_from date default null, p_to date default null, p_branch uuid default null)
returns table (account_id uuid, code text, name_ar text, name_en text, type text,
               opening numeric, debit numeric, credit numeric, closing numeric)
language sql stable security invoker set search_path = public as $$
  with mv as (
    select l.account_id,
           sum(case when e.entry_date <  coalesce(p_from, '0001-01-01') then l.debit - l.credit else 0 end) as opening,
           sum(case when e.entry_date >= coalesce(p_from, '0001-01-01') then l.debit  else 0 end) as debit,
           sum(case when e.entry_date >= coalesce(p_from, '0001-01-01') then l.credit else 0 end) as credit
      from journal_lines l
      join journal_entries e on e.id = l.entry_id
     where e.org_id = current_org_id() and e.status in ('posted','reversed')
       and e.entry_date <= coalesce(p_to, '9999-12-31')
       and (p_branch is null or l.branch_id = p_branch)
     group by l.account_id)
  select a.id, a.code, a.name_ar, a.name_en, a.type,
         coalesce(mv.opening,0), coalesce(mv.debit,0), coalesce(mv.credit,0),
         coalesce(mv.opening,0) + coalesce(mv.debit,0) - coalesce(mv.credit,0)
    from accounts a join mv on mv.account_id = a.id
   where a.org_id = current_org_id()
   order by a.code
$$;

drop function if exists account_ledger(uuid, date, date);
create or replace function account_ledger(p_account uuid, p_from date default null, p_to date default null, p_branch uuid default null)
returns table (entry_id uuid, number text, entry_date date, memo text, description text,
               debit numeric, credit numeric, balance numeric)
language sql stable security invoker set search_path = public as $$
  select e.id, e.number, e.entry_date, e.memo, l.description, l.debit, l.credit,
         sum(l.debit - l.credit) over (order by e.entry_date, e.posted_at, l.line_no
                                       rows between unbounded preceding and current row)
    from journal_lines l join journal_entries e on e.id = l.entry_id
   where l.account_id = p_account and e.org_id = current_org_id()
     and e.status in ('posted','reversed')
     and e.entry_date between coalesce(p_from,'0001-01-01') and coalesce(p_to,'9999-12-31')
     and (p_branch is null or l.branch_id = p_branch)
   order by e.entry_date, e.posted_at, l.line_no
$$;

-- 0034 ar_aging / ap_aging + p_branch (the document's branch)
drop function if exists ar_aging(date);
create or replace function ar_aging(p_as_of date default local_today(), p_branch uuid default null)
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
             and issue_date <= p_as_of and (p_branch is null or branch_id = p_branch)) i
    join customers c on c.id = i.customer_id
   where i.bal > 0
   group by c.id, c.name_ar
   order by 8 desc
$$;

drop function if exists ap_aging(date);
create or replace function ap_aging(p_as_of date default local_today(), p_branch uuid default null)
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
           where org_id = current_org_id() and status = 'posted' and bill_date <= p_as_of
             and (p_branch is null or branch_id = p_branch)) b
    join vendors v on v.id = b.vendor_id
   where b.bal > 0
   group by v.id, v.name_ar
   order by 8 desc
$$;

-- 0014 lookup_projects + branch_id (forms default the branch from the project)
drop function if exists lookup_projects();
create or replace function lookup_projects()
returns table (id uuid, code text, name_ar text, name_en text, customer_id uuid, status text, retention_pct numeric, branch_id uuid)
language sql stable security definer set search_path = public as $$
  select p.id, p.code, p.name_ar, p.name_en, p.customer_id, p.status, p.retention_pct, p.branch_id from projects p
   where p.org_id = current_org_id()
     and (has_perm('projects.view') or has_perm('sales.view') or has_perm('finance.view') or has_perm('accounting.view')
          or has_perm('hr.view') or has_perm('payroll.view'))
   order by p.code
$$;

-- ── 7. what a document prints ───────────────────────────────────────────
-- the identity a document of branch p_branch (null → default branch) prints under:
--   • always the company's (one taxpayer): legal name, VAT number, CR, the seller's national address
--   • the branch's when it has them, else the company's: logo, address block, phone, e-mail,
--     bank + IBAN (as a pair), footer note, letterhead ('branch' | 'org' | null)
create or replace function document_identity(p_branch uuid default null)
returns jsonb language sql stable security invoker set search_path = public as $$
  with b as (
    select * from branches
     where org_id = current_org_id()
       and id = coalesce(p_branch, (select id from branches where org_id = current_org_id() and is_default)))
  select jsonb_build_object(
           'legal_name', coalesce(o.legal_name, o.name_ar), 'name_ar', o.name_ar, 'name_en', o.name_en,
           'vat_number', o.vat_number, 'cr_number', o.cr_number,
           'seller_address', jsonb_build_object('building_no', o.building_no, 'street', o.street, 'district', o.district,
                                                'city', o.city, 'postal_code', o.postal_code),
           'branch_id', b.id, 'branch_code', b.code, 'branch_name_ar', b.name_ar, 'branch_name_en', b.name_en,
           'is_default_branch', coalesce(b.is_default, true),
           'address', case when coalesce(b.building_no, b.street, b.district, b.city, b.postal_code) is not null
                           then jsonb_build_object('building_no', b.building_no, 'street', b.street, 'district', b.district,
                                                   'city', b.city, 'postal_code', b.postal_code)
                           else jsonb_build_object('building_no', o.building_no, 'street', o.street, 'district', o.district,
                                                   'city', o.city, 'postal_code', o.postal_code) end,
           'logo_data', coalesce(b.logo_data, o.logo_data),
           'phone', coalesce(b.phone, o.phone), 'email', coalesce(b.email, o.email), 'website', o.website,
           'bank_name', case when coalesce(b.iban, b.bank_name) is not null then b.bank_name else o.bank_name end,
           'iban', case when coalesce(b.iban, b.bank_name) is not null then b.iban else o.iban end,
           'footer', coalesce(b.footer_text, o.invoice_footer),
           'letterhead', case when exists (select 1 from branch_letterhead l where l.branch_id = b.id) then 'branch'
                              when exists (select 1 from org_letterhead l where l.org_id = o.id) then 'org' end)
    from organizations o left join b on true
   where o.id = current_org_id()
$$;

-- ── 8. branch management ────────────────────────────────────────────────
create or replace function set_default_branch(p_branch uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('settings.manage');
begin
  if not exists (select 1 from branches where id = p_branch and org_id = v_org and active) then
    raise exception 'branch not found or inactive';
  end if;
  update branches set is_default = false where org_id = v_org and is_default and id <> p_branch;
  update branches set is_default = true where id = p_branch and not is_default;
  perform log_audit(v_org, 'branch.default', 'branch', p_branch::text);
end $$;

-- the signed-in user's own default branch in the current company (null clears it)
create or replace function set_my_default_branch(p_branch uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := current_org_id();
begin
  if v_org is null then raise exception 'no active organization' using errcode = '42501'; end if;
  perform _check_branch(v_org, p_branch);
  update org_members set default_branch_id = p_branch where org_id = v_org and user_id = auth.uid();
end $$;

revoke execute on function next_doc_number(uuid, text, uuid) from public, anon, authenticated;
revoke execute on function _resolve_branch(uuid, uuid) from public, anon, authenticated;
revoke execute on function _check_branch(uuid, uuid) from public, anon, authenticated;
revoke execute on function default_branch_id(uuid) from public, anon, authenticated;
revoke execute on function _ensure_default_branch(uuid) from public, anon, authenticated;
revoke execute on function create_default_branch() from public, anon, authenticated;
revoke execute on function doc_branch_fill() from public, anon, authenticated;
revoke execute on function journal_entry_branch() from public, anon, authenticated;
revoke execute on function journal_line_branch() from public, anon, authenticated;
