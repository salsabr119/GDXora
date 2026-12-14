// Development-only page to exercise the signed punch flow in a browser (/#/dev/punch-test).
// It exists only in builds made with VITE_DEV_PUNCH=1 (or `vite dev`); the normal web app has no punch
// screen — employees check in / out from the mobile app. Registering from here declares platform "web",
// which the server refuses unless the company enabled «allow_web_punch» (testing only).
// Flow (same as the native app): a non-extractable ECDSA P-256 key in IndexedDB → register its public key →
// challenge → sign nonce|type|lat|lng|accuracy|client_ts → punch.
import { useState } from "react";
import { api } from "../supabase.js";
import { useApp, PageHead, Panel } from "../ui.jsx";

export function punchTestEnabled() {
  try { return import.meta.env?.DEV === true || import.meta.env?.VITE_DEV_PUNCH === "1"; } catch { return false; }
}

const DB = "gdx-punch-test", STORE = "keys";
function idb(mode, fn) {
  return new Promise((resolve, reject) => {
    const open = indexedDB.open(DB, 1);
    open.onupgradeneeded = () => open.result.createObjectStore(STORE);
    open.onerror = () => reject(open.error);
    open.onsuccess = () => {
      const tx = open.result.transaction(STORE, mode);
      const req = fn(tx.objectStore(STORE));
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error);
    };
  });
}
const b64 = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf)));

async function keyPair() {
  let kp = await idb("readonly", (s) => s.get("device"));
  if (!kp) {
    kp = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, false, ["sign", "verify"]);   // private key not extractable
    await idb("readwrite", (s) => s.put(kp, "device"));
  }
  return kp;
}

export function PunchTest() {
  const { t } = useApp();
  const [log, setLog] = useState([]);
  const say = (x) => setLog((l) => [`${new Date().toLocaleTimeString()} ${typeof x === "string" ? x : JSON.stringify(x)}`, ...l]);
  const guard = (fn) => async () => { try { await fn(); } catch (e) { say(`✗ ${e.message}`); } };
  const register = guard(async () => {
    const kp = await keyPair();
    const spki = b64(await crypto.subtle.exportKey("spki", kp.publicKey));
    say(await api("/api/v1/mobile/attendance/device", { public_key: spki, platform: "web", label: navigator.userAgent.slice(0, 60) }));
  });
  const punch = (type) => guard(async () => {
    const kp = await keyPair();
    const { data: ch } = await api("/api/v1/mobile/attendance/challenge", {});
    const pos = await new Promise((ok, no) => navigator.geolocation.getCurrentPosition(ok, no, { enableHighAccuracy: true, timeout: 20000 }));
    const body = { nonce: ch.nonce, type, lat: pos.coords.latitude, lng: pos.coords.longitude, accuracy: pos.coords.accuracy, client_ts: new Date().toISOString() };
    const msg = [body.nonce, body.type, body.lat, body.lng, body.accuracy, body.client_ts].map(String).join("|");
    const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, kp.privateKey, new TextEncoder().encode(msg));
    say(await api("/api/v1/mobile/attendance/punch", { ...body, signature: b64(sig) }));
  });
  return (
    <>
      <PageHead title={t("اختبار البصمة (للتطوير فقط)", "Punch test (development only)")}
        sub={t("يتطلب تفعيل «السماح بالبصمة من المتصفح» في إعدادات الحضور.", "Requires «allow web punch» in the attendance settings.")} />
      <Panel>
        <div className="row" style={{ gap: 8, flexWrap: "wrap" }}>
          <button className="btn" onClick={register}>{t("ربط هذا المتصفح", "Bind this browser")}</button>
          <button className="btn primary" onClick={punch("in")}>{t("بصمة دخول", "Check in")}</button>
          <button className="btn primary" onClick={punch("out")}>{t("بصمة خروج", "Check out")}</button>
        </div>
        <pre className="mono" style={{ marginTop: 12, whiteSpace: "pre-wrap", direction: "ltr", textAlign: "left" }}>{log.join("\n")}</pre>
      </Panel>
    </>
  );
}
