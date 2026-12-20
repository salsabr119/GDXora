import { useCallback, useEffect, useMemo, useState } from "react";
import { supabase, configured, rpc, run, setOrg, getOrg, authArrival } from "./supabase.js";
import * as auth from "./lib/auth.js";
import { AppCtx, CrumbCtx, useApp, useRoute, match, go, currentPath, confirmLeave, useToasts, ErrorBoundary, ConfirmHost, Modal } from "./ui.jsx";
import { crumbsFor } from "./lib/breadcrumbs.js";
import { recordAt } from "./lib/recordLinks.js";
import { NAV, DETAIL_ROUTES } from "./nav.js";
import { routeAfterOrgSwitch } from "./lib/orgSwitch.js";
import { SideNav, BottomNav } from "./sidenav.jsx";
import { currentNavItem } from "./lib/mobile.js";
import { AttentionBell } from "./attention.jsx";
import { GlobalSearch } from "./search.jsx";
import { Auth, Onboarding } from "./screens/auth.jsx";
import { MfaChallenge, MfaRequired, SetNewPassword, RecoveryCodesHost } from "./screens/security.jsx";
import { PortalShell } from "./screens/portal.jsx";
import { VerifyLetter } from "./screens/verify.jsx";
import { isPortalOnly, portalPath } from "./lib/ess.js";
import { needsPasswordSetup, readPending, rememberPending, clearPending } from "./lib/passwordSetup.js";

