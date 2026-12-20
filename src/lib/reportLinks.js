// A report opened from a link (e.g. a dashboard alert «يحتاج انتباهك») starts on the link's filters:
//   /reports/expiry?days=30&docs=ids&from=documents_expiring
// Only known filter keys with a valid value are taken; `from` names the alert, so the report can say
// «من تنبيه: خلال 30 يوماً» while the filters are still the alert's.

/**
 * @param filters [{ key, type, default(), options?: [{ id }] }]
 * @param query   the hash query ("days=30&from=…", URLSearchParams or a full hash "#/reports/x?days=30")
 * @returns { values, linked, from } — values: every filter's start value; linked: the ones the link set
 */
export function filtersFromLink(filters, query) {
  const q = query instanceof URLSearchParams ? query : new URLSearchParams(String(query || "").split("?")[1] ?? String(query || ""));
  const values = {}, linked = {};
  for (const f of filters || []) {
    const v = q.get(f.key);
    const ok = v !== null && v !== "" && (f.type !== "select" || (f.options || []).some((o) => String(o.id) === v))
      && (f.type !== "date" || /^\d{4}-\d{2}-\d{2}$/.test(v));
    values[f.key] = ok ? v : f.default();
    if (ok) linked[f.key] = v;
  }
  return { values, linked, from: q.get("from") || null };
}

/** the link's note stays while every filter the link set still has the link's value */
export const linkStillApplies = (link, current) =>
  !!link?.from && Object.keys(link.linked || {}).length > 0 && Object.entries(link.linked).every(([k, v]) => String(current?.[k]) === v);
