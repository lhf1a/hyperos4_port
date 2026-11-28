package com.meizu.server;

import android.content.Context;
import android.os.IBinder;
import android.util.Log;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * Narrowly scoped system_server helper injected into services.jar:
 *   1) maybeSkipVerify(): permits V3 signing-block cert extraction without digest
 *      re-verification STRICTLY for patched /system/app/NQNfcNci (com.android.nfc)
 *      and /system/app/SecureElement (com.android.se), preserving Xiaomi platform
 *      cert identity while keeping verification 100% enforced for all other apps.
 *   2) applyPackageCompat(): attaches shared library `com.meizu.brand.compat` and
 *      AppComponentFactory `com.meizu.compat.MeizuAppComponentFactory` STRICTLY to
 *      the 5 Flyme Wallet / UnionPay / SmartCard / MzAccount / MzPay system APKs so
 *      their processes see Build.BRAND/MANUFACTURER="meizu" without altering global
 *      HyperOS properties or resigning the APKs.
 */
public final class MeizuCompatHelper {
    private static final String TAG = "MeizuCompatHelper";
    private static final String LIB_NAME = "com.meizu.brand.compat";
    private static final String FACTORY_CLASS = "com.meizu.compat.MeizuAppComponentFactory";

    private static final Set<String> BRAND_COMPAT_PKGS = new HashSet<>(Arrays.asList(
        "com.meizu.mznfcpay",
        "com.unionpay.tsmservice",
        "com.flyme.smartcard",
        "com.meizu.account",
        "com.meizu.account.pay",
        "com.flyme.bxcamera"
    ));

    private static volatile Method sGetPackageName;
    private static volatile Method sGetPath;
    private static volatile Method sGetUsesOptionalLibraries;
    private static volatile Method sAddUsesOptionalLibrary;
    private static volatile Method sSetAppComponentFactory;

    private MeizuCompatHelper() {}

    public static boolean maybeSkipVerify(Object parsedPkg, boolean origSkipVerify) {
        if (origSkipVerify || parsedPkg == null) {
            return origSkipVerify;
        }
        try {
            String pkgName = getPackageName(parsedPkg);
            if (!"com.android.nfc".equals(pkgName) && !"com.android.se".equals(pkgName)) {
                return false;
            }
            String path = getPath(parsedPkg);
            if (path != null && path.startsWith("/system/app/")) {
                return true;
            }
        } catch (Throwable t) {
            Log.w(TAG, "maybeSkipVerify error: " + t);
        }
        return false;
    }

    @SuppressWarnings("unchecked")
    public static void applyPackageCompat(Object parsedPkg) {
        if (parsedPkg == null) {
            return;
        }
        try {
            String pkgName = getPackageName(parsedPkg);
            if (!BRAND_COMPAT_PKGS.contains(pkgName)) {
                return;
            }
            String path = getPath(parsedPkg);
            if (path == null || !path.startsWith("/system/")) {
                return;
            }

            Method getOptLibs = sGetUsesOptionalLibraries;
            if (getOptLibs == null) {
                getOptLibs = parsedPkg.getClass().getMethod("getUsesOptionalLibraries");
                sGetUsesOptionalLibraries = getOptLibs;
            }
            List<String> optLibs = (List<String>) getOptLibs.invoke(parsedPkg);
            if (optLibs == null || !optLibs.contains(LIB_NAME)) {
                Method addOptLib = sAddUsesOptionalLibrary;
                if (addOptLib == null) {
                    addOptLib = parsedPkg.getClass().getMethod("addUsesOptionalLibrary", int.class, String.class);
                    sAddUsesOptionalLibrary = addOptLib;
                }
                addOptLib.invoke(parsedPkg, 0, LIB_NAME);
            }

            Method setFactory = sSetAppComponentFactory;
            if (setFactory == null) {
                setFactory = parsedPkg.getClass().getMethod("setAppComponentFactory", String.class);
                sSetAppComponentFactory = setFactory;
            }
            setFactory.invoke(parsedPkg, FACTORY_CLASS);
            Log.i(TAG, "Applied Meizu brand compat factory for " + pkgName);
        } catch (Throwable t) {
            Log.w(TAG, "applyPackageCompat error: " + t);
        }
    }

    public static boolean shouldRequireExplicitReceiverExport(String callerPackage, boolean origRequire) {
        if (!origRequire || callerPackage == null) {
            return origRequire;
        }
        return !BRAND_COMPAT_PKGS.contains(callerPackage);
    }

    public static void registerDeviceStateService(Context context) {
        allowFlymeWalletDeviceIdentifiers();
        try {
            MeizuDeviceStateService svc = new MeizuDeviceStateService(context);
            Class<?> sm = Class.forName("android.os.ServiceManager");
            Method addService = sm.getMethod("addService", String.class, IBinder.class);
            addService.invoke(null, MeizuDeviceStateService.SERVICE_NAME, svc);
            Log.i(TAG, "Registered authentic " + MeizuDeviceStateService.SERVICE_NAME + " service");
        } catch (Throwable t) {
            Log.e(TAG, "Failed to register " + MeizuDeviceStateService.SERVICE_NAME + " service", t);
        }
    }

    @SuppressWarnings("unchecked")
    private static void allowFlymeWalletDeviceIdentifiers() {
        try {
            Class<?> cls = Class.forName(
                "com.android.server.pm.permission.MiPermissionManagerServiceImpl"
            );
            Field f = cls.getDeclaredField("sAllowedList");
            f.setAccessible(true);
            Object val = f.get(null);
            if (val instanceof Set) {
                Set<String> allowed = (Set<String>) val;
                allowed.add("com.meizu.mznfcpay");
                allowed.add("com.unionpay.tsmservice");
                allowed.add("com.flyme.smartcard");
                allowed.add("com.meizu.account");
                allowed.add("com.meizu.account.pay");
                Log.i(TAG, "Whitelisted Flyme Wallet packages in MiPermissionManagerServiceImpl");
            }
        } catch (Throwable t) {
            Log.w(TAG, "Failed to whitelist Flyme Wallet device identifiers: " + t);
        }
    }

    private static String getPackageName(Object parsedPkg) throws Exception {
        Method m = sGetPackageName;
        if (m == null) {
            m = parsedPkg.getClass().getMethod("getPackageName");
            sGetPackageName = m;
        }
        return (String) m.invoke(parsedPkg);
    }

    private static String getPath(Object parsedPkg) throws Exception {
        Method m = sGetPath;
        if (m == null) {
            m = parsedPkg.getClass().getMethod("getPath");
            sGetPath = m;
        }
        return (String) m.invoke(parsedPkg);
    }
}
