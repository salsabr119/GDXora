// Vercel catch-all → /api/v1/*
import { send } from "../_lib.js";
import { route } from "./_router.js";

export default async function handler(req, res) {
  res.setHeader("Access-Control-Allow-Origin", "*");
  res.setHeader("Access-Control-Allow-Headers", "Authorization, Content-Type, x-org-id");
  res.setHeader("Access-Control-Allow-Methods", "GET, POST, OPTIONS");
  if (req.method === "OPTIONS") { res.statusCode = 204; return res.end(); }
  // Vercel (non-Next projects) does not match [...path] for more than one segment, so vercel.json
  // rewrites /api/v1/* to /api/v1?__p=<path> (api/v1/index.js re-exports this handler). Restore the
  // original URL so the router sees the same path and query as on the Node server.
  const url = new URL(req.url, "http://x");
  const rewritten = url.searchParams.get("__p");
  if (rewritten !== null) {
    url.searchParams.delete("__p");
    req.url = `/api/v1/${rewritten.replace(/^\/+/, "")}${url.search}`;
  }
  const path = new URL(req.url, "http://x").pathname.replace(/^\/api\/v1\/?/, "");
  const segments = path.split("/").filter(Boolean).map(decodeURIComponent);
  try {
    await route(req, res, segments);
  } catch (e) {
    const status = e.status || 500;
    if (status >= 500) console.error(e);
    send(res, status, { error: status >= 500 ? "internal error" : e.message });
  }
}
