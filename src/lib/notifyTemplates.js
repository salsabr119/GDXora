// E-mail templates for the notification outbox (migration 0039). Isomorphic: the
// sender (api/cron/notifications.js) renders with it, the settings screen previews
// with it. No templating library: each kind builds a small block model per language
// ({ title, greeting, paras, facts, items, action, note }), then one layout turns it
// into plain text and into RTL / LTR HTML. Every value that comes from data
// (customer, company, employee names, labels…) is escaped in the HTML.
import { plainDate } from "./format.js";

export function escapeHtml(v) {
  return String(v ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
}

/** 1234.5 → "1,234.50" (Latin digits in both languages, as the rest of the app) */
export function amount(n) {
  return Number(n || 0).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
}
const cur = (c, lang) => (!c || c === "SAR" ? (lang === "ar" ? "ر.س" : "SAR") : c);
const moneyText = (n, c, lang) => `${amount(n)} ${cur(c, lang)}`;
const d = (x) => plainDate(x);
const nameOf = (o, lang) => (lang === "en" ? o?.name_en || o?.name_ar : o?.name_ar || o?.name_en) || "";

/** an absolute link into the app, or null (only http(s) bases, only app-relative paths) */
export function appLink(appUrl, path) {
  if (!appUrl || !/^https?:\/\/[^\s"'<>]+$/i.test(appUrl) || !path || !String(path).startsWith("/")) return null;
  return `${appUrl.replace(/\/+$/, "")}/#${path}`;
}

const DOCS = {
  id: ["الهوية / الإقامة", "ID / iqama"],
  passport: ["جواز السفر", "Passport"],
  contract: ["عقد العمل", "Employment contract"],
  ajeer: ["عقد العمالة المؤقتة (أجير)", "Temporary-worker (Ajeer) contract"],
};
const SEV = { danger: ["عاجل", "Urgent"], warning: ["تنبيه", "Warning"], info: ["للعلم", "Info"] };

// ── per kind: { ar, en } block models ─────────────────────────────────────
function arReminder(data, lang) {
  const inv = data.invoice || {}, org = data.org || {}, ar = lang === "ar";
  const company = nameOf(org, lang), customer = nameOf(data.customer, lang);
  const late = Number(data.days_overdue || 0), bal = moneyText(inv.balance, inv.currency, lang);
  const status = late > 0
    ? (ar ? `كان موعد سدادها ${d(inv.due_date)}، أي أنها متأخرة ${late} يوماً` : `It was due on ${d(inv.due_date)} and is now ${late} day${late === 1 ? "" : "s"} overdue`)
    : late === 0
      ? (ar ? `يحلّ موعد سدادها اليوم ${d(inv.due_date)}` : `It is due today, ${d(inv.due_date)}`)
      : (ar ? `ويحلّ موعد سدادها في ${d(inv.due_date)} (بعد ${-late} يوماً)` : `It is due on ${d(inv.due_date)} (in ${-late} day${late === -1 ? "" : "s"})`);
  const bank = org.iban ? [[ar ? "البنك" : "Bank", org.bank_name || "—"], [ar ? "الآيبان" : "IBAN", org.iban]] : [];
  return ar ? {
    subject: late > 0 ? `تذكير بسداد الفاتورة رقم ${inv.number} — متأخرة ${late} يوماً` : `تذكير بسداد الفاتورة رقم ${inv.number}`,
    title: "تذكير بالسداد",
    greeting: `السادة ${customer} المحترمين،`,
    paras: [
      "تحية طيبة وبعد،",
      `نودّ تذكيركم بلطف بأن الفاتورة رقم ${inv.number} بتاريخ ${d(inv.issue_date)} عليها مبلغ مستحق قدره ${bal}. ${status}.`,
      org.iban ? "نرجو التكرم بالسداد بالتحويل إلى حسابنا الموضح أدناه، مع ذكر رقم الفاتورة في وصف التحويل." : "نرجو التكرم بترتيب السداد في أقرب فرصة.",
      "إذا كنتم قد سددتم المبلغ فنرجو تجاهل هذه الرسالة، ولكم جزيل الشكر.",
    ],
    facts: [["رقم الفاتورة", inv.number], ["تاريخ الفاتورة", d(inv.issue_date)], ["تاريخ الاستحقاق", d(inv.due_date)],
            ["المبلغ المستحق", bal], ...(late > 0 ? [["أيام التأخير", String(late)]] : []), ...bank],
    sign: `مع التحية،\n${company}${org.phone ? `\nهاتف: ${org.phone}` : ""}`,
    note: `لإيقاف رسائل التذكير هذه، ردّوا على هذه الرسالة بكلمة «إيقاف» أو تواصلوا مع ${company}، وسنوقفها.`,
  } : {
    subject: late > 0 ? `Payment reminder: invoice ${inv.number} is ${late} days overdue` : `Payment reminder: invoice ${inv.number}`,
    title: "Payment reminder",
    greeting: `Dear ${customer},`,
    paras: [
      `This is a friendly reminder that invoice ${inv.number} dated ${d(inv.issue_date)} has an outstanding balance of ${bal}. ${status}.`,
      org.iban ? "Please transfer the amount to the account below, quoting the invoice number." : "We would be grateful if you could arrange payment at your earliest convenience.",
      "If you have already paid, please disregard this message — thank you.",
    ],
    facts: [["Invoice no.", inv.number], ["Invoice date", d(inv.issue_date)], ["Due date", d(inv.due_date)],
            ["Amount due", bal], ...(late > 0 ? [["Days overdue", String(late)]] : []), ...bank],
    sign: `Kind regards,\n${company}${org.phone ? `\nTel: ${org.phone}` : ""}`,
    note: `To stop these reminders, reply with "STOP" or contact ${company} and we will turn them off.`,
  };
}

function digest(data, lang, appUrl) {
  const ar = lang === "ar", company = nameOf(data.org, lang), items = data.items || [];
  return {
    subject: ar ? `ملخص اليوم ${d(data.as_of)} — ${company}: ${items.length} بنود تحتاج انتباهك` : `Daily summary ${d(data.as_of)} — ${company}: ${items.length} items need attention`,
    title: ar ? "يحتاج انتباهك" : "Needs your attention",
    paras: [ar ? `ملخص ${company} ليوم ${d(data.as_of)}:` : `${company} — summary for ${d(data.as_of)}:`],
    items: items.map((x) => ({
      tag: (SEV[x.severity] || SEV.info)[ar ? 0 : 1], severity: x.severity,
      text: (ar ? x.title_ar : x.title_en || x.title_ar) || "",
      sub: x.amount != null ? moneyText(x.amount, data.org?.currency, lang) : null,
      href: appLink(appUrl, x.link),
    })),
    action: appLink(appUrl, "/") && { label: ar ? "فتح GDXora" : "Open GDXora", href: appLink(appUrl, "/") },
    note: ar ? "تصلك هذه الرسالة لأنك ضمن مستلمي الملخص اليومي في إعدادات الإشعارات." : "You receive this because you are a daily-summary recipient in the notification settings.",
  };
}

function docExpiry(data, lang, appUrl) {
  const ar = lang === "ar", p = data.person || {}, doc = (DOCS[data.doc] || [data.doc, data.doc])[ar ? 0 : 1];
  const left = Number(data.days_left || 0), who = nameOf(p, lang) + (p.code ? ` (${p.code})` : "");
  const when = left > 0 ? (ar ? `ينتهي في ${d(data.expiry_date)} — بعد ${left} يوماً` : `expires on ${d(data.expiry_date)} — in ${left} day${left === 1 ? "" : "s"}`)
    : left === 0 ? (ar ? `ينتهي اليوم ${d(data.expiry_date)}` : `expires today, ${d(data.expiry_date)}`)
      : (ar ? `انتهى في ${d(data.expiry_date)}` : `expired on ${d(data.expiry_date)}`);
  return {
    subject: ar ? `تنبيه انتهاء: ${doc} — ${who}` : `Expiry alert: ${doc} — ${who}`,
    title: ar ? "تنبيه انتهاء وثيقة" : "Document expiry alert",
    paras: [ar ? `${doc} الخاص بـ ${who} ${when}.` : `The ${doc.toLowerCase()} of ${who} ${when}.`,
            ar ? "يرجى البدء بإجراءات التجديد في الوقت المناسب." : "Please start the renewal in good time."],
    facts: [[ar ? "الوثيقة" : "Document", doc], [ar ? "الاسم" : "Name", who], [ar ? "تاريخ الانتهاء" : "Expiry date", d(data.expiry_date)]],
    action: appLink(appUrl, data.link) && { label: ar ? "فتح السجل" : "Open the record", href: appLink(appUrl, data.link) },
    note: ar ? "تصلك هذه الرسالة لأنك ضمن مستلمي تنبيهات الموارد البشرية." : "You receive this because you are an HR alert recipient.",
  };
}

function approvalRequest(data, lang, appUrl) {
  const ar = lang === "ar", step = (ar ? data.step_name_ar : data.step_name_en || data.step_name_ar) || "";
  const amt = data.amount != null ? moneyText(data.amount, data.org?.currency, lang) : null;
  return {
    subject: ar ? `طلب اعتماد: ${data.doc_label}` : `Approval request: ${data.doc_label}`,
    title: ar ? "طلب اعتماد بانتظارك" : "An approval is waiting for you",
    paras: [ar ? `قدّم ${data.submitted_name || "أحد المستخدمين"} «${data.doc_label}» للاعتماد، وخطوة «${step}» بانتظار قرارك.`
               : `${data.submitted_name || "A user"} submitted "${data.doc_label}" for approval; the step "${step}" is waiting for your decision.`],
    facts: [[ar ? "المستند" : "Document", data.doc_label], ...(amt ? [[ar ? "المبلغ" : "Amount", amt]] : []),
            [ar ? "تاريخ التقديم" : "Submitted", d(data.submitted_at)], ...(data.note ? [[ar ? "ملاحظة" : "Note", data.note]] : [])],
    action: appLink(appUrl, data.link || "/approvals") && { label: ar ? "فتح الاعتمادات" : "Open approvals", href: appLink(appUrl, data.link || "/approvals") },
  };
}

// employee portal (0048): the decision on the employee's own request
function essDecision(data, lang, appUrl) {
  const ar = lang === "ar", ok = data.status === "approved";
  const st = ok ? (ar ? "تمت الموافقة" : "approved") : (ar ? "مرفوض" : "rejected");
  return {
    subject: ar ? `${data.request_label}: ${st}` : `${data.request_label}: ${st}`,
    title: ar ? (ok ? "تمت الموافقة على طلبك" : "رُفض طلبك") : (ok ? "Your request was approved" : "Your request was rejected"),
    greeting: data.employee_name ? (ar ? `مرحباً ${data.employee_name}،` : `Hello ${data.employee_name},`) : null,
    paras: [ar ? `صدر القرار على «${data.request_label}»: ${st}.` : `A decision was made on "${data.request_label}": ${st}.`],
    facts: [...(data.note ? [[ar ? "ملاحظة" : "Note", data.note]] : [])],
    action: appLink(appUrl, data.link || "/me/requests") && { label: ar ? "فتح بوابة الموظف" : "Open the employee portal", href: appLink(appUrl, data.link || "/me/requests") },
  };
}

// letters (0051): a chamber-attested letter moved a step (sent to the chamber / attested)
const ATTEST_LABEL = {
  awaiting: ["صدر — بانتظار التصديق", "issued — awaiting attestation"],
  sent: ["أُرسل للغرفة التجارية", "sent to the chamber of commerce"],
  attested: ["تم التصديق — النسخة المصدّقة جاهزة للتنزيل", "attested — the attested copy is ready to download"],
};
function essLetterAttest(data, lang, appUrl) {
  const ar = lang === "ar", st = (ATTEST_LABEL[data.status] || [data.status, data.status])[ar ? 0 : 1];
  const no = data.letter_number || "";
  return {
    subject: ar ? `خطابك ${no}: ${st}` : `Your letter ${no}: ${st}`,
    title: ar ? "تحديث على تصديق خطابك" : "Your letter attestation was updated",
    greeting: data.employee_name ? (ar ? `مرحباً ${data.employee_name}،` : `Hello ${data.employee_name},`) : null,
    paras: [ar ? `حالة تصديق الخطاب ${no} من الغرفة التجارية: ${st}.` : `Chamber of commerce attestation of letter ${no}: ${st}.`],
    facts: [...(data.note ? [[ar ? "ملاحظة" : "Note", data.note]] : []),
            ...(data.expected_on && data.status !== "attested" ? [[ar ? "الموعد المتوقع" : "Expected", d(data.expected_on)]] : [])],
    action: appLink(appUrl, data.link || "/me/letters") && { label: ar ? "فتح الخطاب" : "Open the letter", href: appLink(appUrl, data.link || "/me/letters") },
  };
}

function testMessage(data, lang) {
  const ar = lang === "ar", company = nameOf(data.org, lang);
  return {
    subject: ar ? `رسالة تجريبية من GDXora — ${company}` : `GDXora test message — ${company}`,
    title: ar ? "رسالة تجريبية" : "Test message",
    paras: [ar ? `مرحباً ${data.user_name || ""}، إذا وصلتك هذه الرسالة فإعدادات البريد لشركة ${company} تعمل.`
               : `Hello ${data.user_name || ""}, if you can read this, e-mail delivery for ${company} works.`],
  };
}

const KINDS = { ar_reminder: arReminder, digest, doc_expiry: docExpiry, approval_request: approvalRequest, ess_decision: essDecision, ess_letter_attest: essLetterAttest, test: testMessage };

// ── layout ────────────────────────────────────────────────────────────────
function toText(b) {
  const out = [];
  if (b.title) out.push(b.title, "");
  if (b.greeting) out.push(b.greeting, "");
  for (const p of b.paras || []) out.push(p, "");
  if (b.facts?.length) { for (const [k, v] of b.facts) out.push(`${k}: ${v}`); out.push(""); }
  if (b.items?.length) { for (const it of b.items) out.push(`- [${it.tag}] ${it.text}${it.sub ? ` — ${it.sub}` : ""}`); out.push(""); }
  if (b.action) out.push(`${b.action.label}: ${b.action.href}`, "");
  if (b.sign) out.push(b.sign, "");
  if (b.note) out.push("—", b.note);
  return out.join("\n").replace(/\n{3,}/g, "\n\n").trim();
}

const SEV_COLOR = { danger: "#b42318", warning: "#b54708", info: "#175cd3" };
function toHtml(b, lang) {
  const rtl = lang === "ar", dir = rtl ? "rtl" : "ltr", align = rtl ? "right" : "left";
  const e = escapeHtml, h = [];
  h.push(`<div dir="${dir}" lang="${lang}" style="direction:${dir};text-align:${align};background:#ffffff;border:1px solid #e4e7ec;border-radius:10px;padding:20px;margin:0 0 16px;font-size:15px;line-height:1.8;color:#101828">`);
  if (b.title) h.push(`<h2 style="margin:0 0 12px;font-size:18px;color:#0b4a6f">${e(b.title)}</h2>`);
  if (b.greeting) h.push(`<p style="margin:0 0 8px">${e(b.greeting)}</p>`);
  for (const p of b.paras || []) h.push(`<p style="margin:0 0 8px">${e(p)}</p>`);
  if (b.facts?.length) {
    h.push(`<table role="presentation" style="border-collapse:collapse;margin:8px 0 12px;width:100%">`);
    for (const [k, v] of b.facts) {
      h.push(`<tr><td style="padding:6px 8px;border-bottom:1px solid #eaecf0;color:#475467;white-space:nowrap">${e(k)}</td>`
        + `<td style="padding:6px 8px;border-bottom:1px solid #eaecf0;font-weight:600"><bdi>${e(v)}</bdi></td></tr>`);
    }
    h.push(`</table>`);
  }
  if (b.items?.length) {
    h.push(`<ul style="margin:8px 0 12px;padding-${rtl ? "right" : "left"}:20px">`);
    for (const it of b.items) {
      const text = it.href ? `<a href="${e(it.href)}" style="color:#101828">${e(it.text)}</a>` : e(it.text);
      h.push(`<li style="margin:0 0 6px"><span style="color:${SEV_COLOR[it.severity] || SEV_COLOR.info};font-weight:700">[${e(it.tag)}]</span> ${text}`
        + `${it.sub ? ` — <bdi>${e(it.sub)}</bdi>` : ""}</li>`);
    }
    h.push(`</ul>`);
  }
  if (b.action) h.push(`<p style="margin:12px 0"><a href="${e(b.action.href)}" style="display:inline-block;background:#0b4a6f;color:#ffffff;text-decoration:none;padding:8px 16px;border-radius:6px">${e(b.action.label)}</a></p>`);
  if (b.sign) h.push(`<p style="margin:12px 0 0">${e(b.sign).replace(/\n/g, "<br>")}</p>`);
  if (b.note) h.push(`<p style="margin:16px 0 0;font-size:12px;color:#667085;border-top:1px solid #eaecf0;padding-top:8px">${e(b.note)}</p>`);
  h.push(`</div>`);
  return h.join("");
}

/**
 * Render an outbox row ({ kind, data }) → { subject, text, html }.
 * data.lang: "ar" | "en" | "both" (Arabic first). opts.appUrl: base URL for links.
 */
export function renderNotification(msg, opts = {}) {
  const build = KINDS[msg?.kind];
  if (!build) throw new Error(`unknown notification kind: ${msg?.kind}`);
  const data = msg.data || {};
  const langs = data.lang === "en" ? ["en"] : data.lang === "ar" ? ["ar"] : ["ar", "en"];
  const blocks = langs.map((l) => ({ lang: l, b: build(data, l, opts.appUrl) }));
  const subject = blocks.map((x) => x.b.subject).join(" | ").replace(/[\r\n]+/g, " ").slice(0, 250);
  const text = blocks.map((x) => toText(x.b)).join("\n\n────────\n\n");
  const main = langs[0], dir = main === "ar" ? "rtl" : "ltr";
  const html = `<!doctype html><html lang="${main}" dir="${dir}"><head><meta charset="utf-8">`
    + `<meta name="viewport" content="width=device-width, initial-scale=1"><title>${escapeHtml(subject)}</title></head>`
    + `<body style="margin:0;padding:0;background:#f2f4f7;font-family:Tahoma,'Segoe UI',Arial,sans-serif">`
    + `<div style="max-width:640px;margin:0 auto;padding:16px">${blocks.map((x) => toHtml(x.b, x.lang)).join("")}</div></body></html>`;
  return { subject, text, html };
}

export const NOTIFICATION_KINDS = Object.keys(KINDS);
