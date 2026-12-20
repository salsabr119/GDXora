// In-app navigation history (pure, no DOM): the trail of visited hash paths that "رجوع / Back" walks,
// plus the rules that keep a create screen ("/…/new") out of it:
//   • leaving a /new route through the app (e.g. after "Save as draft" opens the saved record) REPLACES the
//     /new entry, so Back from the saved record returns to the list — never to an empty "new" form;
//   • Back skips any /new entry still in the trail.
// The browser wiring (hashchange, location.replace, history.go) lives in ui.jsx.

/** the path without its query: "/sales/invoices/new?customer=1" → "/sales/invoices/new" */
export const pathOnly = (p) => String(p || "/").split("?")[0] || "/";

/** a create screen: one of its segments is "new" ("/sales/quotations/new", "/me/requests/new/letter") */
export const isNewRoute = (p) => pathOnly(p).split("/").filter(Boolean).includes("new");

export function createTrail(start = "/") {
  const stack = [start];
  let pendingReplace = false;   // the next change replaces the current entry (location.replace)
  let pendingBackTo = null;     // the next change lands on stack[pendingBackTo] (history.go(-n))
  const last = () => stack[stack.length - 1];
  return {
    get stack() { return [...stack]; },
    get current() { return last(); },
    /** a hashchange arrived with path p */
    onChange(p) {
      if (pendingReplace) { stack[stack.length - 1] = p; pendingReplace = false; return; }
      if (pendingBackTo !== null) { stack.length = pendingBackTo + 1; stack[pendingBackTo] = p; pendingBackTo = null; return; }
      if (stack.length > 1 && stack[stack.length - 2] === p) stack.pop();
      else if (last() !== p) stack.push(p);
    },
    /** the address changed without a navigation (history.replaceState) */
    replaceCurrent(p) { stack[stack.length - 1] = p; },
    /** should go(to) replace the current entry instead of pushing a new one? */
    shouldReplace(to) { return isNewRoute(last()) && to !== last(); },
    /** go(to) is about to location.replace() */
    markReplace() { pendingReplace = true; },
    /**
     * How many browser history steps "Back" goes: to the nearest earlier entry that is not a /new route.
     * 0 = nothing to go back to inside the app (the caller opens its fallback list).
     */
    backSteps() {
      for (let i = stack.length - 2; i >= 0; i--) {
        if (!isNewRoute(stack[i])) { pendingBackTo = i; return stack.length - 1 - i; }
      }
      return 0;
    },
  };
}

/* ── unsaved-changes registry ───────────────────────────────────────────────────────────────── */
// Editors register while their form differs from what was loaded; switching company, Back and closing the tab ask first.

export const snapshot = (form) => (form == null ? null : JSON.stringify(form));

/** the form's identity: a different record (or new → saved) takes a fresh baseline */
export const formKey = (form) => (form == null ? null : form.id ?? "new");

/**
 * Track one form's baseline. step(form, source) → whether the form now differs from its baseline.
 * The baseline is taken when the form first appears, after it was cleared (null), when it becomes another
 * record, and when `source` (the record as loaded from the server) changes: the form shown on that render and
 * the next form object (the editor's effect rebuilding it from the reloaded record, e.g. after "Save") are the
 * new baseline. Steps are idempotent for the same inputs (React may render twice).
 */
export function createDirtyTracker() {
  let base = null, key = null, src, started = false, pending = null;   // pending: { from, to } around a source change
  const take = (form) => { base = snapshot(form); key = formKey(form); return false; };
  return {
    step(form, source) {
      if (!started) { started = true; src = source; }
      else if (source !== src) { src = source; pending = { from: form, to: undefined }; }
      if (form == null) { base = null; key = null; return false; }
      if (pending) {
        if (form === pending.from || form === pending.to) return take(form);
        if (pending.to === undefined) { pending.to = form; return take(form); }
        pending = null;
      }
      if (base === null || formKey(form) !== key) return take(form);
      return snapshot(form) !== base;
    },
  };
}
