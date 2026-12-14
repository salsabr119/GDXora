import { describe, it, expect } from "vitest";
import crypto from "node:crypto";
import { punchMessage, verifySignature, validPublicKey, checkPunch } from "../api/v1/_attendance.js";

const pair = () => {
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
  return { spki: publicKey.export({ type: "spki", format: "der" }).toString("base64"), privateKey };
};
// what the app does with WebCrypto: ECDSA P-256 / SHA-256, raw r‖s signature
const sign = (privateKey, body) => crypto.sign("sha256", Buffer.from(punchMessage(body)), { key: privateKey, dsaEncoding: "ieee-p1363" }).toString("base64");

const A = pair(), B = pair();
const now = Date.parse("2026-12-14T08:00:00Z");
const device = { id: "dev-1", status: "active", public_key: A.spki };
const challenge = { device_id: "dev-1", expires_at: "2026-12-14T08:00:30Z", used_at: null };
const body = { nonce: "ab12", type: "in", lat: 24.714, lng: 46.6755, accuracy: 12, client_ts: "2026-12-14T07:59:58.000Z" };

describe("signed punches", () => {
  it("the signed text", () => expect(punchMessage(body)).toBe("ab12|in|24.714|46.6755|12|2026-12-14T07:59:58.000Z"));
  it("accepts P-256 SPKI keys only", () => {
    expect(validPublicKey(A.spki)).toBe(true);
    const rsa = crypto.generateKeyPairSync("rsa", { modulusLength: 1024 }).publicKey.export({ type: "spki", format: "der" }).toString("base64");
    expect(validPublicKey(rsa)).toBe(false);
    expect(validPublicKey("bm90IGEga2V5")).toBe(false);
  });
  it("valid signature", () => {
    const signed = { ...body, signature: sign(A.privateKey, body) };
    expect(verifySignature(A.spki, punchMessage(signed), signed.signature)).toBe(true);
    expect(checkPunch({ device, challenge, body: signed, now })).toBe(null);
  });
  it("wrong key", () => {
    const signed = { ...body, signature: sign(B.privateKey, body) };
    expect(checkPunch({ device, challenge, body: signed, now })).toEqual({ status: 401, error: "invalid signature" });
  });
  it("tampered payload (location moved after signing)", () => {
    const signed = { ...body, signature: sign(A.privateKey, body), lat: 24.8 };
    expect(checkPunch({ device, challenge, body: signed, now })).toEqual({ status: 401, error: "invalid signature" });
    const typeChanged = { ...body, signature: sign(A.privateKey, body), type: "out" };
    expect(checkPunch({ device, challenge, body: typeChanged, now })?.error).toBe("invalid signature");
  });
  it("reused nonce", () => {
    const signed = { ...body, signature: sign(A.privateKey, body) };
    expect(checkPunch({ device, challenge: { ...challenge, used_at: "2026-12-14T07:59:59Z" }, body: signed, now }))
      .toEqual({ status: 422, error: "challenge already used" });
  });
  it("expired nonce", () => {
    const signed = { ...body, signature: sign(A.privateKey, body) };
    expect(checkPunch({ device, challenge, body: signed, now: now + 61000 })).toEqual({ status: 422, error: "challenge expired" });
  });
  it("another device's nonce, an unbound device, bad input", () => {
    const signed = { ...body, signature: sign(A.privateKey, body) };
    expect(checkPunch({ device, challenge: { ...challenge, device_id: "dev-2" }, body: signed, now })?.error).toBe("unknown challenge");
    expect(checkPunch({ device: { ...device, status: "revoked" }, challenge, body: signed, now })?.status).toBe(403);
    expect(checkPunch({ device, challenge, body: { ...signed, lat: "24.7" }, now })?.error).toBe("lat must be a number");
    expect(checkPunch({ device, challenge, body: { ...signed, signature: "garbage" }, now })?.error).toBe("invalid signature");
  });
});
