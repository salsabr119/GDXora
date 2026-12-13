import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { renderNotification, escapeHtml, appLink, amount } from "../src/lib/notifyTemplates.js";
import { createMailer, mailConfig, formatAddress, cleanName, MailError } from "../api/_mail.js";
import { runNotifications, riyadhHour, authorized, toMail } from "../api/cron/notifications.js";
import { parseDays, parseEmails, scheduleSummary } from "../src/lib/notifications.js";

const org = { name_ar: "شركة <script>alert(1)</script>", name_en: "Acme & Sons", iban: "SA0000000000000000000001", bank_name: "بنك", phone: "0110000000", currency: "SAR" };
const reminder = (lang = "both", extra = {}) => ({
  kind: "ar_reminder",
  data: { lang, org, customer: { name_ar: "عميل \"<img src=x onerror=alert(1)>\"", name_en: "<b>Bold</b> Ltd" },
          invoice: { number: "INV-00012", issue_date: "2026-11-01", due_date: "2026-12-01", balance: 11500, currency: "SAR" },
          days_overdue: 7, stage: 7, ...extra },
});

describe("notification templates", () => {
  it("escapes HTML special characters", () => {
    expect(escapeHtml(`<a href="x">'&'</a>`)).toBe("&lt;a href=&quot;x&quot;&gt;&#39;&amp;&#39;&lt;/a&gt;");
    expect(escapeHtml(null)).toBe("");
  });
  it("never lets customer or company names inject HTML", () => {
    const { html, text } = renderNotification(reminder());
    expect(html).not.toMatch(/<script/i);
    expect(html).not.toMatch(/<img/i);
    expect(html).not.toMatch(/<b>Bold/);
    expect(html).toContain("&lt;script&gt;alert(1)&lt;/script&gt;");
    expect(html).toContain("&lt;b&gt;Bold&lt;/b&gt; Ltd");
    expect(html).toContain("Acme &amp; Sons");
    expect(text).toContain("<b>Bold</b> Ltd");                       // plain text keeps the name as typed
  });
  it("is RTL Arabic first, then an LTR English section (both)", () => {
    const { html, subject } = renderNotification(reminder());
    expect(html).toMatch(/^<!doctype html><html lang="ar" dir="rtl">/);
    expect(html.indexOf('dir="rtl" lang="ar"')).toBeGreaterThan(-1);
    expect(html.indexOf('dir="ltr" lang="en"')).toBeGreaterThan(html.indexOf('dir="rtl" lang="ar"'));
    expect(subject).toBe("تذكير بسداد الفاتورة رقم INV-00012 — متأخرة 7 يوماً | Payment reminder: invoice INV-00012 is 7 days overdue");
  });
  it("single language: English only is LTR", () => {
    const { html, text } = renderNotification(reminder("en"));
    expect(html).toMatch(/<html lang="en" dir="ltr">/);
    expect(html).not.toContain('lang="ar"');
    expect(text).not.toContain("تذكير");
  });
  it("reminder body: number, amount due, DD-MM-YYYY dates, days overdue, IBAN, opt-out text", () => {
    const { text } = renderNotification(reminder("ar"));
    expect(text).toContain("INV-00012");
    expect(text).toContain("11,500.00 ر.س");
    expect(text).toContain("01-12-2026");
    expect(text).toContain("01-11-2026");
    expect(text).toContain("متأخرة 7 يوماً");
    expect(text).toContain("SA0000000000000000000001");
    expect(text).toContain("لإيقاف رسائل التذكير");
    expect(text).not.toContain("2026-12-01");
    const en = renderNotification(reminder("en")).text;
    expect(en).toContain('To stop these reminders, reply with "STOP"');
    expect(en).toContain("11,500.00 SAR");
  });
  it("reminder before the due date says when it is due, not overdue", () => {
    const { text } = renderNotification(reminder("en", { days_overdue: -3 }));
    expect(text).toContain("in 3 days");
    expect(text).not.toContain("overdue");
  });
  it("digest lists the items with severity and safe links", () => {
    const msg = { kind: "digest", data: { lang: "ar", org, as_of: "2026-12-13", items: [
      { severity: "danger", title_ar: "فواتير متأخرة <x>", title_en: "Overdue", amount: 1000, link: "/reports/overdue" },
      { severity: "info", title_ar: "موظفون بلا وحدة", link: "javascript:alert(1)" }] } };
    const { html, text, subject } = renderNotification(msg, { appUrl: "https://app.example.test/" });
    expect(subject).toContain("13-12-2026");
    expect(text).toContain("- [عاجل] فواتير متأخرة <x> — 1,000.00 ر.س");
    expect(html).toContain('href="https://app.example.test/#/reports/overdue"');
    expect(html).not.toContain("javascript:");
    expect(html).toContain("فواتير متأخرة &lt;x&gt;");
  });
  it("links only with an http(s) base and an app path", () => {
    expect(appLink("https://a.test", "/x")).toBe("https://a.test/#/x");
    expect(appLink("javascript:alert(1)", "/x")).toBeNull();
    expect(appLink("https://a.test", "https://evil.test")).toBeNull();
    expect(appLink(undefined, "/x")).toBeNull();
  });
  it("expiry, approval and test messages render in both languages", () => {
    const exp = renderNotification({ kind: "doc_expiry", data: { lang: "both", org, doc: "id", person: { name_ar: "خالد", code: "EMP-1" }, expiry_date: "2027-01-20", days_left: 7, threshold: 7 } });
    expect(exp.subject).toBe("تنبيه انتهاء: الهوية / الإقامة — خالد (EMP-1) | Expiry alert: ID / iqama — خالد (EMP-1)");
    expect(exp.text).toContain("بعد 7 يوماً");
    expect(exp.text).toContain("20-01-2027");
    const today = renderNotification({ kind: "doc_expiry", data: { lang: "en", org, doc: "ajeer", person: { name_ar: "عامل" }, expiry_date: "2027-01-20", days_left: 0 } });
    expect(today.text).toContain("expires today");
    const apr = renderNotification({ kind: "approval_request", data: { lang: "both", org, doc_label: "مستخلص رقم 3 — <مشروع>", amount: 5000, step_name_ar: "اعتماد المالية", step_name_en: "Finance approval", submitted_name: "مدير المشروع", submitted_at: "2026-12-13T08:00:00Z", link: "/approvals" } }, { appUrl: "https://app.example.test" });
    expect(apr.subject).toContain("طلب اعتماد: مستخلص رقم 3");
    expect(apr.html).toContain("&lt;مشروع&gt;");
    expect(apr.html).toContain("https://app.example.test/#/approvals");
    expect(renderNotification({ kind: "test", data: { lang: "ar", org, user_name: "سعود" } }).text).toContain("مرحباً سعود");
  });
  it("subjects never carry line breaks; unknown kinds throw", () => {
    const r = renderNotification(reminder("en", { invoice: { number: "A\r\nBcc: x@y.test", due_date: "2026-12-01", balance: 1 } }));
    expect(r.subject).not.toMatch(/[\r\n]/);
    expect(() => renderNotification({ kind: "nope", data: {} })).toThrow(/unknown notification kind/);
  });
  it("amounts use Latin digits and two decimals", () => {
    expect(amount(1234.5)).toBe("1,234.50");
    expect(amount(null)).toBe("0.00");
  });
});

