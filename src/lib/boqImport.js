// Excel import of a (hierarchical) bill of quantities into an existing project,
// and of progress quantities. The sheet is found by its header row (Arabic or
// English labels — our template, our export, or an ERP / tender BOQ), rows are
// checked here with the same rules as import_boq() in the database, and every
// problem carries its Excel row number. Nothing is saved until the whole file
// is clean (the database call is all-or-nothing too).
import { normCode, validCode, codePrefixes } from "./boqTree.js";

export const MAX_LEVELS = 12;
const AR_DIGITS = /[٠-٩۰-۹]/g;
const toLatin = (s) => s.replace(AR_DIGITS, (d) => String(d.charCodeAt(0) - (d >= "۰" ? 0x6f0 : 0x660)));
const fold = (s) => toLatin(String(s ?? "")).toLowerCase().replace(/\*/g, "").replace(/[()[\]:]/g, " ")
  .replace(/[أإآ]/g, "ا").replace(/ة/g, "ه").replace(/ى/g, "ي").replace(/\s+/g, " ").trim();

/** header label → field; first match wins, so the more specific labels come first */
const ALIASES = [
  ["id", ["id", "معرف", "معرّف"]],
  ["opening_billed_qty", ["الكمية المفوترة سابقا", "previously billed qty", "billed before"]],
  ["new_qty", ["الكمية التراكمية الجديدة", "new cumulative qty", "cumulative qty", "الكمية التراكمية", "الكمية المنجزة"]],
  ["new_pct", ["نسبة الانجاز % الجديدة", "new % complete", "% complete", "نسبة الانجاز", "pct", "%"]],
  ["note", ["ملاحظه", "ملاحظات", "note", "notes", "remarks"]],
  ["code", ["الكود الهرمي", "الكود", "كود البند", "رمز البند", "code", "wbs", "wbs code", "item code", "boq code", "activity code"]],
  ["bill_ref", ["bill/ref", "bill / ref", "bill", "ref", "المرجع", "مرجع", "رقم المرجع"]],
  ["item_no", ["رقم البند", "item no.", "item no", "item", "no."]],
  ["description", ["الوصف", "description", "desc", "البيان", "وصف البند"]],
  ["unit", ["الوحده", "unit", "uom", "units"]],
  ["quantity", ["الكميه", "كميه العقد", "qty", "quantity", "contract qty"]],
  ["unit_price", ["سعر الوحده", "السعر", "الفئه", "rate", "unit price", "unit rate", "price"]],
  ["amount", ["الاجمالي", "القيمه", "المبلغ", "amount", "total", "value"]],
];
const ALIAS = ALIASES.map(([k, list]) => [k, list.map(fold)]);

/** one header cell → field key (exact label, else a label the cell starts with) */
export function headerKey(cell) {
  const s = fold(cell);
  if (!s) return null;
  for (const [k, list] of ALIAS) if (list.includes(s)) return k;
  for (const [k, list] of ALIAS) if (list.some((a) => a.length > 2 && s.startsWith(a + " "))) return k;
  return null;
}

/**
 * Find the header row among the first rows of a sheet.
 * rows: [[cell, …], …] → { index, cols: { key: columnIndex } } or null.
 * A header names the description and at least two other fields.
 */
export function detectHeader(rows, { need = ["description"], min = 3, scan = 15 } = {}) {
  for (let r = 0; r < Math.min(rows.length, scan); r++) {
    const cols = {};
    (rows[r] || []).forEach((v, c) => { const k = headerKey(v); if (k && cols[k] === undefined) cols[k] = c; });
    if (Object.keys(cols).length >= min && need.every((k) => cols[k] !== undefined)) return { index: r, cols };
  }
  return null;
}

const blank = (v) => v === null || v === undefined || String(v).trim() === "";
/** a number from a cell: 1,250.5 · ١٢٥٠٫٥ · "  40 " → number; blank → null; anything else → NaN */
export function toNum(v) {
  if (blank(v)) return null;
  if (typeof v === "number") return v;
  const s = toLatin(String(v)).replace(/[,\s٬]/g, "").replace("٫", ".");
  return s === "" ? null : (/^-?\d*\.?\d+(e[-+]?\d+)?$/i.test(s) ? Number(s) : NaN);
}
const text = (v) => (blank(v) ? null : (typeof v === "number" && Number.isInteger(v) ? String(v) : String(v).trim()));
const EXAMPLE = "مثال — احذفه";

