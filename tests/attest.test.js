// Device attestation scaffolding (api/v1/_attest.js) and the mobile attendance routes (api/v1/_router.js):
// ATTEST_MODE off = unchanged behaviour; log records; enforce refuses. App Attest is verified against a
// synthetic certificate chain built with the openssl CLI (skipped where openssl is missing).
import { describe, it, expect, afterEach } from "vitest";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";
import {
  attestMode, attestNonce, evaluatePlayIntegrity, verifyPlayIntegrity, cborDecode, verifyAppAttest, appAttestCertNonce, checkAttestation,
} from "../api/v1/_attest.js";
import { mobileAttendance } from "../api/v1/_router.js";

const sha = (b) => crypto.createHash("sha256").update(b).digest();
const spkiOf = (kp) => kp.publicKey.export({ type: "spki", format: "der" }).toString("base64");

/* minimal CBOR encoder for the test fixtures */
function cbor(v) {
  const head = (mt, n) => {
    if (n < 24) return Buffer.from([(mt << 5) | n]);
    if (n < 256) return Buffer.from([(mt << 5) | 24, n]);
    if (n < 65536) { const b = Buffer.alloc(3); b[0] = (mt << 5) | 25; b.writeUInt16BE(n, 1); return b; }
    const b = Buffer.alloc(5); b[0] = (mt << 5) | 26; b.writeUInt32BE(n, 1); return b;
  };
  if (Buffer.isBuffer(v)) return Buffer.concat([head(2, v.length), v]);
  if (typeof v === "string") { const s = Buffer.from(v); return Buffer.concat([head(3, s.length), s]); }
  if (typeof v === "number") return head(0, v);
  if (Array.isArray(v)) return Buffer.concat([head(4, v.length), ...v.map(cbor)]);
  const keys = Object.keys(v);
  return Buffer.concat([head(5, keys.length), ...keys.flatMap((k) => [cbor(k), cbor(v[k])])]);
}

const hasOpenssl = (() => { try { execFileSync("openssl", ["version"]); return true; } catch { return false; } })();

/** a fake App Attest attestation: root → intermediate → credential cert carrying the nonce extension */
function makeAppAttest({ appId, nonce, aaguid = Buffer.concat([Buffer.from("appattest"), Buffer.alloc(7)]), counter = 0 }) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "gdx-attest-"));
  const f = (n) => path.join(dir, n);
  const ossl = (...a) => execFileSync("openssl", a, { stdio: "pipe" });
  ossl("req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-384", "-nodes", "-keyout", f("root.key"), "-out", f("root.pem"),
    "-subj", "/CN=Test App Attestation Root", "-days", "2", "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign");
  ossl("req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-384", "-nodes", "-keyout", f("int.key"), "-out", f("int.csr"), "-subj", "/CN=Test Attestation CA");
  fs.writeFileSync(f("ca.cnf"), "basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\n");
  ossl("x509", "-req", "-in", f("int.csr"), "-CA", f("root.pem"), "-CAkey", f("root.key"), "-CAcreateserial", "-out", f("int.pem"), "-days", "2", "-extfile", f("ca.cnf"));
  const leaf = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
  fs.writeFileSync(f("leaf.key"), leaf.privateKey.export({ type: "pkcs8", format: "pem" }));
  const point = leaf.publicKey.export({ type: "spki", format: "der" }).subarray(-65);
  const keyId = sha(point);
  const authData = Buffer.concat([sha(Buffer.from(appId)), Buffer.from([0x40]), (() => { const b = Buffer.alloc(4); b.writeUInt32BE(counter); return b; })(),
    aaguid, Buffer.from([0, 32]), keyId, Buffer.from("a5010203262001215820", "hex"), Buffer.alloc(32, 1), Buffer.from("225820", "hex"), Buffer.alloc(32, 2)]);
  const certNonce = sha(Buffer.concat([authData, sha(Buffer.from(nonce))]));
  fs.writeFileSync(f("leaf.cnf"), `1.2.840.113635.100.8.2=DER:3024a1220420${certNonce.toString("hex")}\n`);
  ossl("req", "-new", "-key", f("leaf.key"), "-out", f("leaf.csr"), "-subj", "/CN=credential");
  ossl("x509", "-req", "-in", f("leaf.csr"), "-CA", f("int.pem"), "-CAkey", f("int.key"), "-CAcreateserial", "-out", f("leaf.pem"), "-days", "2", "-extfile", f("leaf.cnf"));
  const der = (n) => new crypto.X509Certificate(fs.readFileSync(f(n))).raw;
  const attestation = cbor({ fmt: "apple-appattest", attStmt: { x5c: [der("leaf.pem"), der("int.pem")], receipt: Buffer.from("r") }, authData }).toString("base64");
  const rootPem = fs.readFileSync(f("root.pem"), "utf8");
  fs.rmSync(dir, { recursive: true, force: true });
  return { attestation, keyId: keyId.toString("base64"), rootPem, certNonce };
}