describe("settings helpers", () => {
  it("parses day lists (Arabic digits, separators, range, duplicates)", () => {
    expect(parseDays("1، 7, 15 30 ٧", 1, 365)).toEqual({ days: [1, 7, 15, 30], bad: [] });
    expect(parseDays("0 61 x", 0, 60)).toEqual({ days: [0], bad: ["61", "x"] });
    expect(parseDays("", 0, 60)).toEqual({ days: [], bad: [] });
  });
  it("parses e-mail lists", () => {
    expect(parseEmails("A@b.test, c@d.test\nA@b.test")).toEqual({ emails: ["a@b.test", "c@d.test"], bad: [] });
    expect(parseEmails("nope; x@y.test")).toEqual({ emails: ["x@y.test"], bad: ["nope"] });
  });
  it("summarises the reminder schedule", () => {
    const t = (ar, en) => en;
    expect(scheduleSummary([3], [1, 7, 15, 30], t)).toBe("3 days before the due date · 1, 7, 15, 30 days after");
    expect(scheduleSummary([0], [], t)).toBe("on the due date");
    expect(scheduleSummary([], [], t)).toBe("no reminders");
  });
});

describe("mail adapter", () => {
  it("no provider configured → null, with the reason", () => {
    expect(createMailer({})).toBeNull();
    expect(mailConfig({}).reason).toBe("no provider configured");
    expect(createMailer({ RESEND_API_KEY: "re_test" })).toBeNull();               // MAIL_FROM is required
    expect(mailConfig({ RESEND_API_KEY: "re_test" }).reason).toMatch(/MAIL_FROM/);
    expect(createMailer({ SMTP_HOST: "smtp.example.test" })).toBeNull();          // SMTP: stub only
    expect(mailConfig({ SMTP_HOST: "smtp.example.test" }).reason).toMatch(/SMTP is not supported/);
  });
  it("sanitises display names", () => {
    expect(cleanName('Acme "Co"\r\nBcc: x')).toBe("Acme Co Bcc: x");
    expect(formatAddress("شركة <ألف>", "no-reply@a.test")).toBe('"شركة ألف" <no-reply@a.test>');
    expect(formatAddress("", "no-reply@a.test")).toBe("no-reply@a.test");
  });
  it("Resend: posts the message with auth, idempotency key, reply-to and BCC", async () => {
    const fetchImpl = vi.fn(async () => ({ ok: true, status: 200, json: async () => ({ id: "msg_1" }) }));
    const m = createMailer({ RESEND_API_KEY: "re_test", MAIL_FROM: "notify@mail.example.test" }, fetchImpl);
    expect(m.name).toBe("resend");
    const r = await m.send({ id: 42, to: "payer@customer.test", from_name: "Acme", reply_to: "billing@acme.test", bcc: "copy@acme.test",
                             subject: "Hi", text: "t", html: "<p>h</p>", headers: { "List-Unsubscribe": "<mailto:billing@acme.test?subject=STOP>" } });
    expect(r).toEqual({ id: "msg_1" });
    const [url, init] = fetchImpl.mock.calls[0];
    expect(url).toBe("https://api.resend.com/emails");
    expect(init.method).toBe("POST");
    expect(init.headers.Authorization).toBe("Bearer re_test");
    expect(init.headers["Idempotency-Key"]).toBe("gdxora-notification-42");
    const body = JSON.parse(init.body);
    expect(body).toMatchObject({ from: '"Acme" <notify@mail.example.test>', to: ["payer@customer.test"], reply_to: "billing@acme.test",
                                 bcc: ["copy@acme.test"], subject: "Hi", text: "t", html: "<p>h</p>" });
    expect(body.headers["List-Unsubscribe"]).toContain("mailto:");
  });
  it("Resend: 429 / 5xx / network → retry; 4xx → permanent", async () => {
    const mk = (impl) => createMailer({ RESEND_API_KEY: "k", MAIL_FROM: "n@a.test" }, impl);
    const res = (status, json = {}) => async () => ({ ok: false, status, json: async () => json });
    await expect(mk(res(429)).send({ to: "a@b.test" })).rejects.toMatchObject({ retry: true, message: "HTTP 429" });
    await expect(mk(res(503)).send({ to: "a@b.test" })).rejects.toMatchObject({ retry: true });
    await expect(mk(res(422, { message: "Invalid `to` field" })).send({ to: "a@b.test" })).rejects.toMatchObject({ retry: false, message: "HTTP 422: Invalid `to` field" });
    await expect(mk(async () => { throw new TypeError("fetch failed"); }).send({ to: "a@b.test" })).rejects.toMatchObject({ retry: true });
    const never = vi.fn();
    await expect(mk(never).send({ to: "bad address" })).rejects.toBeInstanceOf(MailError);
    expect(never).not.toHaveBeenCalled();
  });
});

