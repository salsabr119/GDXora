// Sidebar: folding groups with icons. The group holding the current page is
// always open; the others remember whether the user opened or closed them.
import { useEffect, useState } from "react";
import { isActive, activeGroup, loadOpen, saveOpen, withActive } from "./lib/sidenav.js";
import { bottomTabs } from "./lib/mobile.js";

const PATHS = {
  grid: "M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z",
  check: "M4 12.5l5 5L20 6.5",
  home: "M4 11l8-7 8 7v9h-5v-6H9v6H4z",
  ledger: "M5 4h11a3 3 0 013 3v13H8a3 3 0 01-3-3zM5 17a3 3 0 013-3h11M9 8h6",
  invoice: "M6 3h12v18l-3-2-3 2-3-2-3 2zM9 8h6M9 12h6M9 16h3",
  building: "M4 21V8l8-5 8 5v13M9 21v-6h6v6M8 11h.01M12 11h.01M16 11h.01",
  cart: "M3 4h2l2.4 11.2a1.5 1.5 0 001.5 1.2h8.7a1.5 1.5 0 001.5-1.1L21 8H6.2M10 20.5h.01M17 20.5h.01",
  asset: "M3 17V9l9-5 9 5v8M7 21v-8h10v8M3 21h18M10 17h4",
  wallet: "M4 7h14a2 2 0 012 2v9a2 2 0 01-2 2H4zM4 7l11-3v3M16 13.5h.01",
  people: "M9 11a3.5 3.5 0 100-7 3.5 3.5 0 000 7zM3 20c0-3.3 2.7-6 6-6s6 2.7 6 6M16 4.5a3.5 3.5 0 010 6.5M18 14c1.8.8 3 2.7 3 6",
  payroll: "M3 7h18v10H3zM12 14.5a2.5 2.5 0 100-5 2.5 2.5 0 000 5zM6 10v4M18 10v4",
  chart: "M4 20V10M10 20V4M16 20v-7M22 20H2",
  more: "M4 6h16M4 12h16M4 18h16",
  search: "M11 18a7 7 0 100-14 7 7 0 000 14zM20 20l-4-4",
  page: "M7 3h7l5 5v13H7zM14 3v5h5",
  quote: "M6 3h9l4 4v14H6zM9 10h7M9 14h7M9 18h4",
  clock: "M12 21a9 9 0 100-18 9 9 0 000 18zM12 7v5l3 2",
  gear: "M12 15a3 3 0 100-6 3 3 0 000 6zM19.4 15a1.7 1.7 0 00.3 1.8l.1.1a2 2 0 11-2.8 2.8l-.1-.1a1.7 1.7 0 00-1.8-.3 1.7 1.7 0 00-1 1.5V21a2 2 0 11-4 0v-.1a1.7 1.7 0 00-1.1-1.5 1.7 1.7 0 00-1.8.3l-.1.1a2 2 0 11-2.8-2.8l.1-.1a1.7 1.7 0 00.3-1.8 1.7 1.7 0 00-1.5-1H3a2 2 0 110-4h.1a1.7 1.7 0 001.5-1.1 1.7 1.7 0 00-.3-1.8l-.1-.1a2 2 0 112.8-2.8l.1.1a1.7 1.7 0 001.8.3H9a1.7 1.7 0 001-1.5V3a2 2 0 114 0v.1a1.7 1.7 0 001 1.5 1.7 1.7 0 001.8-.3l.1-.1a2 2 0 112.8 2.8l-.1.1a1.7 1.7 0 00-.3 1.8V9a1.7 1.7 0 001.5 1H21a2 2 0 110 4h-.1a1.7 1.7 0 00-1.5 1z",
};

export function Icon({ name, size = 18 }) {
  const d = PATHS[name];
  if (!d) return null;
  return (
    <svg className="ico" width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor"
         strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={d} /></svg>
  );
}

export function SideNav({ groups, path, t, pending }) {
  const [open, setOpen] = useState(() => withActive(loadOpen(), groups, path));
  const current = activeGroup(groups, path);

  // moving to a page in a closed group opens that group
  useEffect(() => {
    if (current && !open.has(current)) setOpen((o) => new Set(o).add(current));
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [current]);

  function toggle(e, key) {
    e.stopPropagation();                        // the sidebar closes on click (mobile); folding must not
    setOpen((o) => {
      const n = new Set(o);
      if (n.has(key)) n.delete(key); else n.add(key);
      saveOpen(n);
      return n;
    });
  }

  const link = (i, withIcon) => (
    <a key={i.path} href={`#${i.path}`} className={isActive(i.path, path) ? "on" : ""}>
      {withIcon && <Icon name={i.icon} />}
      <span className="lbl">{t(...i.label)}</span>
      {i.orPending && pending > 0 && <span className="badge warn">{pending}</span>}
    </a>
  );

  return groups.map((g) => {
    const key = g.group[0];
    if (g.flat) return <div key={key} className="nav-flat">{g.items.map((i) => link(i, true))}</div>;
    const isOpen = open.has(key);
    const id = `nav-${g.icon || key}`;
    return (
      <div key={key} className={`nav-group ${isOpen ? "open" : ""} ${current === key ? "has-on" : ""}`}>
        <button type="button" className="nav-head" aria-expanded={isOpen} aria-controls={id} onClick={(e) => toggle(e, key)}>
          <Icon name={g.icon} />
          <span className="lbl">{t(...g.group)}</span>
          <svg className="chev" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2"
               strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M9 6l6 6-6 6" /></svg>
        </button>
        {isOpen && <div className="nav-items" id={id}>{g.items.map((i) => link(i, false))}</div>}
      </div>
    );
  });
}

/** phone bottom bar (shown by CSS under 640px): Home · Invoices · Projects (each only if the sidebar has it) · More (opens the sidebar) */
export function BottomNav({ groups, path, t, onMore, menuOpen }) {
  const tabs = bottomTabs(groups, path);
  return (
    <nav className="bnav" aria-label={t("التنقل السريع", "Quick navigation")}>
      {tabs.map((b) => (
        <a key={b.path} href={`#${b.path}`} className={b.active && !menuOpen ? "on" : ""} aria-current={b.active ? "page" : undefined}>
          <Icon name={b.icon} size={22} /><span>{t(...b.label)}</span>
        </a>
      ))}
      <button type="button" className={menuOpen ? "on" : ""} aria-expanded={!!menuOpen} onClick={onMore}>
        <Icon name="more" size={22} /><span>{t("المزيد", "More")}</span>
      </button>
    </nav>
  );
}
