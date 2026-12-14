// Public letter verification (#/verify/<token>) — opened from the QR printed on an HR letter, without
// signing in. verify_letter() (0048, granted to anon) answers only: company, letter type, employee name,
// issue date, number and valid / revoked — never a salary or an ID number.
import { useEffect, useState } from "react";
import { rpc } from "../supabase.js";
import { fmtDate } from "../lib/format.js";
import { LETTER_TYPES } from "../lib/ess.js";

export function VerifyLetter({ token, lang = "ar", setLang }) {
  const [v, setV] = useState(undefined);
  const t = (ar, en) => (lang === "en" ? en : ar);
  useEffect(() => {
    let live = true;
    rpc("verify_letter", { p_token: token }).then((x) => live && setV(x)).catch(() => live && setV({ found: false, error: true }));
    return () => { live = false; };
  }, [token]);
  const en = lang === "en";
  const ok = v?.found && v.valid;
  return (
    <div className="verify-page" dir={en ? "ltr" : "rtl"}>
      <div className="verify-card">
        <div className="verify-top">
          <img src="/logo.png" alt="" />
          <span>{t("التحقق من خطاب", "Letter verification")}</span>
          {setLang && <button className="btn ghost sm" onClick={() => setLang(en ? "ar" : "en")}>{en ? "ع" : "EN"}</button>}
        </div>
        {v === undefined ? <p className="muted">{t("جارِ التحقق…", "Checking…")}</p> : !v.found ? (
          <div className="verify-state bad"><div className="verify-icon">✕</div>
            <h1>{t("لم يُعثر على الخطاب", "Letter not found")}</h1>
            <p>{t("رمز التحقق غير صحيح. لا تعتمد هذا الخطاب وتواصل مع الشركة المُصدِرة.", "The verification code is not valid. Do not rely on this letter; contact the issuing company.")}</p></div>
        ) : (
          <>
            <div className={`verify-state ${ok ? "ok" : "bad"}`}><div className="verify-icon">{ok ? "✓" : "✕"}</div>
              <h1>{ok ? t("خطاب صحيح وساري", "Genuine and valid") : t("خطاب ملغى", "This letter was revoked")}</h1>
              {!ok && v.revoked_at && <p>{t("أُلغي بتاريخ", "Revoked on")} <span className="ltr">{fmtDate(v.revoked_at)}</span></p>}</div>
            <dl className="verify-kv">
              <div><dt>{t("الجهة المُصدِرة", "Issued by")}</dt><dd>{en ? v.company_name_en || v.company_name_ar : v.company_name_ar}</dd></div>
              <div><dt>{t("نوع الخطاب", "Letter type")}</dt><dd>{LETTER_TYPES[v.letter_type]?.[en ? 1 : 0] || v.letter_type}</dd></div>
              <div><dt>{t("اسم الموظف", "Employee")}</dt><dd>{en ? v.employee_name_en || v.employee_name_ar : v.employee_name_ar}</dd></div>
              <div><dt>{t("رقم الخطاب", "Reference")}</dt><dd className="ltr">{v.number}</dd></div>
              <div><dt>{t("تاريخ الإصدار", "Issue date")}</dt><dd className="ltr">{fmtDate(v.issue_date)}</dd></div>
            </dl>
            <p className="muted verify-foot">{t("تعرض هذه الصفحة بيانات التحقق فقط. للاستفسار عن مضمون الخطاب تواصل مع الشركة.", "This page shows verification data only. For the letter's content, contact the company.")}</p>
          </>
        )}
        <div className="verify-brand">GDXora</div>
      </div>
    </div>
  );
}
