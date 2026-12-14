// Module registry: sidebar sections + routes, each gated by a permission.
// Adding a module = one entry here + its screens.
import Dashboard from "./screens/Dashboard.jsx";
import * as A from "./screens/accounting.jsx";
import * as S from "./screens/sales.jsx";
import * as P from "./screens/projects.jsx";
import * as F from "./screens/finance.jsx";
import * as H from "./screens/hr.jsx";
import * as Y from "./screens/payroll.jsx";
import * as C from "./screens/settings.jsx";
import * as R from "./screens/reports.jsx";
import { OrgChart } from "./screens/orgchart.jsx";
import { Zatca } from "./screens/zatca.jsx";
import { Qawaem } from "./screens/qawaem.jsx";
import { Ajeer } from "./screens/ajeer.jsx";
import { Quotations, QuotationEditor } from "./screens/quotations.jsx";
import { Approvals } from "./screens/approvals.jsx";
import { PayrollAllocations } from "./screens/costAllocation.jsx";
import { Account } from "./screens/security.jsx";
import { Branches } from "./screens/branchSettings.jsx";
import { NotificationsSettings } from "./screens/notifications.jsx";
import { Commissions, CommissionAgreement } from "./screens/commissions.jsx";
import * as PU from "./screens/purchasing.jsx";
import * as AT from "./screens/attendance.jsx";
import { PunchTest } from "./screens/punchTest.jsx";
import { EssInbox, EssPortal } from "./screens/essAdmin.jsx";
import * as FA from "./screens/assets.jsx";

