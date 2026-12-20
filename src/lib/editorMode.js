// Which face a record editor shows on this render — one rule for every "/:id" screen that is also its own
// create screen ("/new"). A new record never reaches the read-only view: that view reads the saved record,
// and on "/new" there is none (the crash "Cannot read properties of null (reading 'status')").
//
//   loading — lookups not loaded yet, the saved record not loaded yet, or a new form not initialised yet
//   denied  — "/new" without the permission to create (a clear message, not an empty read-only page)
//   edit    — the form
//   view    — the read-only view of a saved record (not editable, or its form not built yet)
export function editorMode({ isNew, canManage, ready = true, record, form, editable }) {
  if (isNew) {
    if (!canManage) return "denied";
    return ready && form ? "edit" : "loading";
  }
  if (!ready || !record) return "loading";
  return editable && form ? "edit" : "view";
}