// a fake service client recording RPC calls
function fakeDb(rows) {
  const calls = [];
  let queue = [...rows];
  return {
    calls,
    async rpc(fn, args) {
      calls.push([fn, args]);
      if (fn === "generate_notifications") return { data: { ar_reminder: 1 }, error: null };
      if (fn === "claim_notifications") { const b = queue.slice(0, args.p_limit); queue = queue.slice(args.p_limit); return { data: b, error: null }; }
      if (fn === "mark_notification") return { data: null, error: null };
      return { data: null, error: { message: `unexpected ${fn}` } };
    },
  };
}
const row = (id, extra = {}) => ({ id, kind: "test", to_address: `u${id}@a.test`, to_name: "U", sender_name: "Acme", reply_to: "r@a.test",
                                    bcc: null, data: { lang: "ar", org, user_name: "U" }, attempts: 1, ...extra });
const marks = (db) => db.calls.filter(([f]) => f === "mark_notification").map(([, a]) => a);

describe("notification cron", () => {
  it("checks the secret in constant time", () => {
    expect(authorized("Bearer s3cret", "s3cret")).toBe(true);
    expect(authorized("Bearer wrong", "s3cret")).toBe(false);
    expect(authorized("Bearer s3cret", "")).toBe(false);
    expect(authorized(undefined, "s3cret")).toBe(false);
  });
  it("daily kinds only from 06:00 Riyadh (03:00 UTC)", async () => {
    expect(riyadhHour(new Date("2026-12-13T02:59:00Z"))).toBe(5);
    expect(riyadhHour(new Date("2026-12-13T03:00:00Z"))).toBe(6);
    expect(riyadhHour(new Date("2026-12-13T22:00:00Z"))).toBe(1);
    const db = fakeDb([]);
    await runNotifications({ db, env: {}, now: new Date("2026-12-13T01:00:00Z") });
    expect(db.calls[0]).toEqual(["generate_notifications", { p_daily: false }]);
    const db2 = fakeDb([]);
    await runNotifications({ db: db2, env: {}, now: new Date("2026-12-13T03:00:00Z") });
    expect(db2.calls[0]).toEqual(["generate_notifications", { p_daily: true }]);
  });
  it("no provider → every claimed message is rendered and skipped, nothing is fetched", async () => {
    const db = fakeDb([row(1), row(2)]);
    const fetchImpl = vi.fn();
    const out = await runNotifications({ db, env: {}, fetchImpl, sleep: async () => {} });
    expect(out).toMatchObject({ provider: null, sent: 0, skipped: 2 });
    expect(fetchImpl).not.toHaveBeenCalled();
    expect(marks(db).map((m) => [m.p_id, m.p_result, m.p_error])).toEqual([[1, "skipped", "no provider configured"], [2, "skipped", "no provider configured"]]);
    expect(marks(db)[0].p_html).toContain('dir="rtl"');
  });
  it("sends through Resend, records retry / failed, respects the per-run limit", async () => {
    const db = fakeDb([row(1), row(2), row(3), row(4, { kind: "bogus" }), row(5)]);
    let n = 0;
    const fetchImpl = vi.fn(async () => {
      n += 1;
      if (n === 2) return { ok: false, status: 503, json: async () => ({}) };
      if (n === 3) return { ok: false, status: 422, json: async () => ({ message: "bad" }) };
      return { ok: true, status: 200, json: async () => ({ id: `m${n}` }) };
    });
    const sleep = vi.fn(async () => {});
    const out = await runNotifications({ db, env: { RESEND_API_KEY: "k", MAIL_FROM: "n@a.test", NOTIFY_MAX_PER_RUN: "4" }, fetchImpl, sleep });
    expect(out).toMatchObject({ provider: "resend", sent: 1, retry: 1, failed: 2 });
    expect(marks(db).map((m) => [m.p_id, m.p_result])).toEqual([[1, "sent"], [2, "retry"], [3, "failed"], [4, "failed"]]);
    expect(marks(db)[0].p_provider_id).toBe("m1");
    expect(marks(db)[3].p_error).toMatch(/^render: unknown notification kind/);
    expect(sleep).toHaveBeenCalledTimes(3);                                 // between sends, not for render failures
    expect(db.calls.filter(([f]) => f === "claim_notifications").every(([, a]) => a.p_limit <= 4)).toBe(true);
  });
  it("adds List-Unsubscribe to customer reminders only", () => {
    const r = { subject: "s", text: "t", html: "h" };
    expect(toMail(row(1, { kind: "ar_reminder" }), r).headers["List-Unsubscribe"]).toBe("<mailto:r@a.test?subject=STOP>");
    expect(toMail(row(1), r).headers).toEqual({});
  });
});

