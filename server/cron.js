// In-container replacement for Vercel Cron. The schedules come from vercel.json
// ("crons") so there is one source of truth. Times are UTC, like Vercel Cron.
// Opt-in: CRON_ENABLED=1 (run it on ONE replica only, or use an external scheduler:
//   curl -fsS -H "Authorization: Bearer $CRON_SECRET" https://erp.example.sa/api/cron/webhooks).

const FIELDS = [
  { name: "minute", min: 0, max: 59 },
  { name: "hour", min: 0, max: 23 },
  { name: "day of month", min: 1, max: 31 },
  { name: "month", min: 1, max: 12, names: ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"] },
  { name: "day of week", min: 0, max: 7, names: ["sun", "mon", "tue", "wed", "thu", "fri", "sat"] },
];

function value(s, f) {
  const i = f.names ? f.names.indexOf(s.toLowerCase()) : -1;
  const n = i >= 0 ? i + (f.min === 1 ? 1 : 0) : /^\d+$/.test(s) ? Number(s) : NaN;
  if (!Number.isInteger(n) || n < f.min || n > f.max) throw new Error(`invalid ${f.name} "${s}"`);
  return n;
}

function field(src, f) {
  const out = new Set();
  for (const part of src.split(",")) {
    const [range, stepS] = part.split("/");
    const step = stepS === undefined ? 1 : Number(stepS);
    if (!Number.isInteger(step) || step < 1) throw new Error(`invalid step in ${f.name} "${part}"`);
    let lo, hi;
    if (range === "*") { lo = f.min; hi = f.max; }
    else if (range.includes("-")) { const [a, b] = range.split("-"); lo = value(a, f); hi = value(b, f); }
    else { lo = value(range, f); hi = stepS === undefined ? lo : f.max; }
    if (lo > hi) throw new Error(`invalid range in ${f.name} "${part}"`);
    for (let v = lo; v <= hi; v += step) out.add(f.name === "day of week" && v === 7 ? 0 : v);
  }
  return out;
}

/** "0 3 * * *" → matcher. Standard 5-field cron (lists, ranges, steps, month/day names). */
export function parseCron(expr) {
  const src = String(expr || "").trim().split(/\s+/);
  if (src.length !== 5) throw new Error(`cron "${expr}": expected 5 fields`);
  const [minute, hour, dom, month, dow] = src.map((s, i) => field(s, FIELDS[i]));
  return { expr, minute, hour, dom, month, dow, domAny: src[2] === "*", dowAny: src[4] === "*" };
}

/** does the schedule fire in the UTC minute of `date`? (day-of-month/day-of-week OR rule as in Vixie cron) */
export function cronMatches(cron, date) {
  const c = typeof cron === "string" ? parseCron(cron) : cron;
  if (!c.minute.has(date.getUTCMinutes()) || !c.hour.has(date.getUTCHours()) || !c.month.has(date.getUTCMonth() + 1)) return false;
  const d = c.dom.has(date.getUTCDate()), w = c.dow.has(date.getUTCDay());
  if (c.domAny && c.dowAny) return true;
  if (c.domAny) return w;
  if (c.dowAny) return d;
  return d || w;
}

/** the next UTC minute (after `from`) at which the schedule fires */
export function nextRun(cron, from = new Date()) {
  const c = typeof cron === "string" ? parseCron(cron) : cron;
  const t = new Date(Math.floor(from.getTime() / 60000) * 60000 + 60000);
  for (let i = 0; i < 60 * 24 * 366 * 2; i++, t.setTime(t.getTime() + 60000)) if (cronMatches(c, t)) return new Date(t);
  return null;
}

/** vercel.json → [{ path, schedule, cron }] (throws on an invalid entry, so a bad deploy fails at start) */
export function cronJobs(vercelConfig) {
  return (vercelConfig?.crons || []).map((j) => {
    if (!j?.path?.startsWith("/")) throw new Error(`cron entry without a path: ${JSON.stringify(j)}`);
    return { path: j.path, schedule: j.schedule, cron: parseCron(j.schedule) };
  });
}

/**
 * Start the scheduler. `call(path)` performs the request (the server calls itself over HTTP,
 * so routing, timeouts and CRON_SECRET auth are exactly those of an external caller).
 * A job is skipped while its previous run is still going.
 */
export function startScheduler(jobs, call, { log = console, now = () => new Date() } = {}) {
  const running = new Set();
  let timer = null, stopped = false;
  const tick = () => {
    const at = now();
    for (const job of jobs) {
      if (!cronMatches(job.cron, at)) continue;
      if (running.has(job.path)) { log.warn?.(`cron ${job.path}: previous run still going, skipped`); continue; }
      running.add(job.path);
      const started = Date.now();
      Promise.resolve().then(() => call(job.path))
        .then((r) => log.log?.(`cron ${job.path}: ${r?.status ?? "done"} in ${Date.now() - started} ms`))
        .catch((e) => log.error?.(`cron ${job.path} failed: ${e.message}`))
        .finally(() => running.delete(job.path));
    }
    schedule();
  };
  const schedule = () => {
    if (stopped) return;
    const ms = 60000 - (now().getTime() % 60000) + 50;       // just after the next minute boundary
    timer = setTimeout(tick, ms);
    timer.unref?.();
  };
  schedule();
  return { stop() { stopped = true; clearTimeout(timer); }, tick };
}
