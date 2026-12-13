-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0036 — Global search (top bar / Ctrl K)
-- ════════════════════════════════════════════════════════════════════════
--  • public.ar_norm(text): immutable normaliser shared by indexes and queries —
--    lower case, Arabic-Indic / Persian digits → 0-9, tashkeel and tatweel
--    removed, أ/إ/آ/ٱ → ا, ة → ه, ى/ی → ي
--  • gs_hay(...): the normalised "haystack" of a record (number, names, VAT,
--    phone…), padded with spaces so " word" / " word " patterns mark word
--    boundaries. Each searched table has a trigram GIN index on exactly that
--    expression, so `like '%…%'` stays an index scan at 10k+ rows per company
--  • global_search(q, limit) → kind, id, title, subtitle, link, rank
--
-- Security model: SECURITY DEFINER with explicit checks, not SECURITY INVOKER.
--   Under RLS a condition the planner cannot prove leakproof (LIKE through a
--   trigram index is not) may not run before the row policies, so an invoker
--   function would read every row of the company and call has_perm() per row.
--   Instead the function resolves the company once (current_org_id(): NULL
--   unless the caller is an active member → no rows), filters every query by
--   that org_id, and gates each kind by the permission of the page its link
--   opens (= the table's RLS read permission) and the company's enabled module,
--   exactly as the sidebar and the router do. Employees need hr.view: the extra
--   RLS read that payroll viewers have on employees does not open the employees
--   page, so ID / iqama numbers are searched for HR users only.
-- ════════════════════════════════════════════════════════════════════════

create extension if not exists pg_trgm with schema extensions;

create or replace function ar_norm(p text)
returns text language sql immutable strict parallel safe as $$
  select lower(translate(
           -- tashkeel U+064B–U+065F, superscript alef U+0670, tatweel U+0640
           regexp_replace(p, '[' || chr(1611) || '-' || chr(1631) || chr(1648) || chr(1600) || ']', '', 'g'),
           'أإآٱةىی٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹',
           'ااااهيي01234567890123456789'))
$$;

-- one search text per record, " a b c … "; NULL parts are skipped
create or replace function gs_hay(a text, b text default null, c text default null,
                                  d text default null, e text default null, f text default null,
                                  g text default null)
returns text language sql immutable parallel safe as $$
  select public.ar_norm(' ' || coalesce(a, '') || ' ' || coalesce(b, '') || ' ' || coalesce(c, '') || ' ' || coalesce(d, '')
                 || ' ' || coalesce(e, '') || ' ' || coalesce(f, '') || ' ' || coalesce(g, '') || ' ')
$$;

-- digits at the end of a document number without leading zeros: INV-00002 → "2"
create or replace function gs_tail(p text)
returns text language sql immutable parallel safe as $$
  select nullif(ltrim(substring(public.ar_norm(p) from '([0-9]+)$'), '0'), '')
$$;

-- rank of a match (q already normalised): exact number / code / VAT / phone /
-- ID 100, the document number typed without prefix and zeros ("2" for
-- INV-00002) 90, number prefix 80, title starts with q 60, a word of the title
-- starts with q 50, anything else 40 — plus up to 9 for trigram similarity, so
-- the tiers never overlap
create or replace function gs_rank(q text, ids text[], tail text, title text)
returns numeric language sql immutable parallel safe as $$
  select case
           when q = any (select public.ar_norm(x) from unnest(ids) x where x is not null) then 100
           when q ~ '^[0-9]+$' and tail is not null and tail = nullif(ltrim(q, '0'), '') then 90
           when exists (select 1 from unnest(ids) x where x is not null and public.ar_norm(x) like q || '%') then 80
           when public.ar_norm(title) like q || '%' then 60
           when public.ar_norm(title) like '% ' || q || '%' then 50
           else 40 end
         + round(9 * extensions.similarity(public.ar_norm(coalesce(title, '')), q)::numeric, 3)
$$;

-- ── indexes on the exact expressions global_search() filters by ─────────
create index customers_search_trgm on customers using gin
  (gs_hay(code, name_ar, name_en, vat_number, phone, cr_number) extensions.gin_trgm_ops);
create index vendors_search_trgm on vendors using gin
  (gs_hay(code, name_ar, name_en, vat_number, phone, cr_number) extensions.gin_trgm_ops);
create index projects_search_trgm on projects using gin
  (gs_hay(code, name_ar, name_en, contract_no) extensions.gin_trgm_ops);
create index invoices_search_trgm on invoices using gin
  (gs_hay(number) extensions.gin_trgm_ops);
create index quotations_search_trgm on quotations using gin
  (gs_hay(number, title, prospect_name, prospect_vat, prospect_phone) extensions.gin_trgm_ops);
create index bills_search_trgm on bills using gin
  (gs_hay(number, vendor_ref) extensions.gin_trgm_ops);
create index journal_entries_search_trgm on journal_entries using gin
  (gs_hay(number, memo) extensions.gin_trgm_ops);
create index payroll_runs_search_trgm on payroll_runs using gin
  (gs_hay(number, period) extensions.gin_trgm_ops);
create index employees_search_trgm on employees using gin
  (gs_hay(code, first_name_ar, last_name_ar, first_name_en, last_name_en, national_id, phone) extensions.gin_trgm_ops);

-- ── global_search ──────────────────────────────────────────────────────
-- Each kind is one branch: candidates come from the trigram index (every word
-- of the query must appear, each word is its own index condition; at most 300
-- per kind) plus up to 300 whole-word matches (so an exact number is not cut
-- off by a crowd of partial matches), then they are ranked and the best
-- p_limit (1–50) of all kinds are returned. Branches the user may not open
-- are not even queried. Built as dynamic SQL so each call is planned with the
-- actual patterns (a generic plan cannot use the trigram index).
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
       $s$gs_rank($1, array[x.code, x.vat_number, x.phone, x.cr_number], gs_tail(x.code), x.name_ar || ' ' || coalesce(x.name_en, ''))$s$),
      ('vendor', 'finance', 'finance.view', 'vendors y',
       'gs_hay(y.code, y.name_ar, y.name_en, y.vat_number, y.phone, y.cr_number)',
       'vendors x',
       'x.name_ar', $s$concat_ws(' · ', x.code, x.name_en, x.vat_number, x.phone)$s$,
       $s$'/finance/vendors?open=' || x.id$s$,
       $s$gs_rank($1, array[x.code, x.vat_number, x.phone, x.cr_number], gs_tail(x.code), x.name_ar || ' ' || coalesce(x.name_en, ''))$s$),
      ('project', 'projects', 'projects.view', 'projects y',
       'gs_hay(y.code, y.name_ar, y.name_en, y.contract_no)',
       'projects x',
       'x.name_ar', $s$concat_ws(' · ', x.code, x.name_en, x.contract_no)$s$,
       $s$'/projects/' || x.id$s$,
       $s$gs_rank($1, array[x.code, x.contract_no], gs_tail(x.code), x.name_ar || ' ' || coalesce(x.name_en, ''))$s$),
      ('progress_billing', 'projects', 'projects.view', 'progress_billings y join projects yp on yp.id = y.project_id',
       $s$gs_hay('مستخلص ' || y.billing_no, yp.code, yp.name_ar, yp.name_en)$s$,
       'progress_billings x join projects p on p.id = x.project_id',
       $s$'مستخلص ' || x.billing_no || ' — ' || p.name_ar$s$, $s$concat_ws(' · ', p.code, x.period_to::text)$s$,
       $s$'/projects/' || p.id || '/billing/' || x.id$s$,
       $s$gs_rank($1, array['مستخلص ' || x.billing_no], x.billing_no::text, 'مستخلص ' || x.billing_no || ' ' || p.name_ar)$s$),
      ('invoice', 'sales', 'sales.view', 'invoices y',
       'gs_hay(y.number)',
       'invoices x left join customers cu on cu.id = x.customer_id',
       'x.number',
       $s$concat_ws(' · ', case x.doc_type when 'credit_note' then 'إشعار دائن' when 'debit_note' then 'إشعار مدين' else 'فاتورة' end,
                   cu.name_ar, x.issue_date::text, to_char(x.total, 'FM999,999,999,990.00'))$s$,
       $s$'/sales/invoices/' || x.id$s$,
       $s$gs_rank($1, array[x.number], gs_tail(x.number), x.number)$s$),
      ('quotation', 'sales', 'sales.view', 'quotations y',
       'gs_hay(y.number, y.title, y.prospect_name, y.prospect_vat, y.prospect_phone)',
       'quotations x left join customers cu on cu.id = x.customer_id',
       $s$coalesce(x.number || ' — ', '') || x.title$s$,
       $s$concat_ws(' · ', coalesce(cu.name_ar, x.prospect_name), x.issue_date::text, to_char(x.total, 'FM999,999,999,990.00'))$s$,
       $s$'/sales/quotations/' || x.id$s$,
       $s$gs_rank($1, array[x.number, x.prospect_vat, x.prospect_phone], gs_tail(x.number), x.title)$s$),
      ('bill', 'finance', 'finance.view', 'bills y',
       'gs_hay(y.number, y.vendor_ref)',
       'bills x join vendors ve on ve.id = x.vendor_id',
       $s$coalesce(x.number, 'مسودة') || coalesce(' (' || x.vendor_ref || ')', '')$s$,
       $s$concat_ws(' · ', ve.name_ar, x.bill_date::text, to_char(x.total, 'FM999,999,999,990.00'))$s$,
       $s$'/finance/bills/' || x.id$s$,
       $s$gs_rank($1, array[x.number, x.vendor_ref], gs_tail(x.number), coalesce(x.number, x.vendor_ref))$s$),
      ('journal', 'accounting', 'accounting.view', 'journal_entries y',
       'gs_hay(y.number, y.memo)',
       'journal_entries x',
       $s$coalesce(x.number, 'مسودة') || coalesce(' — ' || x.memo, '')$s$,
       $s$concat_ws(' · ', x.entry_date::text, to_char(x.total, 'FM999,999,999,990.00'))$s$,
       $s$'/accounting/journals/' || x.id$s$,
       $s$gs_rank($1, array[x.number], gs_tail(x.number), coalesce(x.memo, x.number))$s$),
      ('payroll_run', 'payroll', 'payroll.view', 'payroll_runs y',
       'gs_hay(y.number, y.period)',
       'payroll_runs x',
       $s$coalesce(x.number, 'مسودة') || ' — ' || x.period$s$,
       $s$concat_ws(' · ', x.employees_count || ' موظف', to_char(x.total_net, 'FM999,999,999,990.00'))$s$,
       $s$'/payroll/' || x.id$s$,
       $s$gs_rank($1, array[x.number, x.period], gs_tail(x.number), x.period)$s$),
      ('employee', 'hr', 'hr.view', 'employees y',
       'gs_hay(y.code, y.first_name_ar, y.last_name_ar, y.first_name_en, y.last_name_en, y.national_id, y.phone)',
       'employees x',
       $s$x.first_name_ar || ' ' || x.last_name_ar$s$,
       $s$concat_ws(' · ', x.code, nullif(concat_ws(' ', x.first_name_en, x.last_name_en), ''), x.job_title)$s$,
       $s$'/hr/employees?open=' || x.id$s$,
       $s$gs_rank($1, array[x.code, x.national_id, x.phone], gs_tail(x.code),
                  x.first_name_ar || ' ' || x.last_name_ar || ' ' || coalesce(x.first_name_en, '') || ' ' || coalesce(x.last_name_en, ''))$s$)
    ) as c(kind, module, perm, src, hay, rel, title, subtitle, link, rank)
  loop
    continue when not (k.module = any (v_mods) and has_perm(k.perm));
    v_sql := v_sql || case when v_sql = '' then '' else ' union all ' end || format(
      $f$(select %L::text, x.id, %s, %s, %s, %s
            from %s
           where x.id in ((select y.id from %s where y.org_id = $4 and (%s or %s like $2) limit 300)
                          union
                          (select y.id from %s where y.org_id = $4 and %s like $3 limit 300))
           order by 6 desc, 3 limit $5)$f$,
      k.kind, k.title, k.subtitle, k.link, k.rank, k.rel,
      k.src, coalesce((select string_agg(format('%s like %L', k.hay, w), ' and ') from unnest(v_all) w), 'false'), k.hay,
      k.src, k.hay);
  end loop;
  if v_sql = '' then return; end if;

  return query execute 'select * from (' || v_sql || ') r(kind, id, title, subtitle, link, rank) order by 6 desc, 3 limit $5'
    using v_q, v_p2, v_word, v_org, v_lim;
end $$;

revoke execute on function global_search(text, int) from public, anon;
grant execute on function global_search(text, int) to authenticated, service_role;
