import { useState } from "react";
import { supabase, rpc, run } from "../supabase.js";
import { useApp, useData, PageHead, Panel, Table, Money, StatusBadge, DateText, go } from "../ui.jsx";
import { today } from "../lib/format.js";
import { AttentionPanel } from "../attention.jsx";
import { FinanceView, ProjectsView, HrView } from "./roleDashboards.jsx";
import { DASH_VIEWS, dashboardViews, pickView } from "../lib/roleDashboards.js";
import { periodRange, normalizeSelection, fiscalStartMonth, recentMonths, monthLabel, daysOverdue, arSummary } from "../lib/periods.js";

const safe = async (fn) => { try { return await fn(); } catch { return null; } };
const pct = (a, b) => (b ? Math.round((a / b) * 1000) / 10 : null);

/* the chosen period, remembered per user on this browser */
const storeKey = (uid) => `gdx_dash_period:${uid || "anon"}`;
function loadSel(uid) {
  try { return normalizeSelection(JSON.parse(localStorage.getItem(storeKey(uid)) || "null"), today()); }
  catch { return { kind: "month" }; }
}
function saveSel(uid, sel) {
  try { localStorage.setItem(storeKey(uid), JSON.stringify(sel)); } catch { /* storage blocked */ }
}
/* the chosen view (overview / finance / projects / HR), remembered per user on this browser */
const viewKey = (uid) => `gdx_dash_view:${uid || "anon"}`;
function loadView(uid) {
  try { return localStorage.getItem(viewKey(uid)); } catch { return null; }
}
function saveView(uid, v) {
  try { localStorage.setItem(viewKey(uid), v); } catch { /* storage blocked */ }
}

function ViewSwitcher({ views, view, onChange }) {
  const { t } = useApp();
  return (
    <div className="seg dash-views" role="group" aria-label={t("نوع اللوحة", "Dashboard view")}>
      {DASH_VIEWS.filter((v) => views.includes(v.key)).map((v) => (
        <button key={v.key} type="button" className={view === v.key ? "on" : ""} aria-pressed={view === v.key}
                onClick={() => onChange(v.key)}>{t(v.label[0], v.label[1])}</button>
      ))}
    </div>
  );
}

function Kpi({ l, v, s, dark, sBad }) {
  if (v === null || v === undefined) return null;
  return (
    <div className={`panel kpi ${dark ? "dark" : ""}`}>
      <div className="l">{l}</div>
      <div className="v"><Money v={v} /></div>
      {s && <div className={`s ${sBad ? "bad" : ""}`}>{s}</div>}
    </div>
  );
}

function PeriodPicker({ sel, onChange }) {
  const { t, lang } = useApp();
  const months = recentMonths(today(), 24);
  const btn = (kind, label) => (
    <button type="button" className={sel.kind === kind ? "on" : ""} aria-pressed={sel.kind === kind}
            onClick={() => onChange({ kind })}>{label}</button>
  );
  return (
    <div className="seg" role="group" aria-label={t("الفترة", "Period")}>
      {btn("month", t("هذا الشهر", "This month"))}
      <select className={sel.kind === "pick" ? "on" : ""} aria-label={t("شهر محدد", "Specific month")}
              value={sel.kind === "pick" ? sel.month : ""}
              onChange={(e) => e.target.value && onChange({ kind: "pick", month: e.target.value })}>
        <option value="">{t("شهر محدد…", "Pick a month…")}</option>
        {months.map((m) => <option key={m} value={m}>{monthLabel(m, lang)}</option>)}
      </select>
      {btn("quarter", t("الربع", "Quarter"))}
      {btn("year", t("السنة", "Year"))}
    </div>
  );
}

export default function Dashboard() {
  const { t, can, org, session } = useApp();
  const uid = session?.user?.id;
  const views = dashboardViews(can);
  const [stored, setStored] = useState(() => loadView(uid));
  const view = pickView(stored, views);
  const setView = (v) => { setStored(v); saveView(uid, v); };
  const [sel, setSelState] = useState(() => loadSel(uid));
  const setSel = (s) => { const n = normalizeSelection(s, today()); setSelState(n); saveSel(uid, n); };
  // «يحتاج انتباهك» (needs your attention): in every view, not tied to the period (hidden if it cannot load)
  const att = useData(() => safe(() => rpc("attention_items")), [org.id]);
  const attention = att.data ? <AttentionPanel rows={att.data} /> : null;
  const Role = { finance: FinanceView, projects: ProjectsView, hr: HrView }[view];

  return (
    <>
      <PageHead title={t("لوحة المعلومات", "Dashboard")} sub={org.name_ar}>
        <div className="dash-controls">
          {views.length > 1 && <ViewSwitcher views={views} view={view} onChange={setView} />}
          {view === "general" && <PeriodPicker sel={sel} onChange={setSel} />}
        </div>
      </PageHead>
      {!org.vat_number && can("settings.manage") && (
        <div className="alert warn">{t("أضف الرقم الضريبي والعنوان الوطني للشركة لتتمكن من إصدار الفواتير الضريبية.", "Add the company VAT number and national address to issue tax invoices.")}
          {" "}<a href="#/settings/company">{t("بيانات الشركة", "Company settings")}</a></div>
      )}
      {Role ? <Role key={view} attention={attention} /> : <GeneralView sel={sel} attention={attention} />}
    </>
  );
}

