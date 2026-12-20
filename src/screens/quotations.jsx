// Quotations (عروض الأسعار): prepared as drafts, sent, accepted or rejected;
// reissued as revisions (QUO-00012-R01 …, the previous one superseded);
// printed on the company letterhead in Arabic, English or both; an accepted
// quotation becomes a project with its BOQ in one step.
// Rules live in 0024_quotations.sql and 0041_quotation_revisions.sql.
import { forwardRef, useEffect, useMemo, useRef, useState } from "react";
import { supabase, rpc, run } from "../supabase.js";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Money, StatusBadge, Field, Select, Modal, go, goBack, Loading, NoPermission, useDirtyGuard, confirmDialog, statusLabel } from "../ui.jsx";
import { editorMode } from "../lib/editorMode.js";
import { useListFilter } from "../filters.jsx";
import * as L from "../lookups.js";
import { today, fmtDate, money } from "../lib/format.js";
import { A4Viewer, inlineFor } from "./InvoiceDocument.jsx";
import { docDir, localName, amountInWords, currencyLabel } from "../lib/docLang.js";
import { isLatestRevision, diffLines, diffTotals } from "../lib/quoteRevisions.js";
import { labelFor, useDocLang, DocLangPicker } from "../docLang.jsx";
import { useLetterhead, letterheadStyle } from "../lib/letterhead.js";
import { BranchField, SaveContext, useBranches, useBranchChips, chipBars, branchColumn, useDocumentOrg } from "../branches.jsx";
import { defaultBranchFor, formatAddress } from "../lib/branches.js";

const addDays = (d, n) => new Date(Date.parse(d + "T00:00:00Z") + n * 864e5).toISOString().slice(0, 10);
/** a sent quotation past its validity date shows as expired */
export const quoteState = (q) => (q.status === "sent" && q.valid_until < today() ? "expired" : q.status);
const party = (q) => q.customers?.name_ar || q.prospect_name || "—";
const blank = () => ({ item_no: "", description: "", unit: "", quantity: 1, unit_price: 0, vat_rate: 15 });
const lineNet = (l) => Math.round(Number(l.quantity || 0) * Number(l.unit_price || 0) * 100) / 100;
const lineVat = (l) => Math.round(lineNet(l) * Number(l.vat_rate ?? 15)) / 100;

export function Quotations() {
  const { t, can } = useApp();
  const list = useData(() => run(supabase.from("quotations").select("*, customers(name_ar)").order("created_at", { ascending: false }).limit(1000)), []);
  // only the latest revision of each quotation by default; «كل المراجعات» shows the superseded ones too
  const filters = useMemo(() => [
    ...["draft", "sent", "accepted", "rejected", "expired"].map((s) => ({ key: s, label: statusLabel(s, t), test: (q) => quoteState(q) === s })),
    { key: "revisions", label: t("كل المراجعات", "All revisions"), unscoped: true, test: () => true }], [t]);
  const f = useListFilter(list.data, filters, { scope: isLatestRevision });
  const br = useBranches();
  const fb = useBranchChips(f.rows);
  const manage = can("sales.manage");
  return (
    <>
      <PageHead title={t("عروض الأسعار", "Quotations")} sub={t("تُطبع على الورق الرسمي للشركة، والعرض المقبول يتحول إلى مشروع بجدول كمياته", "Printed on the company letterhead; an accepted quotation becomes a project with its BOQ")}>
        {can("sales.manage") && <button className="btn primary fab" onClick={() => go("/sales/quotations/new")}>{t("+ عرض سعر جديد", "+ New quotation")}</button>}
      </PageHead>
      <Panel pad={false}>
        <Table rows={fb.rows} loading={list.loading} toolbar={chipBars(f.bar, fb.bar)} onRow={(q) => go(`/sales/quotations/${q.id}`)} columns={[
          { key: "number", label: t("الرقم", "No."), caption: true, render: (q) => <span className="mono">{q.number}{q.revision ? `/R${q.revision}` : ""}</span> },
          { key: "party", label: t("العميل", "Customer"), primary: true, render: party },
          { key: "title", label: t("الموضوع", "Subject"), secondary: true, mobile: (q) => q.title },
          { key: "issue_date", label: t("التاريخ", "Date"), type: "date" },
          { key: "valid_until", label: t("صالح حتى", "Valid until"), type: "date" },
          ...branchColumn(br, t),
          { key: "total", label: t("الإجمالي شامل الضريبة", "Total incl. VAT"), mobileLabel: t("الإجمالي", "Total"), type: "money" },
          { key: "status", label: t("الحالة", "Status"), badge: true, render: (q) => <StatusBadge status={quoteState(q)} /> },
        ]} empty={fb.empty(f.empty({ title: t("لا توجد عروض أسعار بعد", "No quotations yet"),
            hint: t("يُطبع العرض على الورق الرسمي، والعرض المقبول يتحول إلى مشروع بجدول كمياته.", "Quotations print on the letterhead; an accepted one becomes a project with its BOQ."),
            action: manage && { label: t("أنشئ أول عرض سعر", "Create the first quotation"), onClick: () => go("/sales/quotations/new") } }))} />
      </Panel>
    </>
  );
}

