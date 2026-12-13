// Printable A4 tax invoice (Arabic-first, bilingual labels as is customary in
// Saudi Arabia). Rendered at a fixed A4 width so screen, print and PDF match;
// scaled down on narrow screens.
//
// Language (lang: 'ar' | 'en' | 'bi', see src/lib/docLang.js): Arabic only, bilingual (default), or
// English. A tax invoice must be issued in Arabic (VAT Implementing Regulations art. 53 — another
// language may be added alongside), so «English» here means English FIRST, never English only:
// LTR layout with English labels and every label keeping its Arabic underneath, the Arabic title,
// the seller's Arabic legal name and the buyer's Arabic name (English names added when the records
// have them), the addresses as registered, and the amount in words in English AND Arabic.
// The ZATCA XML / QR are unaffected by the print language.
import { forwardRef, useEffect, useRef, useState } from "react";
import { amountInArabicWords } from "../lib/tafqeet.js";
import { amountInEnglishWords } from "../lib/tafqeetEn.js";
import { letterheadStyle } from "../lib/letterhead.js";
import { fmtDate } from "../lib/format.js";
import { docDir, localName } from "../lib/docLang.js";
import { labelFor } from "../docLang.jsx";

// document amounts: always Latin digits with thousands separators
const num = (v) => Number(v || 0).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const addr = (p) => [p?.building_no, p?.street, p?.district, p?.city, p?.postal_code].filter(Boolean).join("، ");
const d = (v) => fmtDate(v);   // DD-MM-YYYY, as everywhere in the app

export const TITLES = {
  standard: { ar: "فاتورة ضريبية", en: "Tax Invoice" },
  simplified: { ar: "فاتورة ضريبية مبسطة", en: "Simplified Tax Invoice" },
  credit_note: { ar: "إشعار دائن", en: "Credit Note" },
  debit_note: { ar: "إشعار مدين", en: "Debit Note" },
};
export const docTitle = (inv) => (inv.doc_type === "invoice" ? TITLES[inv.invoice_kind] : TITLES[inv.doc_type]);

/** inline text of a label mode (tail, e.g. «:», follows the second language): 'bi' → «عربي English», 'bi-en' → «English عربي» (the second language isolated,
 *  so its punctuation stays with it) */
export const inlineFor = (mode) => (ar, en, tail = "") => (mode === "ar" ? ar + tail : mode === "en" ? en + tail
  : mode === "bi-en" ? <>{en} <bdi dir="rtl">{ar}</bdi>{tail}</> : <>{ar} <bdi dir="ltr">{en}{tail}</bdi></>);

