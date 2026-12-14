// Account security: two-factor authentication (TOTP authenticator app via
// Supabase Auth MFA), password change / reset, and the company's two-factor
// policy. The database enforces the policy (migration 0032): a member it
// applies to gets no data with an aal1 session — these screens get them to aal2.
// Recovery codes (migration 0034): ten one-time codes shown once after the
// first enrolment; a code removes the lost authenticator via /api/mfa-recover.
import { useEffect, useState } from "react";
import { rpc, api } from "../supabase.js";
import * as auth from "../lib/auth.js";
import { useApp, useAction, useData, Issues, useIssues, PageHead, Panel, Field, Badge, Loading, DateText, Modal, confirmDialog } from "../ui.jsx";
import { passwordIssues, passwordHint, toLatinDigits, normaliseOtp, isOtp } from "../lib/password.js";
import { localStamp } from "../lib/format.js";
import { isRecoveryCode, formatRecoveryCode, recoveryCodesText, RECOVERY_LOW } from "../lib/recoveryCodes.js";
import { MyBranchPanel } from "./branchSettings.jsx";

const must = ({ data, error }) => { if (error) throw error; return data; };
const otpIssue = (code, t) => (isOtp(code) ? [] : [{ key: "code", msg: t("أدخل الرمز المكوّن من 6 أرقام من تطبيق المصادقة", "Enter the 6-digit code from your authenticator app") }]);

function OtpInput({ value, onChange, invalid, autoFocus }) {
  const { t } = useApp();
  return (
    <Field label={t("رمز التحقق (6 أرقام)", "Verification code (6 digits)")} required invalid={invalid}
           hint={t("يمكن كتابته بالأرقام العربية أو الإنجليزية", "Arabic or Latin digits are fine")}>
      <input dir="ltr" inputMode="numeric" autoComplete="one-time-code" maxLength={12} autoFocus={autoFocus}
             style={{ letterSpacing: 4, fontSize: 18, textAlign: "center" }}
             value={value} onChange={(e) => onChange(toLatinDigits(e.target.value))} />
    </Field>
  );
}

/* ── full-screen card used before the app opens ──────────────────────── */
function GateCard({ title, sub, children }) {
  const { t, lang, setLang } = useApp();
  return (
    <div className="auth">
      <div className="card" style={{ width: "min(480px, 100%)" }}>
        <div className="row" style={{ alignItems: "flex-start" }}><img className="logo-img" src="/logo.png" alt="Global Drive" /><span style={{ flex: 1 }} />
          <button type="button" className="btn ghost sm" onClick={() => setLang(lang === "ar" ? "en" : "ar")}>{lang === "ar" ? "EN" : "ع"}</button></div>
        <div className="brand" style={{ fontSize: 22 }}>{title}</div>
        {sub && <div className="tag">{sub}</div>}
        {children}
        <div className="row" style={{ marginTop: 14 }}>
          <button type="button" className="btn ghost sm" onClick={() => auth.signOut()}>{t("خروج", "Sign out")}</button>
        </div>
      </div>
    </div>
  );
}

/* ── recovery codes: shown once, survives the switch from a gate to the app ── */
let shownCodes = null;
const codeListeners = new Set();
function setShownCodes(codes) { shownCodes = codes; codeListeners.forEach((f) => f(codes)); }
/** subscribe to "a set of codes was shown / closed" (to refresh the count) */
function useShownCodes() {
  const [c, setC] = useState(shownCodes);
  useEffect(() => { codeListeners.add(setC); setC(shownCodes); return () => { codeListeners.delete(setC); }; }, []);
  return c;
}

/** a new set of recovery codes (needs an aal2 session; the old set stops working) — shown once */
async function issueRecoveryCodes() {
  const codes = await rpc("regenerate_mfa_recovery_codes");
  setShownCodes({ codes: codes || [], stamp: localStamp() });
  return codes;
}