describe("attestation mode and nonce", () => {
  it("defaults to off; unknown values are off", () => {
    expect(attestMode({})).toBe("off");
    expect(attestMode({ ATTEST_MODE: "LOG" })).toBe("log");
    expect(attestMode({ ATTEST_MODE: "enforce" })).toBe("enforce");
    expect(attestMode({ ATTEST_MODE: "yes" })).toBe("off");
  });
  it("the nonce is base64url SHA-256 of the SPKI (valid Play Integrity nonce: web-safe, ≥ 16 chars)", () => {
    const k = spkiOf(crypto.generateKeyPairSync("ec", { namedCurve: "P-256" }));
    expect(attestNonce(k)).toBe(sha(Buffer.from(k, "base64")).toString("base64url"));
    expect(attestNonce(k)).toMatch(/^[A-Za-z0-9_-]{43}$/);
  });
});

describe("Play Integrity", () => {
  const good = (nonce, now) => ({ tokenPayloadExternal: {
    requestDetails: { requestPackageName: "sa.gdxora.app", nonce, timestampMillis: String(now - 1000) },
    appIntegrity: { appRecognitionVerdict: "PLAY_RECOGNIZED", packageName: "sa.gdxora.app" },
    deviceIntegrity: { deviceRecognitionVerdict: ["MEETS_DEVICE_INTEGRITY"] } } });

  it("evaluates the verdict", () => {
    const now = Date.now();
    expect(evaluatePlayIntegrity(good("n1", now), { nonce: "n1", packageName: "sa.gdxora.app", now }).ok).toBe(true);
    const bad = good("n1", now);
    bad.tokenPayloadExternal.appIntegrity.appRecognitionVerdict = "UNRECOGNIZED_VERSION";
    bad.tokenPayloadExternal.deviceIntegrity.deviceRecognitionVerdict = [];
    const r = evaluatePlayIntegrity(bad, { nonce: "other", packageName: "sa.gdxora.app", now: now + 3600e3 });
    expect(r.ok).toBe(false);
    expect(r.reasons.join(";")).toMatch(/nonce mismatch.*stale token.*app not recognised.*device integrity not met/);
  });

  it("gets a Google token with a signed service-account JWT, then decodes the integrity token", async () => {
    const rsa = crypto.generateKeyPairSync("rsa", { modulusLength: 2048 });
    const sa = { client_email: "verifier@example-project.iam.gserviceaccount.test", private_key: rsa.privateKey.export({ type: "pkcs8", format: "pem" }) };
    const now = Date.now();
    const seen = [];
    const fetchImpl = async (url, init) => {
      seen.push(url);
      if (url.includes("oauth2")) {
        const jwt = new URLSearchParams(init.body).get("assertion").split(".");
        expect(crypto.verify("RSA-SHA256", Buffer.from(`${jwt[0]}.${jwt[1]}`), rsa.publicKey, Buffer.from(jwt[2], "base64url"))).toBe(true);
        expect(JSON.parse(Buffer.from(jwt[1], "base64url")).scope).toBe("https://www.googleapis.com/auth/playintegrity");
        return { ok: true, json: async () => ({ access_token: "at" }) };
      }
      expect(init.headers.authorization).toBe("Bearer at");
      expect(JSON.parse(init.body)).toEqual({ integrity_token: "tok" });
      return { ok: true, json: async () => good("nn", now) };
    };
    const r = await verifyPlayIntegrity("tok", { nonce: "nn", packageName: "sa.gdxora.app", serviceAccount: sa, fetchImpl, now });
    expect(r).toEqual({ ok: true, reasons: [] });
    expect(seen[1]).toBe("https://playintegrity.googleapis.com/v1/sa.gdxora.app:decodeIntegrityToken");
  });
});

