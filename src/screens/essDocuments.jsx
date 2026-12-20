// Printable A4 documents of the employee portal: the payslip (قسيمة الراتب) and HR letters
// (تعريف بالراتب، شهادة عمل، إلى من يهمه الأمر، شهادة خبرة) with a verification QR.
// Same approach as the tax invoice (InvoiceDocument.jsx): a fixed 794 px A4 page, the company or branch
// letterhead behind it, html-to-image → jsPDF for the PDF. Used by the portal and by HR.
import { forwardRef, useEffect, useRef, useState } from "react";
import QRCode from "qrcode";
import { amountInArabicWords } from "../lib/tafqeet.js";
import { amountInEnglishWords } from "../lib/tafqeetEn.js";
import { letterheadStyle, useLetterhead } from "../lib/letterhead.js";
import { fmtDate } from "../lib/format.js";
import { publicOrigin } from "../lib/publicOrigin.js";
import { labelFor } from "../docLang.jsx";
import { payslipBreakdown, periodLabel, letterText, missingLetterFields, missingLabels, LETTER_REQUIRED_LABELS, verifyUrl, LETTER_TYPES, attestSteps, attestBadge, attestNextStep, employeeAttestNote } from "../lib/ess.js";
import { rpc } from "../supabase.js";
import { nodeToPdf, downloadBlob, shareOrDownload } from "../lib/pdf.js";
import { useDocumentOrg, useBranches } from "../branches.jsx";
import { useApp, useAction, Badge } from "../ui.jsx";
import { A4Viewer } from "./InvoiceDocument.jsx";

const num = (v) => Number(v || 0).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const d = (v) => fmtDate(v);

/** the public address of the app (the QR must open the web app, also from the mobile shell) */
export { publicOrigin };

function OrgHead({ org, letterhead, lang, children }) {
  return (
    <header className="a4-head">
      <div className="a4-org">
        {org.logo_data && !letterhead && <img className="a4-logo" src={org.logo_data} alt="" />}
        <div>
          <div className="a4-org-name">{lang === "en" ? org.name_en || org.legal_name || org.name_ar : org.legal_name || org.name_ar}</div>
          {org.name_en && lang === "bi" && <div className="a4-org-en">{org.name_en}</div>}
          <div className="a4-meta">
            {org.cr_number && <span>{lang === "en" ? "CR" : "س.ت"}: <b className="ltr">{org.cr_number}</b></span>}
            {org.branch_name && <span>{lang === "en" ? "Branch" : "الفرع"}: <b>{lang === "en" ? org.branch_name_en || org.branch_name : org.branch_name}</b></span>}
          </div>
        </div>
      </div>
      {children}
    </header>
  );
}

