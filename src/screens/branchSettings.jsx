// Settings → «الفروع»: the company's branches / offices under one CR and VAT number.
// Each branch may print its own identity (logo, letterhead, address, bank, footer) and number its
// documents in its own series (INV-RYD-00001); the company stays the taxpayer. Rules: 0037_branches.sql.
import { useState } from "react";
import { supabase, rpc, run, getOrg } from "../supabase.js";
import { RecordForm, validateRecord } from "../crud.jsx";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Badge, Modal, Field, confirmDialog } from "../ui.jsx";
import { isSaIban } from "../lib/format.js";
import { imageFileToDataUrl } from "../lib/pdf.js";
import { duplicateOf } from "../errors.js";
import { isDocPrefix, numberPreview, branchLabel, activeBranches, allowedBranches } from "../lib/branches.js";

const COLS = "id, code, name_ar, name_en, is_default, active, street, building_no, district, city, postal_code, phone, email, logo_data, bank_name, iban, footer_text, doc_prefix";

export function Branches() {
  const { t, refreshBranches } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [edit, setEdit] = useState(null);
  const list = useData(() => run(supabase.from("branches").select(COLS).order("is_default", { ascending: false }).order("code")), []);
  const letterheads = useData(() => run(supabase.from("branch_letterhead").select("branch_id")), []);
  const hasLh = (id) => (letterheads.data || []).some((x) => x.branch_id === id);
  const reload = () => { list.reload(); letterheads.reload(); refreshBranches?.(); };

  const fields = [
    { section: t("الفرع", "Branch") },
    { key: "code", label: t("رمز الفرع", "Branch code"), required: true, ltr: true, transform: (v) => (v || "").toUpperCase() || null },
    { key: "name_ar", label: t("اسم الفرع (عربي)", "Branch name (Arabic)"), required: true },
    { key: "name_en", label: t("اسم الفرع (إنجليزي)", "Branch name (English)"), ltr: true },
    { key: "doc_prefix", label: t("بادئة ترقيم المستندات", "Document number prefix"), ltr: true,
      transform: (v) => (v || "").toUpperCase().replace(/\s/g, "") || null,
      hint: edit?.doc_prefix ? t(`مثال: ${numberPreview("INV", edit.doc_prefix)} · ${numberPreview("RV", edit.doc_prefix)}`, `e.g. ${numberPreview("INV", edit.doc_prefix)} · ${numberPreview("RV", edit.doc_prefix)}`)
        : t("فارغ = يستخدم الفرع تسلسل الشركة (INV-00001)", "Empty = the branch uses the company series (INV-00001)"),
      validate: (v) => (isDocPrefix(v) ? null : t("حرف إنجليزي كبير ثم حتى 7 حروف كبيرة أو أرقام (مثال: RYD)", "A capital letter then up to 7 capitals or digits (e.g. RYD)")) },
    { key: "active", label: t("نشط", "Active"), type: "checkbox",
      validate: (v, r) => (!v && r.is_default ? t("لا يُوقف الفرع الافتراضي", "The default branch cannot be deactivated") : null) },
    { section: t("العنوان (يظهر على مستندات الفرع)", "Address (printed on the branch's documents)") },
    { key: "street", label: t("الشارع", "Street") }, { key: "building_no", label: t("رقم المبنى", "Building no."), ltr: true },
    { key: "district", label: t("الحي", "District") }, { key: "city", label: t("المدينة", "City") },
    { key: "postal_code", label: t("الرمز البريدي", "Postal code"), ltr: true, validate: (v) => (/^\d{5}$/.test(v) ? null : t("الرمز البريدي 5 أرقام", "Postal code is 5 digits")) },
    { section: t("التواصل والبنك (فارغ = بيانات الشركة)", "Contact & bank (empty = the company's)") },
    { key: "phone", label: t("الهاتف", "Phone"), ltr: true }, { key: "email", label: t("البريد الإلكتروني", "E-mail"), type: "email", ltr: true },
    { key: "bank_name", label: t("البنك", "Bank") },
    { key: "iban", label: t("الآيبان", "IBAN"), ltr: true, transform: (v) => (v || "").replace(/\s/g, "").toUpperCase() || null,
      validate: (v) => (isSaIban(v) ? null : t("الآيبان غير صحيح — SA متبوعاً بـ 22 رقماً", "Invalid IBAN — SA followed by 22 digits")) },
    { key: "footer_text", label: t("عبارة أسفل مستندات الفرع", "Footer note on the branch's documents"), wide: true },
  ];

  async function onLogo(e) {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (!file) return;
    const data = await act(() => imageFileToDataUrl(file, 512));
    if (data) setEdit((x) => ({ ...x, logo_data: data }));
  }
  async function onLetterhead(e) {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (!file || !edit?.id) return;
    if (file.size > 15e6) { iss.check([t("الملف كبير — الحد 15 ميجابايت", "The file is too large — 15 MB at most")]); return; }
    const { fileToLetterhead, forgetLetterhead } = await import("../lib/letterhead.js");
    const ok = await act(async () => {
      const image_data = await fileToLetterhead(file);
      await run(supabase.from("branch_letterhead").upsert({ branch_id: edit.id, org_id: getOrg(), image_data }));
      return true;
    }, t("تم حفظ الورق الرسمي للفرع\nتُطبع عليه مستندات هذا الفرع بدلاً من ورق الشركة.", "Branch letterhead saved"));
    if (ok) { forgetLetterhead(); letterheads.reload(); }
  }
  async function removeLetterhead() {
    if (!await confirmDialog(t("إزالة الورق الرسمي للفرع؟\nتعود مستنداته إلى ورق الشركة.", "Remove the branch letterhead? Its documents go back to the company's."))) return;
    const { forgetLetterhead } = await import("../lib/letterhead.js");
    if (await act(async () => { await run(supabase.from("branch_letterhead").delete().eq("branch_id", edit.id)); return true; })) { forgetLetterhead(); letterheads.reload(); }
  }

  async function save(e) {
    e.preventDefault();
    if (!iss.check(validateRecord(fields, edit, t))) return;
    const rec = { logo_data: edit.logo_data ?? null };
    for (const f of fields) if (f.key) rec[f.key] = edit[f.key] ?? null;
    rec.active = edit.active !== false;
    const ok = await act(async () => {
      try {
        if (edit.id) await run(supabase.from("branches").update(rec).eq("id", edit.id));
        else await run(supabase.from("branches").insert(rec));
      } catch (err) {
        const dup = duplicateOf(err), f = dup && fields.find((x) => x.key === dup.column);
        if (f) { iss.check([{ key: f.key, msg: t(`«${f.label}»: القيمة «${dup.value}» مستخدمة لفرع آخر`, `"${f.label}": "${dup.value}" is used by another branch`) }]); return false; }
        throw err;
      }
      return true;
    }, t("تم حفظ الفرع", "Branch saved"));
    if (ok) { setEdit(null); reload(); (await import("../lib/letterhead.js")).forgetLetterhead(); }
  }
  async function makeDefault() {
    if (!await confirmDialog(t(`جعل «${edit.name_ar}» الفرع الافتراضي؟\nالمستندات التي لا يُحدد لها فرع (ولا لمشروعها أو للمستخدم) تُسجّل عليه.`, `Make "${edit.name_ar}" the default branch?`))) return;
    if (await act(async () => { await rpc("set_default_branch", { p_branch: edit.id }); return true; }, t("تم تغيير الفرع الافتراضي", "Default branch changed"))) { setEdit(null); reload(); }
  }
  async function remove() {
    if (!await confirmDialog(t("حذف الفرع نهائياً؟\nلا يُحذف فرع عليه مستندات — أوقفه بدلاً من ذلك.", "Delete this branch? A branch with documents cannot be deleted — deactivate it instead."))) return;
    if (await act(async () => { await run(supabase.from("branches").delete().eq("id", edit.id)); return true; }, t("تم حذف الفرع", "Branch deleted"))) { setEdit(null); reload(); }
  }

  const open = (r) => { iss.clear(); setEdit({ ...r }); };
  return (
    <>
      <PageHead title={t("الفروع", "Branches")} sub={t("فروع أو مكاتب تحت سجل تجاري ورقم ضريبي واحد — الشركة هي المكلّف أمام زاتكا", "Branches or offices under one CR and VAT number — the company stays the taxpayer")}>
        <button className="btn primary fab" onClick={() => open({ active: true })}>{t("+ فرع جديد", "+ New branch")}</button>
      </PageHead>
      <div className="alert">{t(
        "لكل فرع ترقيم مستقل إذا حددت له «بادئة ترقيم» (مثال: INV-RYD-00001)، وإلا يشارك تسلسل الشركة. عداد ZATCA (ICV) وسلسلة البصمات واحدة للشركة كلها. الفواتير الضريبية تحمل دائماً اسم الشركة ورقمها الضريبي وسجلها، مع اسم الفرع.",
        "A branch with a numbering prefix gets its own series (e.g. INV-RYD-00001); otherwise it shares the company series. The ZATCA counter (ICV) and hash chain stay one for the whole company. Tax invoices always carry the company's name, VAT number and CR, plus the branch name.")}</div>
      <Panel pad={false}>
        <Table rows={list.data} loading={list.loading} onRow={open} exportable={false} columns={[
          { key: "code", label: t("الرمز", "Code"), caption: true, render: (r) => <span className="mono">{r.code}</span> },
          { key: "name_ar", label: t("الفرع", "Branch"), primary: true, render: (r) => r.name_ar },
          { key: "doc_prefix", label: t("الترقيم", "Numbering"), render: (r) => <span className="mono">{numberPreview("INV", r.doc_prefix)}</span> },
          { key: "city", label: t("المدينة", "City"), render: (r) => r.city || "—" },
          { key: "id", label: t("الهوية المطبوعة", "Printed identity"), render: (r) => [r.logo_data && t("شعار", "logo"), hasLh(r.id) && t("ورق رسمي", "letterhead"),
            r.iban && t("حساب بنكي", "bank"), r.footer_text && t("تذييل", "footer")].filter(Boolean).join(" · ") || <span className="muted">{t("هوية الشركة", "company's")}</span> },
          { key: "is_default", label: t("الحالة", "Status"), badge: true, render: (r) => <span className="row">{r.is_default && <Badge kind="info">{t("افتراضي", "Default")}</Badge>}
            {!r.active && <Badge kind="bad">{t("موقوف", "Inactive")}</Badge>}</span> },
        ]} />
      </Panel>
      <MyBranchPanel />
      {edit && (
        <Modal wide title={edit.id ? `${t("الفرع", "Branch")} — ${edit.name_ar}` : t("فرع جديد", "New branch")} onClose={() => { setEdit(null); iss.clear(); }}
          footer={<>
            {edit.id && !edit.is_default && <button className="btn danger" onClick={remove} disabled={busy}>{t("حذف", "Delete")}</button>}
            {edit.id && !edit.is_default && edit.active && <button className="btn" onClick={makeDefault} disabled={busy}>{t("اجعله الافتراضي", "Make default")}</button>}
            <span style={{ flex: 1 }} />
            <button className="btn" onClick={() => setEdit(null)}>{t("إلغاء", "Cancel")}</button>
            <button className="btn primary" form="branch-form" disabled={busy}>{t("حفظ", "Save")}</button>
          </>}>
          <form id="branch-form" onSubmit={save} noValidate>
            <Issues issues={iss.issues} />
            <RecordForm fields={fields} value={edit} onChange={setEdit} invalid={iss.has} />
          </form>
          <div className="section-title">{t("الهوية المطبوعة للفرع (فارغ = هوية الشركة)", "Printed identity of the branch (empty = the company's)")}</div>
          <div className="row" style={{ gap: 16, flexWrap: "wrap", alignItems: "flex-start" }}>
            <Field label={t("شعار الفرع", "Branch logo")}>
              <div className="row" style={{ gap: 10 }}>
                <div style={{ width: 72, height: 72, border: "1px dashed var(--line)", borderRadius: 10, display: "grid", placeItems: "center", background: "#fff" }}>
                  {edit.logo_data ? <img src={edit.logo_data} alt="" style={{ maxWidth: 64, maxHeight: 64, objectFit: "contain" }} /> : <span className="muted" style={{ fontSize: 11 }}>{t("شعار الشركة", "company logo")}</span>}
                </div>
                <label className="btn sm">{t("اختيار صورة…", "Choose image…")}<input type="file" accept="image/png,image/jpeg,image/webp" hidden onChange={onLogo} /></label>
                {edit.logo_data && <button type="button" className="btn ghost sm" onClick={() => setEdit({ ...edit, logo_data: null })}>{t("إزالة", "Remove")}</button>}
              </div>
            </Field>
            <Field label={t("الورق الرسمي للفرع", "Branch letterhead")} hint={edit.id ? t("صفحة A4 فارغة (PDF أو صورة) — بنفس هوامش ورق الشركة الافتراضية", "A blank A4 page (PDF or image)") : t("احفظ الفرع أولاً ثم ارفع ورقه الرسمي", "Save the branch first, then upload its letterhead")}>
              <div className="row" style={{ gap: 8 }}>
                {edit.id && <label className="btn sm">{hasLh(edit.id) ? t("استبدال…", "Replace…") : t("رفع ملف…", "Upload…")}
                  <input type="file" accept="application/pdf,image/png,image/jpeg,image/webp" hidden onChange={onLetterhead} disabled={busy} /></label>}
                {edit.id && hasLh(edit.id) && <button type="button" className="btn ghost sm" onClick={removeLetterhead} disabled={busy}>{t("إزالة", "Remove")}</button>}
                {edit.id && !hasLh(edit.id) && <span className="muted" style={{ fontSize: 12 }}>{t("يستخدم ورق الشركة", "Uses the company's")}</span>}
              </div>
            </Field>
          </div>
          <p className="muted" style={{ fontSize: 12 }}>{t("اضغط «حفظ» بعد اختيار الشعار. الورق الرسمي يُحفظ فور رفعه.", "Press Save after choosing the logo. The letterhead is saved as soon as it is uploaded.")}</p>
        </Modal>
      )}
    </>
  );
}

