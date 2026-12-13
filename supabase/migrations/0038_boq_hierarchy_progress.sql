-- GDXora · 0038 — Hierarchical bill of quantities and progress-based billing
--  • BOQ hierarchy: large contracts carry ERP/NRM-style codes such as
--    01.01.22.01.01.00002.0001. Each item may sit under a group heading
--    (parent_id); a heading has no quantity or rate, and its amount is the sum
--    of the items under it — computed (project_boq_totals), never stored.
--    level is derived from the parent by a trigger; wbs_code is unique per
--    project; bill_ref is free text (the «Bill/Ref» column of tender BOQs).
--    Flat BOQs keep working unchanged: every item is level 1, no headings.
--  • billing stays on leaf items: a heading never gets a progress billing
--    line, a progress record, or quantities; prepare_progress_billing skips
--    headings (the guard on progress_billing_lines enforces it for everyone)
--  • import_boq(project, items, mode): a whole BOQ from Excel into an
--    existing project in one call — parents derived from the codes (the
--    longest code prefix, at a dot, that exists), all-or-nothing, «add» or
--    «replace» (replace only while nothing is billed or progress-recorded)
--  • boq_progress: progress per leaf item (cumulative quantity or % complete,
--    as of a date); prepare_billing_from_progress() starts the next draft
--    billing with this-period quantity = latest progress − billed (never
--    negative, never above the BOQ quantity); the approval workflow applies
--    to the draft as to any other billing
--  • project_health: new warning «unbilled_progress» when recorded work is
--    ahead of billing by more than 10% of the contract

-- ── 1. hierarchy columns ────────────────────────────────────────────────
alter table project_boq_items
  add column parent_id uuid references project_boq_items(id),
  add column level     int not null default 1 check (level between 1 and 12),
  add column is_group  boolean not null default false,
  add column wbs_code  text,
  add column bill_ref  text,
  add constraint boq_group_has_no_qty check (not is_group or (quantity = 0 and unit_price = 0 and opening_billed_qty = 0)),
  add constraint boq_not_own_parent check (parent_id is distinct from id);
create unique index project_boq_items_wbs on project_boq_items (project_id, wbs_code) where wbs_code is not null;
create index project_boq_items_project on project_boq_items (project_id, sort);
create index project_boq_items_parent on project_boq_items (parent_id) where parent_id is not null;
create index progress_billing_lines_item on progress_billing_lines (boq_item_id);

-- level from the parent; the parent must be a heading of the same project
-- (and the project one of the company's own).
-- An item with sub-items keeps its parent (no re-parenting of branches) and
-- stays a heading; a billed / progress-recorded item cannot become a heading.
-- Named «z…» so enforce_org_id (…_org) has filled org_id first.
create or replace function boq_item_tree()
returns trigger language plpgsql security definer set search_path = public as $$
declare par project_boq_items%rowtype;
begin
  new.wbs_code := nullif(btrim(new.wbs_code), '');
  new.bill_ref := nullif(btrim(new.bill_ref), '');
  if tg_op = 'INSERT' and not exists (select 1 from projects where id = new.project_id and org_id = new.org_id) then
    raise exception 'project not found';                         -- never into another company's project
  end if;
  if tg_op = 'UPDATE' then
    if new.project_id is distinct from old.project_id then raise exception 'a BOQ item cannot move to another project'; end if;
    if new.parent_id is distinct from old.parent_id and exists (select 1 from project_boq_items where parent_id = old.id) then
      raise exception 'this heading has sub-items — it cannot move under another heading';
    end if;
    if old.is_group and not new.is_group and exists (select 1 from project_boq_items where parent_id = old.id) then
      raise exception 'this heading has sub-items — it must stay a heading';
    end if;
    if new.is_group and not old.is_group
       and (exists (select 1 from progress_billing_lines where boq_item_id = old.id)
            or exists (select 1 from boq_progress where boq_item_id = old.id)) then
      raise exception 'this item is billed or has recorded progress — it cannot become a heading';
    end if;
  end if;
  if new.parent_id is null then
    new.level := 1;
  else
    select * into par from project_boq_items where id = new.parent_id;
    if not found or par.project_id <> new.project_id then raise exception 'the parent heading is not in this project'; end if;
    if not par.is_group then
      raise exception 'an item with a quantity and rate cannot have sub-items — its parent must be a heading';
    end if;
    new.level := par.level + 1;
  end if;
  return new;
end $$;

-- headings are never billed
create or replace function progress_billing_lines_leaf_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from project_boq_items where id = new.boq_item_id and is_group) then
    raise exception 'group headings are not billed — bill the items under them';
  end if;
  return new;
end $$;
create trigger progress_billing_lines_zleaf before insert or update of boq_item_id on progress_billing_lines
  for each row execute function progress_billing_lines_leaf_guard();

-- ── 2. progress per item ────────────────────────────────────────────────
create table boq_progress (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references organizations(id) on delete cascade,
  project_id     uuid not null references projects(id) on delete cascade,
  boq_item_id    uuid not null references project_boq_items(id) on delete cascade,
  as_of          date not null default current_date,
  cumulative_qty numeric(18,3) not null check (cumulative_qty >= 0),
  pct            numeric(7,3) check (pct between 0 and 100),
  note           text,
  recorded_by    uuid default auth.uid(),
  recorded_at    timestamptz not null default now(),
  unique (boq_item_id, as_of)
);
create index boq_progress_latest on boq_progress (project_id, boq_item_id, as_of desc);

