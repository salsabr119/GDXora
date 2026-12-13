// Global search: a search field in the top bar (an icon on phones) that opens a
// command palette — records from global_search() in the database (which only
// returns what the user may open), matching sidebar pages and recently opened items.
// Ctrl+K / ⌘K anywhere, or "/" outside a text field, opens it.
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { rpc } from "./supabase.js";
import { useApp, go } from "./ui.jsx";
import { Icon } from "./sidenav.jsx";
import { friendlyError } from "./errors.js";
import {
  KINDS, arNorm, matchPages, groupResults, flatten, optionId, paletteKey, opensPalette,
  loadRecent, pushRecent, visibleRecent,
} from "./lib/search.js";

const isMac = typeof navigator !== "undefined" && /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent || "");

export function GlobalSearch({ groups }) {
  const { t } = useApp();
  const [open, setOpen] = useState(false);
  const back = useRef(null);            // element to focus again when the palette closes

  const show = useCallback(() => {
    back.current = document.activeElement;
    setOpen(true);
  }, []);
  const close = useCallback((restore = true) => {
    setOpen(false);
    const el = back.current;
    back.current = null;
    if (restore && el && typeof el.focus === "function" && document.contains(el)) setTimeout(() => el.focus(), 0);
  }, []);

  useEffect(() => {
    const onKey = (e) => {
      if (!opensPalette(e)) return;
      if (open && e.key === "/") return;      // typing "/" in the palette's own field
      e.preventDefault();
      if (open) close(); else show();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [open, show, close]);

  const placeholder = t("ابحث عن فاتورة، عميل، مشروع، موظف…", "Search invoices, customers, projects, employees…");
  return (
    <>
      <button type="button" className="search-trigger" onClick={show} aria-haspopup="dialog"
              aria-label={t("بحث", "Search")} aria-keyshortcuts={isMac ? "Meta+K /" : "Control+K /"} title={placeholder}>
        <Icon name="search" size={17} />
        <span className="search-ph">{placeholder}</span>
        <kbd>{isMac ? "⌘ K" : "Ctrl K"}</kbd>
      </button>
      {open && <Palette groups={groups} onClose={close} placeholder={placeholder} />}
    </>
  );
}

function Palette({ groups, onClose, placeholder }) {
  const { t, org } = useApp();
  const [q, setQ] = useState("");
  const [rows, setRows] = useState(null);      // records for the current query (null = none asked yet)
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState(null);
  const [active, setActive] = useState(0);
  const recent = useMemo(() => visibleRecent(loadRecent(org?.id), groups), [org?.id, groups]);
  const dialog = useRef(null);
  const input = useRef(null);
  const seq = useRef(0);
  const query = q.trim();

  useEffect(() => { input.current?.focus(); }, []);

  // records: 200 ms after the last key stroke; answers to older queries are dropped
  useEffect(() => {
    const n = ++seq.current;
    if (!arNorm(query)) { setRows(null); setLoading(false); setError(null); return undefined; }
    setLoading(true);
    const id = setTimeout(() => {
      rpc("global_search", { p_q: query, p_limit: 20 })
        .then((data) => { if (n === seq.current) { setRows(data || []); setError(null); } })
        .catch((e) => { if (n === seq.current) { setRows([]); setError(e); } })
        .finally(() => { if (n === seq.current) setLoading(false); });
    }, 200);
    return () => clearTimeout(id);
  }, [query]);

  const pages = useMemo(() => matchPages(groups, query), [groups, query]);
  const grouped = useMemo(() => (query ? groupResults(rows || [], pages) : recent.length ? [{ kind: "recent", items: recent }] : []),
    [query, rows, pages, recent]);
  const items = useMemo(() => flatten(grouped), [grouped]);
  useEffect(() => { setActive(0); }, [items]);

  // keep the highlighted item in view
  useEffect(() => {
    const it = items[active];
    if (it) document.getElementById(optionId(it))?.scrollIntoView?.({ block: "nearest" });
  }, [active, items]);

  const openItem = (it) => {
    pushRecent(org?.id, it);
    onClose(false);
    go(it.link);
  };

  const onKeyDown = (e) => {
    if (e.key === "Tab") {                      // focus stays inside the dialog
      const f = [...dialog.current.querySelectorAll("input, button:not([disabled]), [tabindex]:not([tabindex='-1'])")];
      if (!f.length) return;
      const i = f.indexOf(document.activeElement);
      const next = e.shiftKey ? (i <= 0 ? f.length - 1 : i - 1) : (i === f.length - 1 ? 0 : i + 1);
      e.preventDefault();
      f[next].focus();
      return;
    }
    const a = paletteKey(e.key, active, items.length);
    if (!a) return;
    e.preventDefault();
    e.stopPropagation();
    if (a.type === "move") setActive(a.index);
    else if (a.type === "open") openItem(items[active]);
    else onClose();
  };

  const label = (it) => (it.kind === "page" ? t(...it.label) : it.title);
  const sub = (it) => (it.kind === "page" ? t(...it.group) : it.subtitle);
  const status = !query ? (recent.length ? "" : t("اكتب للبحث في الفواتير والعملاء والمشاريع والموظفين والصفحات", "Type to search invoices, customers, projects, employees and pages"))
    : error ? friendlyError(error, t("ar", "en"))
    : items.length === 0 && !loading && rows ? t("لا نتائج", "No results")
    : "";
  let n = -1;

  return (
    <div className="overlay gs-overlay" onMouseDown={(e) => { if (e.target === e.currentTarget) onClose(); }}>
      <div className="gs" role="dialog" aria-modal="true" aria-label={t("البحث الشامل", "Global search")} ref={dialog} onKeyDown={onKeyDown}>
        <div className="gs-head">
          <Icon name="search" size={18} />
          <input ref={input} value={q} onChange={(e) => setQ(e.target.value)} placeholder={placeholder}
                 role="combobox" aria-expanded={items.length > 0} aria-controls="gs-list" aria-autocomplete="list"
                 aria-activedescendant={items[active] ? optionId(items[active]) : undefined}
                 aria-label={t("بحث", "Search")} autoComplete="off" spellCheck={false} enterKeyHint="go" />
          {loading && <span className="gs-spin" aria-hidden="true" />}
          <button type="button" className="btn ghost sm" onClick={() => onClose()} aria-label={t("إغلاق", "Close")}>Esc</button>
        </div>
        <ul id="gs-list" role="listbox" className="gs-list" aria-label={t("النتائج", "Results")}>
          {grouped.map((g) => (
            <li key={g.kind} role="presentation">
              <div className="gs-group" id={`gs-g-${g.kind}`} role="presentation">{t(...KINDS[g.kind].label)}</div>
              <ul role="group" aria-labelledby={`gs-g-${g.kind}`}>
                {g.items.map((it) => {
                  const i = ++n;
                  return (
                    <li key={optionId(it)} id={optionId(it)} role="option" aria-selected={i === active}
                        className={`gs-item ${i === active ? "on" : ""}`}
                        onMouseMove={() => { if (i !== active) setActive(i); }}
                        onMouseDown={(e) => e.preventDefault()} onClick={() => openItem(it)}>
                      <Icon name={KINDS[it.kind]?.icon || "page"} />
                      <span className="gs-text"><span className="gs-title">{label(it)}</span>
                        {sub(it) && <span className="gs-sub">{sub(it)}</span>}</span>
                      {g.kind === "recent" && KINDS[it.kind] && <span className="gs-kind">{t(...KINDS[it.kind].label)}</span>}
                    </li>
                  );
                })}
              </ul>
            </li>
          ))}
        </ul>
        <div className="gs-status" role="status" aria-live="polite">{status}</div>
        <div className="gs-foot" aria-hidden="true">
          <span><kbd>↑</kbd><kbd>↓</kbd> {t("للتنقل", "to move")}</span>
          <span><kbd>Enter</kbd> {t("للفتح", "to open")}</span>
          <span><kbd>Esc</kbd> {t("للإغلاق", "to close")}</span>
        </div>
      </div>
    </div>
  );
}
