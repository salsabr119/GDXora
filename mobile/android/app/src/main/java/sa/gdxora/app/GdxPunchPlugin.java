package sa.gdxora.app;

import android.Manifest;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyInfo;
import android.security.keystore.KeyProperties;
import android.util.Base64;

import androidx.core.content.ContextCompat;

import com.getcapacitor.JSObject;
import com.getcapacitor.PermissionState;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import com.getcapacitor.annotation.Permission;
import com.getcapacitor.annotation.PermissionCallback;
import com.google.android.play.core.integrity.IntegrityManager;
import com.google.android.play.core.integrity.IntegrityManagerFactory;
import com.google.android.play.core.integrity.IntegrityTokenRequest;

import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.Signature;
import java.security.spec.ECGenParameterSpec;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * GdxPunch — native primitives for signed attendance punches. The flow itself (device binding, challenge,
 * the signed text, HTTP) lives in shared JavaScript: src/lib/punchClient.js.
 *
 *   status()                → { platform, hasKey, hardwareBacked, locationPermission, attestation }
 *   getPublicKey()          → { publicKey (SPKI DER, base64), created, hardwareBacked }   creates the key once
 *   sign({ message })       → { signature (base64), format: "der" }   ECDSA P-256 / SHA-256 over the UTF-8 text
 *   getLocation({ timeout })→ { lat, lng, accuracy, mock, time, provider }   a fresh high-accuracy fix
 *   attest({ nonce })       → { platform: "android", token }   Play Integrity (only when enabled in the config)
 *   openSettings()          → opens this app's system settings (to grant a denied permission)
 *
 * The private key lives in the Android Keystore (StrongBox when available), is not exportable and never
 * leaves the device. It is not backed up (allowBackup=false); a new phone means a new key and an admin unbind.
 */
@CapacitorPlugin(
    name = "GdxPunch",
    permissions = {
        @Permission(alias = "location", strings = { Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION })
    }
)
public class GdxPunchPlugin extends Plugin {
    private static final String KEYSTORE = "AndroidKeyStore";
    private static final String ALIAS = "gdxora_punch_v1";

    /* ── key ───────────────────────────────────────────────────────────── */

    private KeyStore keyStore() throws Exception {
        KeyStore ks = KeyStore.getInstance(KEYSTORE);
        ks.load(null);
        return ks;
    }

