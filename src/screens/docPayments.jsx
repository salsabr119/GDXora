// The vouchers that paid an invoice or a bill, with the total paid and what remains (QA 2026-12-26).
import { useApp, Panel, Table, Money, StatusBadge } from "../ui.jsx";
import { paymentSummary, payState } from "../lib/payments.js";

/** «مدفوعة بالكامل / مدفوعة جزئياً / غير مدفوعة» next to the document's status (nothing for a draft) */
export function PayStateBadge({ doc }) {
  const s = payState(doc);
  return s ? <StatusBadge status={s} /> : null;
}

/** kind: 'receipt' (customer receipts of an invoice) | 'payment' (payments of a bill) */
export function DocPayments({ doc, pays, kind = "payment" }) {
  const { t } = useApp();
  const { rows, paid, remaining } = paymentSummary(doc, pays);
  const drafts = (pays || []).filter((p) => p.status === "draft").length;
  return (
    <Panel pad={false} title={<span className="row" style={{ gap: 8 }}>{kind === "receipt" ? t("التحصيلات", "Receipts") : t("المدفوعات", "Payments")}<PayStateBadge doc={doc} /></span>}>
      <Table rows={rows} empty={kind === "receipt" ? t("لا توجد تحصيلات مُرحّلة", "No posted receipts yet") : t("لا توجد مدفوعات مُرحّلة", "No posted payments yet")} columns={[
        { key: "number", label: t("السند", "Voucher"), render: (r) => r.journal_entry_id
            ? <a className="mono" href={`#/accounting/journals/${r.journal_entry_id}`} onClick={(e) => e.stopPropagation()}>{r.number || "—"}</a>
            : <a className="mono" href="#/finance/payments">{r.number || "—"}</a> },
        { key: "payment_date", label: t("التاريخ", "Date"), type: "date" },
        { key: "amount", label: t("المبلغ", "Amount"), type: "money" },
        { key: "status", label: "", render: (r) => <StatusBadge status={r.status} /> },
      ]} footer={<><td colSpan={2}>{t("إجمالي المدفوع", "Total paid")}</td><td className="n"><Money v={paid} currency={null} /></td><td /></>} />
      <div className="panel-body row" style={{ justifyContent: "flex-end", gap: 24 }}>
        <span>{t("المدفوع", "Paid")}: <Money v={paid} /></span>
        <b>{t("المتبقي", "Remaining")}: <Money v={remaining} /></b>
      </div>
      {drafts > 0 && <div className="panel-body muted" style={{ fontSize: 12 }}>{t(`${drafts} سند مسودة لم يُرحّل بعد ولا يُحتسب في المدفوع`, `${drafts} draft voucher(s) not posted yet — not counted as paid`)}</div>}
    </Panel>
  );
}
