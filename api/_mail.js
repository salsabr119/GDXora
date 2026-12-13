// Provider-agnostic e-mail adapter for the notification sender (api/cron/notifications.js).
// createMailer(env) → { name, send(message) } or null when nothing is configured.
//   • Resend (HTTP API)  — RESEND_API_KEY + MAIL_FROM (an address on a domain verified in Resend)
//   • SMTP               — not implemented: Node has no SMTP client built in and we add no
//                          dependency for it. SMTP_HOST alone is reported as "not supported".
//                          To add one, implement send() below with the same contract.
// send() resolves { id } or throws MailError { retry } — retry=true for transient failures
// (network, timeout, 429, 5xx), false for permanent ones (bad address, rejected sender…).
// Nothing here logs addresses or bodies.

export class MailError extends Error {
  constructor(message, retry) { super(message); this.retry = Boolean(retry); }
}

/** a header-safe display name: no CR/LF, quotes or angle brackets, ≤ 80 chars */
export function cleanName(s) {
  return String(s ?? "").replace(/[\r\n"<>]+/g, " ").replace(/\s+/g, " ").trim().slice(0, 80);
}
const ADDR = /^[^@\s<>,;:"()[\]\\]+@[^@\s<>,;:"()[\]\\]+\.[^@\s<>,;:"()[\]\\]+$/;
export const isAddress = (s) => typeof s === "string" && s.length <= 254 && ADDR.test(s);

/** `"Name" <addr>` (or the bare address) */
export function formatAddress(name, addr) {
  const n = cleanName(name);
  return n ? `"${n}" <${addr}>` : addr;
}

/** which provider the environment configures, and why not when none */
export function mailConfig(env = process.env) {
  if (env.RESEND_API_KEY) {
    if (!isAddress(env.MAIL_FROM || "")) return { provider: null, reason: "no provider configured (MAIL_FROM missing or invalid)" };
    return { provider: "resend", from: env.MAIL_FROM };
  }
  if (env.SMTP_HOST) return { provider: null, reason: "no provider configured (SMTP is not supported yet — set RESEND_API_KEY)" };
  return { provider: null, reason: "no provider configured" };
}

const RESEND_URL = "https://api.resend.com/emails";

function resendMailer(env, fetchImpl) {
  const from = env.MAIL_FROM;
  return {
    name: "resend",
    /** msg: { id, to, to_name, from_name, reply_to, bcc, subject, text, html, headers } */
    async send(msg) {
      if (!isAddress(msg.to)) throw new MailError("invalid recipient address", false);
      const body = {
        from: formatAddress(msg.from_name, from),
        to: [msg.to],
        subject: String(msg.subject || "").replace(/[\r\n]+/g, " "),
        text: msg.text,
        html: msg.html,
      };
      if (isAddress(msg.reply_to || "")) body.reply_to = msg.reply_to;
      if (isAddress(msg.bcc || "")) body.bcc = [msg.bcc];
      if (msg.headers && Object.keys(msg.headers).length) body.headers = msg.headers;
      let r;
      try {
        r = await fetchImpl(RESEND_URL, {
          method: "POST",
          headers: {
            Authorization: `Bearer ${env.RESEND_API_KEY}`, "Content-Type": "application/json", "User-Agent": "GDXora-Notifications/1",
            // the same message is never delivered twice, even if a run dies after sending
            ...(msg.id != null ? { "Idempotency-Key": `gdxora-notification-${msg.id}` } : {}),
          },
          body: JSON.stringify(body),
          signal: AbortSignal.timeout(15000),
        });
      } catch (e) {
        throw new MailError(`network error: ${e?.name === "TimeoutError" ? "timeout" : e?.message || e}`, true);
      }
      let j = null;
      try { j = await r.json(); } catch { /* empty body */ }
      if (r.ok) return { id: j?.id || null };
      const detail = j?.message ? `: ${String(j.message).slice(0, 200)}` : "";
      throw new MailError(`HTTP ${r.status}${detail}`, r.status === 429 || r.status >= 500);
    },
  };
}

/** the configured mailer, or null (callers then mark messages "skipped") */
export function createMailer(env = process.env, fetchImpl = globalThis.fetch) {
  const cfg = mailConfig(env);
  if (cfg.provider === "resend") return resendMailer(env, fetchImpl);
  return null;
}