/**
 * Sheet rows (arrays of plain values, 0-based; line = Excel row number) → BOQ rows.
 * Returns { rows: [{ line, code, bill_ref, item_no, description, unit, quantity, unit_price, amount, opening_billed_qty }], errors }.
 */
export function boqRowsFromSheet(rows, { t, firstLine = 1 } = {}) {
  const h = detectHeader(rows);
  if (!h) return { rows: [], errors: [{ line: null, msg: t("لم يُعثر على صف العناوين — يجب أن يحتوي الملف على أعمدة: الكود، الوصف، الوحدة، الكمية، سعر الوحدة",
    "No header row found — the file needs the columns: code, description, unit, quantity, rate") }] };
  const out = []; const errors = [];
  for (let r = h.index + 1; r < rows.length; r++) {
    const cells = rows[r] || [];
    if (r === h.index + 1 && detectHeader([cells], { need: [], min: 3 })) continue;    // English labels under the Arabic ones
    const get = (k) => (h.cols[k] === undefined ? null : cells[h.cols[k]]);
    const keys = ["code", "bill_ref", "item_no", "description", "unit", "quantity", "unit_price", "amount", "opening_billed_qty"];
    if (keys.every((k) => blank(get(k)))) continue;
    const line = r + firstLine;
    const row = { line, code: blank(get("code")) ? null : normCode(text(get("code"))), bill_ref: text(get("bill_ref")), item_no: text(get("item_no")),
                  description: text(get("description")) || "", unit: text(get("unit")) };
    if (row.description.includes(EXAMPLE)) { errors.push({ line, msg: t("سطر مثال — احذفه قبل الرفع", "example row — delete it before uploading") }); continue; }
    for (const [k, ar, en] of [["quantity", "الكمية", "quantity"], ["unit_price", "سعر الوحدة", "rate"], ["amount", "الإجمالي", "amount"],
                                ["opening_billed_qty", "الكمية المفوترة سابقاً", "previously billed qty"]]) {
      const n = toNum(get(k));
      if (Number.isNaN(n)) errors.push({ line, msg: t(`«${ar}»: «${get(k)}» ليس رقماً`, `${en}: "${get(k)}" is not a number`) });
      row[k] = Number.isNaN(n) ? null : n;
    }
    out.push(row);
  }
  return { rows: out, errors };
}

/**
 * Check a BOQ and work out its tree, the way import_boq() will:
 *  • parent = the nearest code above it (cut at a dot) that is in the file, or (mode add) already in the project
 *  • a row is a heading when rows hang under it, or when it has neither quantity nor rate
 * existing: the project's items [{ id, wbs_code, is_group, level }] (ignored in replace mode).
 * Returns { items (payload for import_boq), rows (preview: + level, is_group, errors[]), errors: [{line, msg}], warnings, summary }.
 */
