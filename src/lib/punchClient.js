// Signed check-in / check-out from the mobile app — the shared flow (pure JS, unit-tested with a fake bridge).
// The native GdxPunch plugin (mobile/android … GdxPunchPlugin.java, mobile/ios … GdxPunchPlugin.swift) only
// exposes primitives: a non-exportable ECDSA P-256 key (getPublicKey / sign), a fresh location with the
// mock-location flag (getLocation), optional platform attestation (attest) and openSettings. Everything else
// is here, so Android and iOS build the signed text and talk to the server in exactly the same way.
//
// Server contract (api/v1/_router.js mobileAttendance, api/v1/_attendance.js):
//   GET  /api/v1/mobile/attendance/device     → { data: null | { status, public_key, registered_at } }
//        (servers before this route answer 405: the client then binds by trying, and a 401 on the punch
//         means "bound to another device")
//   POST /api/v1/mobile/attendance/device     { public_key, platform, label, attestation? } → { data: { device_id, status } }
//   POST /api/v1/mobile/attendance/challenge  → { data: { nonce, expires_at } }   single use, 60 s
//   POST /api/v1/mobile/attendance/punch      { nonce, type, lat, lng, accuracy, client_ts, mock, signature }
// signature = ECDSA P-256 / SHA-256, IEEE-P1363 (r‖s, 64 bytes), base64, over punchMessage(body) — the server
// formats each value with String(), so the client signs String() of exactly the numbers it sends.

export const PUNCH_API = "/api/v1/mobile/attendance";

/** the exact text the device signs — byte-for-byte the server's punchMessage() (api/v1/_attendance.js) */
export function punchMessage({ nonce, type, lat, lng, accuracy, client_ts }) {
  return [nonce, type, lat, lng, accuracy, client_ts].map((v) => (v === null || v === undefined ? "" : String(v))).join("|");
}

/* ── bytes ─────────────────────────────────────────────────────────────── */
export function b64ToBytes(b64) {
  const s = atob(String(b64 || "").replace(/-/g, "+").replace(/_/g, "/").replace(/\s/g, ""));
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
  return out;
}
export function bytesToB64(bytes) {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}
export const bytesToB64url = (bytes) => bytesToB64(bytes).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

/** ASN.1 DER ECDSA signature (SEQUENCE { INTEGER r, INTEGER s }) → IEEE-P1363 r‖s (each `size` bytes) */
export function derToP1363(der, size = 32) {
  const b = der instanceof Uint8Array ? der : Uint8Array.from(der);
  let i = 0;
  const len = () => {
    let l = b[i++];
    if (l & 0x80) {
      const n = l & 0x7f;
      if (n < 1 || n > 2) throw new Error("bad DER length");
      l = 0;
      for (let k = 0; k < n; k++) l = (l << 8) | b[i++];
    }
    return l;
  };
  if (b[i++] !== 0x30) throw new Error("not a DER ECDSA signature");
  const total = len();
  if (i + total !== b.length) throw new Error("bad DER signature length");
  const int = () => {
    if (b[i++] !== 0x02) throw new Error("bad DER integer");
    const l = len();
    let v = b.subarray(i, i + l);
    i += l;
    while (v.length > 1 && v[0] === 0) v = v.subarray(1);     // drop the sign padding
    if (v.length > size) throw new Error("DER integer too long");
    const out = new Uint8Array(size);
    out.set(v, size - v.length);
    return out;
  };
  const r = int(), s = int();
  if (i !== b.length) throw new Error("trailing bytes in DER signature");
  const out = new Uint8Array(size * 2);
  out.set(r, 0);
  out.set(s, size);
  return out;
}

/** native { signature, format } → base64 P1363 (what the server verifies) */
export function toP1363Base64(signature, format) {
  const bytes = b64ToBytes(signature);
  if (format === "p1363" || (!format && bytes.length === 64)) {
    if (bytes.length !== 64) throw new Error("P1363 signature must be 64 bytes");
    return bytesToB64(bytes);
  }
  return bytesToB64(derToP1363(bytes));
}

