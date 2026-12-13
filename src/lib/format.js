// Formatting & small validators shared across screens.

export function money(n, lang = "ar", currency = "SAR") {
  const v = Number(n || 0);
  return new Intl.NumberFormat(lang === "ar" ? "ar-SA-u-nu-latn" : "en-SA", {
    minimumFractionDigits: 2, maximumFractionDigits: 2,
  }).format(v) + (currency ? ` ${currency === "SAR" ? (lang === "ar" ? "ر.س" : "SAR") : currency}` : "");
}

export const num = (n, d = 2) => Number(n || 0).toFixed(d);

/**
 * The one display format for dates, in both languages: DD-MM-YYYY with Latin digits.
 * A plain date ("2026-03-05") is shown as is — no time-zone shift; an instant (timestamp / Date)
 * is shown as its calendar day in Riyadh. Empty → "—"; something unreadable is shown unchanged.
 * plainDate() is the bare text (file names, spreadsheets); fmtDate() wraps it in Unicode
 * left-to-right isolates so that inside Arabic text the bidi algorithm does not reorder the
 * hyphen-separated parts ("05-03-2026" would otherwise read "2026-03-05").
 */
export function plainDate(d) {
  if (d === null || d === undefined || d === "") return "—";
  const s = typeof d === "string" ? d.trim() : "";
  let ymd = /^\d{4}-\d{2}-\d{2}$/.test(s) ? s : null;
  if (!ymd) {
    const at = d instanceof Date ? d : new Date(s || d);
    if (Number.isNaN(at.getTime())) return String(d);
    ymd = localDate(at);
  }
  const [y, m, day] = ymd.split("-");
  return `${day}-${m}-${y}`;
}
export const ltr = (s) => `\u2066${s}\u2069`;        // LRI … PDI
export const fmtDate = (d) => { const s = plainDate(d); return s === "—" ? s : ltr(s); };
/** date + time "DD-MM-YYYY HH:mm" (Riyadh) — audit trails, approvals */
export function fmtDateTime(d) {
  if (d === null || d === undefined || d === "") return "—";
  const at = d instanceof Date ? d : new Date(d);
  if (Number.isNaN(at.getTime())) return String(d);
  const [ymd, hm] = localStamp(at).split(" ");
  return ltr(`${plainDate(ymd)} ${hm}`);
}
/** kept for older callers: the language no longer changes the format */
export const date = (d) => fmtDate(d);

/** the app's business time zone: every company is in Saudi Arabia (UTC+3, no daylight saving) */
export const APP_TZ = "Asia/Riyadh";
const _ymdHm = new Intl.DateTimeFormat("en-CA", {
  timeZone: APP_TZ, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23",
});
const _parts = (at) => Object.fromEntries(_ymdHm.formatToParts(at).map((p) => [p.type, p.value]));
/** calendar date "YYYY-MM-DD" of an instant in Riyadh (not UTC: 00:00–03:00 Riyadh is still "yesterday" in UTC) */
export function localDate(at = new Date()) {
  const p = _parts(at);
  return `${p.year}-${p.month}-${p.day}`;
}
/** "YYYY-MM-DD HH:mm" in Riyadh — labels and stamps */
export function localStamp(at = new Date()) {
  const p = _parts(at);
  return `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}`;
}
/** today's date in Riyadh, "YYYY-MM-DD" (takes no arguments: used as a callback, e.g. filter defaults) */
export const today = () => localDate(new Date());

/** Saudi VAT number: 15 digits, starts and ends with 3 */
export const isVatNumber = (v) => /^3\d{13}3$/.test(String(v || ""));
/** Saudi IBAN: SA + 22 digits */
export const isSaIban = (v) => /^SA\d{22}$/.test(String(v || "").replace(/\s/g, ""));

/** CSV with UTF-8 BOM so Excel opens Arabic correctly */
export function downloadCsv(filename, rows, columns) {
  const esc = (v) => {
    const s = v === null || v === undefined ? "" : String(v);
    return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  const head = columns.map((c) => esc(c.label)).join(",");
  const body = rows.map((r) => columns.map((c) => esc(typeof c.value === "function" ? c.value(r) : r[c.key])).join(",")).join("\n");
  const blob = new Blob(["﻿" + head + "\n" + body], { type: "text/csv;charset=utf-8" });
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob);
  a.download = filename;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}

/**
 * Text that goes with a shared document PDF (share sheet: WhatsApp, e-mail…), in the user's language:
 * "<title> <number> — <company> — <amount>". `title` is { ar, en } (InvoiceDocument TITLES); `org` is the
 * identity printed on the document (legal name, else the Arabic / English trade name).
 */
export function shareText({ title, number, org, total, lang = "ar" }) {
  const head = [lang === "ar" ? title?.ar : (title?.en || title?.ar), number].filter(Boolean).join(" ");
  const name = org?.legal_name || (lang === "ar" ? org?.name_ar : (org?.name_en || org?.name_ar));
  return { title: head, text: [head, name, money(total, lang)].filter(Boolean).join(" — ") };
}
