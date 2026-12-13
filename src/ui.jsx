// Shared UI: app context, hash router, and small building blocks.
import { Component, createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from "react";
import { friendlyError, isNotFound } from "./errors.js";
import { isStaleChunk, reloadForNewVersion } from "./lib/staleBuild.js";
import { money as fmtMoney, date as fmtDate } from "./lib/format.js";

/* ── app context ─────────────────────────────────────────────────────── */
export const AppCtx = createContext(null);
export const useApp = () => useContext(AppCtx);

/* ── hash router: #/sales/invoices/123 ───────────────────────────────── */
function currentPath() {
  const h = window.location.hash.replace(/^#/, "");
  return h.startsWith("/") ? h : "/";
}
export function useRoute() {
  const [path, setPath] = useState(currentPath());
  useEffect(() => {
    const on = () => setPath(currentPath());
    window.addEventListener("hashchange", on);
    return () => window.removeEventListener("hashchange", on);
  }, []);
  return path;
}
export const go = (path) => { window.location.hash = path; };

// in-app trail of visited pages, so "Back" returns where the user came from
// (e.g. payroll → its journal entry → back to the payroll, not the journal list)
const trail = [currentPath()];
window.addEventListener("hashchange", () => {
  const p = currentPath();
  if (trail.length > 1 && trail[trail.length - 2] === p) trail.pop();
  else if (trail[trail.length - 1] !== p) trail.push(p);
});
/** go back inside the app; opened directly (no in-app history) → the fallback list */
export function goBack(fallback) {
  if (trail.length > 1) window.history.back();
  else go(fallback);
}

/** match "/sales/invoices/:id" against a path → params or null */
export function match(pattern, path) {
  const a = pattern.split("/").filter(Boolean);
  const b = path.split("?")[0].split("/").filter(Boolean);
  if (a.length !== b.length) return null;
  const params = {};
  for (let i = 0; i < a.length; i++) {
    if (a[i].startsWith(":")) params[a[i].slice(1)] = decodeURIComponent(b[i]);
    else if (a[i] !== b[i]) return null;
  }
  return params;
}

/* ── data hook ───────────────────────────────────────────────────────── */
export function useData(loader, deps = []) {
  const { notifyError } = useApp();
  const [state, setState] = useState({ data: null, loading: true, error: null });
  const seq = useRef(0);
  const reload = useCallback(async () => {
    const n = ++seq.current;
    setState((s) => ({ ...s, loading: true }));
    try {
      const data = await loader();
      if (n === seq.current) setState({ data, loading: false, error: null });
    } catch (e) {
      if (n === seq.current) setState({ data: null, loading: false, error: e });
      notifyError(e);
    }
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps);
  useEffect(() => { reload(); }, [reload]);
  return { ...state, reload };
}

/** wrap an async action: busy flag + error toast + optional success toast */
export function useAction() {
  const { notifyError, notify } = useApp();
  const [busy, setBusy] = useState(false);
  const run = useCallback(async (fn, okMsg) => {
    setBusy(true);
    try {
      const r = await fn();
      if (okMsg && r !== false) notify(okMsg, "ok");   // false = the action stopped itself (problems shown in the form)
      return r;
    } catch (e) {
      notifyError(e);
      return undefined;
    } finally {
      setBusy(false);
    }
  }, [notify, notifyError]);
  return [run, busy];
}

/* ── toasts ──────────────────────────────────────────────────────────── */
/**
 * Toasts. `onNotFound(path)` (optional) is asked first when a record page finds no record: it resolves true
 * when it handled the case itself (e.g. offered to switch to the record's company), false for the usual toast.
 */
export function useToasts(lang, onNotFound) {
  const [items, setItems] = useState([]);
  const notFoundRef = useRef(onNotFound);
  notFoundRef.current = onNotFound;
  const lastNotFound = useRef({ path: null, at: 0 });
  // text may carry a second line ("what happened\nwhat to do next") — those stay longer
  const notify = useCallback((text, kind = "") => {
    const id = Math.random();
    setItems((x) => [...x.slice(-2), { id, text, kind }]);
    setTimeout(() => setItems((x) => x.filter((i) => i.id !== id)), kind === "bad" ? 8000 : String(text).includes("\n") ? 7000 : 4000);
  }, []);
  const notifyError = useCallback((e) => {
    if (isStaleChunk(e) && reloadForNewVersion()) return;   // new deployment: reload to the new version
    // a record page whose record is gone or in another company would otherwise sit on "Loading…" — go home
    if (isNotFound(e)) {
      const here = currentPath();
      if (here !== "/") go("/");
      const ask = notFoundRef.current;
      if (ask && here !== "/") {
        const now = Date.now();   // one page may fail more than one lookup — answer once
        if (lastNotFound.current.path === here && now - lastNotFound.current.at < 3000) return;
        lastNotFound.current = { path: here, at: now };
        Promise.resolve(ask(here)).catch(() => false)
          .then((handled) => { if (!handled) notify(friendlyError(e, lang), "bad"); });
        return;
      }
    }
    notify(friendlyError(e, lang), "bad");
  }, [notify, lang]);
  const view = (
    <div className="toasts">{items.map((i) => {
      const [head, ...rest] = String(i.text).split("\n");
      return <div key={i.id} className={`toast ${i.kind}`} role="status">
        {i.kind === "ok" && "✓ "}<b>{head}</b>{rest.length > 0 && <div className="toast-detail">{rest.join("\n")}</div>}
        <button className="toast-x" aria-label="close" onClick={() => setItems((x) => x.filter((y) => y.id !== i.id))}>×</button></div>;
    })}</div>
  );
  return { notify, notifyError, view };
}

/* ── building blocks ─────────────────────────────────────────────────── */
export function PageHead({ title, sub, children }) {
  return (
    <div className="page-head">
      <div className="grow"><h1>{title}</h1>{sub && <div className="sub">{sub}</div>}</div>
      {children}
    </div>
  );
}

export function Panel({ title, actions, children, pad = true }) {
  return (
    <div className="panel">
      {(title || actions) && <div className="panel-head"><h2 className="grow">{title}</h2>{actions}</div>}
      {pad ? <div className="panel-body">{children}</div> : children}
    </div>
  );
}

export function Money({ v, currency }) {
  const { lang } = useApp();
  const n = Number(v || 0);
  return <span className={n < 0 ? "neg" : ""}>{fmtMoney(n, lang, currency === null ? null : currency || "SAR")}</span>;
}
export function DateText({ v }) {
  const { lang } = useApp();
  return <>{fmtDate(v, lang)}</>;
}

export function Badge({ kind = "", children }) {
  return <span className={`badge ${kind}`}>{children}</span>;
}

export function Field({ label, required, hint, children, wide, invalid }) {
  return (
    <div className={`field ${wide ? "wide" : ""} ${invalid ? "invalid" : ""}`}>
      {label && <label>{label}{required && <span className="req"> *</span>}</label>}
      {children}
      {hint && <span className="hint">{hint}</span>}
    </div>
  );
}

export function Modal({ title, onClose, children, footer, wide }) {
  useEffect(() => {
    const k = (e) => { if (e.key === "Escape") onClose?.(); };
    window.addEventListener("keydown", k);
    return () => window.removeEventListener("keydown", k);
  }, [onClose]);
  return (
    <div className="overlay" onMouseDown={(e) => { if (e.target === e.currentTarget) onClose?.(); }}>
      <div className={`modal ${wide ? "wide" : ""}`} role="dialog" aria-modal="true">
        <div className="modal-head"><h2>{title}</h2><button className="btn ghost sm" onClick={onClose}>✕</button></div>
        <div className="modal-body">{children}</div>
        {footer && <div className="modal-foot">{footer}</div>}
      </div>
    </div>
  );
}

/**
 * Table with typed columns.
 * columns: [{ key, label, type: 'money'|'date'|'num'|'badge', render(row), n }]
 */
export function Table({ columns, rows, onRow, empty, footer, loading, exportName, exportable = true, ctx, exportTotals }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  if (loading && !rows) return <div className="empty">{t("جارِ التحميل…", "Loading…")}</div>;
  if (!rows || rows.length === 0) return <div className="empty">{empty || t("لا توجد بيانات بعد", "Nothing here yet")}</div>;
  const onExport = () => act(() => exportTable({ columns, rows: exportTotals ? [...rows, { ...exportTotals, __total: true }] : rows, t, name: exportName, ctx }));
  return (
    <>
      {exportable && <div className="tbl-tools"><button className="btn sm ghost" onClick={onExport} disabled={busy}>
        ⬇ {t("تصدير Excel", "Export to Excel")}</button></div>}
      <div className="tbl-wrap">
      <table className="tbl">
        <thead><tr>{columns.map((c) => <th key={c.key || c.label} className={c.type === "money" || c.type === "num" || c.n ? "n" : ""}>{c.label}</th>)}</tr></thead>
        <tbody>
          {rows.map((r, i) => (
            <tr key={r.id || i} className={onRow ? "click" : ""} onClick={onRow ? () => onRow(r) : undefined}>
              {columns.map((c) => (
                <td key={c.key || c.label} className={c.type === "money" || c.type === "num" || c.n ? "n" : ""}>
                  {c.render ? c.render(r, ctx) : c.type === "money" ? <Money v={r[c.key]} currency={null} />
                    : c.type === "date" ? <DateText v={r[c.key]} />
                    : c.type === "num" ? Number(r[c.key] || 0).toLocaleString("en")
                    : r[c.key] ?? "—"}
                </td>
              ))}
            </tr>
          ))}
        </tbody>
        {footer && <tfoot><tr>{footer}</tr></tfoot>}
      </table>
      </div>
    </>
  );
}

/** Plain value of a rendered cell, for export: numbers stay numbers, badges become their label. */
export function nodeText(node, t) {
  if (node === null || node === undefined || node === false || node === true) return "";
  if (typeof node === "string" || typeof node === "number") return node;
  if (Array.isArray(node)) {
    const parts = node.map((n) => nodeText(n, t)).filter((x) => x !== "");
    return parts.length === 1 ? parts[0] : parts.join(" ");
  }
  if (node.type === Money) return Number(node.props.v || 0);
  if (node.type === DateText) return node.props.v ? String(node.props.v).slice(0, 10) : "";
  if (node.type === StatusBadge) return statusLabel(node.props.status, t);
  if (typeof node.type === "function" && !node.props?.children) return "";   // e.g. buttons rendered by components
  return nodeText(node.props?.children, t);
}

async function exportTable({ columns, rows, t, name, ctx }) {
  const { exportXlsx } = await import("./lib/excel.js");
  const title = name || document.querySelector(".page-head h1")?.textContent || "export";
  const cols = columns.filter((c) => c.label && c.export !== false).map((c) => ({
    label: typeof c.label === "string" ? c.label : nodeText(c.label, t) || c.key,
    type: c.type === "money" || c.type === "num" ? c.type : c.type === "date" ? "date" : c.n ? "num" : "text",
    value: (r) => {
      if (r.__total) return r[c.key] ?? "";
      if (c.exportValue) return c.exportValue(r);
      if (!c.render) return c.type === "money" || c.type === "num" ? Number(r[c.key] || 0) : r[c.key];
      const v = nodeText(c.render(r, ctx), t);
      return v === "—" ? "" : v;
    },
  }));
  const stamp = new Date().toISOString().slice(0, 10);
  await exportXlsx({ filename: `${title} ${stamp}`, sheet: title, title: `${title} — ${stamp}`, columns: cols, rows,
                     rtl: document.documentElement.dir !== "ltr" });
  return true;
}

/** loading placeholder; after a while offers a retry (a failed load also shows an error toast) */
export function Loading() {
  const { t } = useApp();
  const [slow, setSlow] = useState(false);
  useEffect(() => { const id = setTimeout(() => setSlow(true), 8000); return () => clearTimeout(id); }, []);
  return (
    <div className="empty">
      {slow ? <>{t("تعذّر تحميل البيانات.", "Could not load the data.")} <button className="btn sm" onClick={() => window.location.reload()}>{t("إعادة المحاولة", "Retry")}</button></>
            : t("جارِ التحميل…", "Loading…")}
    </div>
  );
}

/* ── validation messages ─────────────────────────────────────────────
   Every "submit" checks its inputs first; when something is missing the
   user sees a red box listing exactly what to complete (never a silently
   disabled button). An issue is a string or { key, msg } — key highlights
   the matching field / line. */
export function useIssues() {
  const [issues, setIssues] = useState([]);
  const check = useCallback((list) => {
    const clean = (list || []).filter(Boolean).map((i) => (typeof i === "string" ? { msg: i } : i));
    setIssues(clean);
    return clean.length === 0;
  }, []);
  const clear = useCallback(() => setIssues([]), []);
  const has = useCallback((key) => issues.some((i) => i.key === key), [issues]);
  return { issues, check, clear, has };
}

export function Issues({ issues, title }) {
  const { t } = useApp();
  const ref = useRef(null);
  useEffect(() => { if (issues?.length) ref.current?.scrollIntoView({ behavior: "smooth", block: "center" }); }, [issues]);
  if (!issues?.length) return null;
  return (
    <div className="alert bad issues" role="alert" ref={ref}>
      <b>{title || t("الرجاء إكمال ما يلي قبل المتابعة:", "Please complete the following first:")}</b>
      <ul>{issues.map((i, k) => <li key={k}>{i.msg}</li>)}</ul>
    </div>
  );
}

/** keeps one broken screen from blanking the whole app */
export class ErrorBoundary extends Component {
  constructor(props) { super(props); this.state = { error: null }; }
  static getDerivedStateFromError(error) { return { error }; }
  componentDidCatch(error, info) { console.error(error, info?.componentStack); }
  render() {
    if (!this.state.error) return this.props.children;
    const ar = document.documentElement.lang !== "en";
    return (
      <div className="alert bad">
        {ar ? "حدث خطأ غير متوقع في هذه الشاشة." : "Something went wrong on this screen."}{" "}
        <button className="btn sm" onClick={() => window.location.reload()}>{ar ? "إعادة التحميل" : "Reload"}</button>
        <div className="mono" style={{ marginTop: 6 }}>{String(this.state.error.message || this.state.error)}</div>
      </div>
    );
  }
}

/** status → badge */
const statusMap = (t) => ({
    draft: ["", t("مسودة", "Draft")], posted: ["ok", t("مُرحّل", "Posted")], issued: ["ok", t("مُصدرة", "Issued")],
    reversed: ["warn", t("معكوس", "Reversed")], approved: ["info", t("معتمد", "Approved")],
    pending: ["warn", t("قيد الانتظار", "Pending")], rejected: ["bad", t("مرفوض", "Rejected")],
    cancelled: ["bad", t("ملغى", "Cancelled")], invoiced: ["ok", t("مفوتر", "Invoiced")],
    active: ["ok", t("نشط", "Active")], planned: ["", t("مخطط", "Planned")], on_hold: ["warn", t("متوقف", "On hold")],
    completed: ["info", t("مكتمل", "Completed")], closed: ["", t("مغلق", "Closed")], terminated: ["bad", t("منتهي", "Terminated")],
    on_leave: ["warn", t("في إجازة", "On leave")], open: ["ok", t("مفتوحة", "Open")],
    paid: ["ok", t("مدفوعة", "Paid")], partial: ["warn", t("مدفوعة جزئياً", "Partially paid")], unpaid: ["", t("غير مدفوعة", "Unpaid")],
    not_submitted: ["", t("لم تُرسل", "Not submitted")], reported: ["ok", t("مُبلّغ عنها", "Reported")],
    cleared: ["ok", t("معتمدة", "Cleared")], warning: ["warn", t("تحذير", "Warning")],
    sent: ["info", t("مُرسل", "Sent")], accepted: ["ok", t("مقبول", "Accepted")], expired: ["warn", t("منتهي الصلاحية", "Expired")],
});
export const statusLabel = (status, t) => (statusMap(t)[status] || ["", status])[1];
export function StatusBadge({ status }) {
  const { t } = useApp();
  const [k, label] = statusMap(t)[status] || ["", status];
  return <Badge kind={k}>{label}</Badge>;
}

/** select bound to a list of {id, label} */
export function Select({ value, onChange, options, placeholder, required, disabled }) {
  return (
    <select value={value ?? ""} onChange={(e) => onChange(e.target.value || null)} required={required} disabled={disabled}>
      <option value="">{placeholder || "—"}</option>
      {options.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}
    </select>
  );
}

export function Tabs({ tabs, value, onChange }) {
  return (
    <div className="tabs">
      {tabs.map(([k, label]) => <button key={k} className={value === k ? "on" : ""} onClick={() => onChange(k)}>{label}</button>)}
    </div>
  );
}

/** bilingual name helper */
export function useName() {
  const { lang } = useApp();
  return useMemo(() => (r, ar = "name_ar", en = "name_en") => (r ? (lang === "en" && r[en]) || r[ar] || "—" : "—"), [lang]);
}

/* ── confirmation dialog ─────────────────────────────────────────────
   await confirmDialog("message") or confirmDialog({ title, message, confirm, danger })
   → true / false. Rendered by <ConfirmHost/> (mounted once in App). */
let openConfirm = null;
export function confirmDialog(opts) {
  const o = typeof opts === "string" ? { message: opts } : opts;
  if (o.danger === undefined) o.danger = /حذف|إلغاء|إزالة|عكس|إيقاف|Delete|Revoke|Remove|revers|Disable/i.test(`${o.title || ""} ${o.message || ""}`);
  return new Promise((resolve) => (openConfirm ? openConfirm({ ...o, resolve }) : resolve(window.confirm(o.message || o.title))));
}
export function ConfirmHost() {
  const { t } = useApp();
  const [c, setC] = useState(null);
  useEffect(() => { openConfirm = setC; return () => { openConfirm = null; }; }, []);
  if (!c) return null;
  const done = (v) => { c.resolve(v); setC(null); };
  return (
    <Modal title={c.title || (c.danger ? t("تأكيد", "Please confirm") : t("هل أنت متأكد؟", "Are you sure?"))} onClose={() => done(false)}
           footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={() => done(false)}>{c.cancel || t("تراجع", "Cancel")}</button>
             <button className={`btn ${c.danger ? "danger" : "primary"}`} autoFocus onClick={() => done(true)}>{c.confirm || (c.danger ? t("نعم، متأكد", "Yes, do it") : t("نعم، تأكيد", "Yes, confirm"))}</button></>}>
      <p className="confirm-msg">{c.message}</p>
    </Modal>
  );
}
