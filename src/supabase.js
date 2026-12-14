// Supabase client. The active company travels as the `x-org-id` header on
// every request; the database only honours it for members of that company.
import { createClient } from "@supabase/supabase-js";
import { getSession } from "./lib/auth.js";
import { captureAuthArrival } from "./lib/passwordSetup.js";

const env = import.meta.env;
// Self-hosted (server/index.js) hands the URL/key over at run time, so one build serves every
// install; on Vercel there is no run-time config and the build-time VITE_* / NEXT_PUBLIC_* apply.
const rt = (typeof window !== "undefined" && window.__GDX_CONFIG__) || {};
const key = rt.supabaseAnonKey || env.VITE_SUPABASE_ANON_KEY || env.VITE_SUPABASE_PUBLISHABLE_KEY
  || env.NEXT_PUBLIC_SUPABASE_ANON_KEY || env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;
// a run-time key without a URL means "Auth and REST are behind this same origin" (/auth/v1, /rest/v1)
const url = rt.supabaseUrl || (rt.supabaseAnonKey ? window.location.origin : null)
  || env.VITE_SUPABASE_URL || env.NEXT_PUBLIC_SUPABASE_URL;

let currentOrg = null;
try { currentOrg = localStorage.getItem("gdx_org") || null; } catch { /* storage blocked */ }

export function setOrg(id) {
  currentOrg = id || null;
  try { id ? localStorage.setItem("gdx_org", id) : localStorage.removeItem("gdx_org"); } catch { /* ignore */ }
}
export const getOrg = () => currentOrg;

function orgFetch(input, init = {}) {
  const headers = new Headers(init.headers || {});
  if (currentOrg) headers.set("x-org-id", currentOrg);
  return fetch(input, { ...init, headers });
}

export const configured = Boolean(url && key);
// an invite / reset-password link: read the URL before createClient() consumes and clears it, so
// the app can insist on «حدد كلمة المرور» (src/lib/passwordSetup.js)
export const authArrival = captureAuthArrival();
export const supabase = configured
  ? createClient(url, key, { global: { fetch: orgFetch }, auth: { persistSession: true } })
  : null;

/** Call an RPC and throw a readable error on failure. */
export async function rpc(fn, args) {
  const { data, error } = await supabase.rpc(fn, args);
  if (error) throw error;
  return data;
}

/** Await a query builder and throw on error. */
export async function run(query) {
  const { data, error } = await query;
  if (error) throw error;
  return data;
}

/**
 * Where api/* lives. The web app calls its own origin (""). The mobile app is served from the device
 * (https://localhost, capacitor://localhost), so its build names the server: VITE_API_BASE, else VITE_PUBLIC_URL.
 */
export function apiBase(win = typeof window !== "undefined" ? window : undefined, e = env) {
  let native = false;
  try { native = Boolean(win?.Capacitor?.isNativePlatform?.()); } catch { /* not native */ }
  if (!native) return "";
  return String(e.VITE_API_BASE || e.VITE_PUBLIC_URL || "").replace(/\/+$/, "");
}

/** call one of our serverless endpoints (api/*) as the signed-in user, in the active company; throws Error { status } */
export async function apiRequest(method, path, body) {
  const { data: { session } } = await getSession();
  const resp = await fetch(apiBase() + path, { method,
    headers: { ...(method === "GET" ? {} : { "content-type": "application/json" }), authorization: `Bearer ${session?.access_token}`, "x-org-id": getOrg() || "" },
    ...(method === "GET" ? {} : { body: JSON.stringify(body || {}) }) });
  const json = await resp.json().catch(() => ({}));
  if (!resp.ok) throw Object.assign(new Error(json.error || `HTTP ${resp.status}`), { status: resp.status });
  return json;
}

/** POST to one of our serverless endpoints (api/*) as the signed-in user, in the active company. */
export const api = (path, body) => apiRequest("POST", path, body);

/** PostgREST returns at most 1000 rows per request — page through bigger sets (e.g. a 5,000-line BOQ billing). */
export async function fetchAll(build) {
  const out = [];
  for (let from = 0; ; from += 1000) {
    const rows = await run(build().range(from, from + 999));
    out.push(...rows);
    if (rows.length < 1000) return out;
  }
}