describe.skipIf(!hasOpenssl)("App Attest", () => {
  const appId = "TEAM123456.sa.gdxora.app";
  it("verifies a well-formed attestation chained to the configured root", () => {
    const a = makeAppAttest({ appId, nonce: "the-nonce-text-1234" });
    const r = verifyAppAttest({ attestation: a.attestation, keyId: a.keyId, nonce: "the-nonce-text-1234", appId, rootPem: a.rootPem });
    expect(r).toEqual({ ok: true, reasons: [] });
    const obj = cborDecode(Buffer.from(a.attestation, "base64"));
    expect(appAttestCertNonce(obj.attStmt.x5c[0]).equals(a.certNonce)).toBe(true);
  });
  it("refuses a wrong nonce, app id, key id, root, environment or counter", () => {
    const a = makeAppAttest({ appId, nonce: "nonce-aaaaaaaaaaaaaaa" });
    const v = (o) => verifyAppAttest({ attestation: a.attestation, keyId: a.keyId, nonce: "nonce-aaaaaaaaaaaaaaa", appId, rootPem: a.rootPem, ...o }).reasons.join(";");
    expect(v({ nonce: "nonce-bbbbbbbbbbbbbbb" })).toMatch(/nonce mismatch/);
    expect(v({ appId: "OTHER.sa.gdxora.app" })).toMatch(/app id mismatch/);
    expect(v({ keyId: Buffer.alloc(32).toString("base64") })).toMatch(/key id mismatch.*credential id mismatch/);
    expect(v({ rootPem: makeAppAttest({ appId, nonce: "x".repeat(20) }).rootPem })).toMatch(/chain does not verify/);
    const dev = makeAppAttest({ appId, nonce: "nonce-ccccccccccccccc", aaguid: Buffer.from("appattestdevelop"), counter: 1 });
    const d = (o) => verifyAppAttest({ attestation: dev.attestation, keyId: dev.keyId, nonce: "nonce-ccccccccccccccc", appId, rootPem: dev.rootPem, ...o }).reasons.join(";");
    expect(d({})).toMatch(/counter is not zero;wrong App Attest environment/);
    expect(d({ allowDevelopment: true })).not.toMatch(/environment/);
    expect(verifyAppAttest({ attestation: "AAAA", keyId: "", nonce: "", appId, rootPem: a.rootPem }).ok).toBe(false);
  });
  it("checkAttestation (log mode, configured) marks the binding verified", async () => {
    const kp = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
    const nonce = attestNonce(spkiOf(kp));
    const a = makeAppAttest({ appId, nonce });
    const env = { ATTEST_MODE: "log", ATTEST_IOS_APP_ID: appId, APPLE_APP_ATTEST_ROOT_CA: a.rootPem.replace(/\n/g, "\\n") };
    const r = await checkAttestation({ body: { public_key: spkiOf(kp), platform: "ios", attestation: { platform: "ios", key_id: a.keyId, attestation: a.attestation } }, env });
    expect(r).toMatchObject({ mode: "log", status: "verified", block: false });
  });
});

describe("checkAttestation decisions", () => {
  const body = { public_key: "AAAA", platform: "android" };
  it("off: ignored entirely (even a garbage field)", async () => {
    expect(await checkAttestation({ body: { ...body, attestation: { platform: "android", token: "x" } }, env: {} })).toEqual({ mode: "off", status: "off", reasons: [], block: false });
  });
  it("log never blocks; enforce blocks anything not verified (fails closed when unconfigured)", async () => {
    expect(await checkAttestation({ body, env: { ATTEST_MODE: "log" } })).toMatchObject({ status: "missing", block: false });
    expect(await checkAttestation({ body, env: { ATTEST_MODE: "enforce" } })).toMatchObject({ status: "missing", block: true });
    const withToken = { ...body, attestation: { platform: "android", token: "t" } };
    expect(await checkAttestation({ body: withToken, env: { ATTEST_MODE: "log" } })).toMatchObject({ status: "unverified", block: false });
    expect(await checkAttestation({ body: withToken, env: { ATTEST_MODE: "enforce" } })).toMatchObject({ status: "unverified", block: true });
    expect(await checkAttestation({ body: { ...withToken, platform: "ios" }, env: { ATTEST_MODE: "log" } })).toMatchObject({ status: "failed" });
    expect(await checkAttestation({ body: { ...body, attestation: { platform: null, error: "no play services" } }, env: { ATTEST_MODE: "log" } }))
      .toMatchObject({ status: "missing", reasons: ["client: no play services"] });
  });
});