/** rendered by App next to <ConfirmHost/> (in the app and on the two-factor gate) */
export function RecoveryCodesHost() {
  const { t, session, notify } = useApp();
  const c = useShownCodes();
  const [saved, setSaved] = useState(false);
  useEffect(() => { setSaved(false); }, [c]);
  if (!c) return null;
  const text = recoveryCodesText(c.codes, { email: session?.user?.email, stamp: c.stamp });
  async function copy() {
    try { await navigator.clipboard.writeText(text); setSaved(true); notify(t("تم نسخ الرموز", "Codes copied"), "ok"); }
    catch { notify(t("تعذّر النسخ — حدّد الرموز وانسخها يدوياً", "Could not copy — select the codes and copy them by hand"), "bad"); }
  }
  function download() {
    const a = document.createElement("a");
    a.href = URL.createObjectURL(new Blob([text], { type: "text/plain;charset=utf-8" }));
    a.download = `GDXora-recovery-codes-${c.stamp.slice(0, 10)}.txt`;
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
    setSaved(true);
  }
  async function close() {
    if (!saved && !await confirmDialog({ danger: true, message: t("لن تظهر هذه الرموز مرة أخرى. هل حفظتها في مكان آمن؟",
      "These codes will not be shown again. Have you saved them somewhere safe?"), confirm: t("نعم، حفظتها", "Yes, saved") })) return;
    setShownCodes(null);
  }
  return (
    <Modal title={t("رموز الاسترداد الاحتياطية", "Recovery codes")} onClose={close}
           footer={<><button className="btn" onClick={copy}>{t("نسخ", "Copy")}</button>
             <button className="btn" onClick={download}>{t("تنزيل ملف نصي", "Download .txt")}</button>
             <span style={{ flex: 1 }} /><button className="btn primary" onClick={close}>{t("حفظتها — إغلاق", "Saved — close")}</button></>}>
      <div className="grid" style={{ gap: 12 }}>
        <div className="alert warn" style={{ margin: 0 }}>
          <b>{t("احفظ هذه الرموز الآن — لن تظهر مرة أخرى.", "Save these codes now — they will not be shown again.")}</b>
          <div style={{ fontSize: 13, marginTop: 4 }}>{t("إن فقدت جوالك تدخل بكلمة المرور ثم بأحد هذه الرموز. كل رمز يعمل مرة واحدة. احفظها بعيداً عن جوالك (مدير كلمات مرور أو ورقة مطبوعة)، ولا تشاركها مع أحد.",
            "If you lose your phone, sign in with your password and one of these codes. Each code works once. Keep them away from your phone (a password manager or a printed sheet) and share them with no one.")}</div>
        </div>
        <div dir="ltr" className="mono" style={{ display: "grid", gridTemplateColumns: "repeat(2, minmax(0, 1fr))", gap: "6px 24px", fontSize: 17, letterSpacing: 1, userSelect: "all", justifySelf: "center" }}>
          {c.codes.map((x) => <span key={x}>{formatRecoveryCode(x)}</span>)}
        </div>
      </div>
    </Modal>
  );
}

