-- Global search: number matches first, Arabic normalisation, Arabic-Indic
-- digits, permission filtering per kind, tenant isolation, limit
\set QUIET on
set client_min_messages = warning;

-- ── ar_norm ─────────────────────────────────────────────────────────────
select t.ok(ar_norm('أَحْمَد') = 'احمد' and ar_norm('إيمان') = 'ايمان' and ar_norm('آمنة') = 'امنه', 'hamza forms, tashkeel and ta marbuta');
select t.ok(ar_norm('مصطفى') = 'مصطفي' and ar_norm('محـــمد') = 'محمد', 'alef maqsura and tatweel');
select t.ok(ar_norm('٠١٢٣٤٥٦٧٨٩ ۰۱۲۳۴۵۶۷۸۹') = '0123456789 0123456789' and ar_norm('INV-00002') = 'inv-00002', 'digits and case');
select t.ok((select provolatile = 'i' from pg_proc where proname = 'ar_norm'), 'ar_norm is immutable');
select t.ok((select count(*) from pg_indexes where indexname like '%\_search\_trgm') = 9, 'trigram indexes on the search expressions');
select t.ok(not has_function_privilege('anon', 'global_search(text, int)', 'execute'), 'anon cannot search');

-- ── data (fictional) in company A ────────────────────────────────────────
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000004b1', 'search-sales@a.test', '{}');
insert into customers (org_id, name_ar, name_en, vat_number, phone)
select id, 'مؤسسة أحمد البحث التجارية', 'Ahmad Search Trading', '399999999900003', '0551234567' from t.v where k = 'orgA';
insert into customers (org_id, name_ar, name_en)
select id, 'شركة الواحة للبحث', 'Oasis Search Co' from t.v where k = 'orgA';
insert into employees (org_id, first_name_ar, last_name_ar, first_name_en, last_name_en, national_id, hire_date)
select id, 'أحمد', 'البحثي', 'Ahmad', 'Searcher', '2999999991', '2024-01-01' from t.v where k = 'orgA';
-- the same names in company B
insert into customers (org_id, name_ar) select id, 'مؤسسة أحمد البحث التجارية' from t.v where k = 'orgB';

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── owner of A ──────────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-00000000000a', (select id from t.v where k = 'orgA'));
select add_member('search-sales@a.test', 'sales', 'مندوب البحث');

-- exact document number first, in any case / digits
select t.ok((select kind = 'invoice' and title = 'INV-00002' and rank >= 100 from global_search('INV-00002') limit 1), 'exact invoice number ranks first');
select t.ok((select kind = 'invoice' and title = 'INV-00002' from global_search('inv-٠٠٠٠٢') limit 1), 'number typed with Arabic-Indic digits');
select t.ok(exists (select 1 from global_search('INV-00002') where kind = 'journal'), 'journals mentioning the number come too');
select t.ok((select rank from global_search('INV-00002') where kind = 'invoice') > all (select rank from global_search('INV-00002') where kind <> 'invoice'),
            'exact number outranks mentions');
select t.ok(exists (select 1 from global_search('٢', 50) where kind = 'invoice' and title = 'INV-00002' and rank >= 90), 'bare number "٢" finds INV-00002');
select t.ok((select bool_and(rank < 100) from global_search('٢', 50)), 'bare number is not an exact match');
select t.ok((select kind from global_search('PRJ-00001') limit 1) = 'project', 'project code');
select t.ok(exists (select 1 from global_search('QUO-00001') where kind = 'quotation' and rank >= 100), 'quotation number');
select t.ok((select kind = 'bill' from global_search('S-778') limit 1), 'vendor''s own invoice number on a bill');
select t.ok((select kind from global_search('PAY-00001') limit 1) = 'payroll_run', 'payroll run number');
select t.ok((select kind = 'journal' and link like '/accounting/journals/%' from global_search('JV-00001') limit 1), 'journal number + link');