    private void generateKey(boolean strongBox) throws Exception {
        KeyPairGenerator kpg = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, KEYSTORE);
        KeyGenParameterSpec.Builder b = new KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256);
        if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) b.setIsStrongBoxBacked(true);
        kpg.initialize(b.build());
        kpg.generateKeyPair();
    }

    /** @return true when the key was created now */
    private boolean ensureKey() throws Exception {
        KeyStore ks = keyStore();
        if (ks.containsAlias(ALIAS)) return false;
        boolean hasStrongBox = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
            && getContext().getPackageManager().hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE);
        try {
            generateKey(hasStrongBox);
        } catch (Exception e) {
            if (!hasStrongBox) throw e;   // StrongBox refused (StrongBoxUnavailableException): use the TEE
            generateKey(false);
        }
        return true;
    }

    private boolean hardwareBacked() {
        try {
            KeyStore ks = keyStore();
            if (!ks.containsAlias(ALIAS)) return false;
            PrivateKey pk = (PrivateKey) ks.getKey(ALIAS, null);
            KeyInfo info = KeyFactory.getInstance(pk.getAlgorithm(), KEYSTORE).getKeySpec(pk, KeyInfo.class);
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) return info.getSecurityLevel() != KeyProperties.SECURITY_LEVEL_SOFTWARE;
            return info.isInsideSecureHardware();
        } catch (Exception e) {
            return false;
        }
    }

    private boolean attestationEnabled() {
        return getConfig().getBoolean("attestation", false);
    }

    @PluginMethod
    public void status(PluginCall call) {
        JSObject r = new JSObject();
        boolean hasKey;
        try { hasKey = keyStore().containsAlias(ALIAS); } catch (Exception e) { hasKey = false; }
        r.put("platform", "android");
        r.put("hasKey", hasKey);
        r.put("hardwareBacked", hasKey && hardwareBacked());
        r.put("locationPermission", fineGranted() ? "granted" : getPermissionState("location") == PermissionState.DENIED ? "denied" : "prompt");
        r.put("attestation", attestationEnabled());
        r.put("label", (Build.MANUFACTURER + " " + Build.MODEL).trim());
        call.resolve(r);
    }

    @PluginMethod
    public void getPublicKey(PluginCall call) {
        try {
            boolean created = ensureKey();
            PublicKey pub = keyStore().getCertificate(ALIAS).getPublicKey();
            JSObject r = new JSObject();
            r.put("publicKey", Base64.encodeToString(pub.getEncoded(), Base64.NO_WRAP));   // X.509 SubjectPublicKeyInfo
            r.put("created", created);
            r.put("hardwareBacked", hardwareBacked());
            call.resolve(r);
        } catch (Exception e) {
            call.reject("could not create the device key", "key_error", e);
        }
    }

    @PluginMethod
    public void sign(PluginCall call) {
        String message = call.getString("message");
        if (message == null) { call.reject("message is required", "bad_request"); return; }
        try {
            PrivateKey pk = (PrivateKey) keyStore().getKey(ALIAS, null);
            if (pk == null) { call.reject("no device key", "no_key"); return; }
            Signature s = Signature.getInstance("SHA256withECDSA");
            s.initSign(pk);
            s.update(message.getBytes(StandardCharsets.UTF_8));
            JSObject r = new JSObject();
            r.put("signature", Base64.encodeToString(s.sign(), Base64.NO_WRAP));
            r.put("format", "der");
            call.resolve(r);
        } catch (Exception e) {
            call.reject("could not sign", "sign_error", e);
        }
    }

    /* ── location ──────────────────────────────────────────────────────── */

    private boolean fineGranted() {
        return ContextCompat.checkSelfPermission(getContext(), Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED;
    }

    @PluginMethod
    public void getLocation(PluginCall call) {
        if (!fineGranted()) {
            requestPermissionForAlias("location", call, "locationPermsCallback");
            return;
        }
        fetchLocation(call);
    }

    @PermissionCallback
    private void locationPermsCallback(PluginCall call) {
        if (fineGranted()) { fetchLocation(call); return; }
        boolean coarseOnly = ContextCompat.checkSelfPermission(getContext(), Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED;
        call.reject(coarseOnly ? "precise location is required" : "location permission denied", coarseOnly ? "location_precise_denied" : "location_denied");
    }

    private static boolean isMock(Location loc) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) return loc.isMock();
        return loc.isFromMockProvider();
    }

    @SuppressWarnings({ "MissingPermission", "deprecation" })
    private void fetchLocation(final PluginCall call) {
        final LocationManager lm = (LocationManager) getContext().getSystemService(Context.LOCATION_SERVICE);
        final boolean gps = lm != null && lm.isProviderEnabled(LocationManager.GPS_PROVIDER);
        final boolean net = lm != null && lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER);
        if (!gps && !net) { call.reject("location services are off", "location_off"); return; }
        final String provider = gps ? LocationManager.GPS_PROVIDER : LocationManager.NETWORK_PROVIDER;
        final int timeout = call.getInt("timeout", 20000);
        final Handler main = new Handler(Looper.getMainLooper());
        final AtomicBoolean done = new AtomicBoolean(false);
        final CancellationSignal cancel = new CancellationSignal();
        final LocationListener[] legacy = new LocationListener[1];

        final java.util.function.Consumer<Location> deliver = (loc) -> {
            if (!done.compareAndSet(false, true)) return;
            if (legacy[0] != null) lm.removeUpdates(legacy[0]);
            if (loc == null) { call.reject("no location fix", "location_unavailable"); return; }
            JSObject r = new JSObject();
            r.put("lat", loc.getLatitude());
            r.put("lng", loc.getLongitude());
            r.put("accuracy", loc.hasAccuracy() ? (double) loc.getAccuracy() : 9999d);
            r.put("mock", isMock(loc));
            r.put("time", loc.getTime());
            r.put("provider", loc.getProvider());
            call.resolve(r);
        };
        main.postDelayed(() -> {
            if (!done.compareAndSet(false, true)) return;
            cancel.cancel();
            if (legacy[0] != null) lm.removeUpdates(legacy[0]);
            call.reject("timed out waiting for a location fix", "location_timeout");
        }, timeout);

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                lm.getCurrentLocation(provider, cancel, ContextCompat.getMainExecutor(getContext()), deliver);
            } else {
                legacy[0] = new LocationListener() {
                    @Override public void onLocationChanged(Location location) { deliver.accept(location); }
                    @Override public void onStatusChanged(String p, int s, Bundle e) { }
                    @Override public void onProviderEnabled(String p) { }
                    @Override public void onProviderDisabled(String p) { }
                };
                lm.requestSingleUpdate(provider, legacy[0], Looper.getMainLooper());
            }
        } catch (SecurityException e) {
            if (done.compareAndSet(false, true)) call.reject("location permission denied", "location_denied");
        }
    }

    @PluginMethod
    public void openSettings(PluginCall call) {
        Intent i = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", getContext().getPackageName(), null));
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        getContext().startActivity(i);
        call.resolve();
    }

    /* ── integrity (optional, off unless plugins.GdxPunch.attestation = true) ─ */

    @PluginMethod
    public void attest(PluginCall call) {
        if (!attestationEnabled()) {
            JSObject r = new JSObject();
            r.put("platform", "android");
            r.put("skipped", "disabled");
            call.resolve(r);
            return;
        }
        String nonce = call.getString("nonce");
        if (nonce == null || nonce.length() < 16) { call.reject("nonce is required", "bad_request"); return; }
        try {
            IntegrityManager manager = IntegrityManagerFactory.create(getContext().getApplicationContext());
            IntegrityTokenRequest.Builder b = IntegrityTokenRequest.builder().setNonce(nonce);
            String project = getConfig().getString("cloudProjectNumber", "");
            if (project != null && !project.isEmpty()) b.setCloudProjectNumber(Long.parseLong(project));
            manager.requestIntegrityToken(b.build())
                .addOnSuccessListener((resp) -> {
                    JSObject r = new JSObject();
                    r.put("platform", "android");
                    r.put("token", resp.token());
                    call.resolve(r);
                })
                .addOnFailureListener((e) -> call.reject(String.valueOf(e.getMessage()), "attest_failed"));
        } catch (Exception e) {
            call.reject(String.valueOf(e.getMessage()), "attest_failed");
        }
    }
}
