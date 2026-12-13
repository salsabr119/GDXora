// Sidebar helpers (pure): which item is active, which group holds it, and the
// remembered set of open groups.

/** the item path is the current page, or a parent of it ("/projects" for "/projects/123") */
export function isActive(itemPath, path) {
  return path === itemPath || (itemPath !== "/" && path.startsWith(itemPath + "/"));
}

/** key of the group holding the current page, or null */
export function activeGroup(groups, path) {
  for (const g of groups) if (g.items.some((i) => isActive(i.path, path))) return g.group[0];
  return null;
}

const KEY = "gdx_nav_open";

/** remembered open groups; null when nothing usable is stored */
export function loadOpen(storage = globalThis.localStorage) {
  try {
    const v = JSON.parse(storage?.getItem(KEY) || "null");
    return Array.isArray(v) ? new Set(v.filter((x) => typeof x === "string")) : null;
  } catch { return null; }
}

export function saveOpen(set, storage = globalThis.localStorage) {
  try { storage?.setItem(KEY, JSON.stringify([...set])); } catch { /* private mode etc. */ }
}

/** open groups to show: the remembered ones plus the one holding the current page */
export function withActive(open, groups, path) {
  const next = new Set(open || []);
  const a = activeGroup(groups, path);
  if (a) next.add(a);
  return next;
}