export function planBoq(input, { existing = [], mode = "add", t }) {
  const rows = input.map((r, i) => ({ ...r, ord: i, errors: [] }));
  const err = (r, ar, en) => r.errors.push(t(ar, en));
  const inFile = new Map(); const dupes = new Set();
  for (const r of rows) if (r.code) { if (inFile.has(r.code)) dupes.add(r.code); else inFile.set(r.code, r); }
  const old = new Map(mode === "replace" ? [] : existing.filter((x) => x.wbs_code).map((x) => [normCode(x.wbs_code), x]));
  const kids = new Map();
  for (const r of rows) {
    if (!r.code) continue;
    for (const p of codePrefixes(r.code)) {
      if (inFile.has(p)) { r.parent = inFile.get(p); break; }
      if (old.has(p)) { r.oldParent = old.get(p); break; }
    }
    if (r.parent) kids.set(r.parent.ord, (kids.get(r.parent.ord) || 0) + 1);
  }
  const levelOf = (r) => (r.level ??= r.parent ? levelOf(r.parent) + 1 : r.oldParent ? Number(r.oldParent.level || 1) + 1 : 1);
  for (const r of rows) {
    r.kids = kids.get(r.ord) || 0;
    r.is_group = r.kids > 0 || (r.quantity === null && r.unit_price === null);
  }
  for (const r of rows) {
    levelOf(r);
    const name = r.code ? `«${r.code}»` : "";
    if (!r.description) err(r, "الوصف مطلوب", "the description is required");
    if (r.code && !validCode(r.code)) err(r, `الكود ${name} غير صحيح — أجزاء يفصلها نقطة واحدة`, `code ${name} is not valid (parts separated by single dots)`);
    if (r.code && dupes.has(r.code)) err(r, `الكود ${name} مكرر في الملف`, `code ${name} appears more than once`);
    if (r.code && old.has(r.code)) err(r, `الكود ${name} موجود مسبقاً في جدول كميات المشروع`, `code ${name} already exists in the project`);
    if (r.kids > 0 && ((r.quantity || 0) !== 0 || (r.unit_price || 0) !== 0))
      err(r, `البند ${name} عنوان له بنود فرعية، فلا يحمل كمية ولا سعراً`, `${name} has sub-items, so it takes no quantity or rate`);
    if (!r.is_group) {
      if (!(r.quantity > 0)) err(r, "الكمية يجب أن تكون أكبر من صفر", "the quantity must be above zero");
      if (r.unit_price === null) err(r, "سعر الوحدة مطلوب", "the rate is required");
      else if (r.unit_price < 0) err(r, "سعر الوحدة لا يكون سالباً", "the rate cannot be negative");
      if (r.amount !== null && r.quantity !== null && r.unit_price !== null) {
        const calc = Math.round(r.quantity * r.unit_price * 100) / 100;
        if (Math.abs(r.amount - calc) > Math.max(1, Math.round(Math.abs(r.quantity) * 0.005 * 100) / 100))
          err(r, `الإجمالي ${r.amount} لا يساوي الكمية × السعر (${calc})`, `the amount ${r.amount} differs from quantity × rate (${calc})`);
      }
      if (r.opening_billed_qty !== null && r.opening_billed_qty < 0) err(r, "الكمية المفوترة سابقاً لا تكون سالبة", "previously billed qty cannot be negative");
      if (r.opening_billed_qty > r.quantity) err(r, `الكمية المفوترة سابقاً (${r.opening_billed_qty}) أكبر من كمية العقد (${r.quantity})`, "previously billed qty exceeds the contract qty");
    }
    if (r.oldParent && !r.oldParent.is_group)
      err(r, "البند الأعلى منه في المشروع بند مسعّر وليس عنواناً", "its parent in the project is a priced item, not a heading");
    if (r.level > MAX_LEVELS) err(r, `عدد المستويات أكثر من ${MAX_LEVELS}`, `more than ${MAX_LEVELS} levels`);
  }
  // heading totals (for the preview, and to check a heading amount written in the file)
  const total = new Map();
  for (const r of [...rows].sort((a, b) => b.level - a.level)) {
    const own = r.is_group ? (total.get(r.ord) || 0) : Math.round((r.quantity || 0) * (r.unit_price || 0) * 100) / 100;
    total.set(r.ord, own);
    if (r.parent) total.set(r.parent.ord, (total.get(r.parent.ord) || 0) + own);
  }
  const warnings = [];
  for (const r of rows) {
    r.total = Math.round((total.get(r.ord) || 0) * 100) / 100;
    if (r.is_group && r.kids === 0) warnings.push({ line: r.line, msg: t(`سطر ${r.line}: «${r.description}» بلا كمية ولا سعر — سيُحفظ عنواناً بلا بنود`, `row ${r.line}: no quantity or rate — saved as an empty heading`) });
    else if (r.is_group && r.amount !== null && Math.abs(r.amount - r.total) > 1)
      warnings.push({ line: r.line, msg: t(`سطر ${r.line}: إجمالي العنوان في الملف (${r.amount}) يختلف عن مجموع بنوده (${r.total}) — المعتمد مجموع البنود`, `row ${r.line}: heading amount ${r.amount} differs from the sum of its items (${r.total})`) });
  }
  const errors = rows.flatMap((r) => r.errors.map((msg) => ({ line: r.line, msg })));
  const leaves = rows.filter((r) => !r.is_group);
  const items = rows.map((r) => {
    const o = { line: r.line, code: r.code, bill_ref: r.bill_ref, item_no: r.item_no, description: r.description, unit: r.unit };
    if (!r.is_group || r.kids === 0) for (const k of ["quantity", "unit_price", "amount", "opening_billed_qty"]) if (r[k] !== null && r[k] !== undefined) o[k] = r[k];
    return o;
  });
  return {
    items, rows, errors, warnings,
    summary: { rows: rows.length, groups: rows.length - leaves.length, leaves: leaves.length,
               levels: rows.reduce((m, r) => Math.max(m, r.level || 1), 0),
               total: Math.round(leaves.reduce((n, r) => n + Math.round((r.quantity || 0) * (r.unit_price || 0) * 100) / 100, 0) * 100) / 100 },
  };
}