/** «نظرة عامة»: the company at a glance for the chosen period */
function GeneralView({ sel, attention }) {
  const { t, can, org, lang } = useApp();
  const selKey = `${sel.kind}:${sel.month || ""}`;
  const nm = (r) => (lang === "en" && r?.name_en) || r?.name_ar || "—";

  const d = useData(async () => {
    const now = today();
    const acc = can("accounting.view"), sales = can("sales.view");
    // fiscal year start: from the company's fiscal periods (calendar year when none are readable)
    const periods = acc ? await safe(() => run(supabase.from("fiscal_periods").select("start_date"))) : null;
    const startMonth = fiscalStartMonth(periods);
    const range = periodRange(sel, now, startMonth);

    const [tbPeriod, tbNow, accounts, invCount, openInv, invoices, bills, projects, payroll] = await Promise.all([
      acc ? safe(() => rpc("trial_balance", { p_from: range.from, p_to: range.to })) : null,
      acc && range.to !== now ? safe(() => rpc("trial_balance", { p_to: now })) : null,
      acc ? safe(() => run(supabase.from("accounts").select("id, is_cash, system_key"))) : null,
      sales ? safe(async () => {
        const { count, error } = await supabase.from("invoices").select("id", { count: "exact", head: true })
          .eq("status", "issued").neq("doc_type", "credit_note").gte("issue_date", range.from).lte("issue_date", range.to);
        if (error) throw error;
        return count;
      }) : null,
      sales ? safe(() => run(supabase.from("invoices").select("status, doc_type, net_payable, amount_paid, due_date, issue_date").eq("status", "issued"))) : null,
      sales ? safe(() => run(supabase.from("invoices")
        .select("id, number, doc_type, status, issue_date, due_date, total, net_payable, amount_paid, zatca_status, customers(name_ar)")
        .order("created_at", { ascending: false }).limit(8))) : null,
      can("finance.view") ? safe(() => run(supabase.from("bills").select("net_payable, amount_paid").eq("status", "posted"))) : null,
      can("projects.view") ? safe(() => rpc("project_summary", {})) : null,
      can("payroll.view") ? safe(() => run(supabase.from("payroll_runs").select("period, total_net, status").order("period", { ascending: false }).limit(1))) : null,
    ]);

    const byId = new Map((accounts || []).map((a) => [a.id, a]));
    const out = { range, invoices, invCount,
      projects: (projects || []).filter((p) => Number(p.revenue) || Number(p.cost)).slice(0, 6),
      payroll: payroll?.[0] || null,
      ap: bills ? bills.reduce((n, b) => n + Number(b.net_payable) - Number(b.amount_paid), 0) : null,
      ar: openInv ? arSummary(openInv, now) : null };

    if (tbPeriod) {
      // revenue / expenses = movement inside the period (credit − debit / debit − credit), not the running balance
      const move = (r) => Number(r.debit) - Number(r.credit);
      const exp = tbPeriod.filter((r) => r.type === "expense").map((r) => ({ r, v: move(r) })).sort((a, b) => b.v - a.v);
      out.revenue = -tbPeriod.filter((r) => r.type === "revenue").reduce((n, r) => n + move(r), 0);
      out.expenses = exp.reduce((n, x) => n + x.v, 0);
      out.topExpense = exp[0] && exp[0].v > 0 ? { name: nm(exp[0].r), share: pct(exp[0].v, out.expenses) } : null;
      out.profit = out.revenue - out.expenses;
      out.margin = out.revenue > 0 ? pct(out.profit, out.revenue) : null;
      // cash & bank: balances at the end of the period
      const cash = tbPeriod.filter((r) => byId.get(r.account_id)?.is_cash).sort((a, b) => Number(b.closing) - Number(a.closing));
      out.cash = cash.reduce((n, r) => n + Number(r.closing), 0);
      out.cashMain = cash[0] && Number(cash[0].closing) > 0 ? nm(cash[0]) : null;
    }
    const tbAsOfNow = tbNow || (range.to === now ? tbPeriod : null);
    if (tbAsOfNow) {
      const ret = tbAsOfNow.find((r) => byId.get(r.account_id)?.system_key === "retention_receivable");
      out.retention = ret ? Number(ret.closing) : 0;
    }
    return out;
  }, [org.id, selKey, lang]);

  const k = d.data || {};
  const now = today();
  const ar = k.ar;
  const arAllOverdue = Boolean(ar && ar.total > 0 && ar.overdue >= ar.total);
  const periodName = { month: t("هذا الشهر", "This month"), quarter: t("الربع الحالي", "Current quarter"),
                       year: t("السنة المالية حتى اليوم", "Fiscal year to date") }[sel.kind] || (sel.month && monthLabel(sel.month, lang));

  return (
    <>
      {k.range && (
        <div className="dash-range muted">
          {periodName} — {t("من", "from")} <DateText v={k.range.from} /> {t("إلى", "to")} <DateText v={k.range.to} />
        </div>
      )}
      <div className="grid k4" style={{ marginBottom: 16 }}>
        <Kpi l={t("الإيرادات (قبل الضريبة)", "Revenue (before VAT)")} v={k.revenue}
             s={typeof k.invCount === "number" ? t(`${k.invCount} فاتورة في الفترة`, `${k.invCount} invoice(s) in period`) : null} />
        <Kpi l={t("المصروفات والتكاليف", "Expenses & costs")} v={k.expenses}
             s={k.topExpense ? t(`أكبرها: ${k.topExpense.name} (${k.topExpense.share}%)`, `Largest: ${k.topExpense.name} (${k.topExpense.share}%)`) : null} />
        <Kpi dark l={t("صافي الربح", "Net profit")} v={k.profit}
             s={typeof k.margin === "number" ? t(`هامش الربح ${k.margin}%`, `Margin ${k.margin}%`) : t("لا إيرادات في الفترة", "No revenue in period")} />
        <Kpi l={t("النقد والبنوك (نهاية الفترة)", "Cash & bank (period end)")} v={k.cash}
             s={k.cashMain ? t(`الرئيسي: ${k.cashMain}`, `Main: ${k.cashMain}`) : null} />
        <Kpi l={t("مستحقات العملاء (الآن)", "Receivables (now)")} v={ar ? ar.total : null} sBad={arAllOverdue}
             s={ar && ar.total > 0 ? t(`${pct(ar.over60, ar.total)}% متأخر أكثر من 60 يوماً`, `${pct(ar.over60, ar.total)}% over 60 days overdue`)
                                     + (arAllOverdue ? t(" — الرصيد كله متأخر", " — all of it overdue") : "") : null} />
        <Kpi l={t("محتجزات لدى العملاء (الآن)", "Retention receivable (now)")} v={k.retention} />
        <Kpi l={t("مستحقات الموردين (الآن)", "Payables (now)")} v={k.ap} />
        <Kpi l={t("صافي آخر مسيّر رواتب", "Last payroll (net)")} v={k.payroll?.total_net} s={k.payroll?.period} />
      </div>
      {attention}
      <div className="grid c2">
        {k.invoices && (
          <Panel title={t("أحدث الفواتير", "Latest invoices")} pad={false}
                 actions={<a className="btn sm" href="#/sales/invoices">{t("عرض الكل", "View all")}</a>}>
            <Table rows={k.invoices} onRow={(r) => go(`/sales/invoices/${r.id}`)} exportName={t("أحدث الفواتير", "Latest invoices")} columns={[
              { key: "number", label: t("الرقم", "No."), render: (r) => r.number || t("مسودة", "Draft") },
              { key: "c", label: t("العميل", "Customer"), render: (r) => r.customers?.name_ar || t("عميل نقدي", "Cash customer") },
              { key: "total", label: t("الإجمالي", "Total"), type: "money" },
              { key: "late", label: t("أيام التأخير", "Days overdue"), n: true,
                exportValue: (r) => daysOverdue(r, now) || "",
                render: (r) => { const n = daysOverdue(r, now); return n ? <span className={n > 60 ? "neg" : ""}>{n}</span> : "—"; } },
              { key: "status", label: t("الحالة", "Status"), render: (r) => <StatusBadge status={r.status} /> },
            ]} />
          </Panel>
        )}
        {k.projects && (
          <Panel title={t("ربحية المشاريع", "Project profitability")} pad={false}
                 actions={<a className="btn sm" href="#/projects">{t("المشاريع", "Projects")}</a>}>
            <Table rows={k.projects} onRow={(r) => go(`/projects/${r.project_id}`)} empty={t("لا توجد حركات على المشاريع بعد", "No project activity yet")} columns={[
              { key: "name_ar", label: t("المشروع", "Project") },
              { key: "revenue", label: t("الإيراد", "Revenue"), type: "money" },
              { key: "cost", label: t("التكلفة", "Cost"), type: "money" },
              { key: "margin_pct", label: t("الهامش", "Margin"), n: true, render: (r) => r.margin_pct === null ? "—" : `${r.margin_pct}%` },
            ]} />
          </Panel>
        )}
      </div>
    </>
  );
}
