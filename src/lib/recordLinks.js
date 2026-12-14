// Record pages and the table behind each — used to tell which company a direct link belongs to
// (`record_org` in the database accepts exactly these tables). Longer patterns first.
export const RECORD_LINKS = [
  { path: "/projects/:id/billing/:billingId", table: "progress_billings", param: "billingId" },
  { path: "/accounting/journals/:id", table: "journal_entries", param: "id" },
  { path: "/sales/invoices/:id", table: "invoices", param: "id" },
  { path: "/sales/quotations/:id", table: "quotations", param: "id" },
  { path: "/finance/bills/:id", table: "bills", param: "id" },
  { path: "/purchasing/requests/:id", table: "purchase_requests", param: "id" },
  { path: "/purchasing/rfqs/:id", table: "purchase_rfqs", param: "id" },
  { path: "/purchasing/orders/:id", table: "purchase_orders", param: "id" },
  { path: "/payroll/:id", table: "payroll_runs", param: "id" },
  { path: "/projects/:id", table: "projects", param: "id" },
];

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** the record a page path points at → { table, id }, or null (not a record page, or "new") */
export function recordAt(path) {
  const b = String(path || "").split("?")[0].split("/").filter(Boolean);
  for (const r of RECORD_LINKS) {
    const a = r.path.split("/").filter(Boolean);
    if (a.length !== b.length) continue;
    const params = {};
    let ok = true;
    for (let i = 0; i < a.length && ok; i++) {
      if (a[i].startsWith(":")) params[a[i].slice(1)] = decodeURIComponent(b[i]);
      else ok = a[i] === b[i];
    }
    if (ok && UUID.test(params[r.param] || "")) return { table: r.table, id: params[r.param] };
  }
  return null;
}
