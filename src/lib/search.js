// Global search (top bar / Ctrl K) — pure helpers: normalisation, page matching,
// grouping, keyboard handling and the "recently opened" list.
import { toLatinDigits } from "./password.js";

/** same rules as ar_norm() in the database: case, digits, tashkeel/tatweel, أ/إ/آ→ا, ة→ه, ى→ي */
export function arNorm(s) {
  return toLatinDigits(String(s ?? ""))
    .replace(/[ً-ٰٟـ]/g, "")
    .replace(/[أإآٱ]/g, "ا").replace(/ة/g, "ه").replace(/[ىی]/g, "ي")
    .toLowerCase().replace(/\s+/g, " ").trim();
}

/** record kinds in display order: label [ar, en] and icon name */
export const KINDS = {
  page:             { label: ["الصفحات", "Pages"], icon: "page" },
  invoice:          { label: ["الفواتير", "Invoices"], icon: "invoice" },
  quotation:        { label: ["عروض الأسعار", "Quotations"], icon: "quote" },
  customer:         { label: ["العملاء", "Customers"], icon: "people" },
  project:          { label: ["المشاريع", "Projects"], icon: "building" },
  progress_billing: { label: ["المستخلصات", "Progress billings"], icon: "building" },
  bill:             { label: ["فواتير الموردين", "Vendor bills"], icon: "wallet" },
  vendor:           { label: ["الموردون", "Vendors"], icon: "wallet" },
  journal:          { label: ["القيود اليومية", "Journal entries"], icon: "ledger" },
  employee:         { label: ["الموظفون", "Employees"], icon: "people" },
  payroll_run:      { label: ["مسيّرات الرواتب", "Payroll runs"], icon: "payroll" },
  recent:           { label: ["فُتحت مؤخراً", "Recently opened"], icon: "clock" },
};

/**
 * sidebar pages (already filtered by permission/module, as App passes them) whose
 * label (either language) or group contains every word of the query
 */
export function matchPages(groups, query, limit = 6) {
  const words = arNorm(query).split(" ").filter(Boolean);
  if (!words.length) return [];
  const out = [];
  for (const g of groups || []) {
    for (const i of g.items || []) {
      const label = arNorm(`${i.label[0]} ${i.label[1] || ""}`);
      const hay = `${label} ${arNorm(`${g.group[0]} ${g.group[1] || ""}`)}`;
      if (!words.every((w) => hay.includes(w))) continue;
      // label starting with the query first, then label containing it, then group-only matches
      const q = words.join(" ");
      const score = label.startsWith(q) || label.split(" ").some((x) => x.startsWith(q)) ? 0 : words.every((w) => label.includes(w)) ? 1 : 2;
      out.push({ kind: "page", id: i.path, link: i.path, label: i.label, group: g.group, score });
    }
  }
  return out.sort((a, b) => a.score - b.score).slice(0, limit);
}

/**
 * results → [{ kind, items }] in the order they are shown: record kinds ordered by
 * their best rank (an exact number match comes first), pages after the records
 */
export function groupResults(rows, pages = []) {
  const by = new Map();
  for (const r of rows || []) {
    if (!by.has(r.kind)) by.set(r.kind, []);
    by.get(r.kind).push(r);
  }
  const order = Object.keys(KINDS);
  const groups = [...by.entries()].map(([kind, items]) => ({
    kind, items: [...items].sort((a, b) => Number(b.rank) - Number(a.rank)),
    best: Math.max(...items.map((i) => Number(i.rank) || 0)),
  }));
  groups.sort((a, b) => b.best - a.best || order.indexOf(a.kind) - order.indexOf(b.kind));
  const out = groups.map(({ kind, items }) => ({ kind, items }));
  if (pages.length) out.push({ kind: "page", items: pages });
  return out;
}

/** the grouped items as one list (keyboard order) */
export const flatten = (groups) => groups.flatMap((g) => g.items);

/** stable DOM id of an item, for aria-activedescendant */
export const optionId = (item) => `gs-opt-${String(item.kind)}-${String(item.id).replace(/[^\w-]/g, "_")}`;

/**
 * a key pressed in the palette → { type: "move", index } | { type: "open" } | { type: "close" } | null
 * (arrows wrap around; Home/End jump; nothing happens with an empty list)
 */
export function paletteKey(key, index, count) {
  switch (key) {
    case "ArrowDown": return count ? { type: "move", index: index < 0 || index >= count - 1 ? 0 : index + 1 } : null;
    case "ArrowUp":   return count ? { type: "move", index: index <= 0 ? count - 1 : index - 1 } : null;
    case "Home":      return count ? { type: "move", index: 0 } : null;
    case "End":       return count ? { type: "move", index: count - 1 } : null;
    case "Enter":     return count && index >= 0 && index < count ? { type: "open" } : null;
    case "Escape":    return { type: "close" };
    default:          return null;
  }
}

/** is the user typing somewhere (then "/" is a character, not a shortcut) */
export function isTypingTarget(el) {
  if (!el) return false;
  const tag = String(el.tagName || "").toUpperCase();
  return tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || !!el.isContentEditable;
}

/** a key anywhere in the app that opens the palette: Ctrl+K / ⌘K, or "/" outside a field */
export function opensPalette(e) {
  const k = String(e.key || "").toLowerCase();
  if ((e.ctrlKey || e.metaKey) && !e.altKey && !e.shiftKey && (k === "k" || e.code === "KeyK")) return true;
  return e.key === "/" && !e.ctrlKey && !e.metaKey && !e.altKey && !isTypingTarget(e.target);
}

/* ── recently opened (per company, on this device) ─────────────────── */
const RECENT_MAX = 8;
const recentKey = (org) => `gdx_recent_${org || "none"}`;

export function loadRecent(org, storage = globalThis.localStorage) {
  try {
    const v = JSON.parse(storage?.getItem(recentKey(org)) || "[]");
    return Array.isArray(v)
      ? v.filter((x) => x && typeof x.link === "string" && x.link.startsWith("/") && typeof x.kind === "string").slice(0, RECENT_MAX)
      : [];
  } catch { return []; }
}

/** put an opened item first (no duplicates, at most 8) and return the new list */
export function pushRecent(org, item, storage = globalThis.localStorage) {
  const keep = { kind: item.kind, id: item.id, link: item.link, title: item.title, subtitle: item.subtitle, label: item.label };
  const next = [keep, ...loadRecent(org, storage).filter((x) => x.link !== keep.link)].slice(0, RECENT_MAX);
  try { storage?.setItem(recentKey(org), JSON.stringify(next)); } catch { /* private mode etc. */ }
  return next;
}

/** recent items the user can still open: pages must still be in their sidebar */
export function visibleRecent(recent, groups) {
  const paths = new Set((groups || []).flatMap((g) => g.items.map((i) => i.path)));
  return (recent || []).filter((r) => r.kind !== "page" || paths.has(r.link));
}
