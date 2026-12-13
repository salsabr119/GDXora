// Two-factor recovery codes (migration 0034). The database creates them and
// keeps only bcrypt hashes; these helpers clean what the user types and lay
// the codes out for copy / download. Keep in sync with mfa_recovery_normalise().
import { toLatinDigits } from "./password.js";

/** 32 symbols with no look-alikes: no 0/O, no 1/I */
export const RECOVERY_ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ";
export const RECOVERY_COUNT = 10;
/** at or below this many unused codes, /account warns */
export const RECOVERY_LOW = 2;

/** what the user typed → "ABCD2345": any case, spaces, dashes, Arabic-Indic digits */
export const normaliseRecoveryCode = (s) => toLatinDigits(s).replace(/[\s\-_]/g, "").toUpperCase();
/** 8 symbols of the alphabet once cleaned */
export const isRecoveryCode = (s) => /^[2-9A-HJ-NP-Z]{8}$/.test(normaliseRecoveryCode(s));
/** "abcd2345" → "ABCD-2345" */
export const formatRecoveryCode = (s) => { const c = normaliseRecoveryCode(s); return `${c.slice(0, 4)}-${c.slice(4)}`; };

/** the text file the user downloads / copies */
export function recoveryCodesText(codes, { email = "", stamp = "" } = {}) {
  return [
    "GDXora — رموز الاسترداد الاحتياطية / two-step verification recovery codes",
    email && `الحساب / Account: ${email}`,
    stamp && `أُنشئت / Created: ${stamp} (Riyadh)`,
    "",
    "كل رمز يُستخدم مرة واحدة فقط. احفظها في مكان آمن بعيداً عن جوالك.",
    "Each code works once. Keep them somewhere safe, away from your phone.",
    "",
    ...codes.map((c, i) => `${String(i + 1).padStart(2, " ")}. ${formatRecoveryCode(c)}`),
    "",
  ].filter((l) => l !== false && l !== undefined).join("\n");
}