-- the BOQ item decides the project; quantity ↔ % from the contract quantity;
-- progress never above the BOQ quantity; who recorded it is the caller
create or replace function boq_progress_fill()
returns trigger language plpgsql security definer set search_path = public as $$
declare b project_boq_items%rowtype;
begin
  select * into b from project_boq_items where id = new.boq_item_id;
  if not found or b.org_id <> new.org_id then raise exception 'BOQ item not found'; end if;
  if b.is_group then raise exception 'progress is recorded on items, not on group headings'; end if;
  new.project_id := b.project_id;
  if tg_op = 'UPDATE' and new.pct is distinct from old.pct and new.cumulative_qty is not distinct from old.cumulative_qty then
    new.cumulative_qty := null;                                    -- % changed: the quantity follows
  end if;
  if new.cumulative_qty is null then
    if new.pct is null then raise exception 'enter the cumulative quantity or the %% complete'; end if;
    new.cumulative_qty := round(b.quantity * new.pct / 100, 3);
  end if;
  if new.cumulative_qty > b.quantity then
    raise exception 'progress (%) exceeds the BOQ quantity (%) of item %', new.cumulative_qty, b.quantity, coalesce(b.wbs_code, b.item_no, b.description);
  end if;
  new.pct := case when b.quantity > 0 then round(new.cumulative_qty / b.quantity * 100, 3) end;
  new.recorded_by := auth.uid();
  new.recorded_at := now();
  return new;
end $$;

select apply_org_policies('boq_progress', 'projects.view', 'projects.manage');
create trigger boq_progress_zfill before insert or update on boq_progress
  for each row execute function boq_progress_fill();
create trigger project_boq_items_ztree before insert or update on project_boq_items
  for each row execute function boq_item_tree();
revoke execute on function boq_item_tree(), progress_billing_lines_leaf_guard(), boq_progress_fill() from public, anon, authenticated;

-- ── 3. computed figures ─────────────────────────────────────────────────
-- amount of every item: a leaf its own, a heading the sum of the leaves under it
-- (security invoker: RLS decides what the caller sees)
create or replace function project_boq_totals(p_project uuid)
returns table (id uuid, total_amount numeric, leaf_count int)
language sql stable set search_path = public as $$
  with recursive up(leaf, anc, amount) as (
    select b.id, b.id, b.amount from project_boq_items b where b.project_id = p_project and not b.is_group
    union all
    select u.leaf, p.parent_id, u.amount
      from up u join project_boq_items p on p.id = u.anc
     where p.parent_id is not null
  )
  select g.id, coalesce(sum(u.amount), 0), count(u.leaf)::int
    from project_boq_items g left join up u on u.anc = g.id
   where g.project_id = p_project
   group by g.id
$$;

-- latest recorded progress per item (on or before a date)
create or replace function boq_progress_latest(p_project uuid, p_as_of date default null)
returns table (boq_item_id uuid, as_of date, cumulative_qty numeric, pct numeric)
language sql stable set search_path = public as $$
  select distinct on (g.boq_item_id) g.boq_item_id, g.as_of, g.cumulative_qty, g.pct
    from boq_progress g
   where g.project_id = p_project and (p_as_of is null or g.as_of <= p_as_of)
   order by g.boq_item_id, g.as_of desc
$$;

-- quantity already billed per item: the latest invoiced billing, else what was billed on paper
create or replace function boq_billed_qty(p_project uuid)
returns table (boq_item_id uuid, billed_qty numeric)
language sql stable set search_path = public as $$
  with last as (select id from progress_billings where project_id = p_project and status = 'invoiced' order by billing_no desc limit 1)
  select b.id, coalesce(l.cumulative_qty, b.opening_billed_qty)
    from project_boq_items b
    left join progress_billing_lines l on l.boq_item_id = b.id and l.billing_id = (select id from last)
   where b.project_id = p_project and not b.is_group
$$;

-- the whole BOQ of a project in one call (no row cap): items with their totals,
-- billed quantity and latest progress — for the tree, the progress tab and export
create or replace function project_boq(p_project uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id();
begin
  if v_org is null or not has_perm('projects.view') then raise exception 'permission denied: projects.view' using errcode = '42501'; end if;
  if not exists (select 1 from projects where id = p_project and org_id = v_org) then raise exception 'project not found'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', b.id, 'parent_id', b.parent_id, 'level', b.level, 'is_group', b.is_group, 'wbs_code', b.wbs_code,
             'bill_ref', b.bill_ref, 'item_no', b.item_no, 'description', b.description, 'unit', b.unit,
             'quantity', b.quantity, 'unit_price', b.unit_price, 'amount', b.amount, 'total', tot.total_amount,
             'sort', b.sort, 'opening_billed_qty', b.opening_billed_qty, 'variation_no', b.variation_no,
             'variation_date', b.variation_date, 'variation_ref', b.variation_ref,
             'billed_qty', bq.billed_qty, 'progress_qty', pr.cumulative_qty, 'progress_pct', pr.pct, 'progress_as_of', pr.as_of,
             'in_billing', exists (select 1 from progress_billing_lines l where l.boq_item_id = b.id))
           order by b.sort, b.item_no)
      from project_boq_items b
      join project_boq_totals(p_project) tot on tot.id = b.id
      left join boq_billed_qty(p_project) bq on bq.boq_item_id = b.id
      left join boq_progress_latest(p_project) pr on pr.boq_item_id = b.id
     where b.project_id = p_project), '[]'::jsonb);
