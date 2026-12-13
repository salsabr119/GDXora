// Settings-screen helpers for notifications (migration 0039): defaults, list parsing, summaries.

/** the same defaults as the notification_settings columns (no row yet = these, switched off) */
export const NOTIFY_DEFAULTS = {
  enabled: false, ar_enabled: true, ar_days_before: [3], ar_days_after: [1, 7, 15, 30],
  digest_enabled: true, digest_recipients: [], expiry_enabled: true, expiry_days: [30, 14, 7, 0],
  hr_recipients: [], approvals_enabled: true, sender_name: "", reply_to: "", bcc_address: "", language: "both",
};

const AR_DIGITS = /[٠-٩۰-۹]/g;
const latin = (s) => String(s ?? "").replace(AR_DIGITS, (c) => String((c.charCodeAt(0) & 0xf) % 10));

/** "1، 7, 15 30" → { days: [1, 7, 15, 30], bad: [] } — sorted, unique, within [min, max] */
export function parseDays(input, min, max) {
  const days = new Set(), bad = [];
  for (const tok of latin(input).split(/[\s,،;]+/).filter(Boolean)) {
    const n = /^\d+$/.test(tok) ? Number(tok) : NaN;
    if (Number.isInteger(n) && n >= min && n <= max) days.add(n); else bad.push(tok);
  }
  return { days: [...days].sort((a, b) => a - b), bad };
}

const EMAIL = /^[^@\s<>,;:"()[\]\\]+@[^@\s<>,;:"()[\]\\]+\.[^@\s<>,;:"()[\]\\]+$/;
export const isEmail = (s) => EMAIL.test(String(s || ""));

/** a list typed one per line or separated by commas → { emails (lower-case, unique), bad } */
export function parseEmails(input) {
  const emails = [], bad = [];
  for (const tok of String(input ?? "").split(/[\s,،;]+/).filter(Boolean)) {
    const e = tok.toLowerCase();
    if (!isEmail(e)) bad.push(tok); else if (!emails.includes(e)) emails.push(e);
  }
  return { emails, bad };
}

/** "3 days before the due date · 1, 7, 15, 30 days after" */
export function scheduleSummary(before, after, t) {
  const parts = [];
  const b = [...(before || [])].sort((x, y) => y - x), a = [...(after || [])].sort((x, y) => x - y);
  const bDays = b.filter((d) => d > 0);
  if (bDays.length) parts.push(t(`قبل الاستحقاق بـ ${bDays.join("، ")} يوم`, `${bDays.join(", ")} days before the due date`));
  if (b.includes(0)) parts.push(t("يوم الاستحقاق", "on the due date"));
  if (a.length) parts.push(t(`بعده بـ ${a.join("، ")} يوم`, `${a.join(", ")} days after`));
  return parts.length ? parts.join(" · ") : t("لا تذكيرات", "no reminders");
}