/* ── the routes, with a fake database ─────────────────────────────────── */
function harness({ device = null } = {}) {
  const calls = { rpc: [], update: [] };
  const db = {
    async rpc(fn, args) {
      calls.rpc.push([fn, args]);
      if (fn === "attendance_device_of") return { data: device ? [device] : [], error: null };
      if (fn === "attendance_register_device") return { data: { device_id: "dev-9", status: "active" }, error: null };
      return { data: null, error: null };
    },
  };
  const admin = { from: (t) => ({ update: (v) => ({ eq: async (k, id) => { calls.update.push([t, v, id]); return { error: null }; } }) }) };
  const deps = { db, requireMember: async () => ({ user: { id: "u-1" }, orgId: "o-1", admin }) };
  const res = { headers: {}, setHeader(k, v) { this.headers[k] = v; }, end(b) { this.body = JSON.parse(b); } };
  return { calls, deps, res };
}
const req = (method, body) => ({ method, headers: { "user-agent": "test" }, body });

describe("mobile attendance routes", () => {
  const saved = process.env.ATTEST_MODE;
  afterEach(() => { if (saved === undefined) delete process.env.ATTEST_MODE; else process.env.ATTEST_MODE = saved; });
  const key = spkiOf(crypto.generateKeyPairSync("ec", { namedCurve: "P-256" }));

  it("GET device: null when unbound, the key and status when bound", async () => {
    let h = harness();
    await mobileAttendance(req("GET"), h.res, "device", h.deps);
    expect(h.res.statusCode).toBe(200);
    expect(h.res.body).toEqual({ data: null });
    h = harness({ device: { id: "d", status: "pending", public_key: key, registered_at: "2026-12-01T00:00:00Z", employee_id: "e" } });
    await mobileAttendance(req("GET"), h.res, "device", h.deps);
    expect(h.res.body).toEqual({ data: { status: "pending", public_key: key, registered_at: "2026-12-01T00:00:00Z" } });
    await expect(mobileAttendance(req("GET"), h.res, "challenge", h.deps)).rejects.toMatchObject({ status: 405 });
  });

  it("POST device with ATTEST_MODE off: registers exactly as before, stores nothing", async () => {
    delete process.env.ATTEST_MODE;
    const h = harness();
    await mobileAttendance(req("POST", { public_key: key, platform: "android", label: "P", attestation: { platform: "android", token: "x" } }), h.res, "device", h.deps);
    expect(h.res.statusCode).toBe(201);
    expect(h.calls.rpc[0]).toEqual(["attendance_register_device", { p_org: "o-1", p_user: "u-1", p_public_key: key, p_label: "P", p_platform: "android", p_user_agent: "test" }]);
    expect(h.calls.update).toEqual([]);
  });

  it("log records the result on the device; enforce refuses an unattested binding before registering", async () => {
    process.env.ATTEST_MODE = "log";
    let h = harness();
    await mobileAttendance(req("POST", { public_key: key, platform: "android" }), h.res, "device", h.deps);
    expect(h.res.statusCode).toBe(201);
    expect(h.calls.update[0][0]).toBe("attendance_devices");
    expect(h.calls.update[0][1]).toMatchObject({ attestation_status: "missing", attestation: { mode: "log" } });
    expect(h.calls.update[0][2]).toBe("dev-9");
    process.env.ATTEST_MODE = "enforce";
    h = harness();
    await expect(mobileAttendance(req("POST", { public_key: key, platform: "android" }), h.res, "device", h.deps)).rejects.toMatchObject({ status: 403 });
    expect(h.calls.rpc).toEqual([]);
  });
});
