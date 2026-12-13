// Hierarchical bill of quantities: codes such as 01.01.22.01.01.00002.0001,
// group headings (no quantity / rate, amount = sum of the items under them)
// and the rows a collapsible tree shows. Pure functions, O(n) per call, so a
// BOQ of several thousand lines stays responsive. The database derives the
// same parents (0038_boq_hierarchy_progress.sql) — this mirrors it for the
// preview and the display.

const AR_DIGITS = /[٠-٩۰-۹]/g;
const toLatin = (s) => s.replace(AR_DIGITS, (d) => String(d.charCodeAt(0) - (d >= "۰" ? 0x6f0 : 0x660)));

/** «٠١ . ٠٢» → «01.02»: trimmed, Latin digits, no spaces around the dots */
export const normCode = (c) => toLatin(String(c ?? "")).trim().replace(/\s*\.\s*/g, ".");

/** parts separated by single dots, no empty part, no spaces */
export const validCode = (c) => /^[^.\s]+(\.[^.\s]+)*$/.test(c);

/** the code one level up: «01.01.0001» → «01.01»; a top-level code → null */
export function parentCode(code) {
  const s = normCode(code);
  const i = s.lastIndexOf(".");
  return i > 0 ? s.slice(0, i) : null;
}

/** every code above this one, nearest first: «a.b.c» → [«a.b», «a»] */
export function codePrefixes(code) {
  const out = [];
  for (let p = parentCode(code); p; p = parentCode(p)) out.push(p);
  return out;
}

const naturalCmp = (a, b) => String(a ?? "").localeCompare(String(b ?? ""), "en", { numeric: true });
const bySort = (a, b) => (Number(a.sort || 0) - Number(b.sort || 0)) || naturalCmp(a.wbs_code || a.item_no, b.wbs_code || b.item_no);
const r2 = (n) => Math.round(n * 100) / 100;

/**
 * items: rows of project_boq_items (id, parent_id, is_group, amount, sort, …)
 * → { byId, kids: Map(parentId | "" → [item]), order: [item] (depth-first), depth: Map, totals: Map, leaves: Map }
 * totals: a leaf its amount, a heading the sum of the leaves under it.
 */
export function buildTree(items) {
  const byId = new Map();
  for (const it of items || []) byId.set(it.id, it);
  const kids = new Map();
  for (const it of byId.values()) {
    const p = it.parent_id && byId.has(it.parent_id) ? it.parent_id : "";
    if (!kids.has(p)) kids.set(p, []);
    kids.get(p).push(it);
  }
  for (const list of kids.values()) list.sort(bySort);
  const order = []; const depth = new Map();
  const stack = (kids.get("") || []).slice().reverse().map((it) => [it, 1]);
  while (stack.length) {
    const [it, d] = stack.pop();
    if (depth.has(it.id)) continue;           // guards against a malformed cycle
    depth.set(it.id, d); order.push(it);
    const ch = kids.get(it.id);
    if (ch) for (let i = ch.length - 1; i >= 0; i--) stack.push([ch[i], d + 1]);
  }
  const totals = new Map(); const leaves = new Map();
  for (let i = order.length - 1; i >= 0; i--) {
    const it = order[i];
    if (!it.is_group) { totals.set(it.id, Number(it.amount || 0)); leaves.set(it.id, 1); continue; }
    let s = 0, n = 0;
    for (const c of kids.get(it.id) || []) { s += totals.get(c.id) || 0; n += leaves.get(c.id) || 0; }
    totals.set(it.id, r2(s)); leaves.set(it.id, n);
  }
  return { byId, kids, order, depth, totals, leaves };
}

const fold = (s) => toLatin(String(s ?? "")).toLowerCase().replace(/[أإآ]/g, "ا").replace(/ة/g, "ه").replace(/ى/g, "ي");
export const matchesQuery = (it, q) => {
  const f = fold(q).trim();
  if (!f) return true;
  return [it.wbs_code, it.item_no, it.description, it.bill_ref, it.variation_no].some((v) => v && fold(v).includes(f));
};

/** headings open by default: the first `levels` levels */
export function defaultExpanded(tree, levels = 1) {
  const out = new Set();
  for (const it of tree.order) if (it.is_group && tree.depth.get(it.id) <= levels) out.add(it.id);
  return out;
}
export const allGroups = (tree) => new Set(tree.order.filter((it) => it.is_group).map((it) => it.id));

/**
 * The rows the tree shows, in order: [{ item, depth, group, open, hit }].
 * Without a query: a heading's rows show only while it is open.
 * With a query: the matching rows and the headings above them (all open).
 */
export function visibleRows(tree, expanded, query = "") {
  const q = String(query || "").trim();
  const out = [];
  if (!q) {
    const stack = (tree.kids.get("") || []).slice().reverse();
    while (stack.length) {
      const it = stack.pop();
      const open = it.is_group && expanded.has(it.id);
      out.push({ item: it, depth: tree.depth.get(it.id) || 1, group: !!it.is_group, open, hit: false });
      if (open) { const ch = tree.kids.get(it.id) || []; for (let i = ch.length - 1; i >= 0; i--) stack.push(ch[i]); }
    }
    return out;
  }
  const show = new Set(); const hits = new Set();
  for (const it of tree.order) {
    if (!matchesQuery(it, q)) continue;
    hits.add(it.id);
    for (let p = it; p && !show.has(p.id); p = p.parent_id ? tree.byId.get(p.parent_id) : null) show.add(p.id);
  }
  for (const it of tree.order) {
    if (!show.has(it.id)) continue;
    out.push({ item: it, depth: tree.depth.get(it.id) || 1, group: !!it.is_group, open: it.is_group, hit: hits.has(it.id) });
  }
  return out;
}

/** the leaf items in tree order (progress entry, billing) */
export const leafOrder = (tree) => tree.order.filter((it) => !it.is_group);

/** the path of headings above an item: «01 أعمال الموقع › 01.01 الحفر» */
export function ancestry(tree, it) {
  const out = [];
  for (let p = it.parent_id ? tree.byId.get(it.parent_id) : null; p; p = p.parent_id ? tree.byId.get(p.parent_id) : null) out.unshift(p);
  return out;
}