// letterhead: the company's (or the branch's) blank A4 — drawn behind the page, replacing the logo and contact footer;
// the seller's name, VAT number and address stay on the invoice as ZATCA requires.
// `org` is the document identity (src/lib/branches.js documentOrg): the branch's logo, bank and footer
// when it has them, and the branch named on its own line.
export const InvoiceDocument = forwardRef(function InvoiceDocument({ inv, org, qrImg, letterhead, lang = "bi" }, ref) {
  const c = inv.customers;
  const title = docTitle(inv);
  const en = lang === "en";
  const mode = en ? "bi-en" : lang;            // an English tax invoice keeps its Arabic (see above)
  const L = labelFor(mode), tx = inlineFor(mode);
  const cur = inv.currency === "SAR" || !inv.currency ? (en ? "SAR" : "ر.س") : inv.currency;
  const due = Number(inv.retention_amount) > 0 ? inv.net_payable : inv.total;
  return (
    <div className={`a4 ${letterhead ? "lh" : ""}`} ref={ref} dir={docDir(lang)} lang={en ? "en" : "ar"} style={letterheadStyle(letterhead)}>
      <header className="a4-head">
        <div className="a4-org">
          {org.logo_data && !letterhead && <img className="a4-logo" src={org.logo_data} alt="" />}
          <div>
            <div className="a4-org-name">{org.legal_name || org.name_ar}</div>
            {org.name_en && lang !== "ar" && <div className="a4-org-en">{org.name_en}</div>}
            <div className="a4-meta">
              {org.vat_number && <span>{tx("الرقم الضريبي", "VAT No.", ":")} <b className="ltr">{org.vat_number}</b></span>}
              {org.cr_number && <span>{tx("س.ت", "CR", ":")} <b className="ltr">{org.cr_number}</b></span>}
            </div>
            {addr(org) && <div className="a4-meta">{addr(org)}</div>}
            {org.branch_name && <div className="a4-meta"><span>{tx("الفرع", "Branch", ":")} <b>{en ? org.branch_name_en || org.branch_name : org.branch_name}</b>{org.branch_address ? ` — ${org.branch_address}` : ""}</span></div>}
          </div>
        </div>
        <div className="a4-title-box">
          <div className="a4-title">{en ? title.en : title.ar}</div>
          {lang !== "ar" && <div className={en ? "a4-title-en a4-title-ar" : "a4-title-en"}>{en ? title.ar : title.en}</div>}
          {qrImg && <img className="a4-qr" src={qrImg} alt="ZATCA QR" />}
        </div>
      </header>

      <section className="a4-grid">
        <div className="a4-box">
          <div className="a4-box-h">{L("بيانات الفاتورة", "Invoice details")}</div>
          <table className="a4-kv"><tbody>
            <tr><th>{L("رقم الفاتورة", "Invoice no.")}</th><td className="ltr"><b>{inv.number || "—"}</b></td></tr>
            <tr><th>{L("تاريخ الإصدار", "Issue date")}</th><td className="ltr">{d(inv.issue_date)} {String(inv.issue_time || "").slice(0, 5)}</td></tr>
            <tr><th>{L("تاريخ التوريد", "Supply date")}</th><td className="ltr">{d(inv.supply_date || inv.issue_date)}</td></tr>
            {inv.due_date && <tr><th>{L("تاريخ الاستحقاق", "Due date")}</th><td className="ltr">{d(inv.due_date)}</td></tr>}
            {inv.projects && <tr><th>{L("المشروع", "Project")}</th><td>{localName(inv.projects, lang)}</td></tr>}
            {inv.ref?.number && <tr><th>{L("الفاتورة الأصلية", "Original invoice")}</th><td><span className="ltr">{inv.ref.number}</span> — {inv.reason}</td></tr>}
          </tbody></table>
        </div>
        <div className="a4-box">
          <div className="a4-box-h">{L("العميل", "Bill to")}</div>
          {c ? (
            <table className="a4-kv"><tbody>
              <tr><th>{L("الاسم", "Name")}</th><td>
                {en && c.name_en ? <><b>{c.name_en}</b><div className="muted" dir="rtl">{c.name_ar}</div></>
                  : <><b>{c.name_ar}</b>{c.name_en && lang === "bi" && <div className="ltr muted">{c.name_en}</div>}</>}</td></tr>
              {c.vat_number && <tr><th>{L("الرقم الضريبي", "VAT no.")}</th><td className="ltr">{c.vat_number}</td></tr>}
              {c.cr_number && <tr><th>{L("السجل التجاري", "CR no.")}</th><td className="ltr">{c.cr_number}</td></tr>}
              {addr(c) && <tr><th>{L("العنوان", "Address")}</th><td>{addr(c)}</td></tr>}
            </tbody></table>
          ) : <div className="muted" style={{ padding: "6px 10px" }}>{tx("عميل نقدي", "Cash customer")}</div>}
        </div>
      </section>

      <table className="a4-lines">
        <thead><tr>
          <th style={{ width: 28 }}>#</th>
          <th className="desc">{L("الوصف", "Description")}</th>
          <th>{L("الكمية", "Qty")}</th>
          <th>{L("سعر الوحدة", "Unit price")}</th>
          <th>{L("الخصم", "Discount")}</th>
          <th>{L("المبلغ الخاضع", "Taxable")}</th>
          <th>{L("الضريبة", "VAT")}</th>
          <th>{L("الإجمالي", "Total")}</th>
        </tr></thead>
        <tbody>{inv.lines.map((l, k) => (
          <tr key={l.id || k}>
            <td>{k + 1}</td>
            <td className="desc">{en && l.items?.name_en ? <>{l.items.name_en}{l.items.name_en !== l.description && <div className="muted" dir="auto"><small>{l.description}</small></div>}</> : l.description}</td>
            <td className="n">{Number(l.quantity)}{l.unit ? <small> {l.unit}</small> : null}</td>
            <td className="n">{num(l.unit_price)}</td>
            <td className="n">{Number(l.discount) ? num(l.discount) : "—"}</td>
            <td className="n">{num(l.line_net)}</td>
            <td className="n">{num(l.line_vat)}<small> ({Number(l.tax_rate)}%)</small></td>
            <td className="n"><b>{num(l.line_total)}</b></td>
          </tr>))}
        </tbody>
      </table>

      <section className="a4-bottom">
        <div className="a4-words">
          <div className="a4-box-h">{L("المبلغ كتابةً", "Amount in words")}</div>
          {en && <p>{amountInEnglishWords(due)}</p>}
          <p dir="rtl" className={en ? "muted" : undefined}>{amountInArabicWords(due)}</p>
          {(org.bank_name || org.iban) && <>
            <div className="a4-box-h">{L("بيانات التحويل", "Bank details")}</div>
            <p>{org.bank_name}{org.bank_name && org.iban ? " · " : ""}<span className="ltr">{org.iban}</span></p>
          </>}
          {inv.notes && <><div className="a4-box-h">{L("ملاحظات", "Notes")}</div><p>{inv.notes}</p></>}
        </div>
        <table className="a4-totals"><tbody>
          <tr><th>{L("الإجمالي قبل الضريبة", "Subtotal")}</th><td>{num(inv.subtotal)} {cur}</td></tr>
          {Number(inv.advance_deduction) > 0 && <tr><th>{L("استرداد دفعة مقدمة", "Advance recovery")}</th><td>-{num(inv.advance_deduction)} {cur}</td></tr>}
          <tr><th>{L("المبلغ الخاضع للضريبة", "Taxable amount")}</th><td>{num(inv.taxable_amount)} {cur}</td></tr>
          <tr><th>{L("ضريبة القيمة المضافة", "VAT")}</th><td>{num(inv.vat_amount)} {cur}</td></tr>
          <tr className="grand"><th>{L("الإجمالي شامل الضريبة", "Total incl. VAT")}</th><td>{num(inv.total)} {cur}</td></tr>
          {Number(inv.retention_amount) > 0 && <>
            <tr><th>{L("محتجزات ضمان", "Retention")}</th><td>-{num(inv.retention_amount)} {cur}</td></tr>
            <tr className="grand"><th>{L("صافي المستحق", "Net payable")}</th><td>{num(inv.net_payable)} {cur}</td></tr>
          </>}
        </tbody></table>
      </section>

      <footer className="a4-foot">
        {org.invoice_footer && <div className="a4-foot-note">{org.invoice_footer}</div>}
        {!letterhead && <>
          <div className="a4-contact">
            {[org.phone, org.email, org.website].filter(Boolean).map((x) => <span key={x} className="ltr">{x}</span>)}
          </div>
          <div className="a4-gen">GDXora · Global Drive IT Solutions</div>
        </>}
      </footer>
    </div>
  );
});

/** Fits the fixed-width A4 page into its container (scales down on phones/tablets). */
export function A4Viewer({ children }) {
  const wrap = useRef(null);
  const [scale, setScale] = useState(1);
  const [h, setH] = useState(null);
  useEffect(() => {
    const el = wrap.current;
    if (!el) return undefined;
    const fit = () => {
      const page = el.firstElementChild;
      const s = Math.min(1, el.clientWidth / 794);
      setScale(s);
      if (page) setH(page.offsetHeight * s);
    };
    fit();
    const ro = new ResizeObserver(fit);
    ro.observe(el);
    if (el.firstElementChild) ro.observe(el.firstElementChild);
    return () => ro.disconnect();
  }, []);
  return (
    <div className="a4-viewer" dir="rtl" ref={wrap} style={{ height: h || undefined }}>
      <div className="a4-scale" style={{ transform: `scale(${scale})`, transformOrigin: "top right", width: 794 }}>{children}</div>
    </div>
  );
}