export function QuotationEditor({ params }) {
  const { t, can, notify } = useApp();
  const isNew = params.id === "new";
  const [act, busy] = useAction();
  const v = useIssues();
  const [form, setForm] = useState(null);
  const [rejecting, setRejecting] = useState(null);
  const docRef = useRef(null);
  const br = useBranches();
  const lk = useData(async () => ({ customers: await L.customers() }), []);
  const d = useData(async () => {
    if (isNew) return null;
    const q = await run(supabase.from("quotations").select("*, customers(*), projects(code, name_ar)").eq("id", params.id).single());
    return { ...q, lines: await run(supabase.from("quotation_lines").select("*").eq("quotation_id", params.id).order("line_no")) };
  }, [params.id]);
  const q = d.data;
  const editable = can("sales.manage") && (isNew || q?.status === "draft");
  // the revision chain (oldest first) with every revision's lines, for the «المراجعات» panel
  const hist = useData(async () => {
    if (isNew || !q || (!q.root_id && q.status !== "superseded")) return null;
    const list = await rpc("quotation_history", { p_id: q.id });
    const lines = await run(supabase.from("quotation_lines").select("*").in("quotation_id", list.map((x) => x.id)).order("line_no"));
    return { list, lines };
  }, [q?.id, q?.status, q?.updated_at]);

  useEffect(() => {
    if (form && (isNew || form.id === q?.id)) return;     // (another revision opened from the panel → its own form)
    if (isNew) setForm({ customer_id: null, prospect: false, title: "", issue_date: today(), valid_until: addDays(today(), 30), terms: "", notes: "", lines: [blank()],
                         branch_id: defaultBranchFor({ branches: br.list, userBranchId: br.myBranchId }) });
    else if (q && q.id === params.id) setForm({ ...q, prospect: !q.customer_id, lines: q.lines.length ? q.lines : [blank()] });
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [q, isNew]);
  // printed under the branch being edited (or saved), with the company as fallback
  const docBranch = form?.branch_id || q?.branch_id || null;
  const letterhead = useLetterhead(docBranch);
  const docOrg = useDocumentOrg(docBranch);
  const docLang = useDocLang(editable ? form?.doc_language : q?.doc_language);
  useDirtyGuard(editable ? form : null, q);
  if (isNew && !can("sales.manage")) return <NoPermission back="/sales/quotations" />;
  if (!form || (!isNew && (!q || form.id !== q.id)) || !lk.data) return <Loading />;

  const lines = form.lines;
  const sub = lines.reduce((n, l) => n + lineNet(l), 0), vat = lines.reduce((n, l) => n + lineVat(l), 0);
  const setLine = (k, patch) => setForm({ ...form, lines: lines.map((l, j) => (j === k ? { ...l, ...patch } : l)) });
  const used = lines.filter((l) => String(l.description || "").trim() || Number(l.unit_price));

  function problems() {
    const out = [];
    if (!String(form.title || "").trim()) out.push({ key: "title", msg: t("اكتب موضوع العرض (مثال: توريد وتركيب…)", "Enter the subject of the quotation") });
    if (form.prospect ? !String(form.prospect_name || "").trim() : !form.customer_id) out.push({ key: "party", msg: form.prospect ? t("اكتب اسم الجهة الموجّه لها العرض", "Enter the prospect's name") : t("اختر العميل، أو اختر «جهة غير مسجلة»", "Choose the customer, or “Not in the customers list”") });
    if (form.valid_until < form.issue_date) out.push({ key: "valid_until", msg: t("تاريخ الصلاحية قبل تاريخ العرض", "Valid-until is before the quotation date") });
    used.forEach((l, k) => {
      if (!String(l.description || "").trim()) out.push({ key: `line${k}`, msg: t(`البند ${k + 1}: اكتب الوصف`, `Line ${k + 1}: enter a description`) });
      if (!(Number(l.quantity) > 0)) out.push({ key: `line${k}`, msg: t(`البند ${k + 1}: الكمية أكبر من صفر`, `Line ${k + 1}: quantity must be above zero`) });
      if (Number(l.unit_price) < 0) out.push({ key: `line${k}`, msg: t(`البند ${k + 1}: السعر لا يكون سالباً`, `Line ${k + 1}: price cannot be negative`) });
    });
    if (!used.length) out.push(t("أضف بنداً واحداً على الأقل (وصف + كمية + سعر)", "Add at least one line"));
    return out;
  }
  async function save() {
    return rpc("save_quotation", { p: {
      id: isNew ? null : q.id, customer_id: form.prospect ? null : form.customer_id,
      prospect_name: form.prospect_name, prospect_vat: form.prospect_vat, prospect_phone: form.prospect_phone, prospect_email: form.prospect_email,
      title: form.title, issue_date: form.issue_date, valid_until: form.valid_until, terms: form.terms, notes: form.notes, branch_id: form.branch_id || null,
      doc_language: form.doc_language || null,
      lines: used.map((l) => ({ item_no: l.item_no, description: l.description, unit: l.unit, quantity: Number(l.quantity), unit_price: Number(l.unit_price || 0), vat_rate: Number(l.vat_rate ?? 15) })),
    } });
  }
  const reopen = (id) => { setForm(null); if (isNew) go(`/sales/quotations/${id}`); else d.reload(); };
  // the saved quotation's number, for the confirmation toast
  const numberOf = async (id) => (await run(supabase.from("quotations").select("number").eq("id", id).single()))?.number || "";
  async function onSave() {
    if (!v.check(problems())) return;
    const r = await act(async () => { const id = await save(); return { id, number: await numberOf(id).catch(() => "") }; },
      (x) => t(`تم حفظ المسودة ${x.number}\nتجدها في قائمة عروض الأسعار.`, `Draft ${x.number} saved`));
    if (r?.id) reopen(r.id);
  }
  async function onSend() {
    if (!v.check(problems())) return;
    if (!await confirmDialog(t("تعليم العرض كمُرسَل للعميل؟\nلا يُرسل النظام بريداً للعميل — يغيّر الحالة فقط. نزّل ملف PDF وأرسله بنفسك.\nبعدها لا يُعدّل، وأي تغيير يكون بإصدار مراجعة جديدة.",
                                "Mark the quotation as sent to the customer?\nNo e-mail is sent — this only changes the status. Download the PDF and send it yourself.\nFurther changes need a new revision."))) return;
    const id = await act(async () => { const id = await save(); await rpc("set_quotation_status", { p_id: id, p_status: "sent" }); return id; },
      t("العرض مُرسل\nنزّل ملف PDF وأرسله للعميل، ثم سجّل قبوله أو رفضه هنا.", "Quotation sent"));
    if (id) reopen(id);
  }
  async function setStatus(status, reason) {
    const ok = await act(async () => { await rpc("set_quotation_status", { p_id: q.id, p_status: status, p_reason: reason || null }); return true; },
      { draft: t("رجع العرض مسودة — عدّله ثم أرسله كمراجعة جديدة", "Back to draft — edit and send the new revision"),
        accepted: t("تم تسجيل قبول العرض\nالخطوة التالية: «تحويل إلى مشروع».", "Quotation accepted"), rejected: t("تم تسجيل رفض العرض", "Quotation rejected") }[status]);
    if (ok) { setRejecting(null); reopen(q.id); }
  }
  async function onRevise() {
    if (!await confirmDialog(t(`إصدار مراجعة جديدة من العرض ${q.number}؟\nتُنسخ البنود والشروط في مسودة برقم المراجعة التالية، ويصبح هذا العرض «مستبدَلاً» للاطلاع فقط.`,
                               `Issue a new revision of ${q.number}? Lines and terms are copied into a draft with the next revision number; this one becomes superseded (read-only).`))) return;
    const id = await act(() => rpc("revise_quotation", { p_id: q.id }), t("صدرت المراجعة كمسودة — عدّلها ثم علّمها كمُرسَلة للعميل", "Revision created as a draft — edit it, then mark it as sent"));
    if (id) { setForm(null); go(`/sales/quotations/${id}`); }
  }
  async function onLang(x) {
    if (editable) { setForm({ ...form, doc_language: x }); return; }
    if (await act(async () => { await rpc("set_document_language", { p_doc: "quotation", p_id: q.id, p_lang: x }); return true; })) d.reload();
  }
  async function onReject(e) {
    e.preventDefault();
    if (!v.check([!String(rejecting.reason || "").trim() && { key: "reason", msg: t("اكتب سبب الرفض", "Enter the reason") }])) return;
    await setStatus("rejected", rejecting.reason);
  }
  async function onProject() {
    if (!await confirmDialog(t(`إنشاء مشروع «${q.title}» من هذا العرض؟\nقيمة العقد ${money(sub)} قبل الضريبة، وبنود العرض تصير جدول الكميات${q.customer_id ? "" : "، ويُضاف العميل لقائمة العملاء"}.`, "Create a project from this quotation?"))) return;
    const id = await act(() => rpc("quotation_to_project", { p_id: q.id }), t("تم إنشاء المشروع\nراجع بياناته (نسبة المحتجزات والدفعة المقدمة) ثم ابدأ المستخلصات.", "Project created"));
    if (id) go(`/projects/${id}`);
  }
  async function onDelete() {
    if (!await confirmDialog(t("حذف المسودة نهائياً؟", "Delete this draft?"))) return;
    if (await act(async () => { await run(supabase.from("quotations").delete().eq("id", q.id)); return true; }, t("تم الحذف", "Deleted"))) go("/sales/quotations");
  }
  async function onPdf() {
    await act(async () => {
      const { nodeToPdf, downloadBlob } = await import("../lib/pdf.js");
      downloadBlob(await nodeToPdf(docRef.current), `${q?.number || "quotation"}${q?.revision ? `-R${q.revision}` : ""}.pdf`);
      return true;
    });
  }

  const state = q ? quoteState(q) : "draft";
  const latest = hist.data?.list?.[hist.data.list.length - 1];
  const revisable = !isNew && can("sales.manage") && ["sent", "rejected"].includes(q.status);
  const docData = { ...(q || {}), ...form, number: q?.number, revision: q?.revision || 0, customers: form.prospect ? null : lk.data.customers.find((c) => c.id === form.customer_id),
                    lines: used, subtotal: sub, vat_amount: vat, total: sub + vat };
  return (
    <>
      <PageHead title={isNew ? t("عرض سعر جديد", "New quotation") : `${t("عرض سعر", "Quotation")} ${q.number}${q.revision ? ` / R${q.revision}` : ""}`}
        record={isNew ? t("جديد", "New") : `${q.number}${q.revision ? `/R${q.revision}` : ""}`}
                sub={!isNew && <span className="row"><StatusBadge status={state} />{q.projects && <a href={`#/projects/${q.project_id}`}>{t("المشروع:", "Project:")} {q.projects.name_ar}</a>}</span>}>
        <button className="btn" onClick={() => goBack("/sales/quotations")}>{t("رجوع", "Back")}</button>
        {editable && !isNew && <button className="btn danger" onClick={onDelete} disabled={busy}>{t("حذف", "Delete")}</button>}
        {editable && <SaveContext branchId={form?.branch_id} />}
        {editable && <button className="btn" onClick={onSave} disabled={busy}>{t("حفظ كمسودة", "Save draft")}</button>}
        {editable && <button className="btn primary" onClick={onSend} disabled={busy}
          title={t("لا يُرسل بريداً — يغيّر الحالة فقط", "Sends no e-mail — changes the status only")}>{t("تعليم كمُرسَل للعميل", "Mark as sent to customer")}</button>}
        {revisable && <button className="btn" onClick={onRevise} disabled={busy}>{t("إصدار مراجعة", "Issue revision")}</button>}
        {!isNew && can("sales.manage") && q.status === "sent" && <>
          <button className="btn danger" onClick={() => { v.clear(); setRejecting({}); }} disabled={busy}>{t("رفض", "Rejected")}</button>
          <button className="btn primary" onClick={() => setStatus("accepted")} disabled={busy}>{t("قبول", "Accepted")}</button></>}
        {!isNew && q.status === "accepted" && !q.project_id && can("projects.manage") && <button className="btn primary" onClick={onProject} disabled={busy}>{t("تحويل إلى مشروع", "Create project")}</button>}
        {!isNew && <button className="btn" onClick={onPdf} disabled={busy}>⬇ PDF</button>}
      </PageHead>
      {!rejecting && <Issues issues={v.issues} />}
      {q?.status === "rejected" && <div className="alert bad">{t("سبب الرفض:", "Reason:")} {q.reject_reason}</div>}
      {state === "expired" && <div className="alert">{t("انتهت صلاحية العرض — أصدر مراجعة جديدة (بتاريخ وصلاحية جديدين) إذا ما زال العميل مهتماً.", "This quotation has expired — issue a new revision with new dates if the customer is still interested.")}</div>}
      {q?.status === "superseded" && <div className="alert">{t("هذا العرض مستبدَل بمراجعة أحدث — للاطلاع فقط.", "This quotation was superseded by a newer revision — read-only.")}
        {latest && latest.id !== q.id && <> <a href={`#/sales/quotations/${latest.id}`}>{t("فتح آخر مراجعة", "Open the latest revision")} {latest.number}</a></>}</div>}
      {editable && <>
        <Panel>
          <div className="form">
            <Field label={t("الموجّه إليه", "To")} required invalid={v.has("party")}>
              <Select value={form.prospect ? "__p" : form.customer_id} onChange={(x) => setForm({ ...form, prospect: x === "__p", customer_id: x === "__p" ? null : x })}
                      options={[{ id: "__p", label: t("— جهة غير مسجلة في العملاء —", "— Not in the customers list —") }, ...lk.data.customers]} /></Field>
            {form.prospect && <>
              <Field label={t("اسم الجهة", "Name")} required invalid={v.has("party")}><input value={form.prospect_name || ""} onChange={(e) => setForm({ ...form, prospect_name: e.target.value })} /></Field>
              <Field label={t("الرقم الضريبي", "VAT no.")}><input dir="ltr" value={form.prospect_vat || ""} onChange={(e) => setForm({ ...form, prospect_vat: e.target.value })} /></Field>
              <Field label={t("الجوال", "Phone")}><input dir="ltr" value={form.prospect_phone || ""} onChange={(e) => setForm({ ...form, prospect_phone: e.target.value })} /></Field>
              <Field label={t("البريد", "E-mail")}><input dir="ltr" value={form.prospect_email || ""} onChange={(e) => setForm({ ...form, prospect_email: e.target.value })} /></Field>
            </>}
            <Field label={t("الموضوع", "Subject")} required wide invalid={v.has("title")}><input value={form.title || ""} placeholder={t("مثال: توريد وتركيب أنظمة التكييف — مبنى الإدارة", "e.g. Supply & installation of HVAC")} onChange={(e) => setForm({ ...form, title: e.target.value })} /></Field>
            <Field label={t("تاريخ العرض", "Date")}><input type="date" value={form.issue_date} onChange={(e) => e.target.value && setForm({ ...form, issue_date: e.target.value })} /></Field>
            <Field label={t("صالح حتى", "Valid until")} invalid={v.has("valid_until")}><input type="date" value={form.valid_until} onChange={(e) => e.target.value && setForm({ ...form, valid_until: e.target.value })} /></Field>
            {/* a revision keeps the branch (and number series) of the original */}
            {!(q?.revision_no > 0) && <BranchField value={form.branch_id} onChange={(x) => setForm({ ...form, branch_id: x })} />}
          </div>
        </Panel>
        <Panel pad={false} title={t("البنود", "Lines")}>
          <div className="tbl-wrap"><table className="tbl edit">
            <thead><tr><th style={{ width: 70 }}>{t("رقم البند", "Item")}</th><th>{t("الوصف", "Description")}</th><th style={{ width: 80 }}>{t("الوحدة", "Unit")}</th>
              <th className="n" style={{ width: 100 }}>{t("الكمية", "Qty")}</th><th className="n" style={{ width: 120 }}>{t("سعر الوحدة", "Unit price")}</th>
              <th className="n" style={{ width: 80 }}>{t("الضريبة %", "VAT %")}</th><th className="n">{t("المبلغ", "Amount")}</th><th /></tr></thead>
            <tbody>{lines.map((l, k) => (
              <tr key={k} className={v.has(`line${used.indexOf(l)}`) ? "invalid" : ""}>
                <td><input value={l.item_no || ""} onChange={(e) => setLine(k, { item_no: e.target.value })} /></td>
                <td><input value={l.description || ""} onChange={(e) => setLine(k, { description: e.target.value })} /></td>
                <td><input value={l.unit || ""} onChange={(e) => setLine(k, { unit: e.target.value })} /></td>
                <td><input className="num" type="number" step="any" value={l.quantity} onChange={(e) => setLine(k, { quantity: e.target.value })} /></td>
                <td><input className="num" type="number" step="0.01" value={l.unit_price} onChange={(e) => setLine(k, { unit_price: e.target.value })} /></td>
                <td><select value={Number(l.vat_rate ?? 15)} onChange={(e) => setLine(k, { vat_rate: Number(e.target.value) })}><option value={15}>15%</option><option value={0}>0%</option></select></td>
                <td className="n"><Money v={lineNet(l)} currency={null} /></td>
                <td><button className="btn ghost sm" title={t("حذف البند", "Remove line")} onClick={() => setForm({ ...form, lines: lines.length > 1 ? lines.filter((_, j) => j !== k) : [blank()] })}>✕</button></td>
              </tr>))}</tbody>
            <tfoot>
              <tr><td colSpan={6}>{t("الإجمالي قبل الضريبة", "Subtotal")}</td><td className="n"><Money v={sub} currency={null} /></td><td /></tr>
              <tr><td colSpan={6}>{t("ضريبة القيمة المضافة", "VAT")}</td><td className="n"><Money v={vat} currency={null} /></td><td /></tr>
              <tr><td colSpan={6}><b>{t("الإجمالي شامل الضريبة", "Total incl. VAT")}</b></td><td className="n"><b><Money v={sub + vat} currency={null} /></b></td><td /></tr>
            </tfoot>
          </table></div>
          <div style={{ padding: 10 }}><button className="btn sm" onClick={() => setForm({ ...form, lines: [...lines, blank()] })}>{t("+ بند", "+ Line")}</button></div>
        </Panel>
        <Panel>
          <div className="form">
            <Field label={t("الشروط (الدفع، مدة التنفيذ، الاستثناءات)", "Terms (payment, duration, exclusions)")} wide>
              <textarea rows={4} value={form.terms || ""} onChange={(e) => setForm({ ...form, terms: e.target.value })} placeholder={t("مثال: 30% دفعة مقدمة، والباقي حسب المستخلصات. مدة التنفيذ 90 يوماً. الأسعار لا تشمل الأعمال الكهربائية.", "e.g. 30% advance, balance against progress billings…")} /></Field>
            <Field label={t("ملاحظات", "Notes")} wide><textarea rows={2} value={form.notes || ""} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></Field>
          </div>
        </Panel>
      </>}
      {hist.data?.list?.length > 1 && <RevisionsPanel list={hist.data.list} lines={hist.data.lines} current={q} />}
      <div className="section-title row" style={{ justifyContent: "space-between", flexWrap: "wrap", gap: 8 }}>
        <span>{t("معاينة العرض كما يُطبع", "Preview as printed")}</span>
        <DocLangPicker value={editable ? form.doc_language : q?.doc_language} disabled={busy}
          onChange={can("sales.manage") && q?.status !== "superseded" ? onLang : null} />
      </div>
      <A4Viewer><QuotationDocument ref={docRef} q={docData} org={docOrg} letterhead={letterhead} lang={docLang} /></A4Viewer>
      {rejecting && <Modal title={t("رفض عرض السعر", "Quotation rejected")} onClose={() => { setRejecting(null); v.clear(); }}
        footer={<><button className="btn" onClick={() => setRejecting(null)}>{t("إلغاء", "Cancel")}</button><button className="btn danger" form="rej" disabled={busy}>{t("تسجيل الرفض", "Record rejection")}</button></>}>
        <form id="rej" onSubmit={onReject} noValidate>
          <Issues issues={v.issues} />
          <Field label={t("سبب الرفض", "Reason")} required invalid={v.has("reason")} wide>
            <textarea rows={3} value={rejecting.reason || ""} placeholder={t("مثال: السعر أعلى من الميزانية، تمت الترسية على منافس…", "e.g. Over budget, awarded to a competitor…")}
                      onChange={(e) => setRejecting({ reason: e.target.value })} /></Field>
        </form>
      </Modal>}
    </>
  );
}

/* ── «المراجعات»: the chain of revisions and what changed ─────────────── */
export function RevisionsPanel({ list, lines, current }) {
  const { t } = useApp();
  const at = list.findIndex((x) => x.id === current.id);
  // compare this revision with the one before it (the original with the next one)
  const [pair, setPair] = useState(() => (at > 0 ? [list[at - 1].id, current.id] : [current.id, list[Math.min(1, list.length - 1)].id]));
  const byId = Object.fromEntries(list.map((x) => [x.id, x]));
  const a = byId[pair[0]] || list[0], b = byId[pair[1]] || list[list.length - 1];
  const linesOf = (id) => lines.filter((l) => l.quotation_id === id);
  const diff = diffLines(linesOf(a.id), linesOf(b.id));
  const tot = diffTotals(a, b);
  const prev = (x) => list[list.findIndex((y) => y.id === x.id) - 1];
  const fieldName = { description: t("الوصف", "Description"), unit: t("الوحدة", "Unit"), quantity: t("الكمية", "Qty"), unit_price: t("السعر", "Price"), vat_rate: t("الضريبة %", "VAT %") };
  const show = (k, v) => (k === "quantity" || k === "vat_rate" ? Number(v ?? 0) : k === "unit_price" ? money(v) : v || "—");
  const Delta = ({ v }) => (v ? <span className={v > 0 ? "pos" : "neg"} dir="ltr">{v > 0 ? "+" : ""}{money(v)}</span> : <span className="muted">—</span>);
  const pick = (k) => (e) => setPair(k ? [pair[0], e.target.value] : [e.target.value, pair[1]]);
  return (
    <Panel pad={false} title={t(`المراجعات (${list.length})`, `Revisions (${list.length})`)}>
      <div className="tbl-wrap"><table className="tbl">
        <thead><tr><th>{t("الرقم", "No.")}</th><th>{t("التاريخ", "Date")}</th><th>{t("الحالة", "Status")}</th>
          <th className="n">{t("الإجمالي شامل الضريبة", "Total incl. VAT")}</th><th className="n">{t("التغير عن السابقة", "Change vs previous")}</th></tr></thead>
        <tbody>{list.map((x) => (
          <tr key={x.id} style={x.id === current.id ? { fontWeight: 700 } : undefined}>
            <td className="mono">{x.id === current.id ? x.number : <a href={`#/sales/quotations/${x.id}`}>{x.number}</a>}</td>
            <td>{fmtDate(x.issue_date)}</td><td><StatusBadge status={quoteState(x)} /></td>
            <td className="n"><Money v={x.total} currency={null} /></td>
            <td className="n">{prev(x) ? <Delta v={Math.round((Number(x.total) - Number(prev(x).total)) * 100) / 100} /> : <span className="muted">—</span>}</td>
          </tr>))}</tbody>
      </table></div>
      <div className="panel-body">
        <div className="row" style={{ gap: 8, flexWrap: "wrap", marginBottom: 10 }}>
          <b>{t("مقارنة", "Compare")}</b>
          <select value={a.id} onChange={pick(0)} style={{ width: "auto" }} aria-label={t("المراجعة الأقدم", "Earlier revision")}>{list.map((x) => <option key={x.id} value={x.id}>{x.number}</option>)}</select>
          <span>{t("←", "→")}</span>
          <select value={b.id} onChange={pick(1)} style={{ width: "auto" }} aria-label={t("المراجعة الأحدث", "Later revision")}>{list.map((x) => <option key={x.id} value={x.id}>{x.number}</option>)}</select>
        </div>
        <div className="tbl-wrap"><table className="tbl">
          <thead><tr><th /><th className="n mono">{a.number}</th><th className="n mono">{b.number}</th><th className="n">{t("الفرق", "Difference")}</th></tr></thead>
          <tbody>{[["subtotal", t("الإجمالي قبل الضريبة", "Subtotal")], ["vat_amount", t("ضريبة القيمة المضافة", "VAT")], ["total", t("الإجمالي شامل الضريبة", "Total incl. VAT")]].map(([k, label]) => (
            <tr key={k}><td>{label}</td><td className="n"><Money v={tot[k].before} currency={null} /></td><td className="n"><Money v={tot[k].after} currency={null} /></td><td className="n"><Delta v={tot[k].delta} /></td></tr>))}</tbody>
        </table></div>
        {!diff.added.length && !diff.removed.length && !diff.changed.length
          ? <p className="muted">{t("لا فرق في البنود بين المراجعتين.", "No line changes between the two revisions.")}</p>
          : <div className="tbl-wrap" style={{ marginTop: 10 }}><table className="tbl">
              <thead><tr><th>{t("التغيير", "Change")}</th><th>{t("البند", "Line")}</th><th>{t("التفاصيل", "Details")}</th><th className="n">{t("أثره على المبلغ", "Amount effect")}</th></tr></thead>
              <tbody>
                {diff.added.map((l, k) => <tr key={`a${k}`}><td><span className="badge ok">{t("مضاف", "Added")}</span></td><td>{l.item_no ? `${l.item_no} — ` : ""}{l.description}</td>
                  <td className="muted">{Number(l.quantity)} {l.unit || ""} × {money(l.unit_price)}</td><td className="n"><Delta v={Math.round(Number(l.quantity) * Number(l.unit_price) * 100) / 100} /></td></tr>)}
                {diff.removed.map((l, k) => <tr key={`r${k}`}><td><span className="badge bad">{t("محذوف", "Removed")}</span></td><td><s>{l.item_no ? `${l.item_no} — ` : ""}{l.description}</s></td>
                  <td className="muted">{Number(l.quantity)} {l.unit || ""} × {money(l.unit_price)}</td><td className="n"><Delta v={-Math.round(Number(l.quantity) * Number(l.unit_price) * 100) / 100} /></td></tr>)}
                {diff.changed.map((c, k) => <tr key={`c${k}`}><td><span className="badge warn">{t("معدّل", "Changed")}</span></td><td>{c.after.item_no ? `${c.after.item_no} — ` : ""}{c.after.description}</td>
                  <td>{c.fields.map((f) => <div key={f}>{fieldName[f]}: <s className="muted">{show(f, c.before[f])}</s> {t("←", "→")} <b>{show(f, c.after[f])}</b></div>)}</td>
                  <td className="n"><Delta v={c.delta} /></td></tr>)}
              </tbody>
            </table></div>}
      </div>
    </Panel>
  );
}

/* ── the printed quotation (A4, on the company letterhead when there is one) ──
   lang: 'ar' | 'en' (LTR, English labels, English names when the records have them) | 'bi' */
const num = (v) => Number(v || 0).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });

