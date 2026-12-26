// Config-driven list + form screen for master data (customers, vendors,
// employees, items, accounts…). Screens with workflows (invoices, payroll…)
// have their own components.
import { useEffect, useMemo, useRef, useState } from "react";
import { supabase, run } from "./supabase.js";
import { useApp, useData, useAction, PageHead, Panel, Table, Modal, Field, Issues, useIssues, confirmDialog } from "./ui.jsx";
import { useListFilter } from "./filters.jsx";
import { duplicateOf } from "./errors.js";
import { fmtDate } from "./lib/format.js";

/**
 * field: { key, label, type: text|number|money|date|select|checkbox|textarea|email|tel,
 *          required, options: [{id,label}] | (lookups) => [...], section, wide, hint,
 *          placeholder, transform(v), validate(v, record) → message | null,
 *          list: [{id,label}] (suggestions for a text field: the value typed is the id) }
 */

const isEmpty = (v) => v === null || v === undefined || (typeof v === "string" && v.trim() === "");

/** Validate a record against field definitions → [{ key, msg }] (Arabic/English via t). */
export function validateRecord(fields, value, t) {
  const out = [];
  for (const f of fields) {
    if (!f.key) continue;
    const v = value[f.key];
    if (f.required && isEmpty(v)) { out.push({ key: f.key, msg: t(`حقل «${f.label}» مطلوب`, `"${f.label}" is required`) }); continue; }
    if (!isEmpty(v) && f.validate) { const m = f.validate(v, value); if (m) out.push({ key: f.key, msg: m }); }
    if (!isEmpty(v) && f.type === "email" && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(String(v))) out.push({ key: f.key, msg: t(`«${f.label}» غير صحيح`, `"${f.label}" is not a valid e-mail`) });
  }
  return out;
}

export function RecordForm({ fields, value, onChange, lookups, invalid }) {
  return (
    <div className="form">
      {fields.map((f) => {
        if (f.section) return <div key={`s-${f.section}`} className="section-title">{f.section}</div>;
        if (f.formHidden) return null;   // import-only column
        const v = value[f.key];
        const set = (x) => onChange({ ...value, [f.key]: f.transform ? f.transform(x) : x });
        let input;
        switch (f.type) {
          case "select": {
            const opts = typeof f.options === "function" ? f.options(lookups || {}, value) : f.options || [];
            input = (
              <select value={v ?? ""} onChange={(e) => set(e.target.value === "" ? null : e.target.value)}>
                <option value="">{f.placeholder || "—"}</option>
                {opts.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}
              </select>
            );
            break;
          }
          case "checkbox":
            input = <input type="checkbox" checked={!!v} onChange={(e) => set(e.target.checked)} />;
            break;
          case "textarea":
            input = <textarea rows={3} value={v ?? ""} onChange={(e) => set(e.target.value)} />;
            break;
          case "number":
          case "money":
            input = <input className="num" type="number" step={f.type === "money" ? "0.01" : "any"} value={v ?? ""}
                           onChange={(e) => set(e.target.value === "" ? null : Number(e.target.value))} />;
            break;
          default:
            input = <><input type={f.type || "text"} value={v ?? ""} placeholder={f.placeholder}
                           onChange={(e) => set(e.target.value === "" ? null : e.target.value)}
                           dir={f.ltr ? "ltr" : undefined} list={f.list ? `dl-${f.key}` : undefined} />
              {f.list && <datalist id={`dl-${f.key}`}>{f.list.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}</datalist>}</>;
        }
        return <Field key={f.key} label={f.label} required={f.required} hint={f.hint} wide={f.wide} invalid={invalid?.(f.key)}>{input}</Field>;
      })}
    </div>
  );
}