// Sidebar: the first group (flat: true) is always shown as plain links; every other group folds.
export const NAV = [
  { group: ["الرئيسية", "Home"], icon: "home", flat: true, items: [
    { path: "/", label: ["لوحة المعلومات", "Dashboard"], icon: "grid", component: Dashboard },
    // also shown to anyone with something waiting (department managers need no permission)
    { path: "/approvals", label: ["الاعتمادات المطلوبة مني", "Waiting for my approval"], icon: "check", perm: "approvals.view", orPending: true, component: Approvals },
  ]},
  { group: ["المحاسبة", "Accounting"], icon: "ledger", module: "accounting", items: [
    { path: "/accounting/journals", label: ["القيود اليومية", "Journal entries"], perm: "accounting.view", component: A.Journals },
    { path: "/accounting/accounts", label: ["دليل الحسابات", "Chart of accounts"], perm: "accounting.view", component: A.Accounts },
    { path: "/accounting/trial-balance", label: ["ميزان المراجعة", "Trial balance"], perm: "accounting.view", component: A.TrialBalance },
    { path: "/accounting/statements", label: ["القوائم المالية", "Financial statements"], perm: "accounting.view", component: A.Statements },
    { path: "/accounting/ledger", label: ["كشف حساب", "Account ledger"], perm: "accounting.view", component: A.Ledger },
    { path: "/accounting/periods", label: ["الفترات المالية", "Fiscal periods"], perm: "accounting.view", component: A.Periods },
  ]},
  { group: ["المبيعات والفوترة", "Sales & invoicing"], icon: "invoice", module: "sales", items: [
    { path: "/sales/quotations", label: ["عروض الأسعار", "Quotations"], perm: "sales.view", component: Quotations },
    { path: "/sales/invoices", label: ["الفواتير الضريبية", "Tax invoices"], perm: "sales.view", component: S.Invoices },
    { path: "/sales/customers", label: ["العملاء", "Customers"], perm: "sales.view", component: S.Customers },
    { path: "/sales/items", label: ["الخدمات والأصناف", "Services & items"], perm: "sales.view", component: S.Items },
  ]},
  { group: ["المشاريع", "Projects"], icon: "building", module: "projects", items: [
    { path: "/projects", label: ["المشاريع والعقود", "Projects & contracts"], perm: "projects.view", component: P.Projects },
  ]},
  // purchase requests are also prepared / read by project managers (projects.manage / projects.view)
  { group: ["المشتريات", "Purchasing"], icon: "cart", items: [
    { path: "/purchasing/requests", label: ["طلبات الشراء", "Purchase requests"], perm: ["purchasing.view", "projects.view"], component: PU.PurchaseRequests },
    { path: "/purchasing/rfqs", label: ["طلبات عروض الأسعار", "Requests for quotation"], perm: "purchasing.view", component: PU.Rfqs },
    { path: "/purchasing/orders", label: ["أوامر الشراء", "Purchase orders"], perm: "purchasing.view", component: PU.PurchaseOrders },
    { path: "/purchasing/receipts", label: ["الاستلامات", "Receipts"], perm: "purchasing.view", component: PU.PurchaseReceipts },
  ]},
  { group: ["الأصول الثابتة", "Fixed assets"], icon: "asset", items: [
    { path: "/assets", label: ["سجل الأصول", "Asset register"], perm: "assets.view", component: FA.AssetRegister },
    { path: "/assets/depreciation", label: ["الإهلاك الشهري", "Monthly depreciation"], perm: "assets.view", component: FA.Depreciation },
    { path: "/assets/reports", label: ["حركة الأصول والمطابقة", "Movement & reconciliation"], perm: "assets.view", component: FA.AssetReports },
    { path: "/assets/categories", label: ["فئات الأصول", "Asset categories"], perm: "assets.view", component: FA.AssetCategories },
  ]},
  { group: ["المالية", "Finance"], icon: "wallet", module: "finance", items: [
    { path: "/finance/payments", label: ["سندات القبض والصرف", "Receipts & payments"], perm: "finance.view", component: F.Payments },
    { path: "/finance/bills", label: ["فواتير الموردين", "Vendor bills"], perm: "finance.view", component: F.Bills },
    { path: "/finance/vendors", label: ["الموردون ومقاولو الباطن", "Vendors & subcontractors"], perm: "finance.view", component: F.Vendors },
    { path: "/finance/commissions", label: ["عمولات الوسطاء", "Referral commissions"], perm: "commissions.view", component: Commissions },
    { path: "/finance/aging", label: ["أعمار الذمم", "Aging"], perm: "finance.view", component: F.Aging },
    { path: "/finance/vat", label: ["إقرار ضريبة القيمة المضافة", "VAT return"], perm: "accounting.view", component: F.VatReturn },
  ]},
  { group: ["الموارد البشرية", "Human resources"], icon: "people", module: "hr", items: [
    { path: "/hr/employees", label: ["الموظفون", "Employees"], perm: "hr.view", component: H.Employees },
    { path: "/hr/leave", label: ["الإجازات", "Leave"], perm: "hr.view", component: H.Leave },
    { path: "/hr/org-chart", label: ["الهيكل الوظيفي", "Org chart"], perm: "hr.view", component: OrgChart },
    { path: "/hr/departments", label: ["الوحدات التنظيمية", "Organisation units"], perm: "hr.view", component: H.Departments },
    { path: "/hr/eosb", label: ["مكافأة نهاية الخدمة", "End of service"], perm: "hr.view", component: H.Eosb },
    { path: "/hr/ajeer", label: ["العمالة المؤقتة (أجير)", "Temporary workers (Ajeer)"], perm: "hr.view", component: Ajeer },
    // employee self-service (0048): requests from the portal, and the portal itself (accounts, announcements, settings)
    { path: "/hr/ess", label: ["طلبات الموظفين", "Employee requests"], perm: "hr.view", component: EssInbox },
    { path: "/hr/portal", label: ["بوابة الموظف", "Employee portal"], perm: "hr.view", component: EssPortal },
  ]},
  // timesheets are also kept by project managers for their projects (projects.view / projects.manage)
  { group: ["الحضور والساعات", "Attendance & timesheets"], icon: "people", module: "hr", items: [
    { path: "/attendance/daily", label: ["الحضور اليومي", "Daily attendance"], perm: "attendance.view", component: AT.AttendanceDaily },
    { path: "/attendance/monthly", label: ["كشف الحضور الشهري", "Monthly sheet"], perm: "attendance.view", component: AT.AttendanceMonthly },
    { path: "/attendance/timesheets", label: ["جداول الساعات", "Timesheets"], perm: ["attendance.view", "projects.view"], component: AT.Timesheets },
    { path: "/attendance/reports", label: ["تقارير الحضور", "Attendance reports"], perm: "attendance.view", component: AT.AttendanceReports },
    { path: "/attendance/mobile", label: ["البصمة من الجوال", "Mobile punches"], perm: ["attendance.devices", "attendance.manage"], component: AT.MobileAttendance },
    { path: "/attendance/setup", label: ["الدوام والورديات والعطل", "Work week, shifts & holidays"], perm: "attendance.view", component: AT.AttendanceSetup },
  ]},
  { group: ["الرواتب", "Payroll"], icon: "payroll", module: "payroll", items: [
    { path: "/payroll", label: ["مسيّرات الرواتب", "Payroll runs"], perm: "payroll.view", component: Y.PayrollRuns },
    { path: "/payroll/allocations", label: ["توزيع الرواتب على المشاريع", "Payroll cost allocation"], perm: "payroll.view", component: PayrollAllocations },
  ]},
  { group: ["التقارير", "Reports"], icon: "chart", items: [
    { path: "/reports", label: ["مركز التقارير", "Reports centre"], perm: R.REPORT_PERMS, component: R.ReportsHome },
    { path: "/qawaem", label: ["الإيداع في قوائم", "Qawaem filing"], perm: "accounting.view", component: Qawaem },
  ]},
  { group: ["الإعدادات", "Settings"], icon: "gear", items: [
    { path: "/settings/company", label: ["بيانات الشركة", "Company"], perm: "settings.manage", component: C.Company },
    { path: "/settings/branches", label: ["الفروع", "Branches"], perm: "settings.manage", component: Branches },
    { path: "/settings/zatca", label: ["الربط مع زاتكا", "ZATCA integration"], perm: "settings.manage", component: Zatca },
    { path: "/settings/notifications", label: ["الإشعارات والتذكيرات", "Notifications & reminders"], perm: "settings.manage", component: NotificationsSettings },
    { path: "/settings/users", label: ["المستخدمون والصلاحيات", "Users & roles"], perm: "users.manage", component: C.Users },
    { path: "/settings/integrations", label: ["الربط والتكامل (API)", "Integrations (API)"], perm: "integrations.manage", component: C.Integrations },
    { path: "/settings/audit", label: ["سجل التدقيق", "Audit log"], perm: "audit.view", component: C.Audit },
    { path: "/account", label: ["حسابي والأمان", "My account & security"], component: Account },
  ]},
];