/**
 * Progress rows from a sheet (our progress template: id, code, …, new cumulative qty, new %, note)
 * matched to the project's leaf items → { entries: [{ boq_item_id, cumulative_qty | pct, note, line }], errors }.
 */
export function progressFromSheet(rows, leaves, { t, firstLine = 1 } = {}) {
  const h = detectHeader(rows, { need: [], min: 2 });
  if (!h || (h.cols.new_qty === undefined && h.cols.new_pct === undefined) || (h.cols.id === undefined && h.cols.code === undefined && h.cols.item_no === undefined))
    return { entries: [], errors: [{ line: null, msg: t("الملف لا يحتوي عمود البند وعمود «الكمية التراكمية الجديدة» أو «نسبة الإنجاز % الجديدة» — استخدم نموذج الإنجاز المنزّل من هذه الشاشة",
      "The file needs an item column and a new cumulative qty or new % column — use the progress sheet downloaded from this screen") }] };
  const byId = new Map(leaves.map((b) => [b.id, b]));
  const byCode = new Map();
  for (const b of leaves) for (const c of [b.wbs_code, b.item_no]) if (c) { const k = normCode(c); byCode.set(k, byCode.has(k) && byCode.get(k) !== b ? "dup" : b); }
  const entries = []; const errors = []; const seen = new Set();
  for (let r = h.index + 1; r < rows.length; r++) {
    const cells = rows[r] || []; const get = (k) => (h.cols[k] === undefined ? null : cells[h.cols[k]]);
    const qty = toNum(get("new_qty")); const pct = toNum(get("new_pct"));
    if (qty === null && pct === null) continue;
    const line = r + firstLine;
    const ref = text(get("code")) || text(get("item_no"));
    let b = byId.get(text(get("id")));
    if (!b && ref) { const m = byCode.get(normCode(ref)); b = m === "dup" ? null : m; }
    const where = t(`سطر ${line}`, `row ${line}`);
    if (!b) { errors.push({ line, msg: t(`${where}: البند «${ref || text(get("id")) || "—"}» غير موجود في جدول الكميات (أو عنوان)`, `${where}: item "${ref}" not found (or a heading)`) }); continue; }
    if (seen.has(b.id)) { errors.push({ line, msg: t(`${where}: البند «${ref}» مكرر في الملف`, `${where}: item "${ref}" appears twice`) }); continue; }
    seen.add(b.id);
    const e = progressEntry(b, qty, pct, t, where);
    if (e.error) errors.push({ line, msg: e.error });
    else entries.push({ ...e.entry, note: text(get("note")) || undefined, line });
  }
  return { entries, errors };
}

/** one progress input for an item → { entry } or { error } (quantity wins when both are given) */
export function progressEntry(item, qty, pct, t, where = "") {
  const name = where || `«${item.wbs_code || item.item_no || item.description}»`;
  const q = Number(item.quantity);
  if (Number.isNaN(qty) || Number.isNaN(pct)) return { error: t(`${name}: أدخل رقماً صحيحاً`, `${name}: enter a valid number`) };
  if (qty !== null && qty !== undefined) {
    if (qty < 0) return { error: t(`${name}: الكمية لا تكون سالبة`, `${name}: quantity cannot be negative`) };
    if (qty > q) return { error: t(`${name}: الكمية التراكمية (${qty}) أكبر من كمية العقد (${q})`, `${name}: cumulative qty ${qty} exceeds the contract qty ${q}`) };
    return { entry: { boq_item_id: item.id, cumulative_qty: qty } };
  }
  if (pct < 0 || pct > 100) return { error: t(`${name}: النسبة بين 0 و 100`, `${name}: % must be between 0 and 100`) };
  return { entry: { boq_item_id: item.id, pct } };
}

/* ── exceljs glue (browser and Node) ─────────────────────────────────── */
function plain(v) {
  if (v === null || v === undefined) return null;
  if (v instanceof Date || typeof v !== "object") return v;
  if (Array.isArray(v.richText)) return v.richText.map((x) => x.text).join("");
  if ("result" in v) return plain(v.result);          // formula with its cached value
  if ("formula" in v || "sharedFormula" in v) return null;
  if ("text" in v) return v.text;
  if ("error" in v) return null;
  return String(v);
}