/* ── payslip ──────────────────────────────────────────────────────────── */
export const PayslipDocument = forwardRef(function PayslipDocument({ doc, org, letterhead, lang = "bi" }, ref) {
  const L = labelFor(lang);
  const en = lang === "en";
  const b = payslipBreakdown(doc.line);
  const run = doc.run || {}, e = doc.employee || {}, l = doc.line || {};
  const name = (r) => (en ? r[2] : r[1]);
  const cur = en ? "SAR" : "ر.س";
  const rows = Math.max(b.earnings.length, b.deductions.length);
  return (
    <div className={`a4 ess-doc ${letterhead ? "lh" : ""}`} ref={ref} dir={en ? "ltr" : "rtl"} lang={en ? "en" : "ar"} style={letterheadStyle(letterhead)}>
      <OrgHead org={org} letterhead={letterhead} lang={lang}>
        <div className="a4-title-box">
          <div className="a4-title">{en ? "Payslip" : "قسيمة راتب"}</div>
          {lang === "bi" && <div className="a4-title-en">Payslip</div>}
          <div className="ess-period">{periodLabel(run.period, en ? "en" : "ar")}{lang === "bi" ? ` · ${periodLabel(run.period, "en")}` : ""}</div>
          {run.number && <div className="a4-meta ltr">{run.number}</div>}
        </div>
      </OrgHead>

      <section className="a4-grid">
        <div className="a4-box">
          <div className="a4-box-h">{L("بيانات الموظف", "Employee")}</div>
          <table className="a4-kv"><tbody>
            <tr><th>{L("الاسم", "Name")}</th><td><b>{en ? e.name_en || e.name_ar : e.name_ar}</b>{lang === "bi" && e.name_en && <div className="muted ltr">{e.name_en}</div>}</td></tr>
            <tr><th>{L("الرقم الوظيفي", "Employee no.")}</th><td className="ltr">{e.code}</td></tr>
            <tr><th>{L("المسمى الوظيفي", "Job title")}</th><td>{e.job_title || "—"}</td></tr>
            {e.department_ar && <tr><th>{L("الإدارة", "Department")}</th><td>{e.department_ar}</td></tr>}
            <tr><th>{L("رقم الهوية / الإقامة", "ID / Iqama")}</th><td className="ltr">{e.national_id || "—"}</td></tr>
          </tbody></table>
        </div>
        <div className="a4-box">
          <div className="a4-box-h">{L("بيانات المسيّر", "Payroll")}</div>
          <table className="a4-kv"><tbody>
            <tr><th>{L("الفترة", "Period")}</th><td className="ltr">{d(run.period_start)} — {d(run.period_end)}</td></tr>
            <tr><th>{L("أيام العمل", "Days worked")}</th><td>{Number(l.worked_days || 0)}{Number(l.unpaid_days) > 0 && <span className="muted"> ({L("بدون راتب", "unpaid")} {Number(l.unpaid_days)})</span>}</td></tr>
            <tr><th>{L("البنك", "Bank")}</th><td>{e.bank_name || "—"}</td></tr>
            <tr><th>{L("الآيبان", "IBAN")}</th><td className="ltr">{e.iban_masked || "—"}</td></tr>
            {e.gosi_number && <tr><th>{L("رقم المشترك (التأمينات)", "GOSI no.")}</th><td className="ltr">{e.gosi_number}</td></tr>}
          </tbody></table>
        </div>
      </section>

      <table className="a4-lines ess-pay">
        <thead><tr>
          <th className="desc">{L("الاستحقاقات", "Earnings")}</th><th>{L("المبلغ", "Amount")}</th>
          <th className="desc">{L("الاستقطاعات", "Deductions")}</th><th>{L("المبلغ", "Amount")}</th>
        </tr></thead>
        <tbody>
          {Array.from({ length: rows }, (_, i) => {
            const a = b.earnings[i], x = b.deductions[i];
            return (
              <tr key={i}>
                <td className="desc">{a ? name(a) : ""}</td><td className="n">{a ? num(a[3]) : ""}</td>
                <td className="desc">{x ? name(x) : ""}</td><td className="n">{x ? num(x[3]) : ""}</td>
              </tr>
            );
          })}
          <tr className="ess-tot">
            <td className="desc"><b>{L("إجمالي الاستحقاقات", "Total earnings")}</b></td><td className="n"><b>{num(b.gross)}</b></td>
            <td className="desc"><b>{L("إجمالي الاستقطاعات", "Total deductions")}</b></td><td className="n"><b>{num(b.totalDeductions)}</b></td>
          </tr>
        </tbody>
      </table>

      <section className="ess-net">
        <div>
          <div className="ess-net-l">{L("صافي الراتب", "Net pay")}</div>
          <div className="ess-net-v">{num(b.net)} <small>{cur}</small></div>
        </div>
        <div className="ess-words">
          {lang !== "ar" && <p className="ltr">{amountInEnglishWords(b.net)}</p>}
          {lang !== "en" && <p dir="rtl">{amountInArabicWords(b.net)}</p>}
        </div>
      </section>

      {Number(l.gosi_employer) > 0 && <p className="muted ess-note">
        {lang !== "en" && <span>حصة المنشأة في التأمينات الاجتماعية (للعلم، لا تُخصم من راتبك): <b className="ltr">{num(l.gosi_employer)}</b> ر.س
          {Number(l.gosi_wage) > 0 && <> · الأجر الخاضع للتأمينات: <b className="ltr">{num(l.gosi_wage)}</b></>}</span>}
        {lang !== "ar" && <span className="ltr" style={{ display: "block" }}>Employer GOSI contribution (for information, not deducted): <b>{num(l.gosi_employer)}</b> SAR
          {Number(l.gosi_wage) > 0 && <> · contributory wage <b>{num(l.gosi_wage)}</b></>}</span>}
      </p>}

      <footer className="a4-foot">
        <div className="a4-foot-note">{en ? "Issued electronically by the company payroll — no signature required." : "صدرت هذه القسيمة إلكترونياً من نظام الرواتب ولا تحتاج إلى توقيع."}</div>
        {!letterhead && <div className="a4-gen">GDXora · Global Drive IT Solutions</div>}
      </footer>
    </div>
  );
});

