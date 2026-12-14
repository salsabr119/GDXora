// Role views of the dashboard: «المالية», «المشاريع», «الموارد البشرية».
// Each reads one permission-checked function (dashboard_finance / dashboard_projects / dashboard_hr);
// the projects view adds projects_health_summary() for the health badges.
import { useLayoutEffect, useRef, useState } from "react";
import { rpc } from "../supabase.js";
import { useApp, useData, Panel, Table, Money, DateText, Badge, Loading, go } from "../ui.jsx";
import { money as fmtMoney, ltr } from "../lib/format.js";
import { monthLabel } from "../lib/periods.js";
import { HealthBadges } from "./projectHealth.jsx";
import { cashForecast, niceScale, barLayout, shortNum, agingRows, LEAVE_TYPES, DOC_TYPES, periodLabel } from "../lib/roleDashboards.js";

const safe = async (fn) => { try { return await fn(); } catch { return null; } };

/** KPI card in the dashboard style; `money` false → a plain number (counts, %) */
export function Kpi({ l, v, s, dark, sBad, money = true, suffix = "" }) {
  if (v === null || v === undefined) return null;
  return (
    <div className={`panel kpi ${dark ? "dark" : ""}`}>
      <div className="l">{l}</div>
      <div className="v">{money ? <Money v={v} /> : `${Number(v).toLocaleString("en-US")}${suffix}`}</div>
      {s && <div className={`s ${sBad ? "bad" : ""}`}>{s}</div>}
    </div>
  );
}

/* ── chart ───────────────────────────────────────────────────────────── */
function useWidth(fallback = 600) {
  const ref = useRef(null);
  const [w, setW] = useState(fallback);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return undefined;
    const set = () => setW(Math.max(200, Math.floor(el.getBoundingClientRect().width)));
    set();
    if (typeof ResizeObserver === "undefined") return undefined;
    const ro = new ResizeObserver(set);
    ro.observe(el);
    return () => ro.disconnect();
  }, []);
  return [ref, w];
}

/** rect with the corners away from the baseline rounded (r ≤ 4px) */
function barPath(x, y0, y1, w) {
  const top = Math.min(y0, y1), h = Math.abs(y1 - y0);
  if (h < 0.5) return "";
  const r = Math.min(4, w / 2, h);
  if (y1 <= y0) {   // positive: rounded on top
    return `M${x},${y0}V${top + r}Q${x},${top} ${x + r},${top}H${x + w - r}Q${x + w},${top} ${x + w},${top + r}V${y0}Z`;
  }
  const bot = top + h;   // negative: rounded at the bottom
  return `M${x},${y0}V${bot - r}Q${x},${bot} ${x + r},${bot}H${x + w - r}Q${x + w},${bot} ${x + w},${bot - r}V${y0}Z`;
}

/**
 * Grouped bar chart in inline SVG. rows: data; series: [{ key, label, color, negColor? }];
 * cat(row) → short category label; full(row) → tooltip title. Scales to the panel width; in RTL the
 * first category is on the right and the value axis on the right. A legend for ≥ 2 series;
 * every bar has a <title>; the figures are also offered as a table.
 */
