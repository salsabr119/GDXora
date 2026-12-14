// Mobile punch flow (src/lib/punchClient.js): the exact signed text, DER → P1363, SHA-256, and the whole flow
// against a fake native bridge that signs like Android / iOS (DER) and a fake server that uses the REAL
// verifier (api/v1/_attendance.js checkPunch) on the JSON the app sends.
import { describe, it, expect } from "vitest";
import crypto from "node:crypto";
import {
  punchMessage, derToP1363, toP1363Base64, sha256, attestNonce, createPunchClient, punchErrorText, PunchError,
  classifyServerError, nativePunchBridge, roundTo, b64ToBytes, bytesToB64,
} from "../src/lib/punchClient.js";
import { punchMessage as serverMessage, checkPunch, verifySignature } from "../api/v1/_attendance.js";
import { attestNonce as serverNonce } from "../api/v1/_attest.js";
import { backAction } from "../src/lib/nativeNav.js";
import { apiBase } from "../src/supabase.js";

const spki = (kp) => kp.publicKey.export({ type: "spki", format: "der" }).toString("base64");

describe("signed text and signature format", () => {
  it("punchMessage is byte-for-byte the server's, also after a JSON round trip of the body", () => {
    const cases = [
      { nonce: "ab12", type: "in", lat: 24.7136, lng: 46.6753, accuracy: 12, client_ts: "2026-12-14T05:00:00.000Z" },
      { nonce: "x", type: "out", lat: -0.0000001, lng: 1e-7, accuracy: 3.5, client_ts: "2026-01-01T00:00:00Z" },
      { nonce: "n", type: "in", lat: 21.4858123, lng: 39.1925, accuracy: 0.1, client_ts: null },
      { nonce: "n", type: "in", lat: 24.1234567, lng: 46.7654321, accuracy: 15.7, client_ts: undefined },
    ];
    for (const c of cases) {
      const wire = JSON.parse(JSON.stringify(c));
      expect(punchMessage(c)).toBe(serverMessage(c));
      expect(punchMessage(c)).toBe(serverMessage(wire));
    }
    expect(punchMessage(cases[0])).toBe("ab12|in|24.7136|46.6753|12|2026-12-14T05:00:00.000Z");
  });

  it("roundTo keeps numbers that stringify the same after JSON", () => {
    for (const v of [24.71360004, 46.675312345678, 12.300000190734863, -0.00000004]) {
      const r = roundTo(v, 7);
      expect(String(JSON.parse(JSON.stringify(r)))).toBe(String(r));
    }
    expect(roundTo(12.300000190734863, 1)).toBe(12.3);
  });

  it("DER (Android Keystore / iOS Secure Enclave) → IEEE-P1363 verifies with the server", () => {
    const kp = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
    let sawPadded = false;
    for (let i = 0; i < 300; i++) {
      const msg = `n${i}|in|24.7|46.6|10|2026-12-14T05:00:00.000Z`;
      const der = crypto.sign("sha256", Buffer.from(msg), { key: kp.privateKey, dsaEncoding: "der" });
      const rLen = der[3];
      if (rLen === 33) sawPadded = true;
      const p1363 = derToP1363(der);
      expect(p1363.length).toBe(64);
      expect(verifySignature(spki(kp), msg, bytesToB64(p1363))).toBe(true);
      expect(toP1363Base64(der.toString("base64"), "der")).toBe(bytesToB64(p1363));
    }
    expect(sawPadded).toBe(true);    // a 33-byte r (leading 0x00) happens about half the time
  });

  it("short integers are left-padded; P1363 passes through; garbage is refused", () => {
    // SEQUENCE { INTEGER 0x01, INTEGER 0x00 0x80 }
    const der = Uint8Array.from([0x30, 0x07, 0x02, 0x01, 0x01, 0x02, 0x02, 0x00, 0x80]);
    const out = derToP1363(der);
    expect(out[31]).toBe(1);
    expect(out[63]).toBe(0x80);
    expect(out.slice(0, 31).every((b) => b === 0)).toBe(true);
    const raw = bytesToB64(new Uint8Array(64).fill(7));
    expect(toP1363Base64(raw, "p1363")).toBe(raw);
    expect(() => derToP1363(Uint8Array.from([0x31, 0x00]))).toThrow();
    expect(() => derToP1363(Uint8Array.from([0x30, 0x05, 0x02, 0x01, 0x01]))).toThrow();
  });

  it("sha256 matches node:crypto; the attestation nonce matches the server's", () => {
    for (const n of [0, 1, 55, 56, 63, 64, 65, 119, 1000]) {
      const data = crypto.randomBytes(n);
      expect(Buffer.from(sha256(data)).toString("hex")).toBe(crypto.createHash("sha256").update(data).digest("hex"));
    }
    expect(Buffer.from(sha256("abc")).toString("hex")).toBe("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    const kp = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
    expect(attestNonce(spki(kp))).toBe(serverNonce(spki(kp)));
    expect(b64ToBytes(spki(kp)).length).toBe(91);
  });
});

/* ── fakes ─────────────────────────────────────────────────────────────── */
function fakeBridge({ platform = "android", location = { lat: 24.71401234567, lng: 46.67551234567, accuracy: 11.40000057220459, mock: false }, locationError, attestation = false } = {}) {
  const kp = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
  const calls = [];
  return {
    kp, calls,
    async status() { calls.push("status"); return { platform, hasKey: true, locationPermission: "granted", attestation, label: "Test phone" }; },
    async getPublicKey() { calls.push("getPublicKey"); return { publicKey: spki(kp), created: false, hardwareBacked: true }; },
    async getLocation(o) { calls.push(["getLocation", o]); if (locationError) throw Object.assign(new Error("denied"), { code: locationError }); return location; },
    async sign({ message }) { calls.push(["sign", message]); return { signature: crypto.sign("sha256", Buffer.from(message, "utf8"), { key: kp.privateKey, dsaEncoding: "der" }).toString("base64"), format: "der" }; },
    async attest({ nonce }) { calls.push(["attest", nonce]); return { platform, token: `token-for-${nonce}` }; },
  };
}

/** a server with one user: in-memory device + challenges, the real checkPunch on the wire body */
function fakeServer({ device = null, registerStatus = "active", legacy = false } = {}) {
  const state = { device, challenges: new Map(), punches: [], requests: [] };
  async function request(method, path, body) {
    const wire = body === undefined ? undefined : JSON.parse(JSON.stringify(body));   // what readJson() sees
    state.requests.push({ method, path, body: wire });
    const fail = (status, error) => { throw Object.assign(new Error(error), { status }); };
    const action = path.split("/").pop();
    if (legacy && method === "GET") fail(405, "method not allowed");   // before GET /device existed
    if (method === "GET" && action === "device") return { data: state.device && { status: state.device.status, public_key: state.device.public_key } };
    if (action === "device") {
      if (state.device) fail(422, "this account is already bound to another device — ask the administrator to unbind it");
      state.device = { id: "dev-1", public_key: wire.public_key, status: registerStatus, platform: wire.platform };
      return { data: { device_id: "dev-1", status: registerStatus } };
    }
    if (action === "challenge") {
      if (!state.device || state.device.status !== "active") fail(403, "device not registered");
      const nonce = crypto.randomBytes(24).toString("hex");
      state.challenges.set(nonce, { device_id: state.device.id, expires_at: new Date(Date.now() + 60000).toISOString(), used_at: null });
      return { data: { nonce, expires_at: "" } };
    }
    if (action === "punch") {
      const bad = checkPunch({ device: state.device, challenge: state.challenges.get(wire.nonce) || null, body: wire });
      if (bad) fail(bad.status, bad.error);
      state.challenges.get(wire.nonce).used_at = new Date().toISOString();
      state.punches.push(wire);
      return { data: { ok: true, status: wire.mock ? "flagged" : "ok", site: "Test site", punched_at: new Date().toISOString() } };
    }
    fail(404, "no route");
  }
  return { state, request };
}

describe("punch flow (fake bridge, real server verifier)", () => {
  it("first punch binds the device, then signs exactly what it sends — accepted by checkPunch", async () => {
    const bridge = fakeBridge();
    const srv = fakeServer();
    const client = createPunchClient({ bridge, request: srv.request, now: () => new Date("2026-12-14T05:00:00.000Z") });
    const r = await client.punch({ type: "in" });
    expect(r.ok).toBe(true);
    expect(srv.state.device.public_key).toBe(spki(bridge.kp));
    expect(srv.state.device.platform).toBe("android");
    const reg = srv.state.requests.find((q) => q.method === "POST" && q.path.endsWith("/device"));
    expect(reg.body).toEqual({ public_key: spki(bridge.kp), platform: "android", label: "Test phone" });   // no attestation field when off
    const p = srv.state.punches[0];
    expect(p).toMatchObject({ type: "in", lat: 24.7140123, lng: 46.6755123, accuracy: 11.4, client_ts: "2026-12-14T05:00:00.000Z", mock: false });
    const signed = bridge.calls.find((c) => c[0] === "sign")[1];
    expect(signed).toBe(`${p.nonce}|in|24.7140123|46.6755123|11.4|2026-12-14T05:00:00.000Z`);
    expect(verifySignature(spki(bridge.kp), serverMessage(p), p.signature)).toBe(true);
    expect(Buffer.from(p.signature, "base64").length).toBe(64);
    expect(bridge.calls.find((c) => c[0] === "getLocation")[1]).toEqual({ timeout: 20000 });
  });

  it("second punch reuses the binding (no new registration); iOS works the same", async () => {
    const bridge = fakeBridge({ platform: "ios" });
    const srv = fakeServer();
    const client = createPunchClient({ bridge, request: srv.request });
    await client.punch({ type: "in" });
    await client.punch({ type: "out" });
    expect(srv.state.requests.filter((q) => q.method === "POST" && q.path.endsWith("/device")).length).toBe(1);
    expect(srv.state.punches.map((p) => p.type)).toEqual(["in", "out"]);
    expect(srv.state.device.platform).toBe("ios");
  });

  it("the mock-location flag is sent (the server decides: reject or flag)", async () => {
    const bridge = fakeBridge({ location: { lat: 24.7, lng: 46.6, accuracy: 5, mock: true } });
    const srv = fakeServer();
    const r = await createPunchClient({ bridge, request: srv.request }).punch({ type: "in" });
    expect(srv.state.punches[0].mock).toBe(true);
    expect(r.status).toBe("flagged");
  });

  it("the same phone with its key stored wrapped (Postgres base64, 76 chars per line) punches again", async () => {
    const bridge = fakeBridge();
    const wrapped = spki(bridge.kp).replace(/(.{76})/g, "$1\n");
    expect(wrapped).toContain("\n");
    const srv = fakeServer({ device: { id: "d1", public_key: wrapped, status: "active" } });
    const r = await createPunchClient({ bridge, request: srv.request }).punch({ type: "in" });
    expect(r.ok).toBe(true);
    expect(srv.state.requests.some((q) => q.method === "POST" && q.path.endsWith("/device"))).toBe(false);   // no re-registration
  });

  it("bound to another device → the bilingual message, nothing signed", async () => {
    const other = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
    const bridge = fakeBridge();
    const srv = fakeServer({ device: { id: "d0", public_key: spki(other), status: "active" } });
    const err = await createPunchClient({ bridge, request: srv.request }).punch({ type: "in" }).catch((e) => e);
    expect(err).toBeInstanceOf(PunchError);
    expect(err.code).toBe("bound_elsewhere");
    expect(punchErrorText(err, "ar")).toBe("هذا الحساب مربوط بجهاز آخر — اطلب من الإدارة فك الربط");
    expect(punchErrorText(err, "en")).toMatch(/bound to another device/);
    expect(bridge.calls.some((c) => c[0] === "sign" || c[0] === "getLocation")).toBe(false);
  });

  it("a registration race answered with 'already bound' maps to the same error", () => {
    expect(classifyServerError("this account is already bound to another device — ask the administrator to unbind it (…)").code).toBe("bound_elsewhere");
    expect(classifyServerError("outside the allowed work sites (1820 m from موقع)").detail).toBe("1820 m from موقع");
    expect(classifyServerError("mock location detected").code).toBe("mock_location");
    expect(classifyServerError("something else").code).toBe("server");
  });

  it("approval mode: the device is registered but punching waits", async () => {
    const bridge = fakeBridge();
    const srv = fakeServer({ registerStatus: "pending" });
    const client = createPunchClient({ bridge, request: srv.request });
    expect((await client.punch({ type: "in" }).catch((e) => e)).code).toBe("pending_approval");
    expect((await client.punch({ type: "in" }).catch((e) => e)).code).toBe("pending_approval");   // second time: from GET
    expect(srv.state.requests.filter((q) => q.path.endsWith("/challenge")).length).toBe(0);
  });

  it("location permission denied → friendly error with the settings hint; network errors are named", async () => {
    const srv = fakeServer();
    const e1 = await createPunchClient({ bridge: fakeBridge({ locationError: "location_denied" }), request: srv.request }).punch({ type: "in" }).catch((e) => e);
    expect(e1.code).toBe("location_denied");
    expect(punchErrorText(e1, "ar")).toMatch(/الإعدادات/);
    const e2 = await createPunchClient({ bridge: fakeBridge(), request: async () => { throw new TypeError("Failed to fetch"); } }).punch({ type: "in" }).catch((e) => e);
    expect(e2.code).toBe("network");
  });

  it("server refusal reasons come back as known codes (geofence)", async () => {
    const bridge = fakeBridge();
    const srv = fakeServer();
    const request = async (m, p, b) => {
      if (p.endsWith("/punch")) throw Object.assign(new Error("outside the allowed work sites (900 m from Site A)"), { status: 422 });
      return srv.request(m, p, b);
    };
    const e = await createPunchClient({ bridge, request }).punch({ type: "out" }).catch((x) => x);
    expect(e.code).toBe("outside_site");
    expect(punchErrorText(e, "en")).toBe("You are outside the allowed work sites (900 m from Site A)");
  });

  it("with attestation on in the build, the binding carries the token for the key's nonce", async () => {
    const bridge = fakeBridge({ attestation: true });
    const srv = fakeServer();
    await createPunchClient({ bridge, request: srv.request }).punch({ type: "in" });
    const reg = srv.state.requests.find((q) => q.method === "POST" && q.path.endsWith("/device"));
    expect(reg.body.attestation).toEqual({ platform: "android", token: `token-for-${serverNonce(spki(bridge.kp))}` });
  });

  it("a server without GET /device (405): binds by trying; another phone's binding shows up as the clear error", async () => {
    const bridge = fakeBridge();
    const srv = fakeServer({ legacy: true });
    expect((await createPunchClient({ bridge, request: srv.request }).punch({ type: "in" })).ok).toBe(true);
    expect(srv.state.device.public_key).toBe(spki(bridge.kp));
    expect((await createPunchClient({ bridge, request: srv.request }).punch({ type: "out" })).ok).toBe(true);   // "already bound" = this phone
    const other = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
    const srv2 = fakeServer({ legacy: true, device: { id: "d0", public_key: spki(other), status: "active" } });
    const e = await createPunchClient({ bridge: fakeBridge(), request: srv2.request }).punch({ type: "in" }).catch((x) => x);
    expect(e.code).toBe("bound_elsewhere");
    expect(srv2.state.punches).toEqual([]);
  });

  it("outside the native shell there is no bridge (web: no punching)", async () => {
    expect(nativePunchBridge({})).toBe(null);
    expect(nativePunchBridge({ Capacitor: { isNativePlatform: () => false, Plugins: { GdxPunch: {} } } })).toBe(null);
    const plugin = {};
    expect(nativePunchBridge({ Capacitor: { isNativePlatform: () => true, Plugins: { GdxPunch: plugin } } })).toBe(plugin);
    const e = await createPunchClient({ bridge: null, request: fakeServer().request }).punch({ type: "in" }).catch((x) => x);
    expect(e.code).toBe("not_native");
    await expect(createPunchClient({ bridge: fakeBridge(), request: fakeServer().request }).punch({ type: "late" })).rejects.toThrow(/in or out/);
  });
});

describe("native shell helpers", () => {
  it("Android back button: close a dialog, leave the app on the portal home, else go back", () => {
    expect(backAction("#/me/payslips", true)).toBe("close-modal");
    expect(backAction("#/me", false)).toBe("exit");
    expect(backAction("", false)).toBe("exit");
    expect(backAction("#/me/leave", false)).toBe("back");
  });

  it("API base: same origin on the web, the configured server inside the app", () => {
    expect(apiBase({}, { VITE_API_BASE: "https://erp.example.test/" })).toBe("");
    const nativeWin = { Capacitor: { isNativePlatform: () => true } };
    expect(apiBase(nativeWin, { VITE_API_BASE: "https://erp.example.test/" })).toBe("https://erp.example.test");
    expect(apiBase(nativeWin, { VITE_PUBLIC_URL: "https://app.example.test" })).toBe("https://app.example.test");
  });
});
