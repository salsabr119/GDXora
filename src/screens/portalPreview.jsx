// «معاينة كموظف» — HR sees what one employee would see in the portal (0053 portal_preview), before or after
// activation. Read only: the caller's own session is used (no impersonation, no token for the employee), every
// action is disabled, and the data comes from one SQL function guarded by hr.view + the branch scope; salary
// parts (payslips, salary letters, a requested IBAN) only with hr.salaries, as in the other HR screens.
import { useApp, useData, Modal, Badge, Loading } from "../ui.jsx";
import { Icon } from "../sidenav.jsx";
import { rpc } from "../supabase.js";
import { fmtDate } from "../lib/format.js";
import { LEAVE_TYPES, LETTER_TYPES, requestTitle, requestStatus, periodLabel, attestBadge, employeeAttestNote, ACCOUNT_STATUS, previewSections } from "../lib/ess.js";

const money = (v, lang) => `${Number(v || 0).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 })} ${lang === "en" ? "SAR" : "ر.س"}`;
const d = (v) => fmtDate(v);

function Pill({ item }) {
  const { lang } = useApp();
  const s = requestStatus(item);
  return <Badge kind={s.tone}>{lang === "en" ? s.en : s.ar}</Badge>;
}

function Card({ title, children }) {
  return <section className="me-card">{title && <div className="me-card-h"><h2>{title}</h2></div>}{children}</section>;
}

export function PortalPreviewModal({ employeeId, onClose }) {
  const { t } = useApp();
  const p = useData(() => rpc("portal_preview", { p_employee: employeeId }), [employeeId]);
  return (
    <Modal wide title={t("معاينة كموظف", "Preview as employee")} onClose={onClose}
      footer={<button className="btn" onClick={onClose}>{t("إغلاق", "Close")}</button>}>
      {p.error ? <div className="alert bad">{String(p.error.message || p.error)}</div> : !p.data ? <Loading /> : <PortalPreview data={p.data} />}
    </Modal>
  );
}

