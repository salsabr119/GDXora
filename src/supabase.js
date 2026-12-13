// Supabase client. The active company travels as the `x-org-id` header on
// every request; the database only honours it for members of that company.
import { createClient } from "@supabase/supabase-js";

const env = import.meta.env;
const url = env.VITE_SUPABASE_URL || env.NEXT_PUBLIC_SUPABASE_URL;
const key = env.VITE_SUPABASE_ANON_KEY || env.VITE_SUPABASE_PUBLISHABLE_KEY
  || env.NEXT_PUBLIC_SUPABASE_ANON_KEY || env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;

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

/** POST to one of our serverless endpoints (api/*) as the signed-in user, in the active company. */
export async function api(path, body) {
  const { data: { session } } = await supabase.auth.getSession();
  const resp = await fetch(path, { method: "POST",
    headers: { "content-type": "application/json", authorization: `Bearer ${session?.access_token}`, "x-org-id": getOrg() || "" },
    body: JSON.stringify(body || {}) });
  const json = await resp.json().catch(() => ({}));
  if (!resp.ok) throw new Error(json.error || `HTTP ${resp.status}`);
  return json;
}

/** PostgREST returns at most 1000 rows per request — page through bigger sets (e.g. a 5,000-line BOQ billing). */
export async function fetchAll(build) {
  const out = [];
  for (let from = 0; ; from += 1000) {
    const rows = await run(build().range(from, from + 999));
    out.push(...rows);
    if (rows.length < 1000) return out;
  }
}
