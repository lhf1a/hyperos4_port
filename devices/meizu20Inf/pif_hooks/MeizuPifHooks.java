package com.meizu.pif;

import android.app.Application;
import android.content.Context;
import android.os.Build;
import android.util.Log;

import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.InputStreamReader;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;

/**
 * Built-in Play Integrity Fix (PIF) hook injected into framework.jar.
 *
 * Strictly scoped to the isolated DroidGuard process (com.google.android.gms.unstable):
 *   1) Spoofs Build and Build.VERSION fields from /data/adb/pif.json (optional override)
 *      or /product/etc/pif.json (ROM-bundled Pixel Beta profile).
 *   2) Blocks AndroidKeyStore hardware attestation inside DroidGuard stack frames so
 *      unlocked devices gracefully fall back without requiring any external KSU module.
 *
 * Yields automatically when `persist.sys.pihooks.disable=true` (e.g. when OMK /
 * TrickyStore is explicitly installed) or `persist.sys.pihooks.allow_attestation=true`.
 */
public final class MeizuPifHooks {
    private static final String TAG = "MeizuPifHooks";
    private static final String GMS_UNSTABLE_PROCESS = "com.google.android.gms.unstable";
    private static final String[] PROFILE_PATHS = {
        "/data/adb/pif.json",
        "/product/etc/pif.json",
    };

    private static volatile boolean sIsGmsUnstable;
    private static volatile boolean sApplied;

    private MeizuPifHooks() {}

    public static void onNewApplication(Context context) {
        if (context == null || sApplied) {
            return;
        }
        String proc;
        try {
            proc = Application.getProcessName();
        } catch (Throwable t) {
            return;
        }
        if (!GMS_UNSTABLE_PROCESS.equals(proc)) {
            return;
        }
        if (getBoolProp("persist.sys.pihooks.disable", false)) {
            return;
        }
        sIsGmsUnstable = true;
        sApplied = true;
        try {
            applyProfile();
        } catch (Throwable ignored) {
        }
    }

    public static void onEngineGetCertificateChain() {
        if (!sIsGmsUnstable) {
            return;
        }
        if (getBoolProp("persist.sys.pihooks.disable", false)
                || getBoolProp("persist.sys.pihooks.allow_attestation", false)) {
            return;
        }
        boolean droidGuard = false;
        try {
            droidGuard = isCallerDroidGuard();
        } catch (Throwable ignored) {
        }
        if (droidGuard) {
            throw new UnsupportedOperationException();
        }
    }

    private static boolean isCallerDroidGuard() {
        StackTraceElement[] stack = Thread.currentThread().getStackTrace();
        if (stack == null) {
            return false;
        }
        for (StackTraceElement el : stack) {
            if (el == null) {
                continue;
            }
            String cls = el.getClassName();
            if (cls != null) {
                String lower = cls.toLowerCase(java.util.Locale.ROOT);
                if (lower.contains("droidguard")) {
                    return true;
                }
            }
        }
        return false;
    }

    private static void applyProfile() {
        String raw = loadProfileJson();
        if (raw == null || raw.isEmpty()) {
            return;
        }
        try {
            JSONObject obj = new JSONObject(raw);
            if (!obj.optBoolean("spoof_build", true)) {
                return;
            }
            setBuildString("BRAND", optStr(obj, "brand", "BRAND"));
            setBuildString("MANUFACTURER", optStr(obj, "manufacturer", "MANUFACTURER"));
            setBuildString("MODEL", optStr(obj, "model", "MODEL"));
            setBuildString("PRODUCT", optStr(obj, "product", "PRODUCT"));
            setBuildString("DEVICE", optStr(obj, "device", "DEVICE"));
            setBuildString("FINGERPRINT", optStr(obj, "fingerprint", "FINGERPRINT"));
            setBuildString("ID", optStr(obj, "id", "ID"));
            setBuildString("TYPE", optStr(obj, "build_type", "TYPE"));
            setBuildString("TAGS", optStr(obj, "tags", "TAGS"));

            setVersionString("RELEASE", optStr(obj, "release", "RELEASE"));
            setVersionString("INCREMENTAL", optStr(obj, "incremental", "INCREMENTAL"));
            setVersionString("SECURITY_PATCH", optStr(obj, "security_patch", "SECURITY_PATCH"));

            int firstApi = optInt(obj, "device_initial_sdk_int", "DEVICE_INITIAL_SDK_INT", -1);
            if (firstApi > 0) {
                setVersionInt("DEVICE_INITIAL_SDK_INT", firstApi);
            }
            if (getBoolProp("persist.sys.pihooks.debug", false)) {
                Log.d(TAG, "Applied built-in PIF profile: " + Build.PRODUCT + " / " + Build.FINGERPRINT);
            }
        } catch (Throwable t) {
            if (getBoolProp("persist.sys.pihooks.debug", false)) {
                Log.w(TAG, "Failed to apply built-in PIF profile: " + t);
            }
        }
    }

    private static String loadProfileJson() {
        for (String path : PROFILE_PATHS) {
            try {
                File f = new File(path);
                if (!f.isFile() || !f.canRead()) {
                    continue;
                }
                try (BufferedReader br = new BufferedReader(
                        new InputStreamReader(new FileInputStream(f), StandardCharsets.UTF_8))) {
                    StringBuilder sb = new StringBuilder();
                    String line;
                    while ((line = br.readLine()) != null) {
                        sb.append(line);
                    }
                    if (sb.length() > 0) {
                        return sb.toString();
                    }
                }
            } catch (Throwable ignored) {
            }
        }
        return null;
    }

    private static String optStr(JSONObject obj, String k1, String k2) {
        String v = obj.optString(k1, "");
        if (v != null && !v.isEmpty()) {
            return v;
        }
        v = obj.optString(k2, "");
        return (v != null && !v.isEmpty()) ? v : null;
    }

    private static int optInt(JSONObject obj, String k1, String k2, int def) {
        if (obj.has(k1)) {
            return obj.optInt(k1, def);
        }
        if (obj.has(k2)) {
            return obj.optInt(k2, def);
        }
        return def;
    }

    private static void setBuildString(String fieldName, String value) {
        if (value == null) {
            return;
        }
        try {
            Field f = Build.class.getDeclaredField(fieldName);
            f.setAccessible(true);
            f.set(null, value);
        } catch (Throwable ignored) {
        }
    }

    private static void setVersionString(String fieldName, String value) {
        if (value == null) {
            return;
        }
        try {
            Field f = Build.VERSION.class.getDeclaredField(fieldName);
            f.setAccessible(true);
            f.set(null, value);
        } catch (Throwable ignored) {
        }
    }

    private static void setVersionInt(String fieldName, int value) {
        try {
            Field f = Build.VERSION.class.getDeclaredField(fieldName);
            f.setAccessible(true);
            f.setInt(null, value);
        } catch (Throwable ignored) {
        }
    }

    private static boolean getBoolProp(String key, boolean def) {
        try {
            Class<?> sp = Class.forName("android.os.SystemProperties");
            Method m = sp.getMethod("getBoolean", String.class, boolean.class);
            Object res = m.invoke(null, key, def);
            return (res instanceof Boolean) ? (Boolean) res : def;
        } catch (Throwable ignored) {
            return def;
        }
    }
}