export default function App() {
  const [lang, setLang] = useState(() => { try { return localStorage.getItem("gdx_lang") || "ar"; } catch { return "ar"; } });
  const t = useCallback((ar, en) => (lang === "ar" ? ar : en ?? ar), [lang]);
  // a direct link to a record of another of the user's companies → offer to switch there and reopen it.
  // `record_org` answers only for companies the user is an active member of, so nothing leaks across tenants.
  const [switchOffer, setSwitchOffer] = useState(null);     // { org_id, name_ar, name_en, path }
  const toasts = useToasts(lang, async (path) => {
    const rec = recordAt(path);
    if (!rec) return false;
    const row = (await rpc("record_org", { p_table: rec.table, p_id: rec.id }))?.[0];
    if (!row || row.org_id === getOrg()) return false;
    setSwitchOffer({ ...row, path });
    return true;
  });
  const [session, setSession] = useState(undefined);        // undefined = loading
  const [orgs, setOrgs] = useState(null);
  const [org, setOrgRow] = useState(null);
  const [perms, setPerms] = useState(new Set());
  const [modules, setModules] = useState(new Set());
  const [branches, setBranches] = useState([]);              // the company's branches (الفروع)
  const [myBranchId, setMyBranchId] = useState(null);       // the user's default branch in this company
  const [myBranchIds, setMyBranchIds] = useState(null);     // the branches the user may work in (null = every branch)
  const [menuOpen, setMenuOpen] = useState(false);
  const [pending, setPending] = useState(0);        // approval steps waiting for me
  const [aal, setAal] = useState(null);                     // { currentLevel, nextLevel } of the session
  const [mfaNeeded, setMfaNeeded] = useState(false);        // the active company requires 2FA from this user
  const [recovery, setRecovery] = useState(false);          // opened from the reset-password link
  // an invite / reset link arrival (remembered until a password is saved): «حدد كلمة المرور» gate
  const [pwPending, setPwPending] = useState(() => readPending(safeStorage()));
  const [portal, setPortal] = useState(null);               // my_portal_status(): linked employee, portal on, services
  const path = useRoute();

  useEffect(() => {
    document.documentElement.lang = lang;
    document.documentElement.dir = lang === "ar" ? "rtl" : "ltr";
    try { localStorage.setItem("gdx_lang", lang); } catch { /* ignore */ }
  }, [lang]);

  useEffect(() => {
    if (!configured) return;
    auth.getSession().then(({ data }) => setSession(data.session));
    const { data: sub } = auth.onAuthStateChange((e, s) => {
      if (e === "PASSWORD_RECOVERY") {
        setRecovery(true);
        setPwPending(rememberPending(safeStorage(), { type: "recovery", userId: s?.user?.id }));
      }
      if (e === "SIGNED_OUT") { setRecovery(false); clearPending(safeStorage()); setPwPending(null); }
      setSession(s);
    });
    return () => sub.subscription.unsubscribe();
  }, []);

  // assurance level: aal2 once the authenticator code was entered (re-read on every new token)
  useEffect(() => {
    if (!session) { setAal(null); return; }
    let live = true;
    auth.mfa.getAuthenticatorAssuranceLevel()
      .then(({ data }) => { if (live) setAal(data || { currentLevel: "aal1", nextLevel: "aal1" }); })
      .catch(() => { if (live) setAal({ currentLevel: "aal1", nextLevel: "aal1" }); });
    return () => { live = false; };
  }, [session?.access_token]);   // eslint-disable-line react-hooks/exhaustive-deps

  const loadOrgs = useCallback(async () => {
    const list = await rpc("my_organizations");
    setOrgs(list);
    return list;
  }, []);

  // branches + the user's default branch and allowed branches (0043: null = every branch);
  // a database without branches yet simply has none
  const loadBranches = useCallback(async (id) => {
    const uid = (await auth.getSession()).data.session?.user?.id;
    const [list, me, scope] = await Promise.all([
      run(supabase.from("branches").select("id, code, name_ar, name_en, is_default, active, doc_prefix").order("code")).catch(() => []),
      uid ? run(supabase.from("org_members").select("default_branch_id").eq("org_id", id).eq("user_id", uid).maybeSingle()).catch(() => null) : null,
      rpc("branch_scope").catch(() => null),
    ]);
    setBranches(list || []);
    setMyBranchId(me?.default_branch_id || null);
    setMyBranchIds(Array.isArray(scope) ? scope : null);
  }, []);

  const selectOrg = useCallback(async (id) => {
    setOrg(id);
    const [row, p, m, req, ps] = await Promise.all([
      run(supabase.from("organizations").select("*").eq("id", id).single()),
      rpc("my_permissions"),
      run(supabase.from("org_modules").select("module_key, enabled")),
      rpc("my_mfa_requirements").catch(() => []),
      // employee portal (0048): a database without it simply has no portal
      rpc("my_portal_status").catch(() => null),
      loadBranches(id),            // before the company row: new forms default their branch on first render
    ]);
    setPortal(ps);
    setMfaNeeded(!!(req || []).find((r) => r.org_id === id)?.required);
    setOrgRow(row);
    const permSet = new Set(p || []), moduleSet = new Set((m || []).filter((x) => x.enabled).map((x) => x.module_key));
    setPerms(permSet);
    setModules(moduleSet);
    return { perms: permSet, modules: moduleSet };
  }, [loadBranches]);

  // the company selector: ask before dropping unsaved edits, then stay on the same page when the new company
  // has it (a record → its list; no permission → the dashboard) — rules in lib/orgSwitch.js
  const switchCompany = useCallback(async (id) => {
    if (!await confirmLeave()) return;
    const here = currentPath();
    const r = await selectOrg(id);
    const can2 = (x) => (Array.isArray(x) ? x.some((y) => r.perms.has(y)) : r.perms.has(x));
    const to = isPortalOnly(r.perms) ? "/me" : routeAfterOrgSwitch(here, { nav: NAV, details: DETAIL_ROUTES, can: can2, modules: r.modules });
    if (to !== here) go(to);
  }, [selectOrg]);

  // an expired / used e-mail link lands with #error=…: say so on the sign-in screen (once)
  useEffect(() => {
    if (session !== null || !authArrival?.error) return;
    const code = authArrival.error.code;
    toasts.notify(code === "otp_expired"
      ? t("انتهت صلاحية الرابط أو استُخدم من قبل. اطلب دعوة جديدة من مسؤول شركتك، أو استخدم «نسيت كلمة المرور».",
          "The link has expired or was already used. Ask your administrator for a new invitation, or use «Forgot password».")
      : t("تعذّر الدخول بالرابط: ", "The link could not sign you in: ") + (authArrival.error.description || code), "bad");
    authArrival.error = null;
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [session]);

  const stepUp = !!aal && aal.nextLevel === "aal2" && aal.currentLevel !== "aal2";
  useEffect(() => {
    if (!session) { setOrgs(null); setOrgRow(null); setSwitchOffer(null); return; }
    if (!aal || stepUp) return;          // first the authenticator code, then the company data
    loadOrgs().then((list) => {
      if (!list?.length) return;
      const keep = list.find((o) => o.org_id === getOrg());
      selectOrg((keep || list[0]).org_id).catch(toasts.notifyError);
    }).catch(toasts.notifyError);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [session?.user?.id, aal?.currentLevel, stepUp]);

  // in-app notification: how many approvals wait for me (refreshed on navigation and after a decision)
  useEffect(() => {
    if (!org) return undefined;
    let live = true;
    const load = () => rpc("my_approvals_count").then((n) => live && setPending(Number(n) || 0)).catch(() => {});
    load();
    window.addEventListener("gdx-approvals", load);
    return () => { live = false; window.removeEventListener("gdx-approvals", load); };
  }, [org, path]);

  const can = useCallback((p) => (Array.isArray(p) ? p.some((x) => perms.has(x)) : perms.has(p)), [perms]);
  const ctx = useMemo(() => ({
    lang, setLang, t, can, org, orgs, session, modules, aal: aal?.currentLevel || "aal1",
    branches, myBranchId, myBranchIds, refreshBranches: () => org && loadBranches(org.id),
    notify: toasts.notify, notifyError: toasts.notifyError,
    refreshOrg: () => org && selectOrg(org.id),
  }), [lang, t, can, org, orgs, session, modules, aal, branches, myBranchId, myBranchIds, loadBranches, toasts.notify, toasts.notifyError, selectOrg]);

  // public letter verification (QR on HR letters): no sign-in, no company
  const verify = match("/verify/:token", path);
  if (verify && configured) return <VerifyLetter token={verify.token} lang={lang} setLang={setLang} />;
  if (!configured) return <SetupNeeded />;
  if (session === undefined) return <div className="empty">…</div>;
  if (!session) return <AppCtx.Provider value={ctx}><Auth />{toasts.view}</AppCtx.Provider>;
  if (!aal) return <div className="empty">…</div>;
  if (stepUp) return <AppCtx.Provider value={ctx}><MfaChallenge />{toasts.view}</AppCtx.Provider>;
  const pwGate = needsPasswordSetup({ user: session.user, pending: pwPending, recovery });
  if (pwGate) {
    const done = () => {
      clearPending(safeStorage()); setPwPending(null); setRecovery(false);
      go(isPortalOnly(perms) ? "/me" : "/");     // the employee → his portal, management → home
    };
    return <AppCtx.Provider value={ctx}><SetNewPassword reason={pwGate.reason} email={session.user.email} onDone={done} />{toasts.view}<ConfirmHost /></AppCtx.Provider>;
  }
  if (orgs && orgs.length === 0) {
    return (
      <AppCtx.Provider value={ctx}>
        <Onboarding onCreated={async (id) => { await loadOrgs(); await selectOrg(id); go("/"); }} />
        {toasts.view}<ConfirmHost />
      </AppCtx.Provider>
    );
  }
  if (!org) return <div className="empty">…</div>;
  // the company's policy (enforced by the database) requires 2FA and this user has none yet
  if (mfaNeeded && aal.currentLevel !== "aal2") {
    return <AppCtx.Provider value={ctx}><MfaRequired />{toasts.view}<RecoveryCodesHost /><ConfirmHost /></AppCtx.Provider>;
  }

  // employee portal (#/me): self-service users always, linked management users when they switch to it
  const portalOnly = isPortalOnly(perms);
  const mePath = portalPath(path, { portalOnly, linked: !!portal?.linked });   // rules + tests: lib/ess.js
  if (mePath) {
    return (
      <AppCtx.Provider value={ctx}>
        <PortalShell path={mePath} status={portal} portalOnly={portalOnly} />
        {toasts.view}<RecoveryCodesHost /><ConfirmHost />
      </AppCtx.Provider>
    );
  }

  // resolve route
  const visibleNav = NAV.map((s) => ({
    ...s, items: s.items.filter((i) => (!i.perm || can(i.perm) || (i.orPending && pending > 0)) && (!s.module || modules.has(s.module))),
  })).filter((s) => s.items.length);
  let page = null; let params = {};
  for (const s of visibleNav) for (const i of s.items) if (!page && match(i.path, path)) page = i;
  if (!page) {
    for (const r of DETAIL_ROUTES) {
      const m = match(r.path, path);
      if (m && (!r.perm || can(r.perm))) { page = r; params = m; break; }
    }
  }
  const Page = page?.component;
  const here = currentNavItem(visibleNav, path);
  const crumbs = Page ? crumbsFor(path, visibleNav, DETAIL_ROUTES, lang) : null;

  return (
    <AppCtx.Provider value={ctx}>
      <div className="shell">
        <aside className={`side ${menuOpen ? "open" : ""}`} onClick={() => setMenuOpen(false)}>
          <div className="logo"><img src="/logo.png" alt="Global Drive" /><div>GDXora<small>Global Drive IT Solutions</small></div></div>
          <SideNav groups={visibleNav} path={path} t={t} pending={pending} />
          <div className="side-account">
            <span className="muted">{session.user.email}</span>
            <button className="btn sm" onClick={() => { setOrg(null); auth.signOut(); }}>{t("خروج", "Sign out")}</button>
          </div>
        </aside>
        {menuOpen && <div className="side-backdrop" onClick={() => setMenuOpen(false)} aria-hidden="true" />}
        <div className="main">
          <div className="top">
            <button className="btn ghost menu-btn" onClick={() => setMenuOpen(true)} aria-label="menu">☰</button>
            {here && <span className="top-title">{t(...here.label)}</span>}
            {org.logo_data && <img className="org-logo" src={org.logo_data} alt="" style={{ width: 30, height: 30, objectFit: "contain" }} />}
            <select className="org-switch" style={{ width: "auto", maxWidth: 260 }} value={org.id}
                    onChange={(e) => switchCompany(e.target.value).catch(toasts.notifyError)}>
              {orgs.map((o) => <option key={o.org_id} value={o.org_id}>{lang === "en" && o.name_en ? o.name_en : o.name_ar}</option>)}
            </select>
            <GlobalSearch groups={visibleNav} />
            <span className="grow" />
            {portal?.linked && <a className="btn sm my-portal-btn" href="#/me" title={t("بوابة الموظف", "Employee portal")}>{t("بوابتي", "My portal")}</a>}
            <AttentionBell org={org} path={path} />
            {pending > 0 && <a className="btn sm pending-btn" href="#/approvals" title={t("الاعتمادات المطلوبة مني", "Waiting for my approval")}>
              <span className="lbl">{t("بانتظار اعتمادك", "To approve")}</span> <span className="badge warn">{pending}</span></a>}
            <button className="btn ghost sm lang-btn" onClick={() => setLang(lang === "ar" ? "en" : "ar")}><span className="lbl-long">{lang === "ar" ? "English" : "العربية"}</span><span className="lbl-short">{lang === "ar" ? "EN" : "ع"}</span></button>
            <span className="muted who" style={{ fontSize: 13 }}>{session.user.email}</span>
            <button className="btn sm signout" onClick={() => { setOrg(null); auth.signOut(); }}>{t("خروج", "Sign out")}</button>
          </div>
          <div className="content">
            {Page ? <ErrorBoundary key={`${org.id}:${path}`}><CrumbCtx.Provider value={crumbs}><Page params={params} /></CrumbCtx.Provider></ErrorBoundary> : <div className="empty">{t("الصفحة غير موجودة أو لا تملك صلاحية لها", "Page not found or not permitted")}</div>}
          </div>
        </div>
        <BottomNav groups={visibleNav} path={path} t={t} menuOpen={menuOpen} onMore={() => setMenuOpen((o) => !o)} />
      </div>
      {switchOffer && <SwitchCompany offer={switchOffer} onClose={() => setSwitchOffer(null)}
        onSwitch={() => selectOrg(switchOffer.org_id).then(() => { go(switchOffer.path); setSwitchOffer(null); }).catch(toasts.notifyError)} />}
      {toasts.view}<RecoveryCodesHost /><ConfirmHost />
    </AppCtx.Provider>
  );
}

function SwitchCompany({ offer, onSwitch, onClose }) {
  const { t, lang } = useApp();
  const [busy, setBusy] = useState(false);
  const name = lang === "en" && offer.name_en ? offer.name_en : offer.name_ar;
  return (
    <Modal title={t("السجل في شركة أخرى", "Record in another company")} onClose={onClose}
      footer={<><button className="btn" onClick={onClose}>{t("البقاء هنا", "Stay here")}</button>
        <button className="btn primary" disabled={busy} onClick={() => { setBusy(true); onSwitch().finally(() => setBusy(false)); }}>
          {t("الانتقال إليها", "Switch to it")}</button></>}>
      <p>{t(`هذا السجل يتبع شركة "${name}" — الانتقال إليها؟`, `This record belongs to "${name}" — switch to it?`)}</p>
      <p className="muted">{t("سيُفتح السجل نفسه بعد التبديل.", "The same record will open after switching.")}</p>
    </Modal>
  );
}

function SetupNeeded() {
  return (
    <div className="auth">
      <div className="card" dir="rtl">
        <img className="logo-img" src="/logo.png" alt="Global Drive" />
        <div className="brand">GDXora</div>
        <p>لم يتم ربط التطبيق بقاعدة البيانات بعد.</p>
        <ol style={{ lineHeight: 1.9 }}>
          <li>أنشئ مشروعاً على Supabase وطبّق ملفات <code>supabase/migrations</code> بالترتيب.</li>
          <li>انسخ <code>.env.example</code> إلى <code>.env</code> وضع <code>VITE_SUPABASE_URL</code> و <code>VITE_SUPABASE_ANON_KEY</code>.</li>
          <li>أعد تشغيل <code>npm run dev</code>.</li>
        </ol>
        <p className="muted">التفاصيل في README.md</p>
      </div>
    </div>
  );
}

function safeStorage() {
  try { return window.localStorage; } catch { return null; }
}