export function BarChart({ rows, series, cat, full, title, height = 190, table }) {
  const { t, lang } = useApp();
  const rtl = lang !== "en";
  const [ref, width] = useWidth();
  const [hover, setHover] = useState(null);
  const axisW = 44, padTop = 8, axisH = 22;
  const plotW = Math.max(100, width - axisW - 8), plotH = height - padTop - axisH;
  const scale = niceScale(rows.flatMap((r) => series.map((s) => Number(r[s.key] || 0))));
  const lay = barLayout({ n: rows.length, k: series.length, width: plotW, height: plotH, scale, rtl });
  const ox = rtl ? 8 : axisW;                     // plot origin x
  const every = Math.max(1, Math.ceil((rows.length * 44) / plotW));   // label every n-th category when narrow
  const fmt = (v) => fmtMoney(v, lang);
  const hv = hover === null ? null : rows[hover];
  const tipX = hover === null ? 0 : ox + (rtl ? (rows.length - 1 - hover) : hover) * lay.slot + lay.slot / 2;
  return (
    <div className="chart" ref={ref}>
      {series.length > 1 && (
        <div className="chart-legend" aria-hidden="true">
          {series.map((s) => <span key={s.key}><i style={{ background: s.color }} />{s.label}</span>)}
        </div>
      )}
      <div className="chart-plot">
        <svg width={width} height={height} role="img" aria-label={title} style={{ direction: "ltr" }} onMouseLeave={() => setHover(null)}>
          {scale.ticks.map((v) => {
            const y = padTop + lay.y(v);
            return (
              <g key={v}>
                <line x1={ox} x2={ox + plotW} y1={y} y2={y} className={v === 0 ? "chart-zero" : "chart-grid"} />
                <text x={rtl ? ox + plotW + 6 : axisW - 6} y={y} dy="0.32em" textAnchor={rtl ? "start" : "end"} className="chart-tick">{shortNum(v)}</text>
              </g>
            );
          })}
          {rows.map((r, i) => (
            <g key={i}>
              {series.map((s, j) => {
                const v = Number(r[s.key] || 0);
                const x = ox + lay.x(i, j);
                return <path key={s.key} d={barPath(x, padTop + lay.zero, padTop + lay.y(v), lay.bw)}
                             fill={v < 0 && s.negColor ? s.negColor : s.color} opacity={hover === null || hover === i ? 1 : 0.45}>
                  <title>{`${full ? full(r) : cat(r)} — ${s.label}: ${fmt(v)}`}</title></path>;
              })}
              {i % every === 0 && (
                <text x={ox + (rtl ? rows.length - 1 - i : i) * lay.slot + lay.slot / 2} y={height - 6} textAnchor="middle" className="chart-cat">{cat(r)}</text>
              )}
              <rect x={ox + (rtl ? rows.length - 1 - i : i) * lay.slot} y={0} width={lay.slot} height={height - axisH} fill="transparent"
                    onMouseEnter={() => setHover(i)} onClick={() => setHover(i)} />
            </g>
          ))}
        </svg>
        {hv && (
          <div className="chart-tip" style={{ left: Math.min(Math.max(tipX, 80), width - 80) }} role="status">
            <b>{full ? full(hv) : cat(hv)}</b>
            {series.map((s) => <div key={s.key}><i style={{ background: s.color }} />{s.label}: <Money v={hv[s.key]} /></div>)}
          </div>
        )}
      </div>
      {table && (
        <details className="chart-table">
          <summary>{t("عرض الأرقام كجدول", "Show the figures as a table")}</summary>
          {table}
        </details>
      )}
    </div>
  );
}

/** horizontal share bars for aging buckets */
function Aging({ b, overdueLabel }) {
  const { t, lang } = useApp();
  const rows = agingRows(b);
  return (
    <div className="aging">
      {rows.map((r) => (
        <div key={r.key} className={`aging-row ${r.key === "current" ? "" : r.key === "d30" ? "warn" : "bad"}`}>
          <span className="aging-l">{lang === "en" ? r.en : r.ar}</span>
          <span className="aging-bar" aria-hidden="true"><i style={{ width: `${r.share}%` }} /></span>
          <span className="aging-v"><Money v={r.amount} /></span>
        </div>
      ))}
      <div className="aging-row total">
        <span className="aging-l">{t("الإجمالي", "Total")}</span><span className="aging-bar" />
        <span className="aging-v"><Money v={b.total} /></span>
      </div>
      {overdueLabel && Number(b.total) > 0 && <div className="muted aging-note">{overdueLabel}</div>}
    </div>
  );
}

/** a date column that does not break inside DD-MM-YYYY */
const dateCol = (key, label) => ({ key, label, exportValue: (r) => r[key] || "",
  render: (r) => <span className="dash-nowrap"><DateText v={r[key]} /></span> });