end $$;

-- ── 4. loading a BOQ (Excel import, project import) ─────────────────────
-- items: [{ line?, code?, bill_ref?, item_no?, description, unit?, quantity?, unit_price?, amount?, opening_billed_qty? }]
-- The plan: each row's parent = the longest code prefix (cut at a dot) that is
-- in the file or already in the project; a row is a heading when rows hang
-- under it, or when it has neither quantity nor rate.
create or replace function _boq_plan(p_project uuid, p_items jsonb)
returns table (ord int, line int, code text, bill_ref text, item_no text, description text, unit text,
               quantity numeric, unit_price numeric, amount numeric, opening_billed_qty numeric,
               new_parent int, old_parent uuid, old_parent_group boolean, kids int, is_group boolean, dup boolean, exists_already boolean)
language sql stable set search_path = public as $$
  with src as materialized (
    select x.ord::int as ord, coalesce(nullif(e ->> 'line', '')::int, x.ord::int) as line,
           nullif(btrim(e ->> 'code'), '') as code, nullif(btrim(e ->> 'bill_ref'), '') as bill_ref,
           nullif(btrim(e ->> 'item_no'), '') as item_no, btrim(coalesce(e ->> 'description', '')) as description,
           nullif(btrim(e ->> 'unit'), '') as unit,
           nullif(e ->> 'quantity', '')::numeric as quantity, nullif(e ->> 'unit_price', '')::numeric as unit_price,
           nullif(e ->> 'amount', '')::numeric as amount, nullif(e ->> 'opening_billed_qty', '')::numeric as opening_billed_qty
      from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) with ordinality as x(e, ord)),
  pre as (
    select s.ord, k, array_to_string((string_to_array(s.code, '.'))[1:k], '.') as pc
      from src s, generate_series(1, coalesce(array_length(string_to_array(s.code, '.'), 1), 1) - 1) k
     where s.code is not null),
  uniq as (select s.code, min(s.ord) as ord, count(*) as n from src s where s.code is not null group by s.code),
  cand as (
    select p.ord, p.k, u.ord as new_parent, x.id as old_parent, x.is_group as old_group
      from pre p
      left join uniq u on u.code = p.pc
      left join project_boq_items x on x.project_id = p_project and x.wbs_code = p.pc
     where u.ord is not null or x.id is not null),
  par as (select distinct on (c.ord) c.ord, c.new_parent, case when c.new_parent is null then c.old_parent end as old_parent,
                 case when c.new_parent is null then c.old_group end as old_group
            from cand c order by c.ord, c.k desc),
  kids as (select p.new_parent as ord, count(*)::int as n from par p where p.new_parent is not null group by 1)
  select s.ord, s.line, s.code, s.bill_ref, coalesce(s.item_no, s.code), s.description, s.unit,
         s.quantity, s.unit_price, s.amount, s.opening_billed_qty,
         p.new_parent, p.old_parent, p.old_group, coalesce(k.n, 0),
         coalesce(k.n, 0) > 0 or (s.quantity is null and s.unit_price is null),
         coalesce(u.n, 1) > 1,
         s.code is not null and exists (select 1 from project_boq_items x where x.project_id = p_project and x.wbs_code = s.code)
    from src s
    left join par p on p.ord = s.ord
    left join kids k on k.ord = s.ord
    left join uniq u on u.code = s.code
$$;

