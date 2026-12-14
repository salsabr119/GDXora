import Foundation
import Capacitor
import CoreLocation
import CryptoKit
import DeviceCheck
import Security
import UIKit

/// GdxPunch — native primitives for signed attendance punches (the flow itself is shared JavaScript:
/// src/lib/punchClient.js). Same methods as the Android plugin:
///   status()                 → { platform, hasKey, hardwareBacked, locationPermission, attestation }
///   getPublicKey()           → { publicKey (SPKI DER, base64), created, hardwareBacked }   creates the key once
///   sign({ message })        → { signature (base64), format: "der" }  ECDSA P-256 / SHA-256 (X9.62 = DER)
///   getLocation({ timeout }) → { lat, lng, accuracy, mock, time }
///   attest({ nonce })        → { platform: "ios", keyId, attestation }  App Attest (only when enabled)
///   openSettings()
/// The private key is created in the Secure Enclave (not exportable, this device only); the simulator has no
/// Secure Enclave, so there it falls back to a keychain key (hardwareBacked = false).
@objc(GdxPunchPlugin)
public class GdxPunchPlugin: CAPPlugin, CAPBridgedPlugin, CLLocationManagerDelegate {
    public let identifier = "GdxPunchPlugin"
    public let jsName = "GdxPunch"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "status", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getPublicKey", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "sign", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getLocation", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "attest", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "openSettings", returnType: CAPPluginReturnPromise),
    ]

    private let tag = "sa.gdxora.punch.v1".data(using: .utf8)!
    // SubjectPublicKeyInfo header of an uncompressed P-256 point (ecPublicKey, prime256v1)
    private let spkiHeader: [UInt8] = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
                                       0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00]

    /* ── key ──────────────────────────────────────────────────────────── */

    private func loadKey() -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let found = item else { return nil }
        return (found as! SecKey)
    }

    private func createKey() throws -> SecKey {
        var error: Unmanaged<CFError>?
        if let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil) {
            let attrs: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeySizeInBits as String: 256,
                kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
                kSecPrivateKeyAttrs as String: [
                    kSecAttrIsPermanent as String: true,
                    kSecAttrApplicationTag as String: tag,
                    kSecAttrAccessControl as String: access,
                ],
            ]
            if let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error) { return key }
        }
        // no Secure Enclave (simulator): a keychain key on this device only
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: tag,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ],
        ]
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
            throw error?.takeRetainedValue() ?? NSError(domain: "GdxPunch", code: 1)
        }
        return key
    }

    private func isHardware(_ key: SecKey) -> Bool {
        guard let attrs = SecKeyCopyAttributes(key) as? [String: Any] else { return false }
        return (attrs[kSecAttrTokenID as String] as? String) == (kSecAttrTokenIDSecureEnclave as String)
    }

    private func attestationEnabled() -> Bool {
        return getConfig().getBoolean("attestation", false)
    }

    private func permissionName() -> String {
        switch CLLocationManager().authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: return "granted"
        case .denied, .restricted: return "denied"
        default: return "prompt"
        }
    }

    @objc func status(_ call: CAPPluginCall) {
        let key = loadKey()
        call.resolve([
            "platform": "ios",
            "hasKey": key != nil,
            "hardwareBacked": key.map { isHardware($0) } ?? false,
            "locationPermission": permissionName(),
            "attestation": attestationEnabled() && DCAppAttestService.shared.isSupported,
            "label": UIDevice.current.model + " " + UIDevice.current.systemVersion,
        ])
    }

    @objc func getPublicKey(_ call: CAPPluginCall) {
        do {
            var created = false
            var key = loadKey()
            if key == nil { key = try createKey(); created = true }
            guard let priv = key, let pub = SecKeyCopyPublicKey(priv) else { throw NSError(domain: "GdxPunch", code: 2) }
            var error: Unmanaged<CFError>?
            guard let raw = SecKeyCopyExternalRepresentation(pub, &error) as Data? else { throw error!.takeRetainedValue() }
            let spki = Data(spkiHeader) + raw   // 26-byte header + 65-byte point = 91 bytes
            call.resolve(["publicKey": spki.base64EncodedString(), "created": created, "hardwareBacked": isHardware(priv)])
        } catch {
            call.reject("could not create the device key", "key_error", error)
        }
    }

    @objc func sign(_ call: CAPPluginCall) {
        guard let message = call.getString("message") else { call.reject("message is required", "bad_request"); return }
        guard let key = loadKey() else { call.reject("no device key", "no_key"); return }
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, Data(message.utf8) as CFData, &error) as Data? else {
            call.reject("could not sign", "sign_error", error?.takeRetainedValue())
            return
        }
        call.resolve(["signature": sig.base64EncodedString(), "format": "der"])
    }

    /* ── location ─────────────────────────────────────────────────────── */

    private var manager: CLLocationManager?
    private var pending: CAPPluginCall?
    private var timer: DispatchWorkItem?

    @objc func getLocation(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            if self.pending != nil { call.reject("a location request is already running", "busy"); return }
            guard CLLocationManager.locationServicesEnabled() else { call.reject("location services are off", "location_off"); return }
            let m = CLLocationManager()
            m.delegate = self
            m.desiredAccuracy = kCLLocationAccuracyBest
            self.manager = m
            self.pending = call
            let timeout = Double(call.getInt("timeout") ?? 20000) / 1000.0
            let work = DispatchWorkItem { [weak self] in self?.finish(error: ("timed out waiting for a location fix", "location_timeout")) }
            self.timer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
            self.proceed(m)
        }
    }

    private func proceed(_ m: CLLocationManager) {
        switch m.authorizationStatus {
        case .notDetermined:
            m.requestWhenInUseAuthorization()   // continues in locationManagerDidChangeAuthorization
        case .denied, .restricted:
            finish(error: ("location permission denied", "location_denied"))
        default:
            if m.accuracyAuthorization == .reducedAccuracy {
                m.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Punch") { [weak self] _ in
                    guard let self = self else { return }
                    if m.accuracyAuthorization == .reducedAccuracy {
                        self.finish(error: ("precise location is required", "location_precise_denied"))
                    } else {
                        m.requestLocation()
                    }
                }
            } else {
                m.requestLocation()
            }
        }
    }

    public func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        guard pending != nil, m === manager, m.authorizationStatus != .notDetermined else { return }
        proceed(m)
    }

    public func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, let call = pending else { return }
        var mock = false
        if #available(iOS 15.0, *) {
            mock = loc.sourceInformation?.isSimulatedBySoftware ?? false
        }
        finish(error: nil, call: call, result: [
            "lat": loc.coordinate.latitude,
            "lng": loc.coordinate.longitude,
            "accuracy": loc.horizontalAccuracy >= 0 ? loc.horizontalAccuracy : 9999,
            "mock": mock,
            "time": loc.timestamp.timeIntervalSince1970 * 1000,
        ])
    }

    public func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        if let e = error as? CLError, e.code == .denied {
            finish(error: ("location permission denied", "location_denied"))
        } else if let e = error as? CLError, e.code == .locationUnknown {
            return   // keeps trying until the timeout
        } else {
            finish(error: (error.localizedDescription, "location_unavailable"))
        }
    }

    private func finish(error: (String, String)?, call: CAPPluginCall? = nil, result: [String: Any]? = nil) {
        guard let c = call ?? pending else { return }
        timer?.cancel()
        timer = nil
        pending = nil
        manager?.delegate = nil
        manager = nil
        if let e = error { c.reject(e.0, e.1) } else { c.resolve(result ?? [:]) }
    }

    @objc func openSettings(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            call.resolve()
        }
    }

    /* ── App Attest (optional, off unless plugins.GdxPunch.attestation = true) ── */

    @objc func attest(_ call: CAPPluginCall) {
        let service = DCAppAttestService.shared
        guard attestationEnabled() else { call.resolve(["platform": "ios", "skipped": "disabled"]); return }
        guard service.isSupported else { call.resolve(["platform": "ios", "skipped": "unsupported"]); return }
        guard let nonce = call.getString("nonce"), nonce.count >= 16 else { call.reject("nonce is required", "bad_request"); return }
        // clientDataHash = SHA-256(nonce as UTF-8); the server recomputes it (api/v1/_attest.js)
        let clientDataHash = Data(SHA256.hash(data: Data(nonce.utf8)))
        // a fresh attested key per binding (an App Attest key is attested only once)
        service.generateKey { keyId, error in
            guard let keyId = keyId else { call.reject(error?.localizedDescription ?? "generateKey failed", "attest_failed"); return }
            service.attestKey(keyId, clientDataHash: clientDataHash) { attestation, error in
                guard let attestation = attestation else { call.reject(error?.localizedDescription ?? "attestKey failed", "attest_failed"); return }
                call.resolve(["platform": "ios", "keyId": keyId, "attestation": attestation.base64EncodedString()])
            }
        }
    }
}