/** «فقدت جهازي»: password already entered (aal1) + a recovery code → the authenticator is removed */
function RecoverWithCode({ onBack }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [code, setCode] = useState("");
  const [done, setDone] = useState(false);
  async function submit(e) {
    e.preventDefault();
    if (!iss.check(isRecoveryCode(code) ? [] : [{ key: "rcode", msg: t("أدخل الرمز الاحتياطي المكوّن من 8 خانات بالشكل ABCD-2345", "Enter the 8-character recovery code, like ABCD-2345") }])) return;
    const ok = await act(async () => { await api("/api/mfa-recover", { code: formatRecoveryCode(code) }); return true; });
    if (ok) setDone(true);
  }
  // the server ended every session of the account: clear this browser's copy too
  const again = () => auth.signOut({ scope: "local" });
  if (done) return (
    <div className="grid" style={{ gap: 12 }}>
      <Badge kind="ok">{t("تم استخدام الرمز", "Code accepted")}</Badge>
      <div>{t("أزلنا تطبيق المصادقة القديم من حسابك. سجّل الدخول من جديد بكلمة المرور، ثم فعّل التحقق بخطوتين بجوالك الجديد من «حسابي والأمان» — وإن كانت شركتك تُلزم به فستُطلب منك إعادة التفعيل مباشرة. ستحصل على رموز احتياطية جديدة بعد التفعيل.",
        "We removed the old authenticator from your account. Sign in again with your password, then set up two-step verification on your new phone (My account & security) — if your company requires it you will be asked to right away. You get new recovery codes after setting it up.")}</div>
      <button type="button" className="btn primary" onClick={again}>{t("تسجيل الدخول من جديد", "Sign in again")}</button>
    </div>
  );
  return (
    <form onSubmit={submit} noValidate className="grid" style={{ gap: 12 }}>
      <Issues issues={iss.issues} />
      <div className="muted" style={{ fontSize: 13 }}>{t("أدخل أحد الرموز الاحتياطية التي حفظتها عند تفعيل التحقق بخطوتين. سيُزال تطبيق المصادقة القديم من حسابك لتسجّل الدخول وتفعّله على جهازك الجديد.",
        "Enter one of the recovery codes you saved when you turned on two-step verification. The old authenticator is removed so you can sign in and set it up on your new device.")}</div>
      <Field label={t("الرمز الاحتياطي", "Recovery code")} required invalid={iss.has("rcode")} hint={t("مثل ABCD-2345 — الأحرف الصغيرة والمسافات مقبولة", "Like ABCD-2345 — lowercase and spaces are fine")}>
        <input dir="ltr" autoComplete="one-time-code" autoCapitalize="characters" spellCheck={false} maxLength={20} autoFocus
               style={{ letterSpacing: 3, fontSize: 18, textAlign: "center" }} value={code} onChange={(e) => setCode(e.target.value)} />
      </Field>
      <div className="row"><button className="btn primary" disabled={busy}>{t("استخدام الرمز", "Use code")}</button>
        <button type="button" className="btn ghost" onClick={onBack}>{t("رجوع إلى رمز التطبيق", "Back to the app code")}</button></div>
      <span className="muted" style={{ fontSize: 12 }}>{t("ليست لديك رموز احتياطية؟ اطلب من مسؤول النظام لدى Global Drive إزالة التحقق بخطوتين من حسابك.",
        "No recovery codes? Ask the Global Drive platform administrator to remove two-step verification from your account.")}</span>
    </form>
  );
}

/** after the password: ask for the authenticator code (session aal1 → aal2) */
export function MfaChallenge() {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [code, setCode] = useState("");
  const [factorId, setFactorId] = useState(null);
  const [recover, setRecover] = useState(false);
  const f = useData(async () => must(await auth.mfa.listFactors()).totp || [], []);
  const factors = f.data || [];
  const chosen = factorId || factors[0]?.id;

  async function submit(e) {
    e.preventDefault();
    if (!iss.check(otpIssue(code, t))) return;
    // success replaces the session (aal2); App re-reads it through onAuthStateChange
    await act(async () => { must(await auth.mfa.challengeAndVerify({ factorId: chosen, code: normaliseOtp(code) })); });
    setCode("");
  }
  if (recover) return (
    <GateCard title={t("استخدام رمز احتياطي", "Use a recovery code")}>
      <RecoverWithCode onBack={() => setRecover(false)} />
    </GateCard>
  );
  return (
    <GateCard title={t("التحقق بخطوتين", "Two-step verification")}
              sub={t("افتح تطبيق المصادقة على جوالك وأدخل الرمز الظاهر لحساب GDXora.", "Open your authenticator app and enter the code shown for GDXora.")}>
      <form onSubmit={submit} noValidate className="grid" style={{ gap: 12 }}>
        <Issues issues={iss.issues} />
        {factors.length > 1 && <Field label={t("التطبيق", "App")}>
          <select value={chosen || ""} onChange={(e) => setFactorId(e.target.value)}>
            {factors.map((x) => <option key={x.id} value={x.id}>{x.friendly_name || x.id.slice(0, 8)}</option>)}
          </select></Field>}
        <OtpInput value={code} onChange={setCode} invalid={iss.has("code")} autoFocus />
        <button className="btn primary" disabled={busy || f.loading}>{t("تحقق", "Verify")}</button>
        <button type="button" className="btn ghost sm" style={{ justifySelf: "start" }} onClick={() => { iss.clear(); setRecover(true); }}>
          {t("فقدت جهازي — استخدام رمز احتياطي", "Lost my device — use a recovery code")}</button>
      </form>
    </GateCard>
  );
}