/** a percentage that keeps its sign in front in RTL text: −4.6% */
const pctTxt = (v) => ltr(`${v}%`);

const overdueOf = (b) => ["d30", "d60", "d90", "over90"].reduce((n, k) => n + Number(b?.[k] || 0), 0);
const pctOf = (a, b) => (Number(b) > 0 ? Math.round((Number(a) / Number(b)) * 1000) / 10 : null);

/* ── «المالية» ───────────────────────────────────────────────────────── */
export function FinanceView({ attention }) {
  const { t, lang, org } = useApp();
  const d = useData(() => rpc("dashboard_finance", { p_weeks: 13 }), [org.id]);
  if (d.loading && !d.data) return <Loading />;
  const f = d.data;
  if (!f) return <div className="empty">{t("لا تملك صلاحية عرض البيانات المالية.", "You do not have access to the financial figures.")}</div>;
  const fc = f.forecast ? cashForecast(f.cash, f.forecast) : null;
  const arOver = f.ar ? overdueOf(f.ar) : 0;
  const apOver = f.ap ? overdueOf(f.ap) : 0;
  const months = f.months || [];
  const wk = (w) => String(Number(w.week) + 1);
  const wkName = (w) => t(`الأسبوع ${Number(w.week) + 1}`, `Week ${Number(w.week) + 1}`);
  return (
    <div className="dash-role">
      <div className="grid k4" style={{ marginBottom: 16 }}>
        <Kpi dark l={t("النقد والبنوك (الآن)", "Cash & bank (now)")} v={f.cash} />
        <Kpi l={t("رصيد النقد المتوقع بعد 13 أسبوعاً", "Projected cash in 13 weeks")} v={fc && fc.hasCash ? fc.end : null}
             sBad={fc?.firstNegative !== null && fc?.firstNegative !== undefined}
             s={fc ? (fc.firstNegative !== null
               ? t(`ينخفض تحت الصفر في الأسبوع ${fc.firstNegative + 1}`, `Drops below zero in week ${fc.firstNegative + 1}`)
               : t(`أدنى رصيد: ${fmtMoney(fc.low?.balance, lang)}`, `Lowest: ${fmtMoney(fc.low?.balance, lang)}`)) : null} />
        <Kpi l={t("مستحقات العملاء", "Receivables")} v={f.ar?.total} sBad={arOver > 0}
             s={f.ar && Number(f.ar.total) > 0 ? t(`متأخر: ${fmtMoney(arOver, lang)}`, `Overdue: ${fmtMoney(arOver, lang)}`) : null} />
        <Kpi l={t("مستحقات الموردين", "Payables")} v={f.ap?.total} sBad={apOver > 0}
             s={f.ap && Number(f.ap.total) > 0 ? t(`متأخر: ${fmtMoney(apOver, lang)}`, `Overdue: ${fmtMoney(apOver, lang)}`) : null} />
        <Kpi l={t("ضريبة القيمة المضافة المستحقة (تقديري)", "VAT payable (estimate)")} v={f.vat?.payable}
             s={f.vat ? <>{t("الربع الحالي منذ", "Quarter since")} <span className="dash-nowrap"><DateText v={f.vat.from} /></span></> : null} />
        <Kpi l={t("الرواتب الشهرية (تقدير)", "Monthly payroll (estimate)")} v={f.payroll ? f.payroll.amount : null}
             s={f.payroll?.period ? t(`صافي مسيّر ${periodLabel(f.payroll.period)}`, `Net of the ${periodLabel(f.payroll.period)} run`)
                                  : f.payroll ? t("لا يوجد مسيّر معتمد بعد", "No approved run yet") : null} />
      </div>
      {attention}
      {fc && (
        <Panel title={t("التدفق النقدي المتوقع — 13 أسبوعاً", "Cash forecast — 13 weeks")}>
          <p className="muted chart-note">
            {t("الرصيد المتوقع في نهاية كل أسبوع: النقد الحالي + تحصيل فواتير العملاء بتاريخ استحقاقها − سداد فواتير الموردين بتاريخ استحقاقها − الرواتب في آخر كل شهر. المتأخر منها محسوب في الأسبوع الأول.",
               "Projected balance at each week end: cash now + customer invoices on their due date − vendor bills on their due date − payroll at each month end. Overdue items count in week 1.")}
          </p>
          <BarChart rows={fc.rows} cat={wk} title={t("الرصيد النقدي المتوقع أسبوعياً", "Projected weekly cash balance")}
                    full={(w) => `${wkName(w)} · ${fmtDateShort(w.start)} – ${fmtDateShort(w.end)}`}
                    series={[{ key: "balance", label: t("الرصيد المتوقع", "Projected balance"), color: "var(--note)", negColor: "var(--bad)" }]}
                    table={<Table exportName={t("التدفق النقدي المتوقع", "Cash forecast")} rows={fc.rows} columns={[
                      { key: "week", label: t("الأسبوع", "Week"), primary: true, render: (w) => <>{wkName(w)} · <DateText v={w.start} /></> },
                      { key: "in", label: t("تحصيلات", "Receipts"), type: "money" },
                      { key: "out", label: t("موردون", "Vendors"), type: "money" },
                      { key: "payroll", label: t("رواتب", "Payroll"), type: "money" },
                      { key: "net", label: t("الصافي", "Net"), type: "money" },
                      { key: "balance", label: t("الرصيد", "Balance"), type: "money" },
                    ]} />} />
        </Panel>
      )}
      <div className="grid c2">
        {f.ar && <Panel title={t("أعمار مستحقات العملاء", "Receivables aging")}
                        actions={<a className="btn sm" href="#/finance/aging">{t("التقرير", "Report")}</a>}><Aging b={f.ar} /></Panel>}
        {f.ap && <Panel title={t("أعمار مستحقات الموردين", "Payables aging")}
                        actions={<a className="btn sm" href="#/finance/aging">{t("التقرير", "Report")}</a>}><Aging b={f.ap} /></Panel>}
      </div>
      {months.length > 0 && (
        <Panel title={t("الإيرادات مقابل المصروفات — آخر 12 شهراً", "Revenue vs expenses — last 12 months")}>
          <BarChart rows={months} title={t("الإيرادات والمصروفات شهرياً", "Monthly revenue and expenses")}
                    cat={(m) => periodLabel(m.month).slice(0, 2)} full={(m) => monthLabel(m.month, lang)}
                    series={[{ key: "revenue", label: t("الإيرادات", "Revenue"), color: "var(--note)" },
                             { key: "expenses", label: t("المصروفات", "Expenses"), color: "var(--gold)" }]}
                    table={<Table exportName={t("الإيرادات والمصروفات", "Revenue and expenses")} rows={months} columns={[
                      { key: "month", label: t("الشهر", "Month"), primary: true, render: (m) => monthLabel(m.month, lang) },
                      { key: "revenue", label: t("الإيرادات", "Revenue"), type: "money" },
                      { key: "expenses", label: t("المصروفات", "Expenses"), type: "money" },
                      { key: "net", label: t("الصافي", "Net"), n: true, exportValue: (m) => Number(m.revenue) - Number(m.expenses),
                        render: (m) => <Money v={Number(m.revenue) - Number(m.expenses)} /> },
                    ]} />} />
        </Panel>
      )}
      {f.top_overdue && (
        <Panel title={t("أكثر العملاء تأخراً في السداد", "Top overdue customers")} pad={false}
               actions={<a className="btn sm" href="#/reports/overdue">{t("المتأخرات", "Overdue")}</a>}>
          <Table rows={f.top_overdue} exportName={t("أكثر العملاء تأخراً", "Top overdue customers")}
                 empty={t("لا توجد فواتير متأخرة ✓", "No overdue invoices ✓")} columns={[
            { key: "name_ar", label: t("العميل", "Customer"), render: (r) => (lang === "en" && r.name_en) || r.name_ar },
            { key: "amount", label: t("المتأخر", "Overdue"), type: "money" },
            { key: "invoices", label: t("الفواتير", "Invoices"), type: "num" },
            { key: "oldest_days", label: t("أقدم تأخير (يوم)", "Oldest (days)"), n: true,
              render: (r) => <span className={r.oldest_days > 60 ? "neg" : ""}>{r.oldest_days}</span> },
          ]} />
        </Panel>
      )}
    </div>
  );
}
const fmtDateShort = (d) => (d ? `${String(d).slice(8, 10)}-${String(d).slice(5, 7)}` : "");

