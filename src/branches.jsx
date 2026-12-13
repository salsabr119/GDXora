// Branches (الفروع) in the screens: the branch picker on document forms, the branch column and
// filter chips on lists, the branch filter of reports, and the identity a document prints under.
// Everything stays out of sight while the company has a single branch.
import { Fragment, useMemo } from "react";
import { rpc } from "./supabase.js";
import { useApp, useData, Field } from "./ui.jsx";
import { useListFilter } from "./filters.jsx";
import { activeBranches, usesBranches, branchLabel, branchById, branchFilters, documentOrg } from "./lib/branches.js";

/** the company's branches from the app context: { list, active, multi, myBranchId, name(id) } */
export function useBranches() {
  const { branches, myBranchId, lang } = useApp();
  return useMemo(() => {
    const list = branches || [];
    return { list, active: activeBranches(list), multi: usesBranches(list), myBranchId: myBranchId || null,
             name: (id) => (id ? branchLabel(branchById(list, id), lang) : "—") };
  }, [branches, myBranchId, lang]);
}

/** options for a picker: the active branches (+ the current one even if it was deactivated since) */
function useOptions(value) {
  const b = useBranches();
  const { lang } = useApp();
  const cur = value && !b.active.some((x) => x.id === value) ? branchById(b.list, value) : null;
  return [...b.active, ...(cur ? [cur] : [])].map((x) => ({ id: x.id, label: branchLabel(x, lang) }));
}

/** «الفرع» field of a document form; null for a single-branch company */
export function BranchField({ value, onChange, invalid, disabled }) {
  const { t } = useApp();
  const b = useBranches();
  const opts = useOptions(value);
  if (!b.multi) return null;
  return (
    <Field label={t("الفرع", "Branch")} invalid={invalid} hint={t("يحدد ترقيم المستند وهويته المطبوعة وقيوده", "Sets the numbering, printed identity and ledger branch")}>
      <select value={value || ""} disabled={disabled} onChange={(e) => onChange(e.target.value || null)}>
        {opts.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}
      </select>
    </Field>
  );
}

/** select for a page head: «كل الفروع» (null) or one branch; null for a single-branch company */
export function BranchFilterSelect({ value, onChange }) {
  const { t } = useApp();
  const b = useBranches();
  const { lang } = useApp();
  if (!b.multi) return null;
  return (
    <select style={{ width: "auto", maxWidth: 220 }} value={value || ""} onChange={(e) => onChange(e.target.value || null)} aria-label={t("الفرع", "Branch")}>
      <option value="">{t("كل الفروع", "All branches")}</option>
      {b.list.map((x) => <option key={x.id} value={x.id}>{branchLabel(x, lang)}</option>)}
    </select>
  );
}

/** branch chips on top of a list's other filters (?branch=<code>) */
export function useBranchChips(rows) {
  const b = useBranches();
  const { lang } = useApp();
  const filters = useMemo(() => branchFilters(b.list, lang), [b.list, lang]);
  return useListFilter(rows, filters, { param: "branch" });
}

/** combine the status chips and the branch chips of a list into one toolbar */
export const chipBars = (...bars) => (bars.some(Boolean) ? <div className="row" style={{ gap: 8, flexWrap: "wrap" }}>{bars.map((x, i) => <Fragment key={i}>{x}</Fragment>)}</div> : null);

/** the «الفرع» column of a list (none for a single-branch company) */
export function branchColumn(b, t) {
  return b.multi ? [{ key: "branch_id", label: t("الفرع", "Branch"), hideOnMobile: true, render: (r) => b.name(r.branch_id), exportValue: (r) => b.name(r.branch_id) }] : [];
}

/** the org-shaped identity a document of this branch prints (company as taxpayer, branch overrides) */
export function useDocumentOrg(branchId, { taxInvoice = false } = {}) {
  const { org } = useApp();
  const d = useData(() => rpc("document_identity", { p_branch: branchId || null }).catch(() => null), [branchId || "", org?.id]);
  return useMemo(() => documentOrg(org, d.data, { taxInvoice }), [org, d.data, taxInvoice]);
}