/** enrol a TOTP authenticator: QR + secret, then confirm with a code */
export function MfaEnroll({ onDone, onCancel }) {
  const { t, notifyError } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [enr, setEnr] = useState(null);     // { id, totp: { qr_code, secret, uri } }
  const [code, setCode] = useState("");

  async function start() {
    const r = await act(async () => {
      // an abandoned enrolment leaves an unverified factor behind — clear it first
      const all = must(await auth.mfa.listFactors()).all || [];
      for (const x of all.filter((x) => x.status !== "verified")) must(await auth.mfa.unenroll({ factorId: x.id }));
      const stamp = localStamp();
      return must(await auth.mfa.enroll({ factorType: "totp", issuer: "GDXora", friendlyName: `GDXora ${stamp}` }));
    });
    if (r) setEnr(r);
  }
  async function verify(e) {
    e.preventDefault();
    if (!iss.check(otpIssue(code, t))) return;
    const ok = await act(async () => { must(await auth.mfa.challengeAndVerify({ factorId: enr.id, code: normaliseOtp(code) })); return true; },
      t("تم تفعيل التحقق بخطوتين", "Two-step verification is on"));
    if (ok) {
      // recovery codes: a new set with the first authenticator (or when none are left);
      // adding a second device keeps the codes the user already saved
      try {
        const verified = (must(await auth.mfa.listFactors()).all || []).filter((x) => x.status === "verified").length;
        const left = (await rpc("my_mfa_recovery_status"))?.[0]?.remaining || 0;
        if (verified <= 1 || left === 0) await issueRecoveryCodes();
      } catch (err) { notifyError(err); }
      setEnr(null); setCode(""); onDone?.();
    }
  }
  async function cancel() {
    if (enr) await auth.mfa.unenroll({ factorId: enr.id });
    setEnr(null); setCode(""); iss.clear(); onCancel?.();
  }

  if (!enr) return (
    <div className="grid" style={{ gap: 10 }}>
      <div className="muted" style={{ fontSize: 13 }}>{t("تحتاج تطبيق مصادقة على جوالك مثل Google Authenticator أو Microsoft Authenticator أو 1Password.",
        "You need an authenticator app on your phone, e.g. Google Authenticator, Microsoft Authenticator or 1Password.")}</div>
      <div className="row"><button type="button" className="btn primary" onClick={start} disabled={busy}>{t("بدء التفعيل", "Set up")}</button>
        {onCancel && <button type="button" className="btn ghost" onClick={cancel}>{t("إلغاء", "Cancel")}</button>}</div>
    </div>
  );
  return (
    <form onSubmit={verify} noValidate className="grid" style={{ gap: 12 }}>
      <Issues issues={iss.issues} />
      <div>1. {t("امسح الرمز بتطبيق المصادقة:", "Scan this code with your authenticator app:")}</div>
      <img src={enr.totp.qr_code} alt="QR" style={{ width: 190, height: 190, background: "#fff", padding: 8, borderRadius: 8, justifySelf: "center" }} />
      <div className="muted" style={{ fontSize: 12 }}>{t("أو أدخل هذا المفتاح يدوياً:", "Or enter this key manually:")}
        <div className="mono" dir="ltr" style={{ userSelect: "all", wordBreak: "break-all", fontSize: 13, marginTop: 4 }}>{enr.totp.secret}</div></div>
      <div>2. {t("أدخل الرمز الذي يظهر في التطبيق:", "Enter the code the app shows:")}</div>
      <OtpInput value={code} onChange={setCode} invalid={iss.has("code")} autoFocus />
      <div className="row"><button className="btn primary" disabled={busy}>{t("تأكيد وتفعيل", "Confirm & turn on")}</button>
        <button type="button" className="btn ghost" onClick={cancel}>{t("إلغاء", "Cancel")}</button></div>
    </form>
  );
}