/* ── letter ───────────────────────────────────────────────────────────── */
/** 0055: a preview's ⟦field⟧ marks → a red «رقم الهوية: ناقص» (the field the letter needs and the file lacks) */
function withMissing(s, en) {
  const parts = String(s).split(/⟦([a-z_]+)⟧/);
  if (parts.length === 1) return s;
  return parts.map((x, i) => (i % 2 === 0 ? x : <mark key={i} className="letter-missing">{`${LETTER_REQUIRED_LABELS[x]?.[en ? 1 : 0] || x}: ${en ? "missing" : "ناقص"}`}</mark>));
}

export const LetterDocument = forwardRef(function LetterDocument({ letter, org, letterhead, qrImg, verifyLink }, ref) {
  const en = letter.lang === "en";
  const text = letterText(letter, org);
  const title = LETTER_TYPES[letter.letter_type]?.[en ? 1 : 0] || "";
  return (
    <div className={`a4 ess-doc ess-letter ${letterhead ? "lh" : ""}`} ref={ref} dir={en ? "ltr" : "rtl"} lang={en ? "en" : "ar"} style={letterheadStyle(letterhead)}>
      {!letterhead && <OrgHead org={org} letterhead={letterhead} lang={en ? "en" : "ar"} />}
      <div className="ess-letter-ref">
        <div><span className="muted">{en ? "Ref." : "الرقم"}:</span> <b className="ltr">{letter.number || (en ? "LTR-….. (on issue)" : "LTR-….. (عند الإصدار)")}</b></div>
        <div><span className="muted">{en ? "Date" : "التاريخ"}:</span> <b className="ltr">{d(letter.issue_date)}</b></div>
      </div>
      <h2 className="ess-letter-title">{title}</h2>
      <div className="ess-letter-body">{text.split(/\n{2,}/).map((p, i) => <p key={i}>{p.split("\n").map((s, k) => <span key={k}>{k > 0 && <br />}{withMissing(s, en)}</span>)}</p>)}</div>
      {/* 0051: the signature and stamp versions frozen on the letter at issue (none → the blank box as before) */}
      <div className={`ess-sign ${letter.signature_image || letter.stamp_image ? "has-seal" : ""}`}>
        {letter.signature_image && <img className="ess-sign-img" src={letter.signature_image} alt={en ? "Signature" : "التوقيع"} />}
        <div className="ess-sign-name">{letter.signer_name || ""}</div>
        <div className="muted">{letter.signer_title || ""}</div>
        {letter.stamp_image ? <img className="ess-stamp-img" src={letter.stamp_image} alt={en ? "Company stamp" : "ختم الشركة"} />
          : !letter.signature_image && <div className="ess-stamp">{en ? "Signature & stamp" : "التوقيع والختم"}</div>}
      </div>
      <div className="ess-verify">
        {qrImg && <img src={qrImg} alt="QR" />}
        <div>
          <b>{en ? "Verify this letter" : "التحقق من صحة الخطاب"}</b>
          <div className="muted">{en ? "Scan the code or open the link to confirm the letter is genuine and still valid." : "امسح الرمز أو افتح الرابط للتأكد من أن الخطاب صادر من الشركة وما زال سارياً."}</div>
          {verifyLink && <div className="ltr ess-verify-url">{verifyLink}</div>}
          {letter.preview && <div className="muted">{en ? "The code and link are generated when the letter is issued." : "يُولَّد الرمز والرابط عند إصدار الخطاب."}</div>}
        </div>
      </div>
      {letter.status === "revoked" && <div className="ess-revoked">{en ? "REVOKED" : "ملغى"}</div>}
      {letter.preview && <div className="ess-preview-mark" aria-hidden="true">{en ? "PREVIEW" : "معاينة"}</div>}
    </div>
  );
});