/** the preview frame (also used by the screenshots / tests with fixed data) */
export function PortalPreview({ data }) {
  const { t, lang } = useApp();
  const x = data, e = x.employee || {}, h = x.home || {};
  const acc = ACCOUNT_STATUS[x.account?.status || "inactive"] || ACCOUNT_STATUS.inactive;
  const sec = previewSections(x);
  const first = lang === "en" ? e.first_name_en || e.first_name_ar : e.first_name_ar;
  const bal = h.leave ? Math.max(0, Math.floor(Number(h.leave.balance) - Number(h.leave.pending || 0))) : null;
  return (
    <div className="pv-frame" aria-label={t("معاينة — هذا ما سيراه الموظف", "Preview — what the employee will see")}>
      <div className="pv-banner" role="note">
        <span>{t("معاينة — هذا ما سيراه الموظف", "Preview — this is what the employee will see")}</span>
        <Badge kind={acc[0]}>{t(acc[1], acc[2])}</Badge>
        <small>{t("للعرض فقط: كل الأزرار معطلة، ولا يُسجَّل دخول باسم الموظف.", "View only: every action is disabled and nobody is signed in as the employee.")}</small>
      </div>
      {!x.enabled && <div className="alert warn">{t("البوابة متوقفة لهذه الشركة — سيرى الموظف رسالة «بوابة الموظف متوقفة».", "The portal is off for this company — the employee sees «the portal is turned off».")}</div>}
      {x.account?.status !== "active" && <div className="alert note">{x.account?.status === "suspended"
        ? t("الحساب موقوف — لن يستطيع الموظف الدخول حتى يُعاد تفعيله. هذا ما سيراه بعد إعادة التفعيل.", "The account is suspended — the employee cannot sign in until reactivated. This is what they will see then.")
        : e.has_email ? t("الحساب غير مفعّل — هذا ما سيراه الموظف بعد التفعيل وقبول الدعوة.", "Not activated — this is what the employee will see after activation.")
          : t("الحساب غير مفعّل ولا يوجد بريد إلكتروني في بطاقة الموظف — لا يمكن التفعيل قبل إضافته.", "Not activated and no e-mail on the record — add one before activating.")}</div>}
      {!x.salaries_visible && <div className="pv-note" style={{ marginBottom: 8 }}>{t("لا تملك صلاحية الرواتب: القسائم وخطابات الراتب لا تظهر في معاينتك، لكنها تظهر للموظف.", "You lack the salaries permission: payslips and salary letters are hidden in your preview, but the employee sees them.")}</div>}
      <div className="me-stack" aria-disabled="true">
        <div className="me-hello">
          <div className="me-hello-t">{t("صباح الخير", "Good morning")}، {first}</div>
          <div className="muted">{e.job_title || ""}{e.branch_name_ar ? ` · ${lang === "en" ? e.branch_name_en || e.branch_name_ar : e.branch_name_ar}` : ""}</div>
        </div>
        <div className="me-kpis">
          {sec.payslips && <div className="me-kpi"><span className="l">{t("موعد الراتب القادم", "Next payday")}</span><span className="v ltr">{d(h.next_payday)}</span>
            <span className="s">{h.payday_set ? "" : t("تقديري — آخر يوم في الشهر", "Estimated — month end")}</span></div>}
          {h.last_payslip && <div className="me-kpi"><span className="l">{t("آخر راتب", "Last net pay")} · {periodLabel(h.last_payslip.period, lang)}</span><span className="v">{money(h.last_payslip.net, lang)}</span></div>}
          {h.leave && <div className="me-kpi"><span className="l">{t("رصيد الإجازة السنوية", "Annual leave balance")}</span><span className="v">{bal} <small>{t("يوم", "days")}</small></span>
            {Number(h.leave.pending) > 0 && <span className="s">{t(`${h.leave.pending} يوم بانتظار الاعتماد`, `${h.leave.pending} days pending`)}</span>}</div>}
        </div>
        <div className="me-quick">{sec.quick.map(([k, icon, ar, en]) => <a key={k} aria-disabled="true" tabIndex={-1}><Icon name={icon} size={22} /><span>{t(ar, en)}</span></a>)}</div>
        <div className="pv-note">{t("الخدمات المتاحة:", "Services on:")} {sec.services.on.map(([ar, en]) => t(ar, en)).join("، ") || "—"}
          {sec.services.off.length > 0 && <> · {t("متوقفة:", "Off:")} {sec.services.off.map(([ar, en]) => t(ar, en)).join("، ")}</>}</div>

        <Card title={t("طلباتي الأخيرة", "My recent requests")}>
          {(h.pending || []).length === 0 ? <p className="muted">{t("لا طلبات قيد المعالجة.", "Nothing in progress.")}</p> :
            <ul className="me-list">{h.pending.map((r) => <li key={r.id}><div><b>{requestTitle(r, lang)}</b>{r.start_date && <div className="muted ltr" style={{ fontSize: 12 }}>{d(r.start_date)} → {d(r.end_date)}</div>}</div><Pill item={r} /></li>)}</ul>}
        </Card>

        {sec.leave && <Card title={t("إجازاتي", "My leave")}>
          <div className="me-kpis">
            <div className="me-kpi"><span className="l">{t("المتاح من السنوية", "Annual available")}</span><span className="v">{Math.max(0, Math.floor(Number(x.leave.annual.available || 0)))} <small>{t("يوم", "days")}</small></span>
              <span className="s">{t(`المستحق ${x.leave.annual.accrued} · المأخوذ ${x.leave.annual.taken}`, `Accrued ${x.leave.annual.accrued} · taken ${x.leave.annual.taken}`)}</span></div>
            <div className="me-kpi"><span className="l">{t("بانتظار الاعتماد", "Pending")}</span><span className="v">{x.leave.annual.pending || 0} <small>{t("يوم", "days")}</small></span></div>
          </div>
          {(x.leave.history || []).length > 0 && <ul className="me-list">{x.leave.history.map((r) => <li key={r.id}><div><b>{t(...(LEAVE_TYPES[r.leave_type] || ["", ""]))}</b> · {r.days} {t("يوم", "days")}
            <div className="muted ltr" style={{ fontSize: 12 }}>{d(r.start_date)} → {d(r.end_date)}</div></div><Pill item={{ ...r, kind: "leave" }} /></li>)}</ul>}
        </Card>}

        {sec.payslips && <Card title={t("رواتبي", "My payslips")}>
          {!x.salaries_visible ? <p className="muted">{t("مخفية في معاينتك (صلاحية الرواتب).", "Hidden in your preview (salaries permission).")}</p>
            : (x.payslips || []).length === 0 ? <p className="muted">{t("لا توجد قسائم بعد — تظهر بعد ترحيل مسيّر الرواتب.", "No payslips yet — they appear once payroll is posted.")}</p>
            : <ul className="me-list">{x.payslips.map((r) => <li key={r.line_id}><div><b>{periodLabel(r.period, lang)}</b>
                <div className="muted" style={{ fontSize: 12 }}>{t("الإجمالي", "Gross")} {money(r.gross, lang)} · {t("الاستقطاعات", "Deductions")} {money(r.deductions, lang)}</div></div>
                <div className="me-amt">{money(r.net, lang)}</div></li>)}</ul>}
        </Card>}

        {sec.letters && <Card title={t("خطاباتي", "My letters")}>
          {(x.letters || []).length === 0 && !x.letters_hidden ? <p className="muted">{t("لا خطابات صادرة بعد.", "No letters yet.")}</p> :
            <ul className="me-list">{(x.letters || []).map((r) => { const ab = r.status === "valid" && attestBadge(r); const n = r.status === "valid" && employeeAttestNote(r); return (
              <li key={r.id}><div><b>{LETTER_TYPES[r.letter_type]?.[lang === "en" ? 1 : 0]}</b><div className="muted ltr" style={{ fontSize: 12 }}>{r.number} · {d(r.issue_date)}</div>
                {n && <div className="muted" style={{ fontSize: 12 }}>{lang === "en" ? n.en : n.ar}</div>}</div>
                <div className="row" style={{ gap: 6, flexWrap: "wrap", justifyContent: "flex-end" }}>{ab && <Badge kind={ab.tone}>{lang === "en" ? ab.en : ab.ar}</Badge>}
                  <Badge kind={r.status === "valid" ? "ok" : "bad"}>{r.status === "valid" ? t("ساري", "Valid") : t("ملغى", "Revoked")}</Badge></div></li>); })}</ul>}
          {x.letters_hidden > 0 && <p className="pv-note">{t(`و${x.letters_hidden} خطاب بالراتب مخفي في معاينتك (صلاحية الرواتب).`, `+${x.letters_hidden} salary letter(s) hidden in your preview (salaries permission).`)}</p>}
        </Card>}

        <Card title={t("الطلبات والخطابات", "Requests & letters")}>
          {(x.requests || []).length === 0 ? <p className="muted">{t("لا طلبات.", "No requests.")}</p> :
            <ul className="me-list">{x.requests.map((r) => <li key={`${r.source}-${r.id}`}><div style={{ minWidth: 0 }}><b>{requestTitle(r, lang)}</b>
              <div className="muted" style={{ fontSize: 12 }}>{r.start_date ? <span className="ltr">{d(r.start_date)} → {d(r.end_date)}</span> : <span className="ltr">{d(r.created_at)}</span>}</div></div>
              <Pill item={r} /></li>)}</ul>}
        </Card>

        {sec.advances && (x.advances || []).length > 0 && <Card title={t("السلف", "Advances")}>
          <ul className="me-list">{x.advances.map((a) => <li key={a.id}><div><b>{money(a.amount, lang)}</b>
            <div className="muted" style={{ fontSize: 12 }}>{t(`المسدد ${money(a.recovered, lang)} · المتبقي ${money(a.remaining, lang)}`, `Repaid ${money(a.recovered, lang)} · left ${money(a.remaining, lang)}`)}</div></div></li>)}</ul>
        </Card>}

        {sec.announcements && <Card title={t("الإعلانات", "Announcements")}>
          {(x.announcements || []).length === 0 ? <p className="muted">{t("لا إعلانات حالياً.", "No announcements.")}</p> :
            x.announcements.map((a) => <article key={a.id} className="me-ann">{a.pinned && <Badge kind="info">{t("مثبّت", "Pinned")}</Badge>} <b>{a.title}</b>
              <div className="muted" style={{ fontSize: 12 }}>{d(a.publish_on)}</div>{a.body && <p>{a.body}</p>}</article>)}
        </Card>}
      </div>
    </div>
  );
}