/** the company requires 2FA from this member and they have no authenticator yet */
export function MfaRequired() {
  const { t, org } = useApp();
  return (
    <GateCard title={t("التحقق بخطوتين مطلوب", "Two-step verification required")}
              sub={t(`تُلزم شركة «${org?.name_ar || ""}» بالتحقق بخطوتين لحسابك. فعّله الآن للمتابعة — لن تظهر بيانات الشركة قبل ذلك.`,
                     `${org?.name_en || org?.name_ar || "Your company"} requires two-step verification for your account. Turn it on to continue — company data stays hidden until then.`)}>
      <MfaEnroll />
    </GateCard>
  );
}

/** «التحقق بخطوتين» in the user's own settings */
export function TwoFactorPanel() {
  const { t, aal } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [adding, setAdding] = useState(false);
  const d = useData(async () => (must(await auth.mfa.listFactors()).all || []).filter((x) => x.status === "verified"), []);
  const factors = d.data || [];
  const shown = useShownCodes();
  const rc = useData(async () => (await rpc("my_mfa_recovery_status"))?.[0] || { remaining: 0 }, [shown]);
  const left = rc.data?.remaining ?? null;

  async function regenerate() {
    if (!iss.check([aal !== "aal2" && t("سجّل الدخول برمز تطبيق المصادقة أولاً ثم أنشئ الرموز", "Sign in with your authenticator code first, then create the codes")])) return;
    if (left > 0 && !await confirmDialog({ danger: true, message: t("إنشاء رموز احتياطية جديدة؟\nستتوقف الرموز السابقة كلها عن العمل.",
      "Create new recovery codes? All your previous codes stop working.") })) return;
    await act(issueRecoveryCodes);
  }

  async function remove(x) {
    const last = factors.length === 1;
    if (!await confirmDialog(last
      ? t("إزالة آخر تطبيق مصادقة؟\nسيتوقف التحقق بخطوتين لحسابك. إن كانت شركتك تُلزم به فلن تصل إلى بياناتها حتى تفعّله من جديد.",
          "Remove your last authenticator? Two-step verification turns off. If your company requires it, you lose access to its data until you set it up again.")
      : t("إزالة تطبيق المصادقة هذا؟", "Remove this authenticator?"))) return;
    const ok = await act(async () => { must(await auth.mfa.unenroll({ factorId: x.id })); return true; }, t("تمت الإزالة", "Removed"));
    if (ok) { await auth.refreshSession(); d.reload(); }
  }
  return (
    <Panel title={t("التحقق بخطوتين", "Two-step verification")}
           actions={!adding && <button className="btn sm primary" onClick={() => setAdding(true)}>{factors.length ? t("+ تطبيق آخر", "+ Another app") : t("تفعيل", "Turn on")}</button>}>
      <div className="grid" style={{ gap: 12 }}>
        <div>{factors.length ? <Badge kind="ok">{t("مفعّل", "On")}</Badge> : <Badge kind="warn">{t("غير مفعّل", "Off")}</Badge>}{" "}
          <span className="muted" style={{ fontSize: 13 }}>{t("بعد كلمة المرور يُطلب رمز من تطبيق المصادقة على جوالك. يُنصح بإضافة جهازين حتى لا تفقد الوصول إن ضاع أحدهما.",
            "After your password you enter a code from the authenticator app on your phone. Adding two devices avoids losing access if one is lost.")}</span></div>
        {d.loading && !d.data ? <Loading /> : factors.map((x) => (
          <div key={x.id} className="row" style={{ justifyContent: "space-between", borderTop: "1px solid var(--line)", paddingTop: 8 }}>
            <div><b>{x.friendly_name || t("تطبيق مصادقة", "Authenticator app")}</b> <span className="muted" style={{ fontSize: 12 }}>· {t("أضيف", "added")} <DateText v={x.created_at} /></span></div>
            <button className="btn sm ghost" onClick={() => remove(x)} disabled={busy}>{t("إزالة", "Remove")}</button>
          </div>
        ))}
        {factors.length > 0 && (
          <div className="grid" style={{ gap: 8, borderTop: "1px solid var(--line)", paddingTop: 10 }}>
            <Issues issues={iss.issues} />
            <div className="row" style={{ justifyContent: "space-between", flexWrap: "wrap", gap: 8 }}>
              <div><b>{t("رموز الاسترداد الاحتياطية", "Recovery codes")}</b>{" "}
                {left === null ? null : left === 0 ? <Badge kind="bad">{t("لا توجد رموز", "None")}</Badge>
                  : <Badge kind={left <= RECOVERY_LOW ? "warn" : "ok"}>{t(`${left} متبقية`, `${left} left`)}</Badge>}</div>
              <button className="btn sm" onClick={regenerate} disabled={busy}>{t("إنشاء رموز احتياطية جديدة", "Create new recovery codes")}</button>
            </div>
            <span className="muted" style={{ fontSize: 13 }}>{left !== null && left <= RECOVERY_LOW
              ? t("تبقّى لديك عدد قليل من الرموز الاحتياطية — أنشئ مجموعة جديدة واحفظها، حتى لا تفقد الوصول إن ضاع جوالك.",
                  "You have few recovery codes left — create a new set and save it so you do not lose access if your phone is lost.")
              : t("إن فقدت جوالك تدخل بكلمة المرور ثم بأحد هذه الرموز (كل رمز مرة واحدة).",
                  "If you lose your phone, sign in with your password and one of these codes (each works once).")}</span>
          </div>
        )}
        {adding && <MfaEnroll onDone={() => { setAdding(false); d.reload(); }} onCancel={() => setAdding(false)} />}
      </div>
    </Panel>
  );
}

