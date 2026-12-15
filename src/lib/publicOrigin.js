// The public address of the web app, for links that leave the device: QR codes, e-mailed reset links.
// The mobile app runs at https://localhost / capacitor://localhost, which is never a valid link for anyone else.
const FALLBACK = "https://gd-xora.vercel.app";
const LOCAL = /^(https?|capacitor):\/\/localhost(:\d+)?$/;

/**
 * @param {{ runtime?: object, env?: object, origin?: string }} [o] injectable for tests
 * @returns {string} origin without a trailing slash
 */
export function publicOrigin({
  runtime = (typeof window !== "undefined" && window.__GDX_CONFIG__) || {},
  env = import.meta.env || {},
  origin = typeof window !== "undefined" ? window.location.origin : "",
} = {}) {
  const pick = [runtime.publicUrl, env.VITE_PUBLIC_URL, origin]
    .map((v) => String(v || "").replace(/\/+$/, ""))
    .find((v) => /^https?:\/\//.test(v) && !LOCAL.test(v));
  return pick || String(env.VITE_PUBLIC_URL || FALLBACK).replace(/\/+$/, "");
}