-- Arabic normalisation of names
select t.ok(exists (select 1 from global_search('احمد البحث') where kind = 'customer' and title = 'مؤسسة أحمد البحث التجارية'), 'احمد finds أحمد');
select t.ok(exists (select 1 from global_search('أَحْمَد') where kind = 'customer'), 'tashkeel ignored');
select t.ok(exists (select 1 from global_search('الواحه') where kind = 'customer' and title = 'شركة الواحة للبحث'), 'ه finds ة');
select t.ok(exists (select 1 from global_search('oasis SEARCH') where kind = 'customer'), 'English, case-insensitive, words in any position');
select t.ok(exists (select 1 from global_search('search oasis') where kind = 'customer'), 'words in any order');
select t.ok((select kind = 'customer' and rank >= 100 from global_search('٣٩٩٩٩٩٩٩٩٩٠٠٠٠٣') limit 1), 'VAT number in Arabic-Indic digits, exact');
select t.ok((select kind = 'customer' and rank >= 100 from global_search('٠٥٥١٢٣٤٥٦٧') limit 1), 'phone in Arabic-Indic digits, exact');
select t.ok((select link like '/sales/customers?open=%' from global_search('الواحه') limit 1), 'customer link opens the record');
-- employees for the owner (hr.view)
select t.ok(exists (select 1 from global_search('احمد') where kind = 'employee' and link like '/hr/employees?open=%'), 'owner finds the employee');
select t.ok((select kind = 'employee' and rank >= 100 from global_search('2999999991') limit 1), 'iqama number, exact');
select t.ok((select count(*) from global_search('') ) = 0 and (select count(*) from global_search('   ')) = 0 and (select count(*) from global_search(null)) = 0, 'empty query');
select t.ok((select count(*) from global_search('100%_\')) = 0, 'LIKE wildcards are literal');

-- limit
select t.ok((select count(*) from global_search('-000', 3)) = 3, 'limit respected');
select t.ok((select count(*) from global_search('-000', 1000)) = 50, 'limit capped at 50');
select t.ok((select count(*) from global_search('-000')) = 20, 'default limit 20');

-- a disabled module is not searched
reset role;
update org_modules set enabled = false where org_id = (select id from t.v where k = 'orgA') and module_key = 'sales';
set role authenticated;
select t.ok(not exists (select 1 from global_search('INV-00002') where kind = 'invoice'), 'sales module off → no invoices');
reset role;
update org_modules set enabled = true where org_id = (select id from t.v where k = 'orgA') and module_key = 'sales';
set role authenticated;

-- ── sales-only user: invoices and customers, no employees / payroll / journals ─
select t.act('00000000-0000-0000-0000-0000000004b1', (select id from t.v where k = 'orgA'));
select t.ok((select kind from global_search('INV-00002') limit 1) = 'invoice', 'sales finds the invoice');
select t.ok(not exists (select 1 from global_search('INV-00002') where kind = 'journal'), 'sales gets no journals');
select t.ok(not exists (select 1 from global_search('احمد') where kind = 'employee'), 'sales finds no employees');
select t.ok((select count(*) from global_search('2999999991')) = 0, 'sales cannot search iqama numbers');
select t.ok((select count(*) from global_search('PAY-00001')) = 0, 'sales finds no payroll runs');
select t.ok(not exists (select 1 from global_search('S-778')), 'sales finds no vendor bills');
-- everything returned is readable under RLS
select t.ok((select bool_and(case r.kind
                when 'customer'  then exists (select 1 from customers  c where c.id = r.id)
                when 'invoice'   then exists (select 1 from invoices   i where i.id = r.id)
                when 'quotation' then exists (select 1 from quotations q where q.id = r.id)
                else false end)
               from global_search('-000', 50) r), 'every result of the sales user is readable by them');

-- ── HR user: employees, no invoices or customers ────────────────────────
select t.act('00000000-0000-0000-0000-0000000000d1', (select id from t.v where k = 'orgA'));
select t.ok(exists (select 1 from global_search('احمد') where kind = 'employee'), 'HR finds the employee');
select t.ok(not exists (select 1 from global_search('احمد') where kind = 'customer'), 'HR finds no customers');
select t.ok((select count(*) from global_search('INV-00002')) = 0, 'HR finds no invoices');
select t.ok(exists (select 1 from global_search('PAY-00001') where kind = 'payroll_run'), 'HR (payroll.view) finds payroll runs');

-- ── finance manager: reads employees for payroll (RLS) but cannot open the employees page ─
select t.act('00000000-0000-0000-0000-0000000000d4', (select id from t.v where k = 'orgA'));
select t.ok((select count(*) from employees) > 0, 'finance manager reads employee rows (payroll)');
select t.ok(not exists (select 1 from global_search('احمد') where kind = 'employee'), 'but finds no employees: no hr.view');
select t.ok(exists (select 1 from global_search('S-778') where kind = 'bill'), 'finance manager finds the bill');

-- ── tenant isolation ────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgB'));
select t.ok((select count(*) from global_search('احمد البحث')) = 1, 'company B sees only its own customer');
select t.ok((select count(*) from global_search('INV-00002')) = 0, 'company B finds none of A''s invoices');
-- a non-member naming company A in the header gets nothing
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgA'));
select t.ok((select count(*) from global_search('احمد')) = 0 and (select count(*) from global_search('INV-00002')) = 0, 'non-member gets nothing');
select t.act(null, (select id from t.v where k = 'orgA'));
select t.ok((select count(*) from global_search('INV-00002')) = 0, 'no user → nothing');
reset role;
\echo '  ✓ global search: numbers first, Arabic normalisation, Arabic-Indic digits, per-kind permissions, tenants, limit'

-- Postgres 17 builds and maintains indexes with search_path = pg_catalog, pg_temp: every function an
-- index expression reaches must work there (0036 failed on production PG17 when ar_norm was unqualified)
set search_path = pg_catalog, pg_temp;
select public.gs_hay('INV-00002', 'أحمد', null, null) is not null as hay_ok \gset
select public.gs_tail('INV-00002') = '2' as tail_ok \gset
reset search_path;
select t.ok(:'hay_ok'::boolean and :'tail_ok'::boolean, 'search helpers work with the index-build search_path (PG17)');