/** SHA-256 in plain JS (the WebView's crypto.subtle is not available in every native scheme) */
export function sha256(data) {
  const m = typeof data === "string" ? new TextEncoder().encode(data) : Uint8Array.from(data);
  const K = new Uint32Array([
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]);
  const H = new Uint32Array([0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]);
  const bitLen = m.length * 8;
  const padded = new Uint8Array(((m.length + 9 + 63) >> 6) << 6);
  padded.set(m);
  padded[m.length] = 0x80;
  const dv = new DataView(padded.buffer);
  dv.setUint32(padded.length - 8, Math.floor(bitLen / 2 ** 32));
  dv.setUint32(padded.length - 4, bitLen >>> 0);
  const w = new Uint32Array(64);
  const rotr = (x, n) => (x >>> n) | (x << (32 - n));
  for (let off = 0; off < padded.length; off += 64) {
    for (let t = 0; t < 16; t++) w[t] = dv.getUint32(off + t * 4);
    for (let t = 16; t < 64; t++) {
      const s0 = rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ (w[t - 15] >>> 3);
      const s1 = rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ (w[t - 2] >>> 10);
      w[t] = (w[t - 16] + s0 + w[t - 7] + s1) >>> 0;
    }
    let [a, b, c, d, e, f, g, h] = H;
    for (let t = 0; t < 64; t++) {
      const t1 = (h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + K[t] + w[t]) >>> 0;
      const t2 = ((rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c))) >>> 0;
      h = g; g = f; f = e; e = (d + t1) >>> 0; d = c; c = b; b = a; a = (t1 + t2) >>> 0;
    }
    H[0] += a; H[1] += b; H[2] += c; H[3] += d; H[4] += e; H[5] += f; H[6] += g; H[7] += h;
  }
  const out = new Uint8Array(32);
  const ov = new DataView(out.buffer);
  H.forEach((v, i) => ov.setUint32(i * 4, v));
  return out;
}

/** nonce that ties a Play Integrity token / App Attest attestation to the key being bound:
 *  base64url(SHA-256(SPKI DER)) — the server recomputes it from public_key (api/v1/_attest.js attestNonce) */
export const attestNonce = (publicKeyB64) => bytesToB64url(sha256(b64ToBytes(publicKeyB64)));

/** coordinates to 7 decimals (~1 cm), accuracy to 0.1 m — sent and signed as these exact numbers */
export const roundTo = (v, digits) => Number(Number(v).toFixed(digits));

/* ── errors ────────────────────────────────────────────────────────────── */
export const PUNCH_ERRORS = {
  bound_elsewhere: ["هذا الحساب مربوط بجهاز آخر — اطلب من الإدارة فك الربط", "This account is bound to another device — ask the administrator to unbind it"],
  pending_approval: ["تم ربط جهازك وهو بانتظار اعتماد الإدارة — حاول بعد الاعتماد", "Your device is bound and waiting for the administrator's approval"],
  not_native: ["تسجيل الحضور متاح من تطبيق الجوال فقط", "Check-in is available in the mobile app only"],
  old_app: ["هذه النسخة من التطبيق لا تدعم البصمة — حدّث التطبيق", "This app version cannot punch — update the app"],
  location_denied: ["لم يُسمح للتطبيق بالوصول إلى الموقع. فعّل إذن الموقع للتطبيق من الإعدادات ثم أعد المحاولة", "Location permission was denied. Allow location for the app in Settings, then try again"],
  location_precise_denied: ["يلزم «الموقع الدقيق» لتسجيل الحضور. فعّله للتطبيق من الإعدادات", "Precise location is required. Turn it on for the app in Settings"],
  location_off: ["خدمات الموقع مغلقة في الجهاز — شغّلها ثم أعد المحاولة", "Location services are off — turn them on and try again"],
  location_timeout: ["تعذّر تحديد موقعك في الوقت المحدد — اقترب من مكان مكشوف وأعد المحاولة", "Could not get your location in time — move to an open spot and try again"],
  location_unavailable: ["تعذّر تحديد موقعك — أعد المحاولة", "Could not get your location — try again"],
  key_error: ["تعذّر إنشاء مفتاح الجهاز الآمن", "Could not create the secure device key"],
  mock_location: ["تم اكتشاف موقع وهمي — أوقف تطبيقات تغيير الموقع ثم أعد المحاولة", "Mock location detected — turn off location-spoofing apps and try again"],
  outside_site: ["أنت خارج نطاق مواقع العمل المسموح بها", "You are outside the allowed work sites"],
  low_accuracy: ["دقة الموقع ضعيفة — انتظر قليلاً في مكان مكشوف وأعد المحاولة", "Location accuracy is too low — wait a moment in an open spot and try again"],
  duplicate: ["سُجّلت بصمة قبل قليل", "A punch was just recorded"],
  no_site: ["لم يُحدَّد لك موقع عمل — راجع الموارد البشرية", "No work site is set up for you — contact HR"],
  network: ["تعذّر الاتصال بالخادم — تحقق من الإنترنت", "Could not reach the server — check your connection"],
};

