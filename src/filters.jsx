// Filter chips above a list: «الكل · 12 | مسودة · 3 | مُصدرة · 9 …».
// The chosen chip is kept in the hash query (?status=…) so a link can open the list already filtered.
import { useMemo, useState } from "react";
import { useApp, replacePath } from "./ui.jsx";
import { applyFilter, countFilters, selectedFilter, withParam } from "./lib/filters.js";

/**
 * filters: [{ key, label, test(row), kind? }] — kind "bad" paints a non-zero chip red (e.g. overdue).
 * counts: { all, [key]: n } from countFilters().
 */
export function FilterChips({ filters, counts, value, onChange }) {
  const { t } = useApp();
  const chip = (key, label, n, kind) => (
    <button key={key || "all"} type="button" aria-pressed={value === key}
            className={`chip ${value === key ? "on" : ""} ${kind && n > 0 ? kind : ""} ${n ? "" : "zero"}`}
            onClick={() => onChange(key)}>
      {label}{(n > 0 || !key) && <span className="chip-n"> · {n}</span>}
    </button>
  );
  return (
    <div className="chips" role="group" aria-label={t("تصفية", "Filter")}>
      {chip("", t("الكل", "All"), counts.all)}
      {filters.map((f) => chip(f.key, f.label, counts[f.key] || 0, f.kind))}
    </div>
  );
}

/**
 * Filter state for a list: rows → { rows (filtered), bar (chips, or null while there is nothing to filter),
 * (options.scope: rows shown by default — see lib/filters.js; a chip with `unscoped: true` shows every row)
 * empty(base) → the empty state to show (a «no results for this filter» one when the chip hid everything) }.
 */
export function useListFilter(rows, filters, { param = "status", scope } = {}) {
  const { t } = useApp();
  const [key, setKeyState] = useState(() => selectedFilter(window.location.hash, filters, param));
  const setKey = (k) => {
    setKeyState(k);
    replacePath(withParam(window.location.hash, param, k));
  };
  const counts = useMemo(() => countFilters(rows, filters, scope), [rows, filters, scope]);
  const shown = useMemo(() => applyFilter(rows, filters, key, scope), [rows, filters, key, scope]);
  const bar = filters?.length > 0 && (rows?.length > 0 || key)
    ? <FilterChips filters={filters} counts={counts} value={key} onChange={setKey} /> : null;
  const empty = (base) => (key && rows?.length
    ? { title: t("لا نتائج لهذا الفلتر", "No results for this filter"),
        hint: t("لا توجد سجلات بهذه الحالة الآن.", "Nothing has this status right now."),
        action: { label: t("عرض الكل", "Show all"), onClick: () => setKey("") } }
    : base);
  return { key, setKey, rows: shown, bar, empty, counts };
}