/* ── «المشاريع» ──────────────────────────────────────────────────────── */
const APPROVAL = { pending: ["warn", "بانتظار الاعتماد", "Awaiting approval"], approved: ["ok", "معتمد", "Approved"],
                   not_submitted: ["", "لم يُرسل للاعتماد", "Not submitted"] };

export function ProjectsView({ attention }) {
  const { t, lang, org } = useApp();
  const d = useData(async () => {
    const [data, health] = await Promise.all([rpc("dashboard_projects"), safe(() => rpc("projects_health_summary"))]);
    return { ...(data || {}), health: Object.fromEntries((health || []).map((h) => [h.project_id, h.items || []])), ok: !!data };
  }, [org.id]);
  if (d.loading && !d.data) return <Loading />;
  const p = d.data;
  if (!p?.ok) return <div className="empty">{t("لا تملك صلاحية عرض المشاريع.", "You do not have access to projects.")}</div>;
  const rows = p.projects || [];
  const sum = (k) => rows.reduce((n, r) => n + Number(r[k] || 0), 0);
  const tot = { contract: sum("contract"), billed: sum("billed"), collected: sum("collected"), receivable: sum("receivable"),
                revenue: sum("revenue"), cost: sum("cost") };
  const margin = tot.revenue > 0 ? pctOf(tot.revenue - tot.cost, tot.revenue) : null;
  const late = rows.filter((r) => r.billing_overdue).length;
  const nm = (r) => (lang === "en" && r.name_en) || r.name_ar;
  return (
    <div className="dash-role">
      <div className="grid k4" style={{ marginBottom: 16 }}>
        <Kpi dark l={t("قيمة العقود", "Contract value")} v={tot.contract}
             s={t(`${rows.length} مشروع`, `${rows.length} project(s)`)} />
        <Kpi l={t("المفوتر (قبل الضريبة)", "Billed (before VAT)")} v={tot.billed}
             s={tot.contract > 0 ? t(`${pctOf(tot.billed, tot.contract)}% من العقود`, `${pctOf(tot.billed, tot.contract)}% of contracts`) : null} />
        <Kpi l={t("المحصّل", "Collected")} v={tot.collected}
             s={tot.receivable > 0 ? t(`متبقٍ لدى العملاء: ${fmtMoney(tot.receivable, lang)}`, `Still due: ${fmtMoney(tot.receivable, lang)}`) : null} />
        <Kpi l={t("التكاليف الفعلية", "Actual costs")} v={tot.cost}
             s={margin !== null ? t(`هامش الربح ${pctTxt(margin)}`, `Margin ${pctTxt(margin)}`) : null} sBad={margin !== null && margin < 0} />
        <Kpi money={false} l={t("مستخلصات مسودة", "Draft billings")} v={(p.drafts || []).length}
             s={(p.drafts || []).length ? t("بانتظار الإكمال أو الاعتماد", "Awaiting completion or approval") : null} />
        <Kpi money={false} l={t("مشاريع تأخر مستخلصها", "Projects with a late billing")} v={late} sBad={late > 0}
             s={late ? t("مر شهر على آخر مستخلص", "A month since the last billing") : null} />
      </div>
      {attention}
      <Panel title={t("المشاريع", "Projects")} pad={false} actions={<a className="btn sm" href="#/projects">{t("كل المشاريع", "All projects")}</a>}>
        <Table rows={rows} ctx={p.health} onRow={(r) => go(`/projects/${r.project_id}`)} exportName={t("لوحة المشاريع", "Projects dashboard")}
               empty={{ title: t("لا توجد مشاريع قائمة", "No open projects"), action: { label: t("المشاريع", "Projects"), href: "#/projects" } }}
               footer={rows.length > 1 && <>
                 <td>{t("الإجمالي", "Total")}</td><td />
                 <td className="n"><Money v={tot.contract} /></td>
                 <td className="n">{tot.contract > 0 ? pctTxt(pctOf(tot.billed, tot.contract)) : "—"}</td>
                 <td className="n"><Money v={tot.collected} /></td>
                 <td className="n">{margin !== null ? pctTxt(margin) : "—"}</td>
                 <td className="n"><Money v={tot.cost} /></td><td />
               </>}
               columns={[
          { key: "name_ar", label: t("المشروع", "Project"), primary: true, render: (r) => nm(r), exportValue: (r) => `${r.code || ""} ${nm(r)}`.trim() },
          { key: "health", label: t("التنبيهات", "Alerts"), mobileWide: true, export: false,
            render: (r, h) => <HealthBadges items={h?.[r.project_id]} max={2} />,
            mobile: (r, h) => (h?.[r.project_id]?.length ? <HealthBadges items={h[r.project_id]} max={2} /> : null) },
          { key: "contract", label: t("العقد", "Contract"), type: "money" },
          { key: "billed_pct", label: t("المفوتر", "Billed"), n: true, exportValue: (r) => r.billed_pct ?? "",
            render: (r) => (r.billed_pct === null ? "—" : <span className="pbar" title={fmtMoney(r.billed, lang)}>
              <span className="pbar-t"><i style={{ width: `${Math.min(100, Math.max(0, Number(r.billed_pct)))}%` }} /></span><b>{pctTxt(r.billed_pct)}</b></span>) },
          { key: "collected", label: t("المحصّل", "Collected"), type: "money" },
          { key: "margin_pct", label: t("الهامش", "Margin"), n: true, exportValue: (r) => r.margin_pct ?? "",
            render: (r) => (r.margin_pct === null ? "—" : <span className={Number(r.margin_pct) < 0 ? "neg" : ""}>{pctTxt(r.margin_pct)}</span>) },
          { key: "cost", label: t("التكاليف", "Costs"), type: "money" },
          { key: "next_billing", label: t("المستخلص التالي", "Next billing"), exportValue: (r) => r.next_billing || "",
            render: (r) => (r.next_billing ? <span className={`dash-nowrap ${r.billing_overdue ? "neg" : ""}`}><DateText v={r.next_billing} />
              {r.billing_overdue && <> · {t("متأخر", "late")}</>}</span> : "—") },
        ]} />
      </Panel>
      <Panel title={<>{t("مستخلصات بانتظار الاعتماد", "Billings awaiting approval")}
                     {(p.drafts || []).length > 0 && <span className="badge warn att-count">{p.drafts.length}</span>}</>} pad={false}>
        <Table rows={p.drafts || []} onRow={(r) => go(`/projects/${r.project_id}/billing/${r.id}`)} exportName={t("مستخلصات مسودة", "Draft billings")}
               empty={t("لا توجد مستخلصات مسودة ✓", "No draft billings ✓")} columns={[
          { key: "name_ar", label: t("المشروع", "Project"), primary: true, render: (r) => nm(r) },
          { key: "billing_no", label: t("رقم المستخلص", "Billing no."), caption: true, render: (r) => `#${r.billing_no}` },
          dateCol("period_to", t("حتى تاريخ", "Up to")),
          { key: "amount", label: t("قيمة الفترة", "This period"), type: "money" },
          { key: "approval", label: t("الاعتماد", "Approval"), badge: true, exportValue: (r) => t(APPROVAL[r.approval]?.[1], APPROVAL[r.approval]?.[2]),
            render: (r) => { const a = APPROVAL[r.approval] || APPROVAL.not_submitted; return <Badge kind={a[0]}>{t(a[1], a[2])}</Badge>; } },
        ]} />
      </Panel>
    </div>
  );
}

