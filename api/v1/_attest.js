// Platform attestation for the mobile device binding (Play Integrity on Android, App Attest on iOS) —
// verification scaffolding, OFF by default. ATTEST_MODE:
//   off      (default) the attestation field is ignored: behaviour identical to before this file existed
//   log      it is verified when the server is configured, the result is stored on the device row
//            (attendance_devices.attestation_status / attestation, 0049) and logged; nothing is refused
//   enforce  binding is refused unless the attestation verifies (fails closed when not configured)
// The nonce ties the attestation to the key being bound: base64url(SHA-256(SPKI DER of public_key)); the app
// computes the same (src/lib/punchClient.js attestNonce). See docs/MOBILE_APP.md for the setup.
//
// Configuration (Vercel / server environment — never in the repository):
//   ATTEST_ANDROID_PACKAGE            the Android application id (default sa.gdxora.app)
//   PLAY_INTEGRITY_SERVICE_ACCOUNT    JSON key of a Google Cloud service account allowed to call the Play Integrity API
//   ATTEST_IOS_APP_ID                 <Apple Team ID>.<bundle id>, e.g. ABCDE12345.sa.gdxora.app
//   APPLE_APP_ATTEST_ROOT_CA          PEM of Apple's "App Attestation Root CA" (public, from Apple's PKI page)
//   ATTEST_IOS_ALLOW_DEVELOPMENT      "1" to accept development-environment attestations (Xcode builds)
import crypto from "node:crypto";

export const ATTEST_MODES = ["off", "log", "enforce"];

export function attestMode(env = process.env) {
  const m = String(env.ATTEST_MODE || "off").trim().toLowerCase();
  return ATTEST_MODES.includes(m) ? m : "off";
}

/** base64url(SHA-256(SPKI DER)) of the public key being bound */
export function attestNonce(publicKeyB64) {
  return crypto.createHash("sha256").update(Buffer.from(String(publicKeyB64 || ""), "base64")).digest("base64url");
}

const sha256 = (b) => crypto.createHash("sha256").update(b).digest();

/* ── Android: Play Integrity ──────────────────────────────────────────── */

/**
 * Checks a decoded Play Integrity verdict (tokenPayloadExternal). Requires: our nonce and package, an app
 * recognised by Google Play, a device that meets basic device integrity, a fresh token (10 min).
 * @returns {{ ok: boolean, reasons: string[] }}
 */
export function evaluatePlayIntegrity(payload, { nonce, packageName, now = Date.now(), maxAgeMs = 10 * 60 * 1000 }) {
  const p = payload?.tokenPayloadExternal || payload || {};
  const reasons = [];
  const rd = p.requestDetails || {};
  if (rd.nonce !== nonce) reasons.push("nonce mismatch");
  if (rd.requestPackageName !== packageName) reasons.push("request package mismatch");
  const ts = Number(rd.timestampMillis);
  if (!Number.isFinite(ts) || Math.abs(now - ts) > maxAgeMs) reasons.push("stale token");
  const app = p.appIntegrity || {};
  if (app.appRecognitionVerdict !== "PLAY_RECOGNIZED") reasons.push(`app not recognised (${app.appRecognitionVerdict || "none"})`);
  if (app.packageName && app.packageName !== packageName) reasons.push("app package mismatch");
  const dev = p.deviceIntegrity?.deviceRecognitionVerdict || [];
  if (!dev.includes("MEETS_DEVICE_INTEGRITY")) reasons.push(`device integrity not met (${dev.join(",") || "none"})`);
  return { ok: reasons.length === 0, reasons };
}

/** OAuth access token for a Google service account (JWT bearer grant, RS256) */
export async function googleAccessToken(sa, { fetchImpl = fetch, now = Date.now() } = {}) {
  const iat = Math.floor(now / 1000);
  const enc = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
  const unsigned = `${enc({ alg: "RS256", typ: "JWT" })}.${enc({
    iss: sa.client_email, scope: "https://www.googleapis.com/auth/playintegrity",
    aud: sa.token_uri || "https://oauth2.googleapis.com/token", iat, exp: iat + 3600 })}`;
  const sig = crypto.sign("RSA-SHA256", Buffer.from(unsigned), sa.private_key).toString("base64url");
  const r = await fetchImpl(sa.token_uri || "https://oauth2.googleapis.com/token", {
    method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: `${unsigned}.${sig}` }).toString() });
  const j = await r.json().catch(() => ({}));
  if (!r.ok || !j.access_token) throw new Error(`google token: ${j.error || r.status}`);
  return j.access_token;
}

/** decode the token with Google and evaluate the verdict */
export async function verifyPlayIntegrity(token, { nonce, packageName, serviceAccount, fetchImpl = fetch, now = Date.now() }) {
  if (!token) return { ok: false, reasons: ["no integrity token"] };
  const access = await googleAccessToken(serviceAccount, { fetchImpl, now });
  const r = await fetchImpl(`https://playintegrity.googleapis.com/v1/${encodeURIComponent(packageName)}:decodeIntegrityToken`, {
    method: "POST", headers: { authorization: `Bearer ${access}`, "content-type": "application/json" },
    body: JSON.stringify({ integrity_token: token }) });
  const j = await r.json().catch(() => ({}));
  if (!r.ok) return { ok: false, reasons: [`decode failed (${r.status})`] };
  return evaluatePlayIntegrity(j, { nonce, packageName, now });
}

