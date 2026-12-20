// Branches (الفروع) of one legal entity: which branch a new document defaults to,
// how a branch's document numbers look, list filter chips, and what a document prints.
// The rules are enforced in 0037_branches.sql; these helpers mirror them for the forms.

/** active branches, the default one first, then by code */
export function activeBranches(list) {
  return (list || []).filter((b) => b.active)
    .sort((a, b) => (b.is_default ? 1 : 0) - (a.is_default ? 1 : 0) || String(a.code).localeCompare(String(b.code)));
}

/**
 * The branches a user may work in (0043_branch_scope.sql): scope = null → every branch
 * (owner, «branches.all», or no list); otherwise only the listed ones.
 */
export function allowedBranches(list, scope) {
  if (!Array.isArray(scope)) return list || [];
  const ok = new Set(scope);
  return (list || []).filter((b) => ok.has(b.id));
}

/**
 * What Settings → Users shows for a member's «الفروع المسموحة»:
 * { all: true } for the owner / «branches.all» / no list, else { all: false, ids } (ids kept in branch order).
 */
export function memberScope(member, { roleHasAll = false, branches = [] } = {}) {
  if (!member || member.is_owner || roleHasAll || !Array.isArray(member.branch_ids) || !member.branch_ids.length) return { all: true, ids: [] };
  const ids = (branches || []).filter((b) => member.branch_ids.includes(b.id)).map((b) => b.id);
  for (const id of member.branch_ids) if (!ids.includes(id)) ids.push(id);
  return { all: false, ids };
}

/**
 * The «الفروع المسموحة» save: [] / every branch → null (unrestricted); otherwise the chosen ids.
 * Returns { value, issue } — issue is set when nothing was chosen.
 */
export function scopeToSave(all, ids, branches = []) {
  if (all) return { value: null, issue: null };
  const chosen = [...new Set(ids || [])];
  if (!chosen.length) return { value: null, issue: "none" };
  if ((branches || []).length && (branches || []).every((b) => chosen.includes(b.id))) return { value: null, issue: null };
  return { value: chosen, issue: null };
}

/** branch pickers, columns and chips only appear once the company has more than one branch */
export const usesBranches = (list) => (list || []).length > 1;

export function branchLabel(b, lang = "ar") {
  if (!b) return "—";
  const name = lang === "en" && b.name_en ? b.name_en : b.name_ar;
  return b.code && b.code !== name ? `${name} (${b.code})` : name;
}

export const branchById = (list, id) => (list || []).find((b) => b.id === id) || null;

/**
 * Branch of a new document — the same order as the database (_resolve_branch):
 * the referenced document's / project's branch → the user's default branch → the company default.
 * Inactive branches are skipped.
 */
export function defaultBranchFor({ branches, sourceBranchId, projectBranchId, userBranchId } = {}) {
  const ok = (id) => id && (branches || []).some((b) => b.id === id && b.active);
  for (const id of [sourceBranchId, projectBranchId, userBranchId]) if (ok(id)) return id;
  const def = (branches || []).find((b) => b.is_default);
  return def?.id || activeBranches(branches)[0]?.id || null;
}

/** a branch prefix: a capital letter then up to 7 capitals / digits (RYD, JED2) */
export const isDocPrefix = (v) => /^[A-Z][A-Z0-9]{0,7}$/.test(String(v || ""));

/** what the first number of a series looks like: INV + RYD → INV-RYD-00001; no prefix → company series INV-00001 */
export function numberPreview(type, docPrefix, { base, n = 1, pad = 5 } = {}) {
  const head = base || `${String(type).toUpperCase()}-`;
  return `${head}${docPrefix ? `${docPrefix}-` : ""}${String(n).padStart(pad, "0")}`;
}

/**
 * The branch badge of an approval in «الاعتمادات المطلوبة مني» (0054_approvals_branch_scope.sql): the branch of
 * the request's document, or «company-wide» when it belongs to no single branch (a payroll run spanning branches —
 * only users with every branch see those). null while the company has a single branch.
 */
export function approvalBranchBadge(row, { multi = false, lang = "ar" } = {}) {
  if (!multi || !row) return null;
  if (!row.branch_id) return { label: lang === "en" ? "Company-wide" : "كل الفروع", companyWide: true };
  const name = (lang === "en" && row.branch_name_en) || row.branch_name_ar || row.branch_code || "—";
  return { label: name, companyWide: false };
}