/* ── viewers with PDF / share ─────────────────────────────────────────── */
function DocActions({ docRef, fileName, title }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  return (
    <div className="row no-print" style={{ justifyContent: "flex-end", margin: "0 0 10px", gap: 8 }}>
      <button className="btn" disabled={busy} onClick={() => act(async () => shareOrDownload(await nodeToPdf(docRef.current), fileName, { title }))}>{t("مشاركة", "Share")}</button>
      <button className="btn primary" disabled={busy} onClick={() => act(async () => { downloadBlob(await nodeToPdf(docRef.current), fileName); return true; })}>
        {busy ? t("جارِ التجهيز…", "Preparing…") : t("تنزيل PDF", "Download PDF")}</button>
    </div>
  );
}

export function PayslipView({ doc, lang }) {
  const ref = useRef(null);
  const org = useDocumentOrg(doc.branch_id);
  const lh = useLetterhead(doc.branch_id);
  return (
    <>
      <DocActions docRef={ref} fileName={`payslip-${doc.run?.period || ""}-${doc.employee?.code || ""}.pdf`} title="Payslip" />
      <A4Viewer><PayslipDocument ref={ref} doc={doc} org={org} letterhead={lh} lang={lang} /></A4Viewer>
    </>
  );
}

/** download the attested copy of a letter (0051) — the employee or HR */
export async function downloadAttested(letterId) {
  const f = await rpc("letter_attested_file", { p_letter: letterId });
  const blob = await (await fetch(f.data)).blob();
  downloadBlob(blob, f.file_name || "attested.pdf");
  return true;
}

/** chamber attestation of a letter: the three steps, notes, and the attested copy (0051) */
export function AttestTimeline({ letter, audience = "employee", children }) {
  const { t, lang } = useApp();
  const [act, busy] = useAction();
  const b = attestBadge(letter);
  if (!b) return null;
  const steps = attestSteps(letter);
  const next = audience === "admin" ? attestNextStep(letter) : null;
  const note = audience === "admin" ? null : employeeAttestNote(letter);
  return (
    <section className="attest-box no-print">
      <div className="attest-h">
        <b>{t("التصديق من الغرفة التجارية", "Chamber of commerce attestation")}</b>
        <Badge kind={b.tone}>{lang === "en" ? b.en : b.ar}</Badge>
      </div>
      <ol className="attest-steps">{steps.map((s) => (
        <li key={s.key} className={`${s.done ? "done" : ""} ${s.current ? "cur" : ""}`}>
          <span className="attest-dot" aria-hidden="true">{s.done ? "✓" : ""}</span>
          <div><div>{lang === "en" ? s.en : s.ar}</div>
            {s.at && <div className="muted ltr" style={{ fontSize: 11 }}>{fmtDate(s.at)}</div>}
            {s.note && <div className="muted" style={{ fontSize: 12 }}>{s.note}</div>}</div>
        </li>))}</ol>
      {next && <div className="attest-next">{next.done ? t("الحالة:", "Status:") : t("الخطوة التالية:", "Next step:")} <b>{lang === "en" ? next.en : next.ar}</b>
        <span className="who">{t("المسؤول:", "Owner:")} {lang === "en" ? next.who_en : next.who_ar}</span></div>}
      {note && <div className="attest-next">{lang === "en" ? note.en : note.ar}</div>}
      {letter.attest_expected_on && letter.attest_status !== "attested" &&
        <div className="muted" style={{ fontSize: 12 }}>{t("الموعد المتوقع تقريباً:", "Expected around:")} <span className="ltr">{fmtDate(letter.attest_expected_on)}</span></div>}
      <div className="row" style={{ gap: 8, flexWrap: "wrap", marginTop: 8 }}>
        {letter.attest_file && <button className="btn primary sm" disabled={busy} onClick={() => act(() => downloadAttested(letter.id))}>
          {t("تنزيل النسخة المصدّقة", "Download the attested copy")}</button>}
        {children}
      </div>
    </section>
  );
}

