// «يحتاج انتباهك» (needs your attention): rows come from attention_items() in Postgres
// (rules and permissions live there). These helpers only order and present them.

export const ATTENTION_RANK = { danger: 0, warning: 1, info: 2 };
// red / amber / blue; anything else grey
export const ATTENTION_CLASS = { danger: "bad", warning: "warn", info: "note" };
export const BELL_MAX = 8;

export const attentionClass = (severity) => ATTENTION_CLASS[severity] || "grey";

/** stable sort: danger, warning, info, then anything else (the server order is kept within a severity) */
export const sortAttention = (rows) =>
  (rows || []).map((r, i) => [r, i])
    .sort(([a, i], [b, j]) => (ATTENTION_RANK[a.severity] ?? 9) - (ATTENTION_RANK[b.severity] ?? 9) || i - j)
    .map(([r]) => r);

export const attentionTitle = (row, lang = "ar") => (lang === "en" && row?.title_en) || row?.title_ar || "";

/** "توزيع ›" / "Allocate ›"; no action → "فتح ›" / "Open ›" */
export function attentionAction(row, lang = "ar") {
  const label = (lang === "en" ? row?.action_en || row?.action_ar : row?.action_ar) || (lang === "en" ? "Open" : "فتح");
  return `${label} ›`;
}

/** the bell's badge: nothing for 0, "9+" above nine */
export function bellBadge(n) {
  const v = Number(n) || 0;
  if (v <= 0) return "";
  return v > 9 ? "9+" : String(v);
}

/** the bell's dropdown: at most `max` rows (most severe first) and whether more exist */
export function bellItems(rows, max = BELL_MAX) {
  const all = sortAttention(rows);
  return { shown: all.slice(0, max), more: Math.max(0, all.length - max) };
}

/** app route of a row → hash link; anything that is not an in-app path falls back to the dashboard */
export const attentionHref = (row) => `#${typeof row?.link === "string" && row.link.startsWith("/") && !row.link.startsWith("//") ? row.link : "/"}`;

/** show the amount only when there is one (counts-only rows have none) */
export const hasAmount = (row) => row?.amount !== null && row?.amount !== undefined && row?.amount !== "" && Number(row.amount) !== 0
  && Number.isFinite(Number(row.amount));