function NewPasswordForm({ onSaved, submitLabel, okMsg, autoFocus }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [f, setF] = useState({ password: "", confirm: "" });
  async function submit(e) {
    e.preventDefault();
    if (!iss.check(passwordIssues(f.password, t, { confirm: f.confirm }))) return;
    // password_set: the account has chosen a password (src/lib/passwordSetup.js — ends the «حدد كلمة المرور» gate)
    const ok = await act(async () => { must(await auth.updateUser({ password: toLatinDigits(f.password), data: { password_set: true } })); return true; },
      okMsg || t("تم تغيير كلمة المرور", "Password changed"));
    if (ok) { setF({ password: "", confirm: "" }); onSaved?.(); }
  }
  return (
    <form onSubmit={submit} noValidate className="grid" style={{ gap: 12, maxWidth: 420 }}>
      <Issues issues={iss.issues} />
      <Field label={t("كلمة المرور الجديدة", "New password")} required invalid={iss.has("password")} hint={passwordHint(t)}>
        <input type="password" dir="ltr" autoComplete="new-password" autoFocus={autoFocus} value={f.password} onChange={(e) => setF({ ...f, password: e.target.value })} /></Field>
      <Field label={t("تأكيد كلمة المرور", "Confirm password")} required invalid={iss.has("confirm")}>
        <input type="password" dir="ltr" autoComplete="new-password" value={f.confirm} onChange={(e) => setF({ ...f, confirm: e.target.value })} /></Field>
      <div><button className="btn primary" disabled={busy}>{submitLabel || t("حفظ كلمة المرور", "Save password")}</button></div>
    </form>
  );
}

/**
 * «حدد كلمة المرور»: full-screen step after an invite or reset-password link (src/lib/passwordSetup.js).
 * The app (portal or management) opens only once a password is saved.
 */
export function SetNewPassword({ reason = "recovery", email, onDone }) {
  const { t } = useApp();
  const invite = reason === "invite";
  return (
    <GateCard title={t("حدد كلمة المرور", "Set your password")}
              sub={invite
                ? t("مرحباً بك في GDXora. اختر كلمة مرور لحسابك قبل المتابعة — ستدخل بها في المرات القادمة من المتصفح أو تطبيق الجوال.",
                    "Welcome to GDXora. Choose a password for your account before you continue — you will sign in with it next time, on the web or in the mobile app.")
                : t("اختر كلمة مرور جديدة لحسابك قبل المتابعة.", "Choose a new password for your account before you continue.")}>
      {email && <div className="muted" dir="ltr" style={{ margin: "4px 0 12px", textAlign: "start" }}>{email}</div>}
      <NewPasswordForm onSaved={onDone} autoFocus submitLabel={t("حفظ والمتابعة", "Save and continue")}
                       okMsg={t("تم حفظ كلمة المرور", "Password saved")} />
    </GateCard>
  );
}