/** the signed-in user's default branch: new documents start there (shown when the company has branches) */
export function MyBranchPanel() {
  const { t, lang, branches, myBranchId, myBranchIds, refreshBranches } = useApp();
  const [act, busy] = useAction();
  const list = activeBranches(allowedBranches(branches, myBranchIds));
  if (list.length < 2) return null;
  async function set(v) {
    if (await act(async () => { await rpc("set_my_default_branch", { p_branch: v || null }); return true; }, t("تم الحفظ", "Saved"))) refreshBranches?.();
  }
  return (
    <Panel title={t("فرعي الافتراضي", "My default branch")}>
      <div className="row" style={{ gap: 10, flexWrap: "wrap" }}>
        <select style={{ width: "auto", minWidth: 220 }} value={myBranchId || ""} disabled={busy} onChange={(e) => set(e.target.value)}>
          {!myBranchIds && <option value="">{t("الفرع الافتراضي للشركة", "The company's default branch")}</option>}
          {list.map((b) => <option key={b.id} value={b.id}>{branchLabel(b, lang)}</option>)}
        </select>
        <span className="muted" style={{ fontSize: 12 }}>{t("المستندات الجديدة التي تنشئها تبدأ بهذا الفرع ما لم يكن للمشروع فرع آخر.", "New documents you create start in this branch unless their project has another.")}</span>
      </div>
    </Panel>
  );
}
