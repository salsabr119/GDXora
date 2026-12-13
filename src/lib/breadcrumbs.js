// Breadcrumb trail above page titles, derived from the sidebar registry (NAV) and the detail routes:
//   list page   → group › list
//   detail page → group › list (link) › record (the record label comes from the page itself)

function matches(pattern, path) {
  const a = pattern.split("/").filter(Boolean);
  const b = path.split("/").filter(Boolean);
  return a.length === b.length && a.every((s, i) => s.startsWith(":") || s === b[i]);
}
const staticPrefix = (pattern) => {
  const parts = [];
  for (const s of pattern.split("/").filter(Boolean)) { if (s.startsWith(":")) break; parts.push(s); }
  return `/${parts.join("/")}`;
};
const isUnder = (prefix, path) => prefix === "/" ? path === "/" : path === prefix || path.startsWith(`${prefix}/`);

/**
 * @param path  current hash path, may carry a query ("/sales/invoices?status=overdue")
 * @param nav   [{ group: [ar, en], items: [{ path, label: [ar, en] }] }]
 * @param details [{ path }] detail route patterns
 * @returns { trail: [{ label, path|null }], detail: boolean } — empty trail on the dashboard or an unknown page
 */
export function crumbsFor(path, nav, details, lang = "ar") {
  const p = String(path || "/").split("?")[0] || "/";
  const pick = (pair) => (Array.isArray(pair) ? pair[lang === "en" ? 1 : 0] ?? pair[0] : pair);
  const none = { trail: [], detail: false };
  if (p === "/") return none;
  let item = null, group = null, detail = false;
  for (const g of nav || []) for (const i of g.items || []) if (!item && matches(i.path, p)) { item = i; group = g; }
  if (!item) {
    const route = (details || []).find((r) => matches(r.path, p));
    if (!route) return none;
    const prefix = staticPrefix(route.path);
    let best = null;
    for (const g of nav || []) for (const i of g.items || []) {
      if (i.path === "/" || !isUnder(i.path, prefix)) continue;   // the list a record lives under
      if (!best || i.path.length > best.i.path.length) best = { i, g };
    }
    if (!best) return none;
    item = best.i; group = best.g; detail = true;
  }
  const first = group.items?.[0]?.path;
  const trail = [
    { label: pick(group.group), path: first && first !== p ? first : null },
    { label: pick(item.label), path: detail ? item.path : null },
  ];
  return { trail, detail };
}