export function LetterView({ letter, attestActions = null, audience = "employee" }) {
  const ref = useRef(null);
  const org = useDocumentOrg(letter.branch_id);
  const lh = useLetterhead(letter.branch_id);
  const [qr, setQr] = useState(null);
  const link = verifyUrl(publicOrigin(), letter.token);
  useEffect(() => {
    QRCode.toDataURL(link, { margin: 1, width: 260, errorCorrectionLevel: "M" }).then(setQr).catch(() => setQr(null));
  }, [link]);
  return (
    <>
      <AttestTimeline letter={letter} audience={audience}>{attestActions}</AttestTimeline>
      <DocActions docRef={ref} fileName={`${letter.number}.pdf`} title={letter.number} />
      <A4Viewer><LetterDocument ref={ref} letter={letter} org={org} letterhead={lh} qrImg={qr} verifyLink={link} /></A4Viewer>
    </>
  );
}

/**
 * The letter before it is issued (0053): the same LetterDocument as the issued letter, from the draft the
 * server builds with the issuing rules (hr_letter_preview / ess_request_letter_preview) — real employee data,
 * language, the branch letterhead, signer, signature and stamp. No number, token or PDF yet.
 */
export function LetterPreview({ letter }) {
  const { t, lang, can } = useApp();
  const missing = missingLetterFields(letter);
  const org = useDocumentOrg(letter.branch_id);
  const lh = useLetterhead(letter.branch_id);
  const br = useBranches();
  const en = letter.lang === "en";
  return (
    <>
      <div className="letter-pv-meta">
        <span>{t("اللغة:", "Language:")} <b>{en ? "English" : "العربية"}</b></span>
        <span>{t("الفرع:", "Branch:")} <b>{br.multi ? br.name(letter.branch_id) : (org?.name_ar || "—")}</b>
          <span className="muted"> · {lh ? t("بترويسة الفرع / الشركة", "on the letterhead") : t("بدون ترويسة مرفوعة", "no letterhead uploaded")}</span></span>
        <span>{t("الموقّع:", "Signed by:")} <b>{letter.signer_name || "—"}</b>{letter.signer_title ? ` — ${letter.signer_title}` : ""}</span>
        <span>{t("التوقيع والختم:", "Signature & stamp:")} <b>{letter.signature_image || letter.stamp_image
          ? [letter.signature_image && t("التوقيع", "signature"), letter.stamp_image && t("الختم", "stamp")].filter(Boolean).join(" + ")
          : letter.show_seal === false ? t("موقوف في الإعدادات", "switched off") : t("لا توجد صور مرفوعة", "no images uploaded")}</b></span>
        {letter.attestation === "chamber" && <span>{t("التصديق:", "Attestation:")} <b>{t("مصدّق من الغرفة التجارية — يبدأ «بانتظار التصديق»", "Chamber attested — starts «awaiting»")}</b></span>}
      </div>
      {missing.length > 0 && <div className="alert bad letter-missing-alert" role="alert">
        <b>{t("لا يمكن إصدار الخطاب — بيانات ناقصة في ملف الموظف:", "The letter cannot be issued — missing in the employee file:")}</b> {missingLabels(missing, lang)}
        <div style={{ marginTop: 4 }}>{t("أكمل البيانات في ملف الموظف ثم أعد المعاينة.", "Complete the employee record, then preview again.")}
          {letter.employee_id && can("hr.view") && <> <a href={`#/hr/employees?open=${letter.employee_id}`} target="_blank" rel="noreferrer">{t("فتح ملف الموظف للتعديل ←", "Open the employee record →")}</a></>}</div>
      </div>}
      {letter.salary_hidden && <div className="alert warn">{t("الخطاب يتضمن الراتب، والمعاينة لا تعرضه لأنك لا تملك صلاحية الرواتب. سيصدر الخطاب بالراتب.", "The letter states the salary; it is not shown because you lack the salaries permission. The letter is issued with it.")}</div>}
      <A4Viewer><LetterDocument letter={letter} org={org} letterhead={lh} qrImg={null} verifyLink={null} /></A4Viewer>
    </>
  );
}
