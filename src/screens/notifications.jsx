// Settings → «الإشعارات والتذكيرات» (migration 0039): switches, reminder schedule, recipients,
// sender, test message, and the outbox log with «إعادة الإرسال». settings.manage only.
import { useEffect, useState } from "react";
import { supabase, rpc, run } from "../supabase.js";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Badge, Modal, Tabs, Field, Loading, counted } from "../ui.jsx";
import { fmtDateTime } from "../lib/format.js";
import { NOTIFY_DEFAULTS, parseDays, parseEmails, isEmail, scheduleSummary } from "../lib/notifications.js";
import { renderNotification } from "../lib/notifyTemplates.js";

export const KIND_LABELS = (t) => ({
  ar_reminder: t("تذكير تحصيل", "Payment reminder"), digest: t("الملخص اليومي", "Daily digest"),
  doc_expiry: t("انتهاء وثيقة", "Document expiry"), approval_request: t("طلب اعتماد", "Approval request"),
  test: t("رسالة تجريبية", "Test message"),
});
const STATUS = (t) => ({ queued: [t("في الانتظار", "Queued"), "warn"], sent: [t("أُرسلت", "Sent"), "ok"],
                         failed: [t("فشلت", "Failed"), "bad"], skipped: [t("لم تُرسل", "Skipped"), ""] });

const toForm = (s) => {
  const x = { ...NOTIFY_DEFAULTS, ...(s || {}) };
  return { ...x, before: x.ar_days_before.join(", "), after: x.ar_days_after.join(", "), expiry: x.expiry_days.join(", "),
           digest: x.digest_recipients.join("\n"), hr: x.hr_recipients.join("\n"),
           sender_name: x.sender_name || "", reply_to: x.reply_to || "", bcc_address: x.bcc_address || "" };
};

