// Branches (الفروع) in the screens: the branch picker on document forms, the branch column and
// filter chips on lists, the branch filter of reports, and the identity a document prints under.
// Everything stays out of sight while the company has a single branch.
import { Fragment, useMemo } from "react";
import { rpc } from "./supabase.js";
import { useApp, useData, Field } from "./ui.jsx";
import { useListFilter } from "./filters.jsx";
import { activeBranches, usesBranches, branchLabel, branchById, branchFilters, documentOrg, allowedBranches, saveContext } from "./lib/branches.js";

/**
 * the company's branches from the app context: { all, list, active, multi, restricted, myBranchId, name(id) }.
 * list / active / multi are the branches the user may work in (0043: a restricted user's pickers, chips and
 * filters show only theirs); all and name(id) cover every branch (counter branches in reports).
 */
export function useBranches() {
  const { branches, myBranchId, myBranchIds, lang } = useApp();
  return useMemo(() => {
    const all = branches || [];
    const list = allowedBranches(all, myBranchIds);
    return { all, list, active: activeBranches(list), multi: usesBranches(list), restricted: Array.isArray(myBranchIds),
             myBranchId: myBranchId || null,
             name: (id) => (id ? branchLabel(branchById(all, id), lang) : "—") };
  }, [branches, myBranchId, myBranchIds, lang]);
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
      <option value="">{b.restricted ? t("كل فروعي", "All my branches") : t("كل الفروع", "All branches")}</option>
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

/**
 * The small line next to a form's save button: the company the record is saved in and its branch
 * (or «كل الفروع» for a company-wide record, or the default branch the server will apply) — so nobody saves
 * into the wrong company. One component for every editor (the same set that uses useDirtyGuard / editorMode).
 */
export function SaveContext({ branchId = null, companyWide = false }) {
  const { t, org, lang } = useApp();
  const b = useBranches();
  const c = saveContext({ org, branches: b.all, branchId, myBranchId: b.myBranchId, companyWide, lang });
  if (!c.company) return null;
  const branch = c.kind === "single" ? null : c.kind === "all" ? t("كل الفروع", "All branches")
    : c.kind === "default" ? `${c.branch} ${t("(الافتراضي)", "(default)")}` : c.branch;
  return (
    <span className="save-ctx" title={t("يُحفظ السجل في هذه الشركة وهذا الفرع", "The record is saved in this company and branch")}>
      <span className="muted">{t("الحفظ في:", "Saving to:")}</span> <b>{c.company}</b>{branch && <> · {branch}</>}
    </span>
  );
}