export class PunchError extends Error {
  constructor(code, detail) {
    super(detail || (PUNCH_ERRORS[code] || [])[1] || code);
    this.code = code;
    this.detail = detail || null;
  }
}

/** a readable bilingual message for any error thrown by the flow */
export function punchErrorText(err, lang = "ar") {
  const pick = (pair) => (lang === "en" ? pair[1] : pair[0]);
  if (err?.code && PUNCH_ERRORS[err.code]) {
    const base = pick(PUNCH_ERRORS[err.code]);
    return err.code === "outside_site" && err.detail ? `${base} (${err.detail})` : base;
  }
  return err?.message || String(err);
}

/** a server refusal (punch / register) → PunchError with a known code where we recognise it */
export function classifyServerError(message) {
  const m = String(message || "");
  if (/already bound to another device/i.test(m)) return new PunchError("bound_elsewhere");
  if (/waiting for approval/i.test(m)) return new PunchError("pending_approval");
  if (/mock location/i.test(m)) return new PunchError("mock_location");
  if (/outside the allowed work sites/i.test(m)) return new PunchError("outside_site", (m.match(/\((.*)\)/) || [])[1]);
  if (/accuracy too low/i.test(m)) return new PunchError("low_accuracy");
  if (/duplicate punch/i.test(m)) return new PunchError("duplicate");
  if (/no work site/i.test(m)) return new PunchError("no_site");
  return new PunchError("server", m);
}

/* ── the flow ──────────────────────────────────────────────────────────── */
/**
 * @param bridge   the GdxPunch plugin (or a fake in tests)
 * @param request  async (method, path, body?) → parsed JSON; throws Error { status, message } on HTTP errors
 * @param now      () => Date
 */
