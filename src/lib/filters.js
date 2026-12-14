// List filter chips: counting, applying, and keeping the chosen chip in the hash query
// (#/sales/invoices?status=overdue) so a link can open a list already filtered.

/** query of a hash route: "#/sales/invoices?status=draft" → URLSearchParams */
export function hashQuery(hash) {
  const h = String(hash || "");
  const i = h.indexOf("?");
  return new URLSearchParams(i < 0 ? "" : h.slice(i + 1));
}

/** the chip selected in the hash for `param`, or "" when missing / not one of the filters */
export function selectedFilter(hash, filters, param = "status") {
  const v = hashQuery(hash).get(param) || "";
  return (filters || []).some((f) => f.key === v) ? v : "";
}

/** the hash path with `param` set to `value` (or removed when value is empty / "all"); other query keys stay */
export function withParam(hash, param, value) {
  const h = String(hash || "").replace(/^#/, "");
  const i = h.indexOf("?");
  const path = i < 0 ? h : h.slice(0, i);
  const q = new URLSearchParams(i < 0 ? "" : h.slice(i + 1));
  if (value && value !== "all") q.set(param, value); else q.delete(param);
  const s = q.toString();
  return `${path || "/"}${s ? `?${s}` : ""}`;
}

/**
 * scope(row): rows a list shows by default (e.g. only the latest revision of each quotation).
 * «الكل» and the chips count / show only rows in scope, except a chip marked `unscoped`
 * (e.g. «كل المراجعات»), which sees every row. Without a scope every row is in scope.
 */
const inScope = (rows, scope) => (scope && rows ? rows.filter(scope) : rows);

/** { all: n, [key]: n } — how many rows each chip would show */
export function countFilters(rows, filters, scope) {
  const list = rows || [];
  const scoped = inScope(list, scope);
  const out = { all: scoped.length };
  for (const f of filters || []) out[f.key] = (f.unscoped ? list : scoped).reduce((n, r) => n + (f.test(r) ? 1 : 0), 0);
  return out;
}

/** rows shown for the selected chip ("" / unknown → all rows in scope) */
export function applyFilter(rows, filters, key, scope) {
  const f = key && (filters || []).find((x) => x.key === key);
  if (!rows) return rows;
  return f ? (f.unscoped ? rows : inScope(rows, scope)).filter((r) => f.test(r)) : inScope(rows, scope);
}
