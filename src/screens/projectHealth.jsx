import { useApp, go } from "../ui.jsx";
import { sortHealth, healthBadge, HEALTH_ACTIONS, SEVERITY_CLASS } from "../lib/projectHealth.js";

/** Warnings at the top of a project page (danger = red, warning = amber, info = blue), each with a button where one fits. */
export function HealthBanner({ items, onAction }) {
  const { t, lang, can } = useApp();
  if (!items?.length) return null;
  return (
    <div className="health-list">
      {sortHealth(items).map((h) => {
        const a = HEALTH_ACTIONS[h.action];
        return (
          <div key={h.code} className={`alert health ${SEVERITY_CLASS[h.severity] || "note"}`} role={h.severity === "danger" ? "alert" : "status"}>
            <span className="health-msg">{lang === "en" ? h.message_en : h.message_ar}</span>
            {a && onAction && <button className="btn sm" onClick={() => onAction(h)}>{t(a.ar, a.en)}</button>}
            {a?.alt && can(a.alt.perm) && <button className="btn sm" onClick={() => go(a.alt.path)}>{t(a.alt.ar, a.alt.en)}</button>}
          </div>
        );
      })}
    </div>
  );
}

/** Small badges for the projects list (from projects_health_summary().items). */
export function HealthBadges({ items, max = 3 }) {
  const { lang } = useApp();
  const list = sortHealth(items);
  if (!list.length) return <span className="muted">—</span>;
  return (
    <span className="row" style={{ gap: 4, flexWrap: "wrap" }}>
      {list.slice(0, max).map((h) => (
        <span key={h.code} className={`badge ${SEVERITY_CLASS[h.severity] || "note"}`} title={lang === "en" ? h.message_en : h.message_ar}>{healthBadge(h, lang)}</span>
      ))}
      {list.length > max && <span className="badge" title={list.slice(max).map((h) => healthBadge(h, lang)).join(" · ")}>+{list.length - max}</span>}
    </span>
  );
}
