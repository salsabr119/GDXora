// Where the user lands after switching company from the top selector (pure — App.jsx supplies the routes and
// the new company's permissions):
//   • a list / settings / report page the user may open in the new company → stay on it (query dropped: its
//     filters may name the old company's records);
//   • a specific record (/sales/invoices/<id>, /projects/<id>/billing/<id>, a "/new" form) → that record's list;
//   • otherwise (no permission, module off, unknown page) → the dashboard.
import { pathOnly } from "./navHistory.js";

const segs = (p) => pathOnly(p).split("/").filter(Boolean);

/** match a route pattern ("/purchasing/orders/:id") → params, or null */
export function matchRoute(pattern, path) {
  const a = segs(pattern), b = segs(path);
  if (a.length !== b.length) return null;
  const params = {};
  for (let i = 0; i < a.length; i++) {
    if (a[i].startsWith(":")) params[a[i].slice(1)] = b[i];
    else if (a[i] !== b[i]) return null;
  }
  return params;
}

/** a route parameter that names one record (an id or "new"), not a page key such as /reports/:key */
const RECORD_PARAMS = new Set(["id", "billingId"]);

/**
 * @param path    the current hash path
 * @param nav     [{ module?, items: [{ path, perm? }] }]  sidebar pages (list / settings / report pages)
 * @param details [{ path, perm? }]                       detail routes (patterns with :params)
 * @param can     (perm | perm[]) → boolean, for the NEW company
 * @param modules Set of the new company's enabled modules (a nav group with `module` needs it)
 * @returns the path to open after the switch
 */
export function routeAfterOrgSwitch(path, { nav = [], details = [], can = () => false, modules = new Set() } = {}) {
  const p = pathOnly(path);
  const allowed = (perm) => !perm || can(perm);
  const pages = [];
  for (const g of nav) for (const i of g.items || []) if (allowed(i.perm) && (!g.module || modules.has(g.module))) pages.push(i.path);
  if (p === "/" || pages.includes(p)) return p;

  for (const r of details) {
    const m = matchRoute(r.path, p);
    if (!m) continue;
    const record = Object.keys(m).some((k) => RECORD_PARAMS.has(k));
    if (!record) return allowed(r.perm) ? p : "/";
    // the record's list: the longest sidebar page that is a prefix of the record's path
    const list = pages.filter((x) => x !== "/" && (p === x || p.startsWith(`${x}/`))).sort((a, b) => b.length - a.length)[0];
    return list || "/";
  }
  return "/";
}