/**
 * Resource screen.
 * cfg: { table, title, sub, select, order, managePerm, columns, fields, defaults,
 *        search: [keys], loadLookups: async () => ({}), onRow(row) (custom navigation),
 *        canDelete, filter(query), importable, importer (custom import dialog),
 *        toForm(row) (row → form value), saveRecords([records]) (custom persistence for form + import),
 *        banner(rows, lookups) (summary / alerts shown under the page head),
 *        filters: [{ key, label, test(row), kind }] (status chips, kept in ?status=), filterParam,
 *        empty: { title, hint, actionLabel } (guided empty state; «+ جديد» / «استيراد من Excel» are added as actions) }
 */
export function Resource({ cfg }) {
  const { t, can } = useApp();
  const [edit, setEdit] = useState(null);     // record being edited (or {} for new)
  const [importing, setImporting] = useState(false);
  const [q, setQ] = useState("");
  const [act, busy] = useAction();
  const v = useIssues();

  const list = useData(async () => {
    let query = supabase.from(cfg.table).select(cfg.select || "*");
    if (cfg.filter) query = cfg.filter(query);
    const [col, dir] = (cfg.order || "created_at.desc").split(".");
    return run(query.order(col, { ascending: dir !== "desc" }).limit(cfg.limit || 1000));
  }, [cfg.table]);
  const lookups = useData(async () => (cfg.loadLookups ? cfg.loadLookups() : {}), [cfg.table]);

  // "#/sales/customers?open=<id>" (global search, links) opens that record once the list is loaded
  const openId = useRef(new URLSearchParams(window.location.hash.split("?")[1] || "").get("open"));
  useEffect(() => {
    const id = openId.current;
    if (!id || !list.data) return;
    openId.current = null;
    window.history.replaceState(null, "", window.location.hash.split("?")[0]);   // no reopen on reload
    const show = (r) => { if (r) { v.clear(); setEdit(cfg.toForm ? cfg.toForm(r) : { ...r }); } };
    const r = list.data.find((x) => x.id === id);
    if (r) show(r);
    else run(supabase.from(cfg.table).select(cfg.select || "*").eq("id", id).maybeSingle()).then(show).catch(() => {});
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [list.data]);

  const rows = useMemo(() => {
    const s = q.trim().toLowerCase();
    if (!s || !list.data) return list.data;
    const keys = cfg.search || ["name_ar", "name_en", "code"];
    return list.data.filter((r) => keys.some((k) => String(r[k] ?? "").toLowerCase().includes(s)));
  }, [q, list.data, cfg.search]);

  const canManage = !cfg.managePerm || can(cfg.managePerm);
  const chips = useListFilter(rows, cfg.filters, { param: cfg.filterParam || "status" });
  const startNew = () => { v.clear(); setEdit({ ...(cfg.defaults || {}) }); };
  const canImport = canManage && cfg.importable !== false;
  const emptyState = q.trim() && list.data?.length
    ? { title: t("لا نتائج للبحث", "No search results"), hint: t(`لا يوجد ما يطابق «${q.trim()}».`, `Nothing matches "${q.trim()}".`),
        action: { label: t("مسح البحث", "Clear search"), onClick: () => setQ("") } }
    : chips.empty({
        title: cfg.empty?.title || t(`لا توجد سجلات في «${cfg.title}» بعد`, `No ${cfg.title} yet`),
        hint: cfg.empty?.hint,
        action: [canManage && { label: cfg.empty?.actionLabel || t("+ إضافة أول سجل", "+ Add the first one"), onClick: startNew },
                 canImport && { label: `⬆ ${t("استيراد من Excel", "Import from Excel")}`, onClick: () => setImporting(true) }],
      });

  async function save(e) {
    e.preventDefault();
    if (!v.check([...validateRecord(cfg.fields, edit, t), ...(cfg.validate ? cfg.validate(edit, t) : [])])) return;
    const record = {};
    for (const f of cfg.fields) {
      if (!f.key || f.readOnly || f.formHidden) continue;
      const v = edit[f.key] ?? null;
      // new records: leave empty fields out so the database default applies
      if (v === null && !edit.id) continue;
      record[f.key] = v;
    }
    const ok = await act(async () => {
      try {
        if (cfg.saveRecords) await cfg.saveRecords([edit.id ? { ...record, id: edit.id } : record]);
        else if (edit.id) await run(supabase.from(cfg.table).update(record).eq("id", edit.id));
        else await run(supabase.from(cfg.table).insert(record));
      } catch (e) {
        // a duplicate value in a field of this form: mark that field instead of a bare toast
        const dup = duplicateOf(e), f = dup && cfg.fields.find((x) => x.key === dup.column);
        if (f) { v.check([{ key: f.key, msg: t(`«${f.label}»: القيمة «${dup.value ?? edit[f.key]}» مستخدمة في سجل آخر — اختر قيمة مختلفة`, `"${f.label}": "${dup.value ?? edit[f.key]}" is already used — choose another value`) }]); return false; }
        throw e;
      }
      return true;
    }, edit.id ? t(`تم حفظ التعديلات${edit.name_ar || edit.first_name_ar ? ` على «${edit.name_ar || `${edit.first_name_ar} ${edit.last_name_ar || ""}`.trim()}»` : ""}`, "Changes saved")
               : t(`تمت الإضافة${edit.name_ar || edit.first_name_ar ? `: «${edit.name_ar || `${edit.first_name_ar} ${edit.last_name_ar || ""}`.trim()}»` : ""}`, "Added"));
    if (ok) { setEdit(null); list.reload(); }
  }

  async function remove() {
    if (!await confirmDialog(t("حذف هذا السجل نهائياً؟\nلا يمكن التراجع عن الحذف.", "Delete this record permanently?"))) return;
    const ok = await act(async () => { await run(supabase.from(cfg.table).delete().eq("id", edit.id)); return true; },
      t("تم الحذف", "Deleted"));
    if (ok) { setEdit(null); list.reload(); }
  }

  return (
    <>
      <PageHead title={cfg.title} sub={cfg.sub}>
        <input style={{ width: 220 }} placeholder={t("بحث…", "Search…")} value={q} onChange={(e) => setQ(e.target.value)} />
        {cfg.headActions && cfg.headActions(list.data || [])}
        {canImport && <button className="btn" onClick={() => setImporting(true)}>⬆ {t("استيراد Excel", "Import Excel")}</button>}
        {canManage && <button className="btn primary fab" onClick={startNew}>{t("+ جديد", "+ New")}</button>}
      </PageHead>
      {cfg.banner && list.data && cfg.banner(list.data, lookups.data || {})}
      {importing && (() => {
        const Dialog = cfg.importer || ImportDialog;
        return <Dialog cfg={cfg} lookups={lookups.data} existing={list.data || []}
                       onClose={() => setImporting(false)} onDone={() => { setImporting(false); list.reload(); }} />;
      })()}
      <Panel pad={false}>
        <Table columns={cfg.columns} rows={chips.rows} loading={list.loading} ctx={lookups.data}
               toolbar={list.data?.length ? chips.bar : null} empty={emptyState}
               onRow={cfg.onRow || ((r) => { v.clear(); setEdit(cfg.toForm ? cfg.toForm(r) : { ...r }); })} />
      </Panel>
      {edit && (
        <Modal title={edit.id ? t("تعديل", "Edit") + " — " + (edit.code || edit.name_ar || "") : cfg.newTitle || t("إضافة جديد", "Add new")}
               onClose={() => { setEdit(null); v.clear(); }} wide={cfg.fields.length > 10}
               footer={<>
                 {edit.id && cfg.canDelete && canManage && <button className="btn danger" onClick={remove} disabled={busy}>{t("حذف", "Delete")}</button>}
                 <span style={{ flex: 1 }} />
                 <button className="btn" onClick={() => setEdit(null)}>{t("إلغاء", "Cancel")}</button>
                 {canManage && <button className="btn primary" form="rec-form" disabled={busy}>{t("حفظ", "Save")}</button>}
               </>}>
          <form id="rec-form" onSubmit={save} noValidate>
            <Issues issues={v.issues} />
            <fieldset disabled={!canManage} style={{ border: 0, padding: 0, margin: 0 }}>
              <RecordForm fields={cfg.fields} value={edit} onChange={setEdit} lookups={lookups.data} invalid={v.has} />
            </fieldset>
          </form>
          {cfg.formExtra && cfg.formExtra(edit)}
        </Modal>
      )}
    </>
  );
}

/**
 * Excel import for a Resource: download a template built from the form
 * fields, upload it, review a preview where every problem is listed in red
 * with its row number, then insert all rows in one request (all or nothing).
 */
export function ImportDialog({ cfg, lookups, existing, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const v = useIssues();
  const [result, setResult] = useState(null);   // { file, rows: [{ line, record, errors }] }
  const fileRef = useRef(null);
  const fields = cfg.fields.filter((f) => f.key && !f.section && !f.readOnly && f.import !== false);
  // form defaults fill only optional, non-date fields: a missing hire date or nationality must be reported, not guessed
  const defaults = Object.fromEntries(Object.entries(cfg.defaults || {}).filter(([k]) => {
    const f = fields.find((x) => x.key === k);
    return f && !f.required && f.type !== "date";
  }));

  // upsert screens (cfg.importKey, e.g. ["code", "national_id"]): a row whose key matches an existing record updates it
  const keys = cfg.importKey || [];
  const asRow = (r) => (cfg.toImport ? cfg.toImport(r, lookups || {}) : cfg.toForm ? cfg.toForm(r) : r);
  const norm = (x) => String(x ?? "").trim().toLowerCase();
  const findExisting = (rec) => {
    for (const k of keys) {
      const val = norm(rec[k]);
      if (!val) continue;
      const hit = existing.find((e) => norm(asRow(e)[k]) === val);
      if (hit) return hit;
    }
    return null;
  };
  const same = (a, b) => (typeof a === "number" || typeof b === "number" ? Number(a) === Number(b) : norm(a) === norm(b));

  async function template(withData) {
    const { downloadTemplate } = await import("./lib/excel.js");
    await act(() => downloadTemplate({ name: `${cfg.title} - ${withData ? t("البيانات الحالية", "current data") : t("قالب الاستيراد", "import template")}`,
                                       entity: cfg.table, fields, lookups, t, rows: withData ? existing.map(asRow) : [],
                                       rtl: document.documentElement.dir !== "ltr" }).then(() => true));
  }

  async function read(file) {
    v.clear(); setResult(null);
    if (!file) return;
    const { readWorkbook, convertRow } = await import("./lib/excel.js");
    const ok = await act(async () => {
      const wb = await readWorkbook(file, fields);
      const problems = [];
      if (wb.entity && wb.entity !== cfg.table) problems.push(t("هذا الملف قالب لقسم آخر. نزّل قالب هذه الشاشة واستخدمه.", "This file is a template for another screen. Download this screen's template."));
      else if (!wb.mapped) problems.push(t("لم نتعرف على أعمدة الملف. استخدم القالب المنزّل من هذه الشاشة بدون تغيير صف العناوين.", "The file's columns were not recognised. Use the template from this screen without changing the header row."));
      else if (!wb.rows.length) problems.push(t("الملف لا يحتوي على بيانات تحت صف العناوين.", "The file has no data under the header row."));
      if (problems.length) { v.check(problems); return true; }
      const codes = new Map();
      const taken = new Set(existing.map((r) => String(r.code ?? "").trim().toLowerCase()).filter(Boolean));
      const rows = wb.rows.map(({ line, cells }) => {
        const { record, errors, failed } = convertRow(cells, fields, lookups, t);
        const match = keys.length ? findExisting(record) : null;
        if (match) {
          // update: only the cells that differ from the current data; empty cells leave the value as it is
          const cur = asRow(match);
          const changed = Object.keys(record).filter((k) => !same(record[k], cur[k]));
          const merged = { ...cur, ...record };
          errors.push(...validateRecord(fields.filter((f) => !failed.has(f.key)), merged, t).map((e) => e.msg));
          if (cfg.validate) errors.push(...cfg.validate(merged, t).map((e) => (typeof e === "string" ? e : e.msg)));
          return { line, op: changed.length ? "update" : "same", changed: changed.map((k) => fields.find((f) => f.key === k)?.label || k),
                   record: { id: match.id, ...Object.fromEntries(changed.map((k) => [k, record[k]])) }, show: merged, errors: [...new Set(errors)] };
        }
        const full = { ...defaults, ...record };
        // a value that could not be read was already reported — don't also call it "required"
        errors.push(...validateRecord(fields.filter((f) => !failed.has(f.key)), full, t).map((e) => e.msg));
        if (cfg.validate) errors.push(...cfg.validate(full, t).map((e) => (typeof e === "string" ? e : e.msg)));
        const code = String(full.code ?? "").trim().toLowerCase();
        if (code) {   // rows that matched an existing record were handled above as updates
          if (taken.has(code)) errors.push(t(`الرمز «${full.code}» موجود مسبقاً في النظام`, `Code "${full.code}" already exists`));
          else if (codes.has(code)) errors.push(t(`الرمز «${full.code}» مكرر في الملف (سطر ${codes.get(code)})`, `Code "${full.code}" is repeated in the file (row ${codes.get(code)})`));
          else codes.set(code, line);
        }
        return { line, op: "new", record: full, show: full, errors: [...new Set(errors)] };
      });
      setResult({ file: file.name, rows });
      return true;
    });
    if (!ok && fileRef.current) fileRef.current.value = "";
  }

  const bad = result?.rows.filter((r) => r.errors.length) || [];
  const good = (result?.rows.length || 0) - bad.length;
  const count = (op) => result?.rows.filter((r) => r.op === op).length || 0;

  async function commit() {
    if (!result) { v.check([t("اختر ملف Excel أولاً", "Choose an Excel file first")]); return; }
    if (!v.check(bad.slice(0, 200).flatMap((r) => r.errors.map((e) => t(`سطر ${r.line}: ${e}`, `Row ${r.line}: ${e}`))))) return;
    const todo = result.rows.filter((r) => r.op !== "same");
    if (!todo.length) { v.check([t("لا توجد تغييرات في الملف مقارنة بالبيانات الحالية", "The file has no changes compared with the current data")]); return; }
    const parts = [count("new") && t(`إضافة ${count("new")}`, `add ${count("new")}`), count("update") && t(`تحديث ${count("update")}`, `update ${count("update")}`)].filter(Boolean).join(t(" و", " and "));
    if (!await confirmDialog(t(`${parts} في «${cfg.title}»؟\nيُحفظ كل شيء دفعة واحدة.`, `${parts} in "${cfg.title}"?`))) return;
    const ok = await act(async () => {
      // one request → one statement: either every row is saved or none is
      const records = todo.map((r) => r.record);
      if (cfg.saveRecords) await cfg.saveRecords(records);
      else await run(supabase.from(cfg.table).insert(records, { defaultToNull: false }));
      return true;
    }, t(`تم الحفظ: ${[count("new") && `${count("new")} جديد`, count("update") && `${count("update")} محدّث`].filter(Boolean).join("، ")}\nتظهر الآن في قائمة «${cfg.title}».`, "Saved"));
    if (ok) onDone();
  }

  const preview = fields.slice(0, 5);
  const show = (f, r) => {
    const x = (r.show || r.record)[f.key];
    if (x === undefined || x === null) return "";
    if (f.type === "select") { const opts = typeof f.options === "function" ? f.options(lookups || {}, r.record) : f.options || []; return opts.find((o) => o.id === x)?.label ?? x; }
    if (f.type === "checkbox") return x ? t("نعم", "Yes") : t("لا", "No");
    if (f.type === "date") return fmtDate(x);
    return String(x);
  };

  return (
    <Modal title={`${t("استيراد من Excel", "Import from Excel")} — ${cfg.title}`} onClose={onClose} wide
           footer={<>
             <span style={{ flex: 1 }} />
             <button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button>
             <button className="btn primary" onClick={commit} disabled={busy}>
               {result ? t(`تأكيد (${result.rows.filter((r) => r.op !== "same").length} سجل)`, `Confirm (${result.rows.filter((r) => r.op !== "same").length})`) : t("تأكيد الاستيراد", "Import")}</button>
           </>}>
      <ol className="steps">
        <li>{t("نزّل القالب — الأعمدة المعلّمة بـ * إلزامية، والقوائم المنسدلة جاهزة.", "Download the template — columns marked * are required; dropdowns are ready.")}
          {" "}<button className="btn sm" onClick={() => template(false)} disabled={busy}>⬇ {t("تنزيل القالب", "Download template")}</button>
          {keys.length > 0 && <>{" "}<button className="btn sm" onClick={() => template(true)} disabled={busy || !existing.length}>⬇ {t("تنزيل البيانات الحالية للتعديل", "Download current data to edit")}</button>
            <div className="muted" style={{ fontSize: 12, marginTop: 4 }}>{t("عدّل على البيانات الحالية وارفعها: السطر الموجود يُحدَّث، والجديد يُضاف. الخلية الفارغة لا تغيّر القيمة الحالية.",
              "Edit the current data and upload it: existing rows are updated, new ones added. An empty cell keeps the current value.")}</div></>}</li>
        <li>{t("عبّئ البيانات (سطر لكل سجل) واحفظ الملف.", "Fill one row per record and save the file.")}</li>
        <li>{t("ارفع الملف وراجع المعاينة. لن يُحفظ أي شيء حتى تكون كل الأسطر سليمة.", "Upload it and review the preview. Nothing is saved until every row is valid.")}
          <div style={{ marginTop: 6 }}><input ref={fileRef} type="file" accept=".xlsx,application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                                               onChange={(e) => read(e.target.files?.[0])} /></div></li>
      </ol>
      <Issues issues={v.issues} title={result ? t("الرجاء تصحيح الأخطاء التالية في الملف ثم رفعه مرة أخرى:", "Please fix these rows in the file and upload it again:") : undefined} />
      {result && (
        <>
          <div className={`alert ${bad.length ? "bad" : "ok"}`}>
            {t(`${result.file}: ${result.rows.length} سطر — ${good} سليم`, `${result.file}: ${result.rows.length} rows — ${good} valid`)}
            {keys.length > 0 && t(` (جديد ${count("new")} · تحديث ${count("update")} · بدون تغيير ${count("same")})`, ` (new ${count("new")} · update ${count("update")} · unchanged ${count("same")})`)}
            {bad.length > 0 && t(`، ${bad.length} فيه أخطاء (موضّحة بالأحمر)`, `, ${bad.length} with errors (in red)`)}
          </div>
          <div className="tbl-wrap" style={{ maxHeight: 360 }}>
            <table className="tbl">
              <thead><tr><th>{t("سطر", "Row")}</th>{preview.map((f) => <th key={f.key}>{f.label}</th>)}{keys.length > 0 && <th>{t("العملية", "Action")}</th>}<th>{t("الحالة", "Status")}</th></tr></thead>
              <tbody>{result.rows.slice(0, 300).map((r) => (
                <tr key={r.line} className={r.errors.length ? "invalid" : ""}>
                  <td className="mono">{r.line}</td>
                  {preview.map((f) => <td key={f.key}>{show(f, r)}</td>)}
                  {keys.length > 0 && <td>{r.op === "new" ? t("جديد", "New") : r.op === "update" ? <span title={r.changed.join("، ")}>{t("تحديث", "Update")}: {r.changed.join("، ")}</span> : <span className="muted">{t("بدون تغيير", "Unchanged")}</span>}</td>}
                  <td>{r.errors.length ? <span className="neg">{r.errors.join(" · ")}</span> : "✓"}</td>
                </tr>))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </Modal>
  );
}