/* ── «الموارد البشرية» ───────────────────────────────────────────────── */
export function HrView({ attention }) {
  const { t, lang, org } = useApp();
  const d = useData(() => rpc("dashboard_hr"), [org.id]);
  const att = useData(() => rpc("attendance_today").catch(() => null), [org.id]);     // 0046: null without attendance.view
  if (d.loading && !d.data) return <Loading />;
  const h = d.data;
  if (!h) return <div className="empty">{t("لا تملك صلاحية عرض بيانات الموظفين.", "You do not have access to employee data.")}</div>;
  const nm = (r) => (lang === "en" && r.name_en) || r.name_ar;
  const pay = h.payroll || null;
  const last = pay?.length ? pay[pay.length - 1] : null, prev = pay?.length > 1 ? pay[pay.length - 2] : null;
  const change = last && prev && Number(prev.cost) > 0 ? pctOf(Number(last.cost) - Number(prev.cost), prev.cost) : null;
  const gaps = Number(h.no_unit || 0) + Number(h.no_manager || 0);
  return (
    <div className="dash-role">
      <div className="grid k4" style={{ marginBottom: 16 }}>
        <Kpi dark money={false} l={t("عدد الموظفين", "Headcount")} v={h.headcount}
             s={t(`سعوديون: ${h.saudi}`, `Saudis: ${h.saudi}`)} />
        <Kpi money={false} suffix="%" l={t("نسبة التوطين", "Saudization")} v={h.saudi_pct ?? (h.headcount ? 0 : null)} />
        <Kpi money={false} l={t("المنضمون هذا الشهر", "Joined this month")} v={h.joiners}
             s={t(`المغادرون: ${h.leavers}`, `Leaving: ${h.leavers}`)} />
        {att.data && Number(att.data.tracked) > 0 && <Kpi money={false} l={t("حاضرون اليوم", "Present today")} v={att.data.present}
             sBad={Number(att.data.flagged) > 0}
             s={t(`متأخرون: ${att.data.late} · لم يبصموا: ${att.data.not_in}`, `Late: ${att.data.late} · Not in: ${att.data.not_in}`)
               + (Number(att.data.flagged) > 0 ? t(` · للمراجعة: ${att.data.flagged}`, ` · to review: ${att.data.flagged}`) : "")} />}
        <Kpi money={false} l={t("في إجازة اليوم", "On leave today")} v={h.leave_today}
             s={t(`هذا الأسبوع: ${h.leave_week}`, `This week: ${h.leave_week}`)} />
        <Kpi money={false} l={t("وثائق تنتهي خلال 30 يوماً", "Documents expiring in 30 days")} v={(h.documents || []).length}
             sBad={(h.documents || []).some((x) => x.days_left < 0)}
             s={(h.documents || []).some((x) => x.days_left < 0) ? t(`منها ${(h.documents || []).filter((x) => x.days_left < 0).length} منتهية`,
                                                                     `${(h.documents || []).filter((x) => x.days_left < 0).length} already expired`) : null} />
        <Kpi l={t("تكلفة آخر مسيّر رواتب", "Last payroll cost")} v={last ? last.cost : null}
             sBad={change !== null && change > 0}
             s={last ? `${periodLabel(last.period)}${change !== null ? t(` · ${ltr(`${change > 0 ? "+" : ""}${change}%`)} عن السابق`, ` · ${change > 0 ? "+" : ""}${change}% vs previous`) : ""}` : null} />
      </div>
      {attention}
      <div className="grid c2">
        <Panel title={t("وثائق تنتهي قريباً", "Documents expiring soon")} pad={false}
               actions={<a className="btn sm" href="#/reports/expiry">{t("التقرير", "Report")}</a>}>
          <Table rows={h.documents || []} exportName={t("وثائق تنتهي قريباً", "Expiring documents")}
                 empty={t("لا توجد وثائق تنتهي خلال 30 يوماً ✓", "No documents expiring within 30 days ✓")} columns={[
            { key: "name_ar", label: t("الموظف", "Employee"), primary: true, render: nm },
            { key: "doc", label: t("الوثيقة", "Document"), render: (r) => t(...(DOC_TYPES[r.doc] || [r.doc, r.doc])) },
            dateCol("expiry", t("تاريخ الانتهاء", "Expires")),
            { key: "days_left", label: t("المتبقي", "Left"), badge: true, exportValue: (r) => r.days_left,
              render: (r) => (r.days_left < 0 ? <Badge kind="bad">{t(`منتهية منذ ${-r.days_left} يوم`, `expired ${-r.days_left}d ago`)}</Badge>
                : <Badge kind={r.days_left <= 7 ? "warn" : ""}>{t(`${r.days_left} يوم`, `${r.days_left} days`)}</Badge>) },
          ]} />
        </Panel>
        <Panel title={t("الإجازات هذا الأسبوع", "Leave this week")} pad={false}>
          <Table rows={h.on_leave || []} exportName={t("الإجازات هذا الأسبوع", "Leave this week")}
                 empty={t("لا توجد إجازات هذا الأسبوع", "Nobody is on leave this week")} columns={[
            { key: "name_ar", label: t("الموظف", "Employee"), primary: true, render: nm },
            { key: "leave_type", label: t("النوع", "Type"), render: (r) => t(...(LEAVE_TYPES[r.leave_type] || [r.leave_type, r.leave_type])) },
            dateCol("start_date", t("من", "From")),
            dateCol("end_date", t("إلى", "To")),
            { key: "today", label: t("اليوم", "Today"), badge: true, exportValue: (r) => (r.today ? "✓" : ""),
              render: (r) => (r.today ? <Badge kind="warn">{t("في إجازة اليوم", "Out today")}</Badge> : null) },
          ]} />
        </Panel>
      </div>
      {pay && (
        <Panel title={t("تكلفة الرواتب — آخر 6 مسيّرات", "Payroll cost — last 6 runs")}>
          {pay.length ? (
            <BarChart rows={pay} title={t("تكلفة الرواتب لكل مسيّر", "Payroll cost per run")} cat={(r) => periodLabel(r.period)}
                      series={[{ key: "net", label: t("صافي الرواتب", "Net pay"), color: "var(--note)" },
                               { key: "cost", label: t("التكلفة على الشركة", "Cost to the company"), color: "var(--gold)" }]}
                      table={<Table exportName={t("تكلفة الرواتب", "Payroll cost")} rows={pay} columns={[
                        { key: "period", label: t("الشهر", "Month"), primary: true, render: (r) => periodLabel(r.period) },
                        { key: "employees", label: t("الموظفون", "Employees"), type: "num" },
                        { key: "gross", label: t("الإجمالي", "Gross"), type: "money" },
                        { key: "net", label: t("الصافي", "Net"), type: "money" },
                        { key: "cost", label: t("التكلفة (مع التأمينات)", "Cost (with GOSI)"), type: "money" },
                      ]} />} />
          ) : <div className="empty">{t("لا توجد مسيّرات رواتب بعد", "No payroll runs yet")}</div>}
        </Panel>
      )}
      {h.uses_units && (
        <Panel title={t("اكتمال الهيكل التنظيمي", "Organisation structure")}
               actions={<a className="btn sm" href="#/hr/employees">{t("الموظفون", "Employees")}</a>}>
          {gaps === 0 ? <div className="att-empty">{t("كل الموظفين في وحدات ولهم مدير مباشر ✓", "Every employee has a unit and a direct manager ✓")}</div> : (
            <div className="grid k4">
              <Kpi money={false} l={t("بلا وحدة تنظيمية", "Without a unit")} v={h.no_unit} sBad={h.no_unit > 0} />
              <Kpi money={false} l={t("بلا مدير مباشر", "Without a direct manager")} v={h.no_manager} sBad={h.no_manager > 0} />
            </div>
          )}
        </Panel>
      )}
    </div>
  );
}