// detail routes (not in the sidebar)
export const DETAIL_ROUTES = [
  { path: "/reports/:key", perm: R.REPORT_PERMS, component: R.ReportView },
  { path: "/accounting/journals/:id", perm: "accounting.view", component: A.JournalEditor },
  { path: "/sales/invoices/:id", perm: "sales.view", component: S.InvoiceEditor },
  { path: "/sales/quotations/:id", perm: "sales.view", component: QuotationEditor },
  { path: "/projects/:id", perm: "projects.view", component: P.ProjectDetail },
  { path: "/projects/:id/billing/:billingId", perm: "projects.view", component: P.ProgressBilling },
  { path: "/finance/bills/:id", perm: "finance.view", component: F.BillEditor },
  { path: "/purchasing/requests/:id", perm: ["purchasing.view", "projects.view"], component: PU.PurchaseRequestEditor },
  { path: "/purchasing/rfqs/:id", perm: "purchasing.view", component: PU.RfqView },
  { path: "/purchasing/orders/:id", perm: "purchasing.view", component: PU.PurchaseOrderEditor },
  { path: "/finance/commissions/:id", perm: "commissions.view", component: CommissionAgreement },
  { path: "/assets/:id", perm: "assets.view", component: FA.AssetDetail },
  { path: "/payroll/:id", perm: "payroll.view", component: Y.PayrollRun },
  // development only (vite dev, or a build with VITE_DEV_PUNCH=1): the signed punch flow in a browser — a
  // compile-time condition, so normal builds contain neither the route nor the page (see punchTest.jsx)
  ...(import.meta.env.DEV || import.meta.env.VITE_DEV_PUNCH === "1" ? [{ path: "/dev/punch-test", component: PunchTest }] : []),
];
