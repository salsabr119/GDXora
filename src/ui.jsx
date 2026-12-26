// Shared UI: app context, hash router, and small building blocks.
import { Children, Component, Fragment, createContext, isValidElement, useCallback, useContext, useEffect, useMemo, useRef, useState } from "react";
import { friendlyError, isNotFound } from "./errors.js";
import { isStaleChunk, reloadForNewVersion } from "./lib/staleBuild.js";
import { money as fmtMoney, fmtDate, today } from "./lib/format.js";
import { NARROW_QUERY, cardLayout, cardLabel, numericColumn, footerLayout } from "./lib/mobile.js";
import { createTrail, createDirtyTracker } from "./lib/navHistory.js";

/* ── app context ─────────────────────────────────────────────────────── */
export const AppCtx = createContext(null);
export const useApp = () => useContext(AppCtx);

/* ── hash router: #/sales/invoices/123 ───────────────────────────────── */
export function currentPath() {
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
// in-app trail of visited pages, so "Back" returns where the user came from
// (e.g. payroll → its journal entry → back to the payroll, not the journal list). Rules in lib/navHistory.js:
// leaving a "/new" create screen replaces its history entry, and Back never lands on a "/new" route.
const trail = createTrail(currentPath());
window.addEventListener("hashchange", () => trail.onChange(currentPath()));
export const go = (path) => {
  if (trail.shouldReplace(path)) { trail.markReplace(); window.location.replace(`#${path}`); }
  else window.location.hash = path;
};
/** change the current address without a navigation (e.g. a list's ?status= chip) — no reload, no history entry */
export function replacePath(path) {
  window.history.replaceState(window.history.state, "", `#${path}`);
  trail.replaceCurrent(path);
}
/** go back inside the app (skipping "/new" screens); opened directly (no in-app history) → the fallback list */
export async function goBack(fallback) {
  if (!await confirmLeave()) return;
  const n = trail.backSteps();
  if (n > 0) window.history.go(-n);
  else go(fallback);
}

/* ── unsaved changes ── an editor calls useDirtyGuard(form); Back, switching company and closing the tab ask first */
const dirtyForms = new Set();
export const hasUnsavedChanges = () => dirtyForms.size > 0;
window.addEventListener("beforeunload", (e) => { if (dirtyForms.size) { e.preventDefault(); e.returnValue = ""; } });
export function useDirtyGuard(form, source) {
  const tracker = useRef(null);
  if (!tracker.current) tracker.current = createDirtyTracker();
  const token = useRef({}).current;
  const dirty = tracker.current.step(form, source);
  useEffect(() => {
    if (dirty) dirtyForms.add(token); else dirtyForms.delete(token);
  }, [dirty, token]);
  useEffect(() => () => { dirtyForms.delete(token); }, [token]);
  return dirty;
}
/** true when there is nothing unsaved, or the user agreed to discard it */
export async function confirmLeave() {
  if (!dirtyForms.size) return true;
  const lang = document.documentElement.lang === "en" ? "en" : "ar";
  const ok = await confirmDialog({
    title: lang === "en" ? "Unsaved changes" : "تغييرات غير محفوظة",
    message: lang === "en" ? "This form has changes that were not saved. Leave and discard them?"
                           : "في النموذج تغييرات لم تُحفظ بعد. المغادرة وتجاهلها؟",
    danger: true,
  });
  if (ok) dirtyForms.clear();
  return ok;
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
      return data;                                    // a caller may wait for the fresh record (e.g. after posting)
    } catch (e) {
      if (n === seq.current) setState({ data: null, loading: false, error: e });
      notifyError(e);
      return undefined;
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
      if (okMsg && r !== false) notify(typeof okMsg === "function" ? okMsg(r) : okMsg, "ok");   // a function: the message names the result (e.g. its number)   // false = the action stopped itself (problems shown in the form)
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
/** breadcrumb trail of the current page ({ trail, detail } from lib/breadcrumbs.js), provided by App */
export const CrumbCtx = createContext(null);

/**
 * Page title. Above it, the trail group › list › record from the sidebar registry:
 * `record` (text, or [{ label, path }] for deeper pages) names the record on a detail page;
 * `crumbs` ([{ label, path }]) replaces the whole trail.
 * `stickyActions`: on phones the buttons stay in a bar at the bottom (long editors).
 */
export function PageHead({ title, sub, children, record, crumbs, stickyActions }) {
  const base = useContext(CrumbCtx);
  let trail = crumbs || null;
  if (!trail && base?.trail?.length) {
    const extra = Array.isArray(record) ? record : record ? [{ label: record }]
      : base.detail && typeof title === "string" ? [{ label: title }] : [];
    trail = [...base.trail, ...extra];
  }
  return (
    <div className="page-head">
      <div className="grow">
        {trail?.length > 0 && <Breadcrumbs trail={trail} listPage={!crumbs && !base?.detail && !record} />}
        <h1>{title}</h1>{sub && <div className="sub">{sub}</div>}
      </div>
      {stickyActions ? <div className="page-actions sticky">{children}</div> : children}
    </div>
  );
}

/** `listPage`: the trail of a list itself (hidden on phones, where the top bar names the list) */
export function Breadcrumbs({ trail, listPage }) {
  const { t } = useApp();
  const last = trail.length - 1;
  return (
    <nav className={`crumbs ${listPage ? "list-page" : ""}`} aria-label={t("مسار التنقل", "Breadcrumb")}>
      <ol>{trail.map((c, i) => (
        <li key={i} className={i === 0 && trail.length > 2 ? "grp" : undefined}>{c.path && i < last ? <a href={`#${c.path}`}>{c.label}</a>
          : <span aria-current={i === last ? "page" : undefined}>{c.label}</span>}</li>))}</ol>
    </nav>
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
/** a date as DD-MM-YYYY (one format in both languages) */
export function DateText({ v }) {
  return <>{fmtDate(v)}</>;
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
 * Empty list. `empty` is text, or { title, hint, action } where action is { label, onClick | href }
 * or a list of them (the first is the primary one). Nothing passed → a friendly default.
 */
export function EmptyState({ empty }) {
  const { t } = useApp();
  const e = empty === null || empty === undefined || empty === "" ? {}
    : typeof empty === "object" && !isValidElement(empty) && !Array.isArray(empty) ? empty : { title: empty };
  const title = e.title || t("لا توجد بيانات بعد", "Nothing here yet");
  const hint = e.title ? e.hint : e.hint ?? t("ستظهر السجلات هنا فور إضافتها.", "Records will show up here as soon as they are added.");
  const actions = (Array.isArray(e.action) ? e.action : e.action ? [e.action] : []).filter(Boolean);
  return (
    <div className="empty guided">
      <svg className="empty-icon" viewBox="0 0 24 24" width="36" height="36" aria-hidden="true" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round">
        <path d="M3 13h5l1.5 2.5h5L16 13h5" /><path d="M5.5 5h13L21 13v5a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-5z" /></svg>
      <div className="empty-title">{title}</div>
      {hint && <div className="empty-hint">{hint}</div>}
      {actions.length > 0 && <div className="empty-actions">{actions.map((a, i) => (a.href
        ? <a key={i} className={`btn ${i === 0 ? "primary" : ""}`} href={a.href}>{a.label}</a>
        : <button key={i} type="button" className={`btn ${i === 0 ? "primary" : ""}`} onClick={a.onClick}>{a.label}</button>))}</div>}
    </div>
  );
}

/**
 * Table with typed columns.
 * columns: [{ key, label, type: 'money'|'date'|'num'|'badge', render(row), n }]
 * Under 640px every row becomes a card; optional column hints for the card (see cardLayout in lib/mobile.js):
 * primary, caption, secondary, badge, mobileWide, hideOnMobile, mobileLabel, mobile(row, ctx) (card-only render).
 * empty: see EmptyState. toolbar: shown above the rows / cards (e.g. filter chips), also when nothing matches.
 */
export function Table({ columns, rows, onRow, empty, footer, loading, exportName, exportable = true, ctx, exportTotals, toolbar }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const narrow = useNarrow();
  if (loading && !rows) return <div className="empty">{t("جارِ التحميل…", "Loading…")}</div>;
  if (!rows || rows.length === 0) return <>{toolbar && <div className="tbl-tools has-filters">{toolbar}</div>}<EmptyState empty={empty} /></>;
  const onExport = () => act(() => exportTable({ columns, rows: exportTotals ? [...rows, { ...exportTotals, __total: true }] : rows, t, name: exportName, ctx }));
  return (
    <>
      {(exportable || toolbar) && <div className={`tbl-tools ${toolbar ? "has-filters" : ""}`}>{toolbar}{exportable && <button className="btn sm ghost" onClick={onExport} disabled={busy}>
        ⬇ {t("تصدير Excel", "Export to Excel")}</button>}</div>}
      {narrow ? <TableCards columns={columns} rows={rows} onRow={onRow} footer={footer} ctx={ctx} /> : (
      <div className="tbl-wrap">
      <table className="tbl">
        <thead><tr>{columns.map((c) => <th key={c.key || c.label} className={isNum(c) ? "n" : ""}>{c.label}</th>)}</tr></thead>
        <tbody>
          {rows.map((r, i) => (
            <tr key={r.id || i} className={onRow ? "click" : ""} onClick={onRow ? () => onRow(r) : undefined}>
              {columns.map((c) => (
                <td key={c.key || c.label} className={isNum(c) ? "n" : ""}>{cellValue(c, r, ctx)}</td>
              ))}
            </tr>
          ))}
        </tbody>
        {footer && <tfoot><tr>{footer}</tr></tfoot>}
      </table>
      </div>)}
    </>
  );
}

const isNum = (c) => c.type === "money" || c.type === "num" || !!c.n;
function cellValue(c, r, ctx) {
  return c.render ? c.render(r, ctx) : c.type === "money" ? <Money v={r[c.key]} currency={null} />
    : c.type === "date" ? <DateText v={r[c.key]} />
    : c.type === "num" ? Number(r[c.key] || 0).toLocaleString("en")
    : r[c.key] ?? "—";
}
const cardValue = (c, r, ctx) => (c.mobile ? c.mobile(r, ctx) : cellValue(c, r, ctx));
const blank = (v) => v === null || v === undefined || v === false || v === "";

/** true under 640px (phones): tables show cards, the bottom bar and the floating «+» appear */
export function useNarrow() {
  const get = () => typeof window !== "undefined" && !!window.matchMedia?.(NARROW_QUERY).matches;
  const [narrow, setNarrow] = useState(get);
  useEffect(() => {
    const m = window.matchMedia?.(NARROW_QUERY);
    if (!m) return undefined;
    const on = () => setNarrow(m.matches);
    on();
    m.addEventListener?.("change", on);
    return () => m.removeEventListener?.("change", on);
  }, []);
  return narrow;
}

/** phone layout of a Table: one card per row, the totals row as a summary card */
function TableCards({ columns, rows, onRow, footer, ctx }) {
  const { t } = useApp();
  const [open, setOpen] = useState(() => new Set());
  const lay = useMemo(() => cardLayout(columns), [columns]);
  const toggle = (k) => setOpen((o) => { const n = new Set(o); if (n.has(k)) n.delete(k); else n.add(k); return n; });
  const pair = (c, r) => {
    const v = cardValue(c, r, ctx);
    if (blank(v)) return null;
    return <div key={c.key || c.label} className={`tcard-f ${numericColumn(c) ? "n" : ""}`}><dt>{cardLabel(c)}</dt><dd>{v}</dd></div>;
  };
  return (
    <div className="tcards">
      {rows.map((r, i) => {
        const k = r.id || i;
        const more = open.has(k);
        const badge = lay.badge && cardValue(lay.badge, r, ctx);
        const caps = lay.captions.map((c) => cardValue(c, r, ctx)).filter((v) => !blank(v));
        const subs = lay.secondary.map((c) => [c, cardValue(c, r, ctx)]).filter(([, v]) => !blank(v));
        const wide = lay.wide.map((c) => [c, cardValue(c, r, ctx)]).filter(([, v]) => !blank(v));
        const extra = lay.extra.map((c) => [c, cardValue(c, r, ctx)]).filter(([, v]) => !blank(v));
        return (
          <div key={k} className={`tcard ${onRow ? "click" : ""}`} onClick={onRow ? () => onRow(r) : undefined}
               role={onRow ? "button" : undefined} tabIndex={onRow ? 0 : undefined}
               onKeyDown={onRow ? (e) => { if ((e.key === "Enter" || e.key === " ") && e.target === e.currentTarget) { e.preventDefault(); onRow(r); } } : undefined}>
            {(caps.length > 0 || !blank(badge)) && <div className="tcard-top">
              <span className="tcard-cap">{caps.map((v, j) => <span key={j}>{v}</span>)}</span>
              {!blank(badge) && <span className="tcard-badge">{badge}</span>}
            </div>}
            {lay.title && <div className="tcard-title">{cardValue(lay.title, r, ctx)}</div>}
            {subs.map(([c, v]) => <div key={c.key || c.label} className="tcard-sub">{v}</div>)}
            {wide.map(([c, v]) => <div key={c.key || c.label} className="tcard-wide">{v}</div>)}
            {(lay.fields.length > 0 || (more && lay.more.length > 0)) && <dl className="tcard-kv">
              {lay.fields.map((c) => pair(c, r))}
              {more && lay.more.map((c) => pair(c, r))}
            </dl>}
            {extra.length > 0 && <div className="tcard-extra">{extra.map(([c, v]) => <span key={c.key || c.label}>{v}</span>)}</div>}
            {lay.more.length > 0 && <button type="button" className="tcard-more" aria-expanded={more}
              onClick={(e) => { e.stopPropagation(); toggle(k); }}>{more ? t("أقل", "Less") : t("المزيد", "More")}</button>}
          </div>
        );
      })}
      {footer && <FooterCard footer={footer} columns={columns} />}
    </div>
  );
}

/** the cells of a totals row (<td>s, possibly in fragments / arrays) */
function footerCells(node, out = []) {
  Children.forEach(node, (ch) => {
    if (!isValidElement(ch)) return;
    if (ch.type === Fragment) footerCells(ch.props.children, out);
    else out.push({ span: ch.props.colSpan, children: ch.props.children, n: /(^|\s)n(\s|$)/.test(ch.props.className || "") });
  });
  return out;
}

function FooterCard({ footer, columns }) {
  const cells = footerCells(footer);
  const lay = footerLayout(cells, columns);
  const title = cells.filter((c, i) => lay[i].title && !blank(c.children));
  const pairs = cells.map((c, i) => [c, lay[i]]).filter(([c, l]) => !l.title && !blank(c.children));
  return (
    <div className="tcard total">
      {title.map((c, i) => <div key={i} className="tcard-title">{c.children}</div>)}
      {pairs.length > 0 && <dl className="tcard-kv">{pairs.map(([c, l], i) => (
        <div key={i} className={`tcard-f ${c.n || numericColumn(l.column) ? "n" : ""}`}><dt>{cardLabel(l.column)}</dt><dd>{c.children}</dd></div>))}</dl>}
    </div>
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
      if (c.exportValue) return c.exportValue(r, ctx);
      if (!c.render) return c.type === "money" || c.type === "num" ? Number(r[c.key] || 0) : r[c.key];
      const v = nodeText(c.render(r, ctx), t);
      return v === "—" ? "" : v;
    },
  }));
  const stamp = today();
  await exportXlsx({ filename: `${title} ${stamp}`, sheet: title, title: `${title} — ${stamp}`, columns: cols, rows,
                     rtl: document.documentElement.dir !== "ltr" });
  return true;
}

/** loading placeholder; after a while offers a retry (a failed load also shows an error toast) */
/** a create screen ("/new") opened without the permission to create — a clear message, never an empty record */
export function NoPermission({ back, children }) {
  const { t } = useApp();
  return (
    <div className="empty" role="alert">
      <p><b>{t("لا تملك صلاحية إنشاء هذا السجل.", "You do not have permission to create this record.")}</b></p>
      <p className="muted">{children || t("اطلب الصلاحية من مسؤول الشركة.", "Ask your company administrator for the permission.")}</p>
      {back && <button className="btn" onClick={() => go(back)}>{t("رجوع للقائمة", "Back to the list")}</button>}
    </div>
  );
}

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
    paid: ["ok", t("مدفوعة", "Paid")], fully_paid: ["ok", t("مدفوعة بالكامل", "Fully paid")], accrued: ["warn", t("مستحقة", "Accrued")], partial: ["warn", t("مدفوعة جزئياً", "Partially paid")], unpaid: ["", t("غير مدفوعة", "Unpaid")],
    not_submitted: ["", t("لم تُرسل", "Not submitted")], reported: ["ok", t("مُبلّغ عنها", "Reported")],
    cleared: ["ok", t("معتمدة", "Cleared")], warning: ["warn", t("تحذير", "Warning")],
    sent: ["info", t("مُرسل", "Sent")], accepted: ["ok", t("مقبول", "Accepted")], expired: ["warn", t("منتهي الصلاحية", "Expired")], superseded: ["", t("مستبدَل", "Superseded")],
    // purchasing (0044)
    submitted: ["warn", t("بانتظار الاعتماد", "Awaiting approval")], partially_ordered: ["info", t("مطلوب جزئياً", "Partially ordered")],
    ordered: ["ok", t("مطلوب بالكامل", "Ordered")], partially_received: ["warn", t("مستلم جزئياً", "Partially received")],
    received: ["ok", t("مستلم", "Received")], awarded: ["ok", t("تمت الترسية", "Awarded")], invited: ["", t("بانتظار العرض", "Invited")],
    not_awarded: ["", t("لم يُرسَّ عليه", "Not awarded")],
    // fixed assets (0047)
    in_service: ["ok", t("في الخدمة", "In service")], fully_depreciated: ["info", t("مُهلك بالكامل", "Fully depreciated")],
    disposed: ["", t("مُستبعد", "Disposed")], written_off: ["bad", t("مشطوب", "Written off")],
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

/** tab label with a counter: «المستخدمون · 3»; bad → red counter (e.g. overdue items, failed deliveries) */
export function counted(label, n, bad) {
  return <>{label}{n > 0 && <span className={`tab-count ${bad ? "bad" : ""}`}>{n}</span>}</>;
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