export const QuotationDocument = forwardRef(function QuotationDocument({ q, org, letterhead, lang = "bi" }, ref) {
  const c = q.customers;
  const L = labelFor(lang), tx = inlineFor(lang), en = lang === "en";
  const cur = currencyLabel(lang);
  const to = c ? { name: localName(c, lang), alt: lang === "bi" && c.name_en ? c.name_en : null, vat: c.vat_number, phone: c.phone, email: c.email }
               : { name: q.prospect_name, vat: q.prospect_vat, phone: q.prospect_phone, email: q.prospect_email };
  const orgName = en ? org.name_en || org.legal_name || org.name_ar : org.legal_name || org.name_ar;
  return (
    <div className={`a4 ${letterhead ? "lh" : ""}`} ref={ref} dir={docDir(lang)} lang={en ? "en" : "ar"} style={letterheadStyle(letterhead)}>
      {q.status === "superseded" && <div className="a4-stamp">{tx("مستبدَل", "Superseded")}</div>}
      <header className="a4-head">
        <div className="a4-org">
          {!letterhead && org.logo_data && <img className="a4-logo" src={org.logo_data} alt="" />}
          <div>
            <div className="a4-org-name">{orgName}</div>
            {lang === "bi" && org.name_en && <div className="a4-org-en">{org.name_en}</div>}
            <div className="a4-meta">
              {org.vat_number && <span>{tx("الرقم الضريبي", "VAT No.", ":")} <b className="ltr">{org.vat_number}</b></span>}
              {org.cr_number && <span>{tx("س.ت", "CR", ":")} <b className="ltr">{org.cr_number}</b></span>}
            </div>
            {org.branch_name && <div className="a4-meta"><span>{tx("الفرع", "Branch", ":")} <b>{en ? org.branch_name_en || org.branch_name : org.branch_name}</b></span></div>}
            {formatAddress(org) && <div className="a4-meta">{formatAddress(org)}</div>}
          </div>
        </div>
        <div className="a4-title-box">
          <div className="a4-title">{en ? "Quotation" : "عرض سعر"}</div>
          {lang === "bi" && <div className="a4-title-en">Quotation</div>}
        </div>
      </header>
      <section className="a4-grid">
        <div className="a4-box">
          <div className="a4-box-h">{L("بيانات العرض", "Quotation details")}</div>
          <table className="a4-kv"><tbody>
            <tr><th>{L("رقم العرض", "No.")}</th><td className="ltr"><b>{q.number || "—"}{q.revision ? ` / R${q.revision}` : ""}</b></td></tr>
            {q.revision_no > 0 && <tr><th>{L("المراجعة", "Revision")}</th><td className="ltr">{q.revision_no}</td></tr>}
            <tr><th>{L("التاريخ", "Date")}</th><td className="ltr">{fmtDate(q.issue_date)}</td></tr>
            <tr><th>{L("صالح حتى", "Valid until")}</th><td className="ltr">{fmtDate(q.valid_until)}</td></tr>
          </tbody></table>
        </div>
        <div className="a4-box">
          <div className="a4-box-h">{L("السادة", "To")}</div>
          <table className="a4-kv"><tbody>
            <tr><th>{L("الاسم", "Name")}</th><td><b>{to.name || "—"}</b>{to.alt && <div className="ltr muted">{to.alt}</div>}</td></tr>
            {to.vat && <tr><th>{L("الرقم الضريبي", "VAT no.")}</th><td className="ltr">{to.vat}</td></tr>}
            {(to.phone || to.email) && <tr><th>{L("التواصل", "Contact")}</th><td className="ltr">{[to.phone, to.email].filter(Boolean).join(" · ")}</td></tr>}
          </tbody></table>
        </div>
      </section>
      <p style={{ margin: "0 0 10px" }}><b>{tx("الموضوع", "Subject", ":")}</b> <span dir="auto">{q.title || "—"}</span></p>
      <table className="a4-lines">
        <thead><tr>
          <th style={{ width: 40 }}>#</th><th className="desc">{L("الوصف", "Description")}</th><th>{L("الوحدة", "Unit")}</th>
          <th>{L("الكمية", "Qty")}</th><th>{L("سعر الوحدة", "Unit price")}</th><th>{L("المبلغ", "Amount")}</th>
        </tr></thead>
        <tbody>{(q.lines || []).map((l, k) => (
          <tr key={k}><td>{l.item_no || k + 1}</td><td className="desc" dir="auto">{l.description}</td><td>{l.unit || ""}</td>
            <td className="n">{Number(l.quantity)}</td><td className="n">{num(l.unit_price)}</td><td className="n"><b>{num(lineNet(l))}</b></td></tr>))}
        </tbody>
      </table>
      <section className="a4-bottom">
        <div className="a4-words">
          <div className="a4-box-h">{L("المبلغ كتابةً", "Amount in words")}</div>
          <p>{amountInWords(q.total, lang)}</p>
          {q.terms && <><div className="a4-box-h">{L("الشروط", "Terms")}</div><p dir="auto" style={{ whiteSpace: "pre-line" }}>{q.terms}</p></>}
          {q.notes && <><div className="a4-box-h">{L("ملاحظات", "Notes")}</div><p dir="auto" style={{ whiteSpace: "pre-line" }}>{q.notes}</p></>}
        </div>
        <table className="a4-totals"><tbody>
          <tr><th>{L("الإجمالي قبل الضريبة", "Subtotal")}</th><td>{num(q.subtotal)} {cur}</td></tr>
          <tr><th>{L("ضريبة القيمة المضافة", "VAT")}</th><td>{num(q.vat_amount)} {cur}</td></tr>
          <tr className="grand"><th>{L("الإجمالي شامل الضريبة", "Total incl. VAT")}</th><td>{num(q.total)} {cur}</td></tr>
        </tbody></table>
      </section>
      <div className="qd-sign" style={{ marginTop: 24 }}><div>{tx("الاعتماد", "Approved by", ":")} ............................</div><div>{tx("التوقيع والختم", "Signature & stamp", ":")} ............................</div></div>
      {!letterhead && <footer className="a4-foot">
        <div className="a4-contact">{[org.phone, org.email, org.website].filter(Boolean).map((x) => <span key={x} className="ltr">{x}</span>)}</div>
        <div className="a4-gen">GDXora · Global Drive IT Solutions</div>
      </footer>}
    </div>
  );
});
