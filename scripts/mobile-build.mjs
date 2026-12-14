#!/usr/bin/env node
// Build the web app for the mobile shell and copy it into the native projects:
//   npm run mobile:build            → vite build --mode mobile, then `cap sync` (android + ios)
//   npm run mobile:build -- android → only Android
// The bundle lives inside the app (no remote URL). Configuration comes from the environment or `.env.mobile`
// (git-ignored): VITE_SUPABASE_URL, VITE_SUPABASE_ANON_KEY (public anon / publishable key) and
// VITE_PUBLIC_URL (the deployed web app; the app calls its /api). Never a service-role / secret key.
import { spawnSync } from "node:child_process";
import { loadEnv } from "vite";

const env = { ...loadEnv("mobile", process.cwd(), ["VITE_", "NEXT_PUBLIC_"]), ...process.env };
const pick = (...k) => k.map((x) => env[x]).find(Boolean);
const url = pick("VITE_SUPABASE_URL", "NEXT_PUBLIC_SUPABASE_URL");
const key = pick("VITE_SUPABASE_ANON_KEY", "VITE_SUPABASE_PUBLISHABLE_KEY", "NEXT_PUBLIC_SUPABASE_ANON_KEY", "NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY");
const api = pick("VITE_API_BASE", "VITE_PUBLIC_URL");

/** refuse a secret key: the bundle is public (anyone can unzip an APK) */
function isSecretKey(k) {
  const s = String(k || "");
  if (s.startsWith("sb_secret_")) return true;
  try { return JSON.parse(Buffer.from(s.split(".")[1], "base64url").toString("utf8")).role === "service_role"; } catch { return false; }
}

const problems = [];
if (!url) problems.push("VITE_SUPABASE_URL is not set");
if (!key) problems.push("VITE_SUPABASE_ANON_KEY is not set");
if (isSecretKey(key)) problems.push("the Supabase key is a SERVICE-ROLE / SECRET key — use the public anon (publishable) key");
if (!api) problems.push("VITE_PUBLIC_URL (or VITE_API_BASE) is not set — the app needs the server address for /api");
else if (!/^https:\/\//.test(api)) problems.push(`VITE_PUBLIC_URL must be https:// (got ${api})`);
if (problems.length) {
  console.error(`mobile build refused:\n  - ${problems.join("\n  - ")}\nSet them in the environment or in .env.mobile (see docs/MOBILE_APP.md).`);
  process.exit(1);
}

const run = (cmd, args) => {
  const r = spawnSync(cmd, args, { stdio: "inherit", shell: process.platform === "win32", env: { ...process.env } });
  if (r.status !== 0) process.exit(r.status ?? 1);
};
run("npx", ["vite", "build", "--mode", "mobile"]);
run("npx", ["cap", "sync", ...process.argv.slice(2)]);
console.log(`✓ mobile bundle built for ${api} and copied into the native project(s)`);
