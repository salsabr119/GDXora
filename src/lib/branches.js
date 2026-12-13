// Branches (الفروع) of one legal entity: which branch a new document defaults to,
// how a branch's document numbers look, list filter chips, and what a document prints.
// The rules are enforced in 0037_branches.sql; these helpers mirror them for the forms.

/** active branches, the default one first, then by code */
export function activeBranches(list) {
  return (list || []).filter((b) => b.active)
    .sort((a, b) => (b.is_default ? 1 : 0) - (a.is_default ? 1 : 0) || String(a.code).localeCompare(String(b.code)));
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