/* ── iOS: App Attest ──────────────────────────────────────────────────── */

/** minimal CBOR decoder (maps, arrays, byte/text strings, integers, simple values) — enough for App Attest */
export function cborDecode(buf) {
  const b = Buffer.from(buf);
  let i = 0;
  const arg = (ai) => {
    if (ai < 24) return ai;
    if (ai === 24) return b[i++];
    if (ai === 25) { const v = b.readUInt16BE(i); i += 2; return v; }
    if (ai === 26) { const v = b.readUInt32BE(i); i += 4; return v; }
    if (ai === 27) { const v = Number(b.readBigUInt64BE(i)); i += 8; return v; }
    throw new Error("unsupported CBOR length");
  };
  const item = () => {
    if (i >= b.length) throw new Error("truncated CBOR");
    const ib = b[i++], mt = ib >> 5, ai = ib & 31;
    if (mt === 7) {
      if (ai === 20) return false;
      if (ai === 21) return true;
      if (ai === 22 || ai === 23) return null;
      throw new Error("unsupported CBOR simple value");
    }
    const n = arg(ai);
    switch (mt) {
      case 0: return n;
      case 1: return -1 - n;
      case 2: { if (i + n > b.length) throw new Error("truncated CBOR"); const v = b.subarray(i, i + n); i += n; return Buffer.from(v); }
      case 3: { if (i + n > b.length) throw new Error("truncated CBOR"); const v = b.toString("utf8", i, i + n); i += n; return v; }
      case 4: { const a = []; for (let k = 0; k < n; k++) a.push(item()); return a; }
      case 5: { const o = {}; for (let k = 0; k < n; k++) { const key = item(); o[key] = item(); } return o; }
      case 6: return item();   // tag: ignore
      default: throw new Error("unsupported CBOR type");
    }
  };
  const v = item();
  if (i !== b.length) throw new Error("trailing CBOR bytes");
  return v;
}

/** WebAuthn-style authenticator data */
export function parseAuthData(ad) {
  const b = Buffer.from(ad);
  if (b.length < 37 + 16 + 2) throw new Error("authenticator data too short");
  const rpIdHash = b.subarray(0, 32), flags = b[32], signCount = b.readUInt32BE(33);
  const aaguid = b.subarray(37, 53);
  const idLen = b.readUInt16BE(53);
  const credentialId = b.subarray(55, 55 + idLen);
  return { rpIdHash, flags, signCount, aaguid, credentialId };
}

/** read one DER TLV at offset → { tag, start (of value), end } */
function tlv(b, at) {
  const tag = b[at];
  let len = b[at + 1], p = at + 2;
  if (len & 0x80) { const n = len & 0x7f; len = 0; for (let k = 0; k < n; k++) len = (len << 8) | b[p++]; }
  return { tag, start: p, end: p + len };
}

/** the App Attest nonce extension (OID 1.2.840.113635.100.8.2) of the credential certificate → 32 bytes or null */
export function appAttestCertNonce(certDer) {
  const b = Buffer.from(certDer);
  const oid = Buffer.from("06092a864886f763640802", "hex");
  const at = b.indexOf(oid);
  if (at < 0) return null;
  let p = at + oid.length;
  if (b[p] === 0x01) p = tlv(b, p).end;                     // critical flag
  const octet = tlv(b, p);                                   // OCTET STRING (extnValue)
  if (octet.tag !== 0x04) return null;
  const seq = tlv(b, octet.start);                           // SEQUENCE
  if (seq.tag !== 0x30) return null;
  const tagged = tlv(b, seq.start);                          // [1] EXPLICIT
  if (tagged.tag !== 0xa1) return null;
  const inner = tlv(b, tagged.start);                        // OCTET STRING (32)
  if (inner.tag !== 0x04 || inner.end - inner.start !== 32) return null;
  return b.subarray(inner.start, inner.end);
}

const AAGUID_PROD = Buffer.concat([Buffer.from("appattest"), Buffer.alloc(7)]);
const AAGUID_DEV = Buffer.from("appattestdevelop");

/**
 * Verifies an App Attest attestation object (Apple's documented steps 1–9).
 * @returns {{ ok: boolean, reasons: string[] }}
 */
