// Formatting & small validators shared across screens.

export function money(n, lang = "ar", currency = "SAR") {
  const v = Number(n || 0);
  return new Intl.NumberFormat(lang === "ar" ? "ar-SA-u-nu-latn" : "en-SA", {
    minimumFractionDigits: 2, maximumFractionDigits: 2,
  }).format(v) + (currency ? ` ${currency === "SAR" ? (lang === "ar" ? "ر.س" : "SAR") : currency}` : "");
}

export const num = (n, d = 2) => Number(n || 0).toFixed(d);

export function date(d, lang = "ar") {
  if (!d) return "—";
  try {
    return new Intl.DateTimeFormat(lang === "ar" ? "ar-SA-u-ca-gregory-nu-latn" : "en-GB",
      { year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date(d));
  } catch { return String(d); }
}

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
