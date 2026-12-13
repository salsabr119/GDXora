// Project health warnings (computed in Postgres by project_health / projects_health_summary):
// ordering, short badge labels for the projects list, and the project-page tab each action opens.

export const SEVERITY_RANK = { danger: 0, warning: 1, info: 2 };
export const SEVERITY_CLASS = { danger: "bad", warning: "warn", info: "note" };

export const sortHealth = (rows) =>
  [...(rows || [])].sort((a, b) => (SEVERITY_RANK[a.severity] ?? 9) - (SEVERITY_RANK[b.severity] ?? 9));

/** 454250 → "454,250" (whole riyals, Latin digits) */
export const compact = (n) => Math.round(Number(n || 0)).toLocaleString("en-US");

/** action key → project-page tab and button label; `alt` = a second button that opens another screen (shown with its permission) */
export const HEALTH_ACTIONS = {
  review_boq:      { tab: "boq",       ar: "مراجعة البنود",      en: "Review items" },
  add_boq:         { tab: "boq",       ar: "إضافة البنود",       en: "Add items" },
  review_billings: { tab: "billings",  ar: "مراجعة المستخلصات",  en: "Review billings" },
  collect:         { tab: "invoices",  ar: "عرض الفواتير",       en: "View invoices" },
  review_budget:   { tab: "budget",    ar: "مراجعة الميزانية",   en: "Review budget" },
  record_cost:     { tab: "bills",     ar: "تحميل التكاليف",     en: "Record costs",
                     alt: { path: "/payroll/allocations", perm: "payroll.view", ar: "توزيع التكاليف", en: "Allocate payroll" } },
  retention:       { tab: "retention", ar: "المحتجزات",          en: "Retention" },
  bill_progress:   { tab: "billings",  ar: "مستخلص من الإنجاز",  en: "Bill the progress" },
};

/** short label for a warning badge on the projects list */
export function healthBadge(h, lang = "ar") {
  const ar = lang !== "en";
  const a = compact(h.amount);
  switch (h.code) {
    case "boq_missing":           return ar ? "بلا جدول كميات" : "No BOQ";
    case "boq_over_contract":     return ar ? "الكميات تتجاوز العقد" : "BOQ over contract";
    case "boq_under_contract":    return ar ? "الكميات أقل من العقد" : "BOQ under contract";
    case "billed_over_boq":       return ar ? "المفوتر يتجاوز الكميات" : "Billed over BOQ";
    case "billed_over_completed": return ar ? "فواتير خارج المستخلصات" : "Billed over certified";
    case "billed_over_contract":  return ar ? "المفوتر يتجاوز العقد" : "Billed over contract";
    case "invoices_overdue":      return ar ? `مستحق ${a}` : `Overdue ${a}`;
    case "budget_exceeded":       return ar ? "تجاوز الميزانية" : "Over budget";
    case "budget_near_limit":     return ar ? "قارب الميزانية" : "Near budget";
    case "no_cost_recorded":      return ar ? "بلا تكاليف" : "No costs";
    case "retention_held":        return ar ? `محتجزات ${a}` : `Retention ${a}`;
    case "unbilled_progress":     return ar ? `إنجاز غير مفوتر ${a}` : `Unbilled work ${a}`;
    default:                      return h.code;
  }
}
