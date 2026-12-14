#!/usr/bin/env node
// Prints the PUBLIC Supabase settings of a deployed GDXora web app as KEY=value lines (for $GITHUB_ENV):
//   node scripts/mobile-public-config.mjs https://<your-app>
// Used by .github/workflows/android-apk.yml when the repository has no VITE_SUPABASE_* variables: the
// deployed bundle already contains the project URL and the anon (publishable) key — both public by design.
// Refuses anything that is not an anon / publishable key.
const base = String(process.argv[2] || "").replace(/\/+$/, "");
if (!/^https:\/\//.test(base)) { console.error("usage: mobile-public-config.mjs https://<deployed app>"); process.exit(1); }

const get = async (u) => {
  const r = await fetch(u, { headers: { "user-agent": "gdxora-mobile-build" } });
  if (!r.ok) throw new Error(`${u}: HTTP ${r.status}`);
  return r.text();
};

export function extractPublicConfig(js) {
  const url = (js.match(/https:\/\/[a-z0-9-]+\.supabase\.(?:co|in)\b/) || [])[0] || null;
  const role = (jwt) => { try { return JSON.parse(Buffer.from(jwt.split(".")[1], "base64url").toString("utf8")).role; } catch { return null; } };
  const jwts = js.match(/eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/g) || [];
  const key = (js.match(/sb_publishable_[A-Za-z0-9_-]+/) || [])[0] || jwts.find((j) => role(j) === "anon") || null;
  return { url, key };
}

const html = await get(`${base}/`);
const scripts = [...html.matchAll(/src="([^"]+\.js)"/g)].map((m) => new URL(m[1], `${base}/`).href);
let found = { url: null, key: null };
for (const s of scripts) {
  const c = extractPublicConfig(await get(s));
  found = { url: found.url || c.url, key: found.key || c.key };
}
if (!found.url || !found.key) { console.error(`could not find the public Supabase settings in ${base}`); process.exit(1); }
console.log(`VITE_SUPABASE_URL=${found.url}`);
console.log(`VITE_SUPABASE_ANON_KEY=${found.key}`);
