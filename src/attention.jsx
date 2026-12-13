// «يحتاج انتباهك» (needs your attention): the dashboard panel and the bell in the top bar.
// Both read attention_items() / attention_count(); what shows and to whom is decided in Postgres.
import { useEffect, useRef, useState } from "react";
import { rpc } from "./supabase.js";
import { useApp, Money, go } from "./ui.jsx";
import { attentionClass, attentionTitle, attentionAction, attentionHref, hasAmount, bellBadge, bellItems, sortAttention } from "./lib/attention.js";

function AttentionRow({ r, onPick }) {
  const { lang } = useApp();
  return (
    <a className={`att-row ${attentionClass(r.severity)}`} href={attentionHref(r)} onClick={onPick}>
      <span className="att-dot" aria-hidden="true" />
      <span className="att-title">{attentionTitle(r, lang)}</span>
      {hasAmount(r) && <span className="att-amt"><Money v={r.amount} /></span>}
      <span className="att-act">{attentionAction(r, lang)}</span>
    </a>
  );
}

/** the dashboard card; rows = attention_items() (null while loading) */
export function AttentionPanel({ rows }) {
  const { t } = useApp();
  if (!rows) return null;
  const list = sortAttention(rows);
  return (
    <div className="panel att-panel">
      <div className="panel-head">
        <h2 className="grow">{t("يحتاج انتباهك", "Needs your attention")}
          {list.length > 0 && <span className="badge bad att-count">{list.length}</span>}</h2>
      </div>
      {list.length
        ? <div className="att-list">{list.map((r) => <AttentionRow key={`${r.kind}:${r.link}`} r={r} />)}</div>
        : <div className="att-empty">{t("لا شيء يحتاج انتباهك الآن ✓", "Nothing needs your attention right now ✓")}</div>}
    </div>
  );
}

const BellIcon = () => (
  <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round"
       strokeLinejoin="round" aria-hidden="true"><path d="M6 9a6 6 0 1112 0c0 5 2 6.5 2 6.5H4S6 14 6 9zM10 19a2 2 0 004 0" /></svg>
);

/** the bell in the top bar: count from attention_count(), the list on open */
export function AttentionBell({ org, path }) {
  const { t } = useApp();
  const [count, setCount] = useState(0);
  const [open, setOpen] = useState(false);
  const [rows, setRows] = useState(null);
  const box = useRef(null);

  // refreshed on navigation and after an approval decision (as the approvals count)
  useEffect(() => {
    if (!org) return undefined;
    let live = true;
    const load = () => rpc("attention_count").then((n) => live && setCount(Number(n) || 0)).catch(() => {});
    load();
    window.addEventListener("gdx-approvals", load);
    return () => { live = false; window.removeEventListener("gdx-approvals", load); };
  }, [org, path]);

  useEffect(() => { setOpen(false); }, [path, org]);

  useEffect(() => {
    if (!open) return undefined;
    let live = true;
    setRows(null);
    rpc("attention_items").then((r) => { if (live) { setRows(r || []); setCount((r || []).length); } }).catch(() => live && setRows([]));
    const outside = (e) => { if (box.current && !box.current.contains(e.target)) setOpen(false); };
    const esc = (e) => { if (e.key === "Escape") setOpen(false); };
    document.addEventListener("mousedown", outside);
    document.addEventListener("keydown", esc);
    return () => { live = false; document.removeEventListener("mousedown", outside); document.removeEventListener("keydown", esc); };
  }, [open]);

  const badge = bellBadge(count);
  const { shown, more } = bellItems(rows);
  const label = t("يحتاج انتباهك", "Needs your attention");
  return (
    <div className="att-bell" ref={box}>
      <button type="button" className="btn ghost sm att-bell-btn" aria-haspopup="true" aria-expanded={open}
              aria-label={badge ? `${label} (${count})` : label} title={label} onClick={() => setOpen((o) => !o)}>
        <BellIcon />
        {badge && <span className="att-bell-badge">{badge}</span>}
      </button>
      {open && (
        <div className="att-drop" role="menu">
          <div className="att-drop-head">{label}</div>
          {rows === null ? <div className="att-empty">…</div>
            : shown.length
              ? <div className="att-list">{shown.map((r) => <AttentionRow key={`${r.kind}:${r.link}`} r={r} onPick={() => setOpen(false)} />)}</div>
              : <div className="att-empty">{t("لا شيء يحتاج انتباهك الآن ✓", "Nothing needs your attention right now ✓")}</div>}
          <button type="button" className="att-all" onClick={() => { setOpen(false); go("/"); }}>
            {t("عرض الكل", "View all")}{more > 0 ? ` (+${more})` : ""} ›
          </button>
        </div>
      )}
    </div>
  );
}