/* ── «حسابي والأمان»: available to every user ─────────────────────────── */
export function Account() {
  const { t, session } = useApp();
  return (
    <>
      <PageHead title={t("حسابي والأمان", "My account & security")} sub={session?.user?.email} />
      <MyBranchPanel />
      <TwoFactorPanel />
      <Panel title={t("تغيير كلمة المرور", "Change password")}><NewPasswordForm /></Panel>
    </>
  );
}

/* ── company policy: «إلزام التحقق بخطوتين» (Company settings) ─────────── */
export function MfaPolicyPanel() {
  const { t, org, refreshOrg, aal } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const d = useData(async () => (await rpc("my_mfa_requirements")).find((r) => r.org_id === org.id) || {}, [org.id]);
  const [f, setF] = useState(null);
  const cur = f || { mfa_owner: !!d.data?.mfa_owner, mfa_finance: !!d.data?.mfa_finance };

  async function save() {
    if (!iss.check([aal !== "aal2" && t("فعّل التحقق بخطوتين لحسابك أولاً (من «حسابي والأمان») ثم ادخل به قبل تغيير هذا الإعداد",
      "Turn on two-step verification for your own account first (My account & security) and sign in with it before changing this")])) return;
    const ok = await act(async () => { await rpc("set_org_mfa_policy", { p_owner: cur.mfa_owner, p_finance: cur.mfa_finance }); return true; }, t("تم الحفظ", "Saved"));
    if (ok) { setF(null); d.reload(); refreshOrg(); }
  }
  if (!d.data) return <Panel title={t("إلزام التحقق بخطوتين", "Require two-step verification")}><Loading /></Panel>;
  return (
    <Panel title={t("إلزام التحقق بخطوتين", "Require two-step verification")}
           actions={<button className="btn sm primary" onClick={save} disabled={busy}>{t("حفظ", "Save")}</button>}>
      <div className="grid" style={{ gap: 10 }}>
        <Issues issues={iss.issues} />
        <label className="row" style={{ gap: 8 }}><input type="checkbox" style={{ width: "auto" }} checked={cur.mfa_owner} onChange={(e) => setF({ ...cur, mfa_owner: e.target.checked })} />
          {t("مالك الشركة", "The company owner")}</label>
        <label className="row" style={{ gap: 8 }}><input type="checkbox" style={{ width: "auto" }} checked={cur.mfa_finance} onChange={(e) => setF({ ...cur, mfa_finance: e.target.checked })} />
          {t("كل من يملك صلاحيات مالية", "Everyone with financial permissions")}</label>
        <div className="muted" style={{ fontSize: 12, lineHeight: 1.8 }}>
          {t("الصلاحيات المالية: كل صلاحيات المحاسبة والمالية والرواتب (بما فيها العرض)، وعرض الرواتب وبيانات البنك، وإصدار الفواتير الضريبية، واعتماد تعديلات الميزانية، وإدارة مفاتيح API. المالك يملكها كلها ضمناً.",
             "Financial permissions: everything in accounting, finance and payroll (view included), salaries & bank details, issuing tax invoices, approving budget changes and managing API keys. The owner implicitly holds them all.")}
          <br />{t("التطبيق في قاعدة البيانات: من يشمله الإلزام لا يرى أي بيانات للشركة حتى يدخل بالرمز. يلزم أن تكون أنت قد دخلت بالتحقق بخطوتين لتغيير هذا الإعداد.",
             "Enforced in the database: members it covers see no company data until they sign in with a code. You must be signed in with two-step verification to change this.")}
        </div>
      </div>
    </Panel>
  );
}
