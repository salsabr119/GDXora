// Signed mobile punches (server side). The app keeps an ECDSA P-256 key pair on the device (private key
// non-extractable: WebCrypto / IndexedDB in the PWA, Keystore / Secure Enclave in the native app) and registers
// the public key once (one bound device per user). Every punch:
//   1. POST /api/v1/mobile/attendance/challenge → { nonce, expires_at }   (single use, 60 s, bound to user + device)
//   2. the app signs  nonce|type|lat|lng|accuracy|client_ts  (SHA-256, IEEE-P1363 signature = WebCrypto's format)
//   3. POST /api/v1/mobile/attendance/punch { nonce, type, lat, lng, accuracy, client_ts, mock?, signature }
// The signature is verified here with node:crypto (Postgres/pgcrypto has no ECDSA verification); the
// service-role-only SQL function attendance_punch() then consumes the nonce atomically and applies the
// geofence, accuracy, duplicate, clock-skew, impossible-travel and mock-location rules (0046). The punch
// time is the server's. Auth is the signed-in user's session (requireMember), never an API key.
import crypto from "node:crypto";

/** the exact text the device signs */
export function punchMessage({ nonce, type, lat, lng, accuracy, client_ts }) {
  return [nonce, type, lat, lng, accuracy, client_ts].map((v) => (v === null || v === undefined ? "" : String(v))).join("|");
}

/** is this a base64 SPKI ECDSA P-256 public key? */
export function validPublicKey(b64) {
  try {
    const key = crypto.createPublicKey({ key: Buffer.from(String(b64 || ""), "base64"), format: "der", type: "spki" });
    return key.asymmetricKeyType === "ec" && key.asymmetricKeyDetails?.namedCurve === "prime256v1";
  } catch {
    return false;
  }
}

/** ECDSA P-256 / SHA-256 signature (base64, IEEE-P1363 r‖s) over message by the base64 SPKI public key */
export function verifySignature(publicKeyB64, message, signatureB64) {
  try {
    const key = crypto.createPublicKey({ key: Buffer.from(publicKeyB64, "base64"), format: "der", type: "spki" });
    return crypto.verify("sha256", Buffer.from(message, "utf8"), { key, dsaEncoding: "ieee-p1363" }, Buffer.from(String(signatureB64 || ""), "base64"));
  } catch {
    return false;
  }
}

/**
 * Checks before the database call (the database re-checks the nonce atomically).
 * @param device    the user's bound device { id, public_key, status }
 * @param challenge the stored challenge of that nonce { device_id, expires_at, used_at } or null
 * @returns null when fine, else { status, error }
 */
export function checkPunch({ device, challenge, body, now = Date.now() }) {
  if (!device || device.status !== "active") return { status: 403, error: "device not registered or not active" };
  if (!body || typeof body.nonce !== "string" || !body.nonce) return { status: 400, error: "nonce is required" };
  if (!["in", "out"].includes(body.type)) return { status: 400, error: "type must be in or out" };
  for (const k of ["lat", "lng", "accuracy"]) if (typeof body[k] !== "number" || !Number.isFinite(body[k])) return { status: 400, error: `${k} must be a number` };
  if (!challenge || challenge.device_id !== device.id) return { status: 422, error: "unknown challenge" };
  if (challenge.used_at) return { status: 422, error: "challenge already used" };
  if (Date.parse(challenge.expires_at) < now) return { status: 422, error: "challenge expired" };
  if (!verifySignature(device.public_key, punchMessage(body), body.signature)) return { status: 401, error: "invalid signature" };
  return null;
}