/** every visible sheet as arrays of plain values; returns the first one with a BOQ (or progress) header */
export async function readSheetRows(buffer, { progress = false } = {}) {
  const ExcelJS = (await import("exceljs")).default;
  const wb = new ExcelJS.Workbook();
  await wb.xlsx.load(buffer);
  let first = null;
  for (const ws of wb.worksheets) {
    if (ws.state !== "visible" || ws.name.startsWith("_")) continue;
    const rows = [];
    ws.eachRow({ includeEmpty: true }, (row, n) => {
      const vals = []; row.eachCell({ includeEmpty: true }, (c, col) => { vals[col - 1] = plain(c.value); });
      rows[n - 1] = vals;
    });
    for (let i = 0; i < rows.length; i++) if (!rows[i]) rows[i] = [];
    first ??= rows;
    const h = progress ? detectHeader(rows, { need: [], min: 2 }) : detectHeader(rows);
    if (h && (!progress || h.cols.new_qty !== undefined || h.cols.new_pct !== undefined)) return { rows, sheet: ws.name };
  }
  return { rows: first || [], sheet: null };
}

export const BOQ_HEADERS = (t) => [
  [t("الكود", "Code"), 18], ["Bill/Ref", 12], [t("الوصف", "Description"), 60], [t("الوحدة", "Unit"), 10],
  [t("الكمية", "Qty"), 14], [t("سعر الوحدة", "Rate"), 14], [t("الإجمالي", "Amount"), 18],
];

/** the BOQ as an .xlsx: the import layout, headings bold, descriptions indented, Excel outline levels */
export async function boqWorkbook(order, depth, totals, { t, title, examples = false } = {}) {
  const ExcelJS = (await import("exceljs")).default;
  const wb = new ExcelJS.Workbook();
  const ws = wb.addWorksheet(t("جدول الكميات", "BOQ"), { views: [{ rightToLeft: true, state: "frozen", ySplit: title ? 2 : 1 }],
                                                       properties: { outlineProperties: { summaryBelow: false } } });
  let r0 = 1;
  if (title) { ws.getCell(1, 1).value = title; ws.getCell(1, 1).font = { bold: true, size: 13, name: "Arial" }; r0 = 2; }
  BOQ_HEADERS(t).forEach(([label, w], j) => {
    const c = ws.getCell(r0, j + 1);
    c.value = label; c.font = { bold: true, color: { argb: "FFFFFFFF" }, name: "Arial", size: 11 };
    c.fill = { type: "pattern", pattern: "solid", fgColor: { argb: "FF111111" } }; c.alignment = { horizontal: "center", vertical: "middle" };
    ws.getColumn(j + 1).width = w;
  });
  ws.getColumn(1).numFmt = "@";
  const rows = examples ? [
    { wbs_code: "01", description: `أعمال الموقع (${EXAMPLE})`, is_group: true },
    { wbs_code: "01.01", bill_ref: "B-1", description: `أعمال الحفر (${EXAMPLE})`, is_group: true },
    { wbs_code: "01.01.0001", bill_ref: "B-1/1", description: `حفر في تربة عادية (${EXAMPLE})`, unit: "م3", quantity: 1200, unit_price: 45 },
    { wbs_code: "01.01.0002", bill_ref: "B-1/2", description: `حفر في الصخر (${EXAMPLE})`, unit: "م3", quantity: 150, unit_price: 120 },
  ] : order;
  rows.forEach((it, i) => {
    const d = examples ? normCode(it.wbs_code).split(".").length : (depth.get(it.id) || 1);
    const row = ws.getRow(r0 + 1 + i);
    const amount = it.is_group ? (examples ? null : totals.get(it.id)) : Math.round(Number(it.quantity) * Number(it.unit_price) * 100) / 100;
    row.values = [it.wbs_code || it.item_no || null, it.bill_ref || null, it.description, it.unit || null,
                  it.is_group ? null : Number(it.quantity), it.is_group ? null : Number(it.unit_price), amount ?? null];
    row.getCell(3).alignment = { indent: Math.min(d - 1, 15), wrapText: true };
    for (const c of [5, 7]) row.getCell(c).numFmt = "#,##0.00#";
    row.getCell(6).numFmt = "#,##0.00";
    if (it.is_group) row.font = { bold: true, name: "Arial" };
    if (d > 1) row.outlineLevel = Math.min(d - 1, 7);
  });
  return wb;
}
