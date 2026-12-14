// Notification sender — a plain HTTP endpoint protected by CRON_SECRET (Vercel Cron calls it
// daily at 06:00 Riyadh on the Hobby plan (hourly once on Pro), see vercel.json; any scheduler can: curl -H "Authorization: Bearer $CRON_SECRET" …).
//  1. generate_notifications(): queues what is due (SQL, idempotent). The once-a-day kinds
//     (customer reminders, digest, expiry alerts) only from 06:00 Riyadh, so nothing reaches
//     a customer at night; approval e-mails every run (they are also queued at once by a trigger).
//  2. claims queued messages in small batches, renders them (src/lib/notifyTemplates.js),
//     delivers through api/_mail.js and records the result: sent | retry (backoff, max 5
//     attempts, in SQL) | failed | skipped (no provider configured — never an error).
// Per run at most NOTIFY_MAX_PER_RUN messages (default 50), one every NOTIFY_SEND_INTERVAL_MS
// (default 600 ms — Resend's default limit is 2 requests / second), within a time budget.
// Logs carry counts only — no addresses, names or bodies.
import crypto from "node:crypto";
import { serviceClient, send } from "../_lib.js";
import { createMailer, mailConfig } from "../_mail.js";
import { renderNotification } from "../../src/lib/notifyTemplates.js";

/** hour of day in Riyadh (UTC+3, no daylight saving) */
export const riyadhHour = (now = new Date()) => (now.getUTCHours() + 3) % 24;
export const DAILY_FROM_HOUR = 6;

export function authorized(header, secret) {
  if (!secret) return false;
  const a = Buffer.from(String(header || "")), b = Buffer.from(`Bearer ${secret}`);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

const intEnv = (v, dflt, min, max) => { const n = Number.parseInt(v, 10); return Number.isFinite(n) ? Math.min(Math.max(n, min), max) : dflt; };
const defaultSleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** the message handed to the mailer for one claimed outbox row */
export function toMail(row, rendered, env = {}) {
  const headers = {};
  // customers can opt out by replying (the body says so); mail clients show an "unsubscribe" link
  if (row.kind === "ar_reminder" && row.reply_to) headers["List-Unsubscribe"] = `<mailto:${row.reply_to}?subject=STOP>`;
  return { id: row.id, to: row.to_address, to_name: row.to_name, from_name: row.sender_name || env.MAIL_FROM_NAME || "GDXora",
           reply_to: row.reply_to, bcc: row.bcc, subject: rendered.subject, text: rendered.text, html: rendered.html, headers };
}

export async function runNotifications({ db, env = process.env, fetchImpl = globalThis.fetch, now = new Date(), sleep = defaultSleep } = {}) {
  const started = Date.now();
  const maxPerRun = intEnv(env.NOTIFY_MAX_PER_RUN, 50, 1, 500);
  const interval = intEnv(env.NOTIFY_SEND_INTERVAL_MS, 600, 0, 10000);
  const budgetMs = intEnv(env.NOTIFY_TIME_BUDGET_MS, 45000, 1000, 290000);
  const daily = riyadhHour(now) >= DAILY_FROM_HOUR;

  const gen = await db.rpc("generate_notifications", { p_daily: daily });
  if (gen.error) throw new Error(`generate_notifications: ${gen.error.message}`);

  const mailer = createMailer(env, fetchImpl);
  const reason = mailer ? null : mailConfig(env).reason;
  const out = { generated: gen.data, provider: mailer?.name || null, sent: 0, retry: 0, failed: 0, skipped: 0 };
  let handled = 0;
  while (handled < maxPerRun && Date.now() - started < budgetMs) {
    const { data: batch, error } = await db.rpc("claim_notifications", { p_limit: Math.min(10, maxPerRun - handled) });
    if (error) throw new Error(`claim_notifications: ${error.message}`);
    if (!batch?.length) break;
    for (const row of batch) {
      handled += 1;
      let rendered = null, result, err = null, providerId = null;
      try {
        rendered = renderNotification(row, { appUrl: env.APP_URL });
      } catch (e) {
        result = "failed"; err = `render: ${e.message}`;
      }
      if (rendered) {
        if (!mailer) { result = "skipped"; err = reason; }
        else {
          try {
            providerId = (await mailer.send(toMail(row, rendered, env)))?.id || null;
            result = "sent";
          } catch (e) {
            result = e?.retry ? "retry" : "failed"; err = e?.message || String(e);
          }
          if (interval) await sleep(interval);
        }
      }
      const m = await db.rpc("mark_notification", {
        p_id: row.id, p_result: result, p_error: err, p_subject: rendered?.subject ?? null, p_text: rendered?.text ?? null,
        p_html: rendered?.html ?? null, p_provider: mailer?.name ?? null, p_provider_id: providerId,
      });
      if (m.error) throw new Error(`mark_notification: ${m.error.message}`);
      out[result] += 1;
    }
  }
  return out;
}

export default async function handler(req, res) {
  if (!authorized(req.headers.authorization, process.env.CRON_SECRET)) return send(res, 401, { error: "unauthorized" });
  try {
    const db = serviceClient();
    const out = await runNotifications({ db });
    // employee portal (0048): suspend the accounts of employees whose termination date has passed
    // (the portal already refuses them on every call; this keeps the account status in step)
    const leavers = await db.rpc("portal_suspend_leavers", {});
    if (leavers.error) console.error("portal_suspend_leavers failed:", leavers.error.message);
    else out.portal_suspended = leavers.data;
    console.log("notifications", JSON.stringify({ provider: out.provider, sent: out.sent, retry: out.retry, failed: out.failed, skipped: out.skipped }));
    send(res, 200, out);
  } catch (e) {
    console.error("notifications failed:", e.message);
    send(res, 500, { error: e.message });
  }
}