export function verifyAppAttest({ attestation, keyId, nonce, appId, rootPem, allowDevelopment = false, now = new Date() }) {
  const reasons = [];
  let obj;
  try { obj = cborDecode(Buffer.from(String(attestation || ""), "base64")); } catch (e) { return { ok: false, reasons: [`bad attestation (${e.message})`] }; }
  if (obj?.fmt !== "apple-appattest") return { ok: false, reasons: ["not an apple-appattest attestation"] };
  const x5c = obj.attStmt?.x5c;
  if (!Array.isArray(x5c) || x5c.length < 2) return { ok: false, reasons: ["missing certificate chain"] };
  let cred, inter, root;
  try {
    cred = new crypto.X509Certificate(x5c[0]);
    inter = new crypto.X509Certificate(x5c[1]);
    root = new crypto.X509Certificate(rootPem);
  } catch (e) { return { ok: false, reasons: [`bad certificate (${e.message})`] }; }
  // 1. chain to Apple's App Attestation root
  if (!cred.verify(inter.publicKey) || !inter.verify(root.publicKey)) reasons.push("certificate chain does not verify");
  for (const c of [cred, inter]) if (now < new Date(c.validFrom) || now > new Date(c.validTo)) reasons.push("certificate expired or not yet valid");
  // 2–4. nonce = SHA-256(authData ‖ SHA-256(clientData)), clientData = our nonce text
  const authData = obj.authData;
  if (!Buffer.isBuffer(authData)) return { ok: false, reasons: [...reasons, "missing authenticator data"] };
  const expected = sha256(Buffer.concat([authData, sha256(Buffer.from(String(nonce), "utf8"))]));
  const certNonce = appAttestCertNonce(cred.raw);
  if (!certNonce || !certNonce.equals(expected)) reasons.push("nonce mismatch");
  // 5. key identifier = SHA-256 of the credential public key (uncompressed point)
  const kid = Buffer.from(String(keyId || ""), "base64");
  const spki = cred.publicKey.export({ type: "spki", format: "der" });
  const point = spki.subarray(spki.length - 65);
  if (!sha256(point).equals(kid)) reasons.push("key id mismatch");
  let ad;
  try { ad = parseAuthData(authData); } catch (e) { return { ok: false, reasons: [...reasons, e.message] }; }
  // 6. RP ID = SHA-256(<team id>.<bundle id>)
  if (!ad.rpIdHash.equals(sha256(Buffer.from(String(appId), "utf8")))) reasons.push("app id mismatch");
  // 7. counter 0, 8. environment, 9. credential id = key id
  if (ad.signCount !== 0) reasons.push("counter is not zero");
  if (!(ad.aaguid.equals(AAGUID_PROD) || (allowDevelopment && ad.aaguid.equals(AAGUID_DEV)))) reasons.push("wrong App Attest environment");
  if (!ad.credentialId.equals(kid)) reasons.push("credential id mismatch");
  return { ok: reasons.length === 0, reasons };
}

/* ── decision ─────────────────────────────────────────────────────────── */

/**
 * Attestation check of a device binding request.
 * @returns {{ mode, status: "off"|"missing"|"unverified"|"verified"|"failed", reasons: string[], block: boolean }}
 *   unverified = sent but the server is not configured to verify it
 */
export async function checkAttestation({ body, env = process.env, fetchImpl = fetch, now = Date.now() }) {
  const mode = attestMode(env);
  if (mode === "off") return { mode, status: "off", reasons: [], block: false };
  const att = body?.attestation;
  let status, reasons = [];
  if (!att || typeof att !== "object" || (!att.token && !att.attestation)) {
    status = "missing";
    if (att?.error) reasons.push(`client: ${String(att.error).slice(0, 200)}`);
  } else if (att.platform !== body.platform) {
    status = "failed"; reasons.push("attestation platform differs from the declared platform");
  } else {
    const nonce = attestNonce(body.public_key);
    try {
      if (att.platform === "android") {
        const raw = env.PLAY_INTEGRITY_SERVICE_ACCOUNT;
        if (!raw) { status = "unverified"; reasons.push("Play Integrity not configured"); }
        else {
          const r = await verifyPlayIntegrity(att.token, { nonce, packageName: env.ATTEST_ANDROID_PACKAGE || "sa.gdxora.app",
            serviceAccount: JSON.parse(raw), fetchImpl, now });
          status = r.ok ? "verified" : "failed"; reasons = r.reasons;
        }
      } else if (att.platform === "ios") {
        if (!env.APPLE_APP_ATTEST_ROOT_CA || !env.ATTEST_IOS_APP_ID) { status = "unverified"; reasons.push("App Attest not configured"); }
        else {
          const r = verifyAppAttest({ attestation: att.attestation, keyId: att.key_id, nonce, appId: env.ATTEST_IOS_APP_ID,
            rootPem: env.APPLE_APP_ATTEST_ROOT_CA.replace(/\\n/g, "\n"), allowDevelopment: env.ATTEST_IOS_ALLOW_DEVELOPMENT === "1", now: new Date(now) });
          status = r.ok ? "verified" : "failed"; reasons = r.reasons;
        }
      } else { status = "failed"; reasons.push("unknown attestation platform"); }
    } catch (e) {
      status = "failed"; reasons.push(`verification error: ${e.message}`);
    }
  }
  return { mode, status, reasons, block: mode === "enforce" && status !== "verified" };
}