describe("notification cron handler", () => {
  const env = { ...process.env };
  beforeEach(() => { vi.resetModules(); });
  afterEach(() => { process.env = { ...env }; vi.doUnmock("../api/_lib.js"); });
  const res = () => { const r = { headers: {}, setHeader(k, v) { this.headers[k] = v; }, end(b) { this.body = JSON.parse(b); } }; return r; };

  it("401 without the cron secret", async () => {
    process.env.CRON_SECRET = "s3cret";
    const { default: handler } = await import("../api/cron/notifications.js");
    const r = res();
    await handler({ headers: { authorization: "Bearer nope" } }, r);
    expect(r.statusCode).toBe(401);
    delete process.env.CRON_SECRET;
    const r2 = res();
    await handler({ headers: { authorization: "Bearer " } }, r2);
    expect(r2.statusCode).toBe(401);
  });
  it("200 and skipped when no provider is configured", async () => {
    process.env.CRON_SECRET = "s3cret";
    delete process.env.RESEND_API_KEY; delete process.env.SMTP_HOST;
    const db = fakeDb([row(7)]);
    vi.doMock("../api/_lib.js", async (orig) => ({ ...(await orig()), serviceClient: () => db }));
    const { default: handler } = await import("../api/cron/notifications.js");
    const r = res();
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    await handler({ headers: { authorization: "Bearer s3cret" } }, r);
    log.mockRestore();
    expect(r.statusCode).toBe(200);
    expect(r.body).toMatchObject({ provider: null, skipped: 1, sent: 0 });
  });
});