/** filter chips of a list by branch (kept in ?branch=<code>) */
export function branchFilters(branches, lang = "ar") {
  if (!usesBranches(branches)) return [];
  return (branches || []).map((b) => ({ key: b.code, label: lang === "en" && b.name_en ? b.name_en : b.name_ar, test: (r) => r.branch_id === b.id }));
}

export const formatAddress = (a) => [a?.building_no, a?.street, a?.district, a?.city, a?.postal_code].filter(Boolean).join("، ");

/**
 * The org-shaped object a printed document uses, from document_identity() (see 0037):
 * the company stays the taxpayer (legal name, VAT number, CR); the branch overrides logo,
 * contact, bank / IBAN and footer. A tax invoice keeps the seller's national address (as in
 * its ZATCA XML) and names the branch on a line of its own; other documents print the
 * branch address. Until the identity is loaded (or without one) the company row is used as is.
 */
export function documentOrg(org, identity, { taxInvoice = false } = {}) {
  if (!identity) return org;
  const addr = taxInvoice ? identity.seller_address : identity.address;
  const branchAddress = formatAddress(identity.address);
  const named = identity.branch_id && !identity.is_default_branch;
  return {
    ...org,
    legal_name: identity.legal_name, name_ar: identity.name_ar, name_en: identity.name_en,
    vat_number: identity.vat_number, cr_number: identity.cr_number,
    building_no: addr?.building_no ?? null, street: addr?.street ?? null, district: addr?.district ?? null,
    city: addr?.city ?? null, postal_code: addr?.postal_code ?? null,
    logo_data: identity.logo_data, phone: identity.phone, email: identity.email, website: identity.website,
    bank_name: identity.bank_name, iban: identity.iban, invoice_footer: identity.footer,
    branch_name: named ? identity.branch_name_ar : null,
    branch_name_en: named ? identity.branch_name_en || identity.branch_name_ar : null,
    // the branch's own address under its name (tax invoices only — other documents already print it)
    branch_address: named && taxInvoice && branchAddress !== formatAddress(identity.seller_address) ? branchAddress : null,
  };
}

/**
 * «أرصدة جاري الفروع» as a matrix from inter_branch_balances() rows
 * ({ branch_id, counter_branch_id, balance }): cell(a, b) is what b owes a (positive) — every
 * cell mirrors its opposite and the whole matrix nets to zero. ids: the branches in it, in the
 * given branch order; unknown counter branches (manual lines without one) get the key "none".
 */
export function interBranchMatrix(rows, branches = []) {
  const key = (id) => id || "none";
  const cells = new Map();
  const seen = new Set();
  for (const r of rows || []) {
    const a = key(r.branch_id), b = key(r.counter_branch_id);
    seen.add(a); seen.add(b);
    cells.set(`${a}|${b}`, (cells.get(`${a}|${b}`) || 0) + Number(r.balance || 0));
  }
  const order = (branches || []).map((x) => x.id).filter((id) => seen.has(id));
  for (const id of seen) if (!order.includes(id)) order.push(id);
  const cell = (a, b) => Math.round((cells.get(`${key(a)}|${key(b)}`) || 0) * 100) / 100;
  const rowTotal = (a) => Math.round(order.reduce((n, b) => n + cell(a, b), 0) * 100) / 100;
  const total = Math.round(order.reduce((n, a) => n + rowTotal(a), 0) * 100) / 100;
  return { ids: order, cell, rowTotal, total, balanced: Math.abs(total) < 0.005 };
}

/**
 * The context line next to a form's save button (0053 QA): which company and which branch the record is saved
 * in → { company, branch, kind } where kind is record | default | all | single.
 *   single  — the company has one branch: the company only
 *   all     — the record is company-wide (the document type has no branch): «كل الفروع»
 *   record  — the branch chosen on the record
 *   default — no branch on the record yet: the user's default branch, else the company's default branch
 *             (the order the database applies on save, _resolve_branch)
 */
export function saveContext({ org, branches = [], branchId = null, myBranchId = null, companyWide = false, lang = "ar" } = {}) {
  const company = (lang === "en" ? org?.name_en || org?.name_ar : org?.name_ar || org?.name_en) || "";
  if (!usesBranches(branches)) return { company, branch: null, kind: "single" };
  if (companyWide) return { company, branch: null, kind: "all" };
  if (branchId) return { company, branch: branchLabel(branchById(branches, branchId), lang) || null, kind: "record" };
  const fallback = branchById(branches, myBranchId) || (branches || []).find((b) => b.is_default) || null;
  if (fallback) return { company, branch: branchLabel(fallback, lang), kind: "default" };
  return { company, branch: null, kind: "all" };
}