create or replace function _boq_load(p_org uuid, p_project uuid, p_items jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare v_sort int; v_errors text[]; v_n int;
begin
  if jsonb_typeof(coalesce(p_items, '[]'::jsonb)) <> 'array' then raise exception 'BOQ items must be a list'; end if;
  select array_agg(m order by line, m) into v_errors from (
    select p.line, 'row ' || p.line || ': ' || e.msg as m
      from _boq_plan(p_project, p_items) p
      cross join lateral (values
        (case when p.description = '' then 'the description is required' end),
        (case when p.code is not null and p.code !~ '^[^.[:space:]]+(\.[^.[:space:]]+)*$' then 'code «' || p.code || '» is not a valid code (parts separated by dots)' end),
        (case when p.dup then 'code «' || p.code || '» appears more than once in the file' end),
        (case when p.exists_already then 'code «' || p.code || '» already exists in this project' end),
        (case when p.kids > 0 and (coalesce(p.quantity, 0) <> 0 or coalesce(p.unit_price, 0) <> 0)
              then 'heading «' || p.code || '» has sub-items, so it takes no quantity or rate' end),
        (case when not p.is_group and not coalesce(p.quantity > 0, false) then 'the quantity must be above zero' end),
        (case when not p.is_group and p.unit_price is null then 'the rate is required' end),
        (case when not p.is_group and p.unit_price < 0 then 'the rate cannot be negative' end),
        (case when not p.is_group and p.amount is not null and p.quantity is not null and p.unit_price is not null
                   and abs(p.amount - round(p.quantity * p.unit_price, 2)) > greatest(1, round(abs(p.quantity) * 0.005, 2))
              then 'the amount ' || p.amount || ' differs from quantity × rate (' || round(p.quantity * p.unit_price, 2) || ')' end),
        (case when p.old_parent is not null and not p.old_parent_group
              then 'its parent in the project is an item with a quantity and rate, not a heading' end)
      ) e(msg)
     where e.msg is not null) z;
  if v_errors is not null then
    raise exception '% problem(s) in the BOQ: %', array_length(v_errors, 1),
      array_to_string(v_errors[1:20], '; ') || case when array_length(v_errors, 1) > 20 then '; …' else '' end;
  end if;

  select coalesce(max(sort), 0) into v_sort from project_boq_items where project_id = p_project;
  -- parents first (the tree trigger reads the parent row inserted earlier in this statement)
  with recursive plan as materialized (select * from _boq_plan(p_project, p_items)),
  ids as materialized (select plan.ord, gen_random_uuid() as id from plan),
  depth(ord, d) as (
    select plan.ord, 1 from plan where plan.new_parent is null
    union all
    select c.ord, depth.d + 1 from depth join plan c on c.new_parent = depth.ord
  )
  insert into project_boq_items (id, org_id, project_id, parent_id, is_group, wbs_code, bill_ref, item_no, description, unit,
                                 quantity, unit_price, opening_billed_qty, sort)
  select i.id, p_org, p_project, coalesce(pi.id, p.old_parent), p.is_group, p.code, p.bill_ref, p.item_no, p.description, p.unit,
         case when p.is_group then 0 else p.quantity end, case when p.is_group then 0 else p.unit_price end,
         case when p.is_group then 0 else coalesce(p.opening_billed_qty, 0) end, v_sort + p.ord
    from plan p
    join ids i on i.ord = p.ord
    join depth on depth.ord = p.ord
    left join ids pi on pi.ord = p.new_parent
   order by depth.d, p.ord;
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke execute on function _boq_plan(uuid, jsonb), _boq_load(uuid, uuid, jsonb) from public, anon, authenticated;

-- a hierarchical BOQ from Excel into an existing project, all or nothing
--   p_mode 'add': appended to the BOQ (codes must be new; a parent already in
--   the project must be a heading) · 'replace': the BOQ is replaced, only while
--   no progress billing and no progress record refers to its items
create or replace function import_boq(p_project uuid, p_items jsonb, p_mode text default 'add')
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('projects.manage'); v_n int; v_removed int := 0;
begin
  perform 1 from projects where id = p_project and org_id = v_org for update;     -- one import at a time per project
  if not found then raise exception 'project not found'; end if;
  if coalesce(p_mode, '') not in ('add', 'replace') then raise exception 'mode must be add or replace'; end if;
  if jsonb_array_length(coalesce(p_items, '[]'::jsonb)) = 0 then raise exception 'the file has no BOQ items'; end if;
  if p_mode = 'replace' then
    if exists (select 1 from progress_billing_lines l join project_boq_items b on b.id = l.boq_item_id where b.project_id = p_project) then
      raise exception 'the BOQ is already used in progress billings — it cannot be replaced; add the new items instead';
    end if;
    if exists (select 1 from boq_progress where project_id = p_project) then
      raise exception 'progress is recorded on this BOQ — delete the progress records before replacing it';
    end if;
    delete from project_boq_items where project_id = p_project;
    get diagnostics v_removed = row_count;
  end if;
  v_n := _boq_load(v_org, p_project, p_items);
  perform log_audit(v_org, 'project.boq_import', 'project', p_project::text,
                    jsonb_build_object('mode', p_mode, 'items', v_n, 'removed', v_removed));
  return jsonb_build_object('inserted', v_n, 'removed', v_removed,
    'groups', (select count(*) from project_boq_items where project_id = p_project and is_group),
    'leaves', (select count(*) from project_boq_items where project_id = p_project and not is_group),
    'total',  (select coalesce(sum(amount), 0) from project_boq_items where project_id = p_project));
end $$;
revoke execute on function import_boq(uuid, jsonb, text) from public, anon;
grant execute on function import_boq(uuid, jsonb, text) to authenticated;

-- same as 0012; the BOQ goes through _boq_load (codes and headings in the template)
create or replace function import_project(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('projects.manage');
  pr jsonb := p -> 'project'; v_cust uuid := nullif(p ->> 'customer_id', '')::uuid; v_id uuid;
begin
  if coalesce(trim(pr ->> 'name_ar'), '') = '' then raise exception 'project name is required'; end if;
  if p -> 'new_customer' is not null and jsonb_typeof(p -> 'new_customer') = 'object' then
    if not has_perm('sales.manage') then raise exception 'permission denied: sales.manage (adding a new customer)'; end if;
    insert into customers (org_id, name_ar, name_en, vat_number, cr_number, building_no, street, district, city, postal_code, email, phone)
    select v_org, c.name_ar, c.name_en, c.vat_number, c.cr_number, c.building_no, c.street, c.district, c.city, c.postal_code, c.email, c.phone
      from jsonb_to_record(p -> 'new_customer') as c(name_ar text, name_en text, vat_number text, cr_number text, building_no text,
                                                    street text, district text, city text, postal_code text, email text, phone text)
    returning id into v_cust;
  elsif v_cust is not null and not exists (select 1 from customers where id = v_cust and org_id = v_org) then
    raise exception 'customer not found';
  end if;

  insert into projects (org_id, code, name_ar, name_en, customer_id, contract_no, contract_value, retention_pct,
                        advance_amount, advance_recovery_pct, start_date, end_date, status, manager_name, location, notes,
                        opening_billing_count, opening_advance_recovered)
  select v_org, nullif(x.code, ''), x.name_ar, x.name_en, v_cust, x.contract_no, coalesce(x.contract_value, 0), coalesce(x.retention_pct, 0),
         coalesce(x.advance_amount, 0), coalesce(x.advance_recovery_pct, 0), x.start_date, x.end_date, coalesce(x.status, 'active'),
         x.manager_name, x.location, x.notes, coalesce(x.opening_billing_count, 0), coalesce(x.opening_advance_recovered, 0)
    from jsonb_to_record(pr) as x(code text, name_ar text, name_en text, contract_no text, contract_value numeric, retention_pct numeric,
                                  advance_amount numeric, advance_recovery_pct numeric, start_date date, end_date date, status text,
                                  manager_name text, location text, notes text, opening_billing_count int, opening_advance_recovered numeric)
  returning id into v_id;

  perform _boq_load(v_org, v_id, coalesce(p -> 'boq', '[]'::jsonb));

  perform log_audit(v_org, 'project.import', 'project', v_id::text,
                    jsonb_build_object('boq_items', jsonb_array_length(coalesce(p -> 'boq', '[]'::jsonb)), 'new_customer', p -> 'new_customer' is not null));
  return v_id;
end $$;

-- ── 5. billing ──────────────────────────────────────────────────────────
-- same as 0012, headings left out
create or replace function prepare_progress_billing(p_project uuid, p_period_to date default current_date)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('projects.manage'); v_id uuid; v_no int; v_prev uuid;
begin
  if not exists (select 1 from projects where id = p_project and org_id = v_org) then raise exception 'project not found'; end if;
  if exists (select 1 from progress_billings where project_id = p_project and status = 'draft') then
    raise exception 'a draft progress billing already exists for this project';
  end if;
  select id into v_prev from progress_billings where project_id = p_project order by billing_no desc limit 1;
  select greatest(coalesce(max(billing_no),0), (select opening_billing_count from projects where id = p_project)) + 1
    into v_no from progress_billings where project_id = p_project;

  insert into progress_billings (org_id, project_id, billing_no, period_to)
  values (v_org, p_project, v_no, p_period_to) returning id into v_id;

  insert into progress_billing_lines (org_id, billing_id, boq_item_id, previous_qty, cumulative_qty, unit_price)
  select v_org, v_id, b.id, coalesce(pl.cumulative_qty, b.opening_billed_qty), coalesce(pl.cumulative_qty, b.opening_billed_qty), b.unit_price
    from project_boq_items b
    left join progress_billing_lines pl on pl.billing_id = v_prev and pl.boq_item_id = b.id
   where b.project_id = p_project and not b.is_group;
  return v_id;
end $$;

-- record progress for many items at once (the grid / Excel): one record per item and date
--   p_items: [{ boq_item_id? | code?, cumulative_qty? | pct?, note? }]
create or replace function record_boq_progress(p_project uuid, p_as_of date, p_items jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('projects.manage'); v_rows jsonb; v_bad text; v_n int;
begin
  if not exists (select 1 from projects where id = p_project and org_id = v_org) then raise exception 'project not found'; end if;
  if p_as_of is null then raise exception 'the progress date is required'; end if;
  if p_as_of > local_today() then raise exception 'the progress date cannot be in the future'; end if;
  if jsonb_array_length(coalesce(p_items, '[]'::jsonb)) = 0 then raise exception 'no progress to record'; end if;
  -- each entry → its item (by id, by code, or by item number on a BOQ without codes)
  select jsonb_agg(e || jsonb_build_object('_item', coalesce(
           (select b.id from project_boq_items b where b.project_id = p_project and b.id::text = e ->> 'boq_item_id'),
           (select b.id from project_boq_items b where b.project_id = p_project and b.wbs_code = btrim(e ->> 'code')),
           (select min(b.id::text)::uuid from project_boq_items b
             where b.project_id = p_project and b.wbs_code is null and b.item_no = btrim(e ->> 'code'))),
           '_ref', coalesce(e ->> 'code', e ->> 'boq_item_id', '#' || x.ord)))
    into v_rows from jsonb_array_elements(p_items) with ordinality x(e, ord);
  select string_agg(r ->> '_ref', ', ') into v_bad from jsonb_array_elements(v_rows) r where r ->> '_item' is null;
  if v_bad is not null then raise exception 'BOQ items not found in this project: %', v_bad; end if;
  select string_agg(ref, ', ') into v_bad from (
    select min(r ->> '_ref') as ref from jsonb_array_elements(v_rows) r group by r ->> '_item' having count(*) > 1) d;
  if v_bad is not null then raise exception 'an item appears more than once: %', v_bad; end if;

  insert into boq_progress (org_id, project_id, boq_item_id, as_of, cumulative_qty, pct, note)
  select v_org, p_project, (r ->> '_item')::uuid, p_as_of, nullif(r ->> 'cumulative_qty', '')::numeric,
         case when nullif(r ->> 'cumulative_qty', '') is null then nullif(r ->> 'pct', '')::numeric end,
         nullif(btrim(r ->> 'note'), '')
    from jsonb_array_elements(v_rows) r
  on conflict (boq_item_id, as_of) do update
     set cumulative_qty = excluded.cumulative_qty, pct = excluded.pct, note = coalesce(excluded.note, boq_progress.note);
  get diagnostics v_n = row_count;
  perform log_audit(v_org, 'project.progress', 'project', p_project::text, jsonb_build_object('as_of', p_as_of, 'items', v_n));
  return v_n;
end $$;
revoke execute on function record_boq_progress(uuid, date, jsonb) from public, anon;
grant execute on function record_boq_progress(uuid, date, jsonb) to authenticated;

-- the next draft billing from recorded progress: this period = latest progress up to
-- the date − previously billed, never negative, never above the BOQ quantity.
-- The draft then follows the usual path (approval when the workflow is on, invoice).
create or replace function prepare_billing_from_progress(p_project uuid, p_period_to date default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('projects.manage'); v_to date := coalesce(p_period_to, local_today()); v_id uuid; v_n int;
begin
  if not exists (select 1 from projects where id = p_project and org_id = v_org) then raise exception 'project not found'; end if;
  v_id := prepare_progress_billing(p_project, v_to);
  update progress_billing_lines l
     set cumulative_qty = greatest(l.previous_qty, least(b.quantity, pr.cumulative_qty))
    from project_boq_items b, boq_progress_latest(p_project, v_to) pr
   where l.billing_id = v_id and b.id = l.boq_item_id and pr.boq_item_id = l.boq_item_id
     and greatest(l.previous_qty, least(b.quantity, pr.cumulative_qty)) <> l.cumulative_qty;
  get diagnostics v_n = row_count;
  if v_n = 0 then
    raise exception 'recorded progress up to % is not ahead of the billed quantities — nothing to bill', v_to;
  end if;
  update progress_billings set notes = 'من الإنجاز المسجّل حتى ' || to_char(v_to, 'YYYY-MM-DD') where id = v_id;
  perform log_audit(v_org, 'progress_billing.from_progress', 'progress_billing', v_id::text,
                    jsonb_build_object('project_id', p_project, 'as_of', v_to, 'items', v_n));
  return v_id;
end $$;
revoke execute on function prepare_billing_from_progress(uuid, date) from public, anon;
grant execute on function prepare_billing_from_progress(uuid, date) to authenticated;

-- ── 6. project health (+ unbilled_progress) ─────────────────────────────
-- same as 0034; items counted without headings; recorded progress ahead of
-- billing by more than 10% of the (revised) contract → warning
create or replace function project_health(p_project uuid)
returns table (code text, severity text, message_ar text, message_en text,
               amount numeric, reference numeric, difference numeric, days int, action text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare
  v_org uuid := current_org_id(); p projects%rowtype;
  v_items int; v_boq_base numeric; v_var numeric; v_boq numeric; v_opening numeric;
  v_revised numeric; v_invoiced numeric; v_billed numeric; v_certified numeric;
  v_overdue numeric; v_overdue_days int; v_overdue_n int;
  v_revenue numeric; v_cost numeric; v_budget numeric;
  v_ret_out numeric; v_ret_avail numeric;
  v_unbilled numeric; v_base numeric;
  m constant text := ' ر.س';
begin
  if v_org is null or not (has_perm('projects.view') or has_perm('accounting.view')) then return; end if;
  select * into p from projects where id = p_project and org_id = v_org;
  if not found then return; end if;

  -- contract and BOQ (variation orders are BOQ items with a variation number:
  -- they raise the contract value and the BOQ together)
  select count(*) filter (where not is_group), coalesce(sum(amount) filter (where variation_no is null), 0),
         coalesce(sum(amount) filter (where variation_no is not null), 0),
         coalesce(sum(round(opening_billed_qty * unit_price, 2)), 0)
    into v_items, v_boq_base, v_var, v_opening
    from project_boq_items where project_id = p.id;
  v_boq := v_boq_base + v_var;
  v_revised := p.contract_value + v_var;

  -- billed: issued invoices of the project (credit notes reduce) + what was billed on paper before the system
  select coalesce(sum(case when doc_type = 'credit_note' then -subtotal else subtotal end), 0) into v_invoiced
    from invoices where project_id = p.id and org_id = v_org and status = 'issued';
  v_billed := v_opening + v_invoiced;
  -- certified (completed) work: the latest invoiced progress billing, to date
  select greatest(v_opening, coalesce(max(gross_to_date), 0)) into v_certified
    from progress_billings where project_id = p.id and status = 'invoiced';

  -- ── contract value vs BOQ ────────────────────────────────────────────
  if p.contract_value > 0 and v_items = 0 then
    return query select 'boq_missing'::text, 'info'::text,
      'لا يوجد جدول كميات لهذا المشروع — أضف بنود العقد (قيمة العقد ' || _money_txt(p.contract_value) || m || ') لتتمكن من إعداد المستخلصات',
      'This project has no bill of quantities — add the contract items (contract value ' || _money_txt(p.contract_value) || ' SAR) to prepare progress billings',
      0::numeric, p.contract_value, p.contract_value, null::int, 'add_boq'::text;
  elsif p.contract_value > 0 and v_boq_base > p.contract_value + 1 then
    return query select 'boq_over_contract'::text, 'warning'::text,
      'إجمالي جدول الكميات (' || _money_txt(v_boq_base) || m || ') يتجاوز قيمة العقد (' || _money_txt(p.contract_value) || m || ') بمبلغ '
        || _money_txt(v_boq_base - p.contract_value) || m || ' — راجع البنود، أو سجّل الأعمال الإضافية كأمر تغيير',
      'The BOQ total (' || _money_txt(v_boq_base) || ' SAR) exceeds the contract value (' || _money_txt(p.contract_value) || ' SAR) by '
        || _money_txt(v_boq_base - p.contract_value) || ' SAR — review the items, or record the extra work as a variation order',
      v_boq_base, p.contract_value, v_boq_base - p.contract_value, null::int, 'review_boq'::text;
  elsif p.contract_value > 0 and v_boq_base > 0 and v_boq_base < p.contract_value - 1 then
    return query select 'boq_under_contract'::text, 'info'::text,
      'إجمالي جدول الكميات (' || _money_txt(v_boq_base) || m || ') أقل من قيمة العقد (' || _money_txt(p.contract_value) || m || ') بمبلغ '
        || _money_txt(p.contract_value - v_boq_base) || m || ' — قد تكون بعض البنود ناقصة',
      'The BOQ total (' || _money_txt(v_boq_base) || ' SAR) is below the contract value (' || _money_txt(p.contract_value) || ' SAR) by '
        || _money_txt(p.contract_value - v_boq_base) || ' SAR — some items may be missing',
      v_boq_base, p.contract_value, v_boq_base - p.contract_value, null::int, 'review_boq'::text;
  end if;

  -- ── billing vs work done, BOQ and contract ───────────────────────────
  if v_boq > 0 and v_billed > v_boq + 1 then
    return query select 'billed_over_boq'::text, 'danger'::text,
      'المفوتر (' || _money_txt(v_billed) || m || ') يتجاوز قيمة جدول الكميات (' || _money_txt(v_boq) || m || ') بمبلغ ' || _money_txt(v_billed - v_boq) || m,
      'Billed (' || _money_txt(v_billed) || ' SAR) exceeds the BOQ value (' || _money_txt(v_boq) || ' SAR) by ' || _money_txt(v_billed - v_boq) || ' SAR',
      v_billed, v_boq, v_billed - v_boq, null::int, 'review_billings'::text;
  elsif v_boq > 0 and v_billed > v_certified + 1 then
    return query select 'billed_over_completed'::text, 'warning'::text,
      'المفوتر (' || _money_txt(v_billed) || m || ') أكبر من الأعمال المنجزة في المستخلصات (' || _money_txt(v_certified) || m || ') بمبلغ '
        || _money_txt(v_billed - v_certified) || m || ' — فواتير على المشروع خارج المستخلصات',
      'Billed (' || _money_txt(v_billed) || ' SAR) is above the work certified in progress billings (' || _money_txt(v_certified) || ' SAR) by '
        || _money_txt(v_billed - v_certified) || ' SAR — invoices on the project outside the billings',
      v_billed, v_certified, v_billed - v_certified, null::int, 'review_billings'::text;
  end if;
  if p.contract_value > 0 and v_billed > v_revised + 1 then
    return query select 'billed_over_contract'::text, 'danger'::text,
      'المفوتر (' || _money_txt(v_billed) || m || ') تجاوز قيمة العقد' || case when v_var > 0 then ' بعد أوامر التغيير' else '' end
        || ' (' || _money_txt(v_revised) || m || ') بمبلغ ' || _money_txt(v_billed - v_revised) || m,
      'Billed (' || _money_txt(v_billed) || ' SAR) is beyond the contract value' || case when v_var > 0 then ' with variations' else '' end
        || ' (' || _money_txt(v_revised) || ' SAR) by ' || _money_txt(v_billed - v_revised) || ' SAR',
      v_billed, v_revised, v_billed - v_revised, null::int, 'review_billings'::text;
  end if;

  -- ── recorded progress not yet billed ─────────────────────────────────
  select coalesce(sum(round(greatest(least(pr.cumulative_qty, b.quantity) - coalesce(bq.billed_qty, 0), 0) * b.unit_price, 2)), 0)
    into v_unbilled
    from boq_progress_latest(p.id) pr
    join project_boq_items b on b.id = pr.boq_item_id
    left join boq_billed_qty(p.id) bq on bq.boq_item_id = b.id;
  v_base := case when v_revised > 0 then v_revised else v_boq end;
  if v_base > 0 and v_unbilled > v_base * 0.10 then
    return query select 'unbilled_progress'::text, 'warning'::text,
      'أعمال منجزة غير مفوترة: ' || _money_txt(v_unbilled) || m || ' (' || round(v_unbilled / v_base * 100) || '% من العقد) — أعدّ مستخلصاً من الإنجاز',
      'Recorded progress not yet billed: ' || _money_txt(v_unbilled) || ' SAR (' || round(v_unbilled / v_base * 100) || '% of the contract) — prepare a billing from progress',
      v_unbilled, v_base, v_unbilled, null::int, 'bill_progress'::text;
  end if;

  -- ── invoices overdue more than 30 days (same basis as ar_aging) ──────
  select count(*), coalesce(sum(net_payable - amount_paid), 0), max(local_today() - coalesce(due_date, issue_date))
    into v_overdue_n, v_overdue, v_overdue_days
    from invoices
   where project_id = p.id and org_id = v_org and status = 'issued' and doc_type <> 'credit_note'
     and net_payable - amount_paid > 0 and local_today() - coalesce(due_date, issue_date) > 30;
  if v_overdue_n > 0 then
    return query select 'invoices_overdue'::text, case when v_overdue_days > 90 then 'danger' else 'warning' end,
      'مستحقات متأخرة: ' || _money_txt(v_overdue) || m || ' في ' || v_overdue_n || ' فاتورة — أقدمها متأخرة ' || v_overdue_days || ' يوماً عن تاريخ الاستحقاق',
      'Overdue: ' || _money_txt(v_overdue) || ' SAR on ' || v_overdue_n || ' invoice(s) — the oldest is ' || v_overdue_days || ' days past due',
      v_overdue, null::numeric, null::numeric, v_overdue_days, 'collect'::text;
  end if;

  -- ── cost: ledger vs budget, and billings with no cost ────────────────
  select coalesce(sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end), 0),
         coalesce(sum(case when a.type = 'expense' then l.debit - l.credit else 0 end), 0)
    into v_revenue, v_cost
    from journal_lines l join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id
   where e.org_id = v_org and e.status in ('posted','reversed') and l.project_id = p.id;
  select coalesce(sum(amount), 0) into v_budget from project_budget_lines where project_id = p.id and org_id = v_org;

  if v_budget > 0 and v_cost > v_budget then
    return query select 'budget_exceeded'::text, 'danger'::text,
      'التكاليف الفعلية (' || _money_txt(v_cost) || m || ') تجاوزت الميزانية (' || _money_txt(v_budget) || m || ') بمبلغ ' || _money_txt(v_cost - v_budget) || m,
      'Actual cost (' || _money_txt(v_cost) || ' SAR) is over the budget (' || _money_txt(v_budget) || ' SAR) by ' || _money_txt(v_cost - v_budget) || ' SAR',
      v_cost, v_budget, v_cost - v_budget, null::int, 'review_budget'::text;
  elsif v_budget > 0 and v_cost >= v_budget * 0.9 then
    return query select 'budget_near_limit'::text, 'warning'::text,
      'التكاليف الفعلية (' || _money_txt(v_cost) || m || ') بلغت ' || floor(v_cost / v_budget * 100) || '% من الميزانية (' || _money_txt(v_budget) || m || ')',
      'Actual cost (' || _money_txt(v_cost) || ' SAR) has reached ' || floor(v_cost / v_budget * 100) || '% of the budget (' || _money_txt(v_budget) || ' SAR)',
      v_cost, v_budget, v_cost - v_budget, null::int, 'review_budget'::text;
  end if;

  if v_revenue > 0 and v_cost <= 0 then
    return query select 'no_cost_recorded'::text, 'warning'::text,
      'على المشروع إيرادات (' || _money_txt(v_revenue) || m || ') بلا أي تكلفة مسجّلة، فيظهر الهامش 100% — حمّل تكاليف المشروع (فواتير الموردين، الرواتب، القيود)',
      'The project has revenue (' || _money_txt(v_revenue) || ' SAR) but no recorded cost, so the margin shows 100% — charge the project''s costs (vendor bills, payroll, journals)',
      v_revenue, 0::numeric, v_revenue, null::int, 'record_cost'::text;
  end if;

  -- ── retention held by the customer ───────────────────────────────────
  select outstanding, available into v_ret_out, v_ret_avail from project_retention(p.id);
  if coalesce(v_ret_out, 0) > 0 then
    return query select 'retention_held'::text,
      case when p.status in ('completed','closed') then 'warning' else 'info' end,
      'محتجزات ضمان لدى العميل: ' || _money_txt(v_ret_out) || m
        || case when p.status in ('completed','closed') and v_ret_avail > 0 then ' — المشروع منتهٍ، قدّم مطالبة الإفراج عن المحتجزات' else '' end,
      'Retention held by the customer: ' || _money_txt(v_ret_out) || ' SAR'
        || case when p.status in ('completed','closed') and v_ret_avail > 0 then ' — the project is finished, claim the retention release' else '' end,
      v_ret_out, v_ret_avail, null::numeric, null::int, 'retention'::text;
  end if;
end $$;