export function NotificationsSettings() {
  const { t, org } = useApp();
  const [tab, setTab] = useState("settings");
  const [act, busy] = useAction();
  const iss = useIssues();
  const cfg = useData(() => run(supabase.from("notification_settings").select("*").maybeSingle()), []);
  const log = useData(() => run(supabase.from("notification_outbox")
    .select("id, kind, to_address, to_name, subject, status, attempts, last_error, created_at, sent_at, scheduled_for, data, body_html")
    .order("id", { ascending: false }).limit(200)), []);
  const [f, setF] = useState(null);
  const [preview, setPreview] = useState(null);
  useEffect(() => { if (cfg.data !== null || !cfg.loading) setF((cur) => cur || toForm(cfg.data)); }, [cfg.data, cfg.loading]);
  if (!f) return <Loading />;
  const set = (patch) => setF({ ...f, ...patch });
  const kinds = KIND_LABELS(t), st = STATUS(t);
  const failed = (log.data || []).filter((x) => x.status === "failed").length;
  const before = parseDays(f.before, 0, 60), after = parseDays(f.after, 1, 365), expiry = parseDays(f.expiry, 0, 180);

  async function save(e) {
    e?.preventDefault();
    const out = [];
    const dg = parseEmails(f.digest), hr = parseEmails(f.hr);
    if (before.bad.length) out.push({ key: "before", msg: t(`أيام قبل الاستحقاق: أرقام من 0 إلى 60 (${before.bad.join("، ")})`, `Days before the due date: numbers 0–60 (${before.bad.join(", ")})`) });
    if (after.bad.length) out.push({ key: "after", msg: t(`أيام بعد الاستحقاق: أرقام من 1 إلى 365 (${after.bad.join("، ")})`, `Days after the due date: numbers 1–365 (${after.bad.join(", ")})`) });
    if (expiry.bad.length) out.push({ key: "expiry", msg: t(`أيام تنبيه الانتهاء: أرقام من 0 إلى 180 (${expiry.bad.join("، ")})`, `Expiry alert days: numbers 0–180 (${expiry.bad.join(", ")})`) });
    if (dg.bad.length) out.push({ key: "digest", msg: t(`بريد غير صحيح في مستلمي الملخص: ${dg.bad.join("، ")}`, `Invalid digest recipient: ${dg.bad.join(", ")}`) });
    if (hr.bad.length) out.push({ key: "hr", msg: t(`بريد غير صحيح في مستلمي تنبيهات الموارد البشرية: ${hr.bad.join("، ")}`, `Invalid HR recipient: ${hr.bad.join(", ")}`) });
    if (f.reply_to && !isEmail(f.reply_to.trim())) out.push({ key: "reply_to", msg: t("بريد الرد غير صحيح", "Invalid reply-to address") });
    if (f.bcc_address && !isEmail(f.bcc_address.trim())) out.push({ key: "bcc", msg: t("بريد النسخة المخفية غير صحيح", "Invalid BCC address") });
    if (/[\r\n<>"]/.test(f.sender_name)) out.push({ key: "sender", msg: t("اسم المرسل لا يحتوي على < > \"", "Sender name cannot contain < > \"") });
    if (f.enabled && f.digest_enabled && !dg.emails.length) out.push({ key: "digest", msg: t("أضف مستلماً واحداً على الأقل للملخص اليومي أو أوقفه", "Add at least one digest recipient or turn the digest off") });
    if (f.enabled && f.expiry_enabled && !hr.emails.length) out.push({ key: "hr", msg: t("أضف مستلماً واحداً على الأقل لتنبيهات الانتهاء أو أوقفها", "Add at least one HR recipient or turn expiry alerts off") });
    if (!iss.check(out)) return;
    const p = {
      enabled: f.enabled, ar_enabled: f.ar_enabled, ar_days_before: before.days, ar_days_after: after.days,
      digest_enabled: f.digest_enabled, digest_recipients: dg.emails, expiry_enabled: f.expiry_enabled, expiry_days: expiry.days,
      hr_recipients: hr.emails, approvals_enabled: f.approvals_enabled, sender_name: f.sender_name.trim(),
      reply_to: f.reply_to.trim(), bcc_address: f.bcc_address.trim(), language: f.language,
    };
    if (await act(async () => { await rpc("save_notification_settings", { p }); return true; }, t("تم الحفظ", "Saved"))) {
      setF(toForm(p));
      cfg.reload();
    }
  }
  async function sendTest() {
    if (await act(() => rpc("queue_test_notification"),
      t("أُضيفت رسالة تجريبية إلى بريدك — تُرسل مع الدفعة التالية (كل ساعة)", "A test message to your e-mail is queued — it goes out with the next batch (hourly)"))) log.reload();
  }
  async function resend(id) {
    if (await act(async () => { await rpc("resend_notification", { p_id: id }); return true; }, t("أُعيدت إلى قائمة الإرسال", "Queued again"))) log.reload();
  }
  const Toggle = ({ k, label, hint }) => (
    <label className="row" style={{ gap: 10, alignItems: "flex-start" }}>
      <input type="checkbox" style={{ width: "auto", marginTop: 4 }} checked={!!f[k]} onChange={(e) => set({ [k]: e.target.checked })} />
      <span><b>{label}</b>{hint && <> — <span className="muted">{hint}</span></>}</span>
    </label>
  );
  const off = !f.enabled;

  return (
    <>
      <PageHead title={t("الإشعارات والتذكيرات", "Notifications & reminders")}
        sub={t("رسائل بريد تلقائية: تذكير العملاء بالسداد، ملخص يومي لما يحتاج انتباهك، تنبيهات انتهاء الإقامات والوثائق والعقود، وطلبات الاعتماد",
               "Automatic e-mails: customer payment reminders, a daily summary of what needs attention, expiry alerts for iqamas, documents and contracts, and approval requests")}>
        <button className="btn" onClick={sendTest} disabled={busy}>{t("إرسال رسالة تجريبية", "Send a test message")}</button>
        {tab === "settings" && <button className="btn primary" form="notify" disabled={busy}>{t("حفظ", "Save")}</button>}
      </PageHead>
      <Tabs value={tab} onChange={setTab} tabs={[["settings", t("الإعدادات", "Settings")],
        ["log", counted(t("سجل الرسائل", "Message log"), failed || log.data?.length, failed > 0)]]} />

      {tab === "settings" && <form id="notify" onSubmit={save} className="grid" style={{ gap: 0 }} noValidate>
        <Issues issues={iss.issues} />
        <Panel title={t("عام", "General")}>
          <div className="grid" style={{ gap: 12 }}>
            <Toggle k="enabled" label={t("تفعيل الإشعارات بالبريد لهذه الشركة", "Turn on e-mail notifications for this company")}
              hint={t("عند الإيقاف لا يُولَّد أي تذكير أو تنبيه تلقائي (الرسالة التجريبية و«إرسال تذكير الآن» تعمل دائماً)", "When off nothing is generated automatically (the test message and «send reminder now» still work)")} />
            <div className="form">
              <Field label={t("اسم المرسل", "Sender name")} hint={t(`الافتراضي: ${org?.name_ar || ""}`, `Default: ${org?.name_ar || ""}`)} invalid={iss.has("sender")}>
                <input value={f.sender_name} maxLength={80} onChange={(e) => set({ sender_name: e.target.value })} /></Field>
              <Field label={t("الرد إلى", "Reply-to")} hint={t("الافتراضي: بريد الشركة", "Default: the company e-mail")} invalid={iss.has("reply_to")}>
                <input dir="ltr" type="email" value={f.reply_to} placeholder={org?.email || ""} onChange={(e) => set({ reply_to: e.target.value })} /></Field>
              <Field label={t("نسخة مخفية (BCC) من تذكيرات العملاء", "BCC of customer reminders")} invalid={iss.has("bcc")}>
                <input dir="ltr" type="email" value={f.bcc_address} placeholder={org?.email || ""} onChange={(e) => set({ bcc_address: e.target.value })} /></Field>
              <Field label={t("لغة الرسائل", "Language")}>
                <select value={f.language} onChange={(e) => set({ language: e.target.value })}>
                  <option value="both">{t("العربية والإنجليزية", "Arabic and English")}</option>
                  <option value="ar">{t("العربية", "Arabic")}</option><option value="en">{t("الإنجليزية", "English")}</option>
                </select></Field>
            </div>
          </div>
        </Panel>
        <Panel title={t("تذكير العملاء بالسداد", "Customer payment reminders")}>
          <div className="grid" style={{ gap: 12, opacity: off ? 0.6 : 1 }}>
            <Toggle k="ar_enabled" label={t("تذكير تلقائي للفواتير المستحقة", "Automatic reminders for open invoices")}
              hint={t("إلى بريد العميل، بالمبلغ المستحق وتاريخ الاستحقاق وأيام التأخير وآيبان الشركة. لا يُرسل لعميل بلا بريد أو فُعّل له «إيقاف التذكيرات».",
                      "To the customer's e-mail, with amount due, due date, days overdue and the company IBAN. Never to a customer without e-mail or with «stop reminders».")} />
            <div className="form">
              <Field label={t("قبل الاستحقاق بـ (أيام)", "Days before the due date")} hint={t("مثال: 3 — و0 = يوم الاستحقاق", "e.g. 3 — 0 = on the due date")} invalid={iss.has("before")}>
                <input dir="ltr" value={f.before} onChange={(e) => set({ before: e.target.value })} /></Field>
              <Field label={t("بعد الاستحقاق بـ (أيام)", "Days after the due date")} hint={t("مثال: 1، 7، 15، 30", "e.g. 1, 7, 15, 30")} invalid={iss.has("after")}>
                <input dir="ltr" value={f.after} onChange={(e) => set({ after: e.target.value })} /></Field>
            </div>
            <div className="muted" style={{ fontSize: 13 }}>{t("الجدول: ", "Schedule: ")}{scheduleSummary(before.days, after.days, t)}</div>
          </div>
        </Panel>
        <Panel title={t("الملخص اليومي (داخلي)", "Daily digest (internal)")}>
          <div className="grid" style={{ gap: 12, opacity: off ? 0.6 : 1 }}>
            <Toggle k="digest_enabled" label={t("ملخص «يحتاج انتباهك» كل صباح", "«Needs your attention» summary every morning")}
              hint={t("يشمل كل الوحدات (عرض المالك): ذمم متأخرة، فواتير موردين، مشاريع، وثائق، اعتمادات… لا يُرسل إن لم يوجد شيء.",
                      "Covers every module (the owner's view): overdue receivables, bills, projects, documents, approvals… Not sent when there is nothing.")} />
            <Field label={t("المستلمون (بريد في كل سطر)", "Recipients (one e-mail per line)")} invalid={iss.has("digest")} wide>
              <textarea dir="ltr" rows={3} value={f.digest} onChange={(e) => set({ digest: e.target.value })} /></Field>
          </div>
        </Panel>
        <Panel title={t("تنبيهات انتهاء الإقامات والوثائق والعقود", "Iqama, document and contract expiry alerts")}>
          <div className="grid" style={{ gap: 12, opacity: off ? 0.6 : 1 }}>
            <Toggle k="expiry_enabled" label={t("تنبيه الموارد البشرية قبل الانتهاء", "Alert HR before expiry")}
              hint={t("الهوية / الإقامة، جواز السفر، عقود العمل محددة المدة، وعقود أجير.", "ID / iqama, passport, fixed-term contracts and Ajeer contracts.")} />
            <div className="form">
              <Field label={t("قبل الانتهاء بـ (أيام)", "Days before expiry")} hint={t("مثال: 30، 14، 7، 0", "e.g. 30, 14, 7, 0")} invalid={iss.has("expiry")}>
                <input dir="ltr" value={f.expiry} onChange={(e) => set({ expiry: e.target.value })} /></Field>
            </div>
            <Field label={t("مستلمو تنبيهات الموارد البشرية (بريد في كل سطر)", "HR recipients (one e-mail per line)")} invalid={iss.has("hr")} wide>
              <textarea dir="ltr" rows={3} value={f.hr} onChange={(e) => set({ hr: e.target.value })} /></Field>
          </div>
        </Panel>
        <Panel title={t("طلبات الاعتماد", "Approval requests")}>
          <div style={{ opacity: off ? 0.6 : 1 }}>
            <Toggle k="approvals_enabled" label={t("إبلاغ المعتمِد بالبريد عندما تصل إليه خطوة اعتماد", "E-mail the approver when an approval step reaches them")} />
          </div>
        </Panel>
        <div className="muted" style={{ fontSize: 12, padding: "0 4px 16px" }}>
          {t("تُرسل الرسائل كل ساعة؛ التذكيرات والملخص وتنبيهات الانتهاء مرة يومياً بعد السادسة صباحاً بتوقيت الرياض. يلزم ضبط مزوّد البريد على الخادم (انظر docs/NOTIFICATIONS.md) وإلا تُسجّل الرسائل «لم تُرسل».",
             "Messages go out hourly; reminders, the digest and expiry alerts once a day after 06:00 Riyadh time. A mail provider must be configured on the server (see docs/NOTIFICATIONS.md), otherwise messages are logged as «skipped».")}
        </div>
      </form>}

      {tab === "log" && <Panel pad={false}><Table rows={log.data} loading={log.loading}
        empty={{ title: t("لا توجد رسائل بعد", "No messages yet") }}
        onRow={(x) => setPreview(x)} columns={[
        { key: "created_at", label: t("الوقت", "Time"), render: (x) => <span className="mono">{fmtDateTime(x.created_at)}</span> },
        { key: "kind", label: t("النوع", "Kind"), render: (x) => kinds[x.kind] || x.kind },
        { key: "to_address", label: t("إلى", "To"), render: (x) => <span className="mono" style={{ fontSize: 12 }}>{x.to_address}</span> },
        { key: "subject", label: t("الموضوع", "Subject"), render: (x) => x.subject || <span className="muted">—</span> },
        { key: "status", label: t("الحالة", "Status"), render: (x) => <Badge kind={st[x.status]?.[1]}>{st[x.status]?.[0] || x.status}</Badge> },
        { key: "attempts", label: t("المحاولات", "Attempts"), type: "num" },
        { key: "last_error", label: t("الخطأ", "Error"), render: (x) => <span className="muted" style={{ fontSize: 12 }}>{x.last_error || ""}</span> },
        { key: "a", label: "", render: (x) => ["failed", "skipped"].includes(x.status)
            ? <button className="btn sm" disabled={busy} onClick={(e) => { e.stopPropagation(); resend(x.id); }}>{t("إعادة الإرسال", "Resend")}</button> : null },
      ]} /></Panel>}

      {preview && <Modal title={preview.subject || kinds[preview.kind]} onClose={() => setPreview(null)}
        footer={<button className="btn" onClick={() => setPreview(null)}>{t("إغلاق", "Close")}</button>}>
        <MessagePreview row={preview} />
      </Modal>}
    </>
  );
}

/** the message as sent (stored HTML), or as it would be rendered — in a sandboxed frame */
function MessagePreview({ row }) {
  const { t } = useApp();
  let html = row.body_html;
  if (!html) { try { html = renderNotification(row, { appUrl: window.location.origin }).html; } catch { html = ""; } }
  return (
    <div className="grid" style={{ gap: 8 }}>
      <div className="muted" style={{ fontSize: 12 }}>{t("إلى", "To")}: <span className="mono">{row.to_address}</span>
        {row.sent_at && <> · {t("أُرسلت", "Sent")} {fmtDateTime(row.sent_at)}</>}</div>
      <iframe title="preview" sandbox="" srcDoc={html} style={{ width: "100%", height: 420, border: "1px solid var(--line)", borderRadius: 8, background: "#fff" }} />
    </div>
  );
}
