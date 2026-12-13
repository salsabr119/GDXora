// Mobile helpers (pure): how a Table row becomes a card, how a totals row
// becomes a summary card, and which bottom-bar tabs a user sees.
import { isActive } from "./sidenav.js";

/** width under which tables turn into cards and the bottom bar appears (keep in step with styles.css) */
export const NARROW_QUERY = "(max-width: 640px)";

/** label/value pairs shown on a card before «المزيد» */
export const MAX_CARD_FIELDS = 4;

const isNumeric = (c) => c.type === "money" || c.type === "num" || !!c.n;

/** a column that holds a status badge (used as the card's corner badge when no column says `badge`) */
export function isStatusColumn(c) {
  return c.type === "badge" || /(^|_)status$/.test(String(c.key || "")) || c.key === "state";
}

/**
 * Card layout from table columns. Optional hints on a column:
 *   primary      — card title (default: the first column with a label)
 *   caption      — small line above the title (e.g. a document number)
 *   secondary    — sub-line under the title
 *   badge        — top corner (default: the first status-like column)
 *   mobileWide   — full-width block without a label (e.g. a progress bar, warning chips)
 *   hideOnMobile — not shown on the card
 *   mobileLabel  — label on the card instead of the column label
 * Everything else becomes label/value pairs: the first `max` are shown, the rest behind «المزيد».
 * Columns without a label (buttons, flags) go to `extra`, shown at the bottom of the card.
 */
export function cardLayout(columns, max = MAX_CARD_FIELDS) {
  const cols = (columns || []).filter((c) => c && !c.hideOnMobile);
  const used = new Set();
  const take = (c) => { if (c) used.add(c); return c || null; };

  const title = take(cols.find((c) => c.primary) || cols.find((c) => c.label && !c.badge && !c.caption && !c.secondary && !c.mobileWide));
  const captions = cols.filter((c) => c.caption && !used.has(c)).map(take);
  const badge = take(cols.find((c) => c.badge && !used.has(c))
    || (cols.some((c) => c.badge) ? null : cols.find((c) => !used.has(c) && !c.caption && !c.secondary && !c.mobileWide && isStatusColumn(c))));
  const secondary = cols.filter((c) => c.secondary && !used.has(c)).map(take);
  const wide = cols.filter((c) => c.mobileWide && !used.has(c)).map(take);
  const rest = cols.filter((c) => !used.has(c));
  const fields = rest.filter((c) => c.label || c.mobileLabel);
  const extra = rest.filter((c) => !c.label && !c.mobileLabel);
  return {
    title, captions, badge, secondary, wide, extra,
    fields: fields.slice(0, max), more: fields.slice(max),
  };
}

/** label shown on a card for a column */
export const cardLabel = (c) => c.mobileLabel || c.label;

/** numeric columns line their values up at the end of the card */
export const numericColumn = isNumeric;

/**
 * Totals row → summary card. `cells` are the footer cells in order, each `{ span }` (colSpan, default 1).
 * Returns, per cell, `{ title: true }` for a caption cell (first cell, or one spanning several columns)
 * or `{ column }` for the column it sits under.
 */
export function footerLayout(cells, columns) {
  let at = 0;
  return (cells || []).map((cell, i) => {
    const span = Math.max(1, Number(cell?.span) || 1);
    const column = (columns || [])[at] || null;
    at += span;
    if (i === 0 || span > 1 || !column) return { title: true };
    return { column };
  });
}

/** bottom bar: fixed tabs (shown only when the user's sidebar has that page) + «المزيد» that opens the sidebar */
export const BOTTOM_TABS = [
  { path: "/", label: ["الرئيسية", "Home"], icon: "home" },
  { path: "/sales/invoices", label: ["الفواتير", "Invoices"], icon: "invoice" },
  { path: "/projects", label: ["المشاريع", "Projects"], icon: "building" },
];

/**
 * Bottom-bar tabs for the visible sidebar groups (already filtered by permission and module, as in App)
 * → [{ path, label, icon, active }]. The home tab is active only on the dashboard itself.
 */
export function bottomTabs(groups, path) {
  const visible = new Set((groups || []).flatMap((g) => (g.items || []).map((i) => i.path)));
  return BOTTOM_TABS.filter((b) => visible.has(b.path))
    .map((b) => ({ ...b, active: isActive(b.path, path) }));
}

/** the sidebar item whose page (or a detail page under it) is open — its label is the mobile top-bar title */
export function currentNavItem(groups, path) {
  let best = null;
  for (const g of groups || []) for (const i of g.items || []) {
    if (isActive(i.path, path) && (!best || i.path.length > best.path.length)) best = i;
  }
  return best;
}
