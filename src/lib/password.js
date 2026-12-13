// Password and one-time-code helpers shared by sign-up, reset, change password
// and two-factor screens. The server-side rules (Supabase Auth: minimum length,
// "letters_digits", leaked-password protection) are authoritative — these
// checks only explain the rules before the request is sent. Keep them in sync
// with supabase/config.toml and the dashboard (docs/SECURITY.md).

export const PASSWORD_MIN = 10;

// Arabic-Indic (٠-٩) and Persian (۰-۹) digits ↔ Latin digits. An Arabic keyboard
// types ١٢٣; we store Latin digits for new passwords and, on sign-in, also try
// the other form so accounts created either way still work.
export const toLatinDigits = (s) => String(s ?? "")
  .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660))
  .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0));
export const toArabicDigits = (s) => String(s ?? "").replace(/[0-9]/g, (d) => String.fromCharCode(0x660 + Number(d)));

/** problems with a new password ([] = acceptable), as { key, msg } for <Issues/> */
export function passwordIssues(password, t, { confirm, key = "password" } = {}) {
  const pw = toLatinDigits(password || "");
  const out = [];
  if (!pw) out.push({ key, msg: t("أدخل كلمة المرور", "Enter a password") });
  else {
    if (pw.length < PASSWORD_MIN) out.push({ key, msg: t(`كلمة المرور ${PASSWORD_MIN} أحرف على الأقل`, `The password must be at least ${PASSWORD_MIN} characters`) });
    if (!/[A-Za-z]/.test(pw)) out.push({ key, msg: t("كلمة المرور يجب أن تحتوي حرفاً إنجليزياً واحداً على الأقل (a-z)", "The password must contain at least one letter (a-z)") });
    if (!/[0-9]/.test(pw)) out.push({ key, msg: t("كلمة المرور يجب أن تحتوي رقماً واحداً على الأقل", "The password must contain at least one digit") });
  }
  if (confirm !== undefined && pw && toLatinDigits(confirm) !== pw) out.push({ key: "confirm", msg: t("تأكيد كلمة المرور لا يطابق", "The confirmation does not match the password") });
  return out;
}

export const passwordHint = (t) => t(`${PASSWORD_MIN} أحرف على الأقل، تتضمن حروفاً إنجليزية وأرقاماً`, `At least ${PASSWORD_MIN} characters, with letters and digits`);

/** a 6-digit authenticator code typed with any digits / spaces → "123456" (or the cleaned input) */
export const normaliseOtp = (s) => toLatinDigits(s).replace(/[\s-]/g, "");
export const isOtp = (s) => /^[0-9]{6}$/.test(normaliseOtp(s));