export function createPunchClient({ bridge, request, now = () => new Date(), locationTimeout = 20000 }) {
  const call = async (method, path, body) => {
    try {
      return await request(method, `${PUNCH_API}/${path}`, body);
    } catch (e) {
      if (e instanceof PunchError) throw e;
      if (!e?.status) throw new PunchError("network", e?.message);
      throw classifyServerError(e.message);
    }
  };
  const native = async (fn, args) => {
    if (!bridge || typeof bridge[fn] !== "function") throw new PunchError(bridge ? "old_app" : "not_native");
    try {
      return await bridge[fn](args || {});
    } catch (e) {
      throw PUNCH_ERRORS[e?.code] ? new PunchError(e.code) : e;
    }
  };

  /** optional attestation for the binding (null when the build has it off or the platform cannot) */
  async function attestation(publicKey) {
    try {
      const st = await native("status");
      if (!st?.attestation || typeof bridge.attest !== "function") return null;
      const r = await bridge.attest({ nonce: attestNonce(publicKey) });
      if (!r || r.skipped) return null;
      return r.platform === "android" ? { platform: "android", token: r.token } : { platform: "ios", key_id: r.keyId, attestation: r.attestation };
    } catch (e) {
      return { platform: null, error: String(e?.message || e).slice(0, 200) };   // the server decides (ATTEST_MODE)
    }
  }

  /** local key + server binding: { platform, publicKey, hardwareBacked, server: null|{status,…}, bound, sameDevice } */
  async function status() {
    const st = await native("status");
    const { publicKey, hardwareBacked } = await native("getPublicKey");
    let server, known = true;
    try {
      ({ data: server } = await request("GET", `${PUNCH_API}/device`));
    } catch (e) {
      // a server older than the GET route (405 / 404): binding unknown until we try (see ensureBound / punch)
      if (e?.status === 405 || e?.status === 404) known = false;
      else if (!e?.status) throw new PunchError("network", e?.message);
      else throw classifyServerError(e.message);
    }
    return {
      platform: st.platform, label: st.label || null, publicKey, hardwareBacked: Boolean(hardwareBacked),
      locationPermission: st.locationPermission || null, server: server || null, known,
      bound: Boolean(server), sameDevice: Boolean(server && sameKey(server.public_key, publicKey)),
    };
  }

  /** make sure this device's key is the account's active device (registers it once) */
  async function ensureBound() {
    const s = await status();
    if (!s.known) {
      // older server: try to bind; "already bound" may be this phone or another one — the signature decides
      try {
        const { data } = await call("POST", "device", { public_key: s.publicKey, platform: s.platform, label: s.label });
        if (data?.status === "pending") throw new PunchError("pending_approval");
      } catch (e) {
        if (e?.code !== "bound_elsewhere") throw e;
      }
      return { ...s, unverifiedBinding: true };
    }
    if (s.server && !s.sameDevice) throw new PunchError("bound_elsewhere");
    if (!s.server) {
      const att = await attestation(s.publicKey);
      const { data } = await call("POST", "device", {
        public_key: s.publicKey, platform: s.platform, label: s.label,
        ...(att ? { attestation: att } : {}),
      });
      if (data?.status === "pending") throw new PunchError("pending_approval");
      return { ...s, bound: true, sameDevice: true, server: { status: data?.status || "active", public_key: s.publicKey } };
    }
    if (s.server.status === "pending") throw new PunchError("pending_approval");
    return s;
  }

  /** check in (type "in") or out ("out"): bind → location → challenge → sign → punch; returns the server result */
  async function punch({ type }) {
    if (type !== "in" && type !== "out") throw new Error("type must be in or out");
    const bound = await ensureBound();
    const loc = await native("getLocation", { timeout: locationTimeout });
    const lat = roundTo(loc.lat, 7), lng = roundTo(loc.lng, 7), accuracy = roundTo(loc.accuracy, 1);
    if (![lat, lng, accuracy].every(Number.isFinite)) throw new PunchError("location_unavailable");
    const { data: ch } = await call("POST", "challenge", {});
    const body = { nonce: ch.nonce, type, lat, lng, accuracy, client_ts: now().toISOString(), mock: Boolean(loc.mock) };
    const sig = await native("sign", { message: punchMessage(body) });
    body.signature = toP1363Base64(sig.signature, sig.format);
    try {
      const { data } = await request("POST", `${PUNCH_API}/punch`, body);
      return data;
    } catch (e) {
      if (!e?.status) throw new PunchError("network", e?.message);
      // our key is not the account's device (only possible when the binding could not be checked first)
      if (bound.unverifiedBinding && e.status === 401) throw new PunchError("bound_elsewhere");
      if (/waiting for approval/i.test(e.message || "") || (bound.unverifiedBinding && /not registered or not active/i.test(e.message || ""))) throw new PunchError("pending_approval");
      throw classifyServerError(e.message);
    }
  }

  return { status, ensureBound, punch, attestation };
}

/** same base64 key, ignoring line breaks / spaces (the database stores it wrapped at 76 characters) */
export function sameKey(a, b) {
  const n = (k) => String(k || "").replace(/\s+/g, "");
  return Boolean(n(a)) && n(a) === n(b);
}

/** the GdxPunch plugin inside the native shell (null on the web) */
export function nativePunchBridge(win = typeof window !== "undefined" ? window : undefined) {
  const cap = win?.Capacitor;
  if (!cap?.isNativePlatform?.()) return null;
  return cap.Plugins?.GdxPunch || (typeof cap.registerPlugin === "function" ? cap.registerPlugin("GdxPunch") : null);
}
