package com.meizu.server;

import android.content.Context;
import android.os.IBinder;
import android.util.Log;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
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
    private static volatile Boolean sIsPvtDisplayPanel;

    private static final String PANEL_INFO_PATH = "/sys/kernel/display_drivers/panel_info";
    private static final String CMDLINE_PATH = "/proc/cmdline";

    // Stock Flyme 12.5.1 config_newScreenAutoBrightnessDisplayValuesNits for NT37290_BOE_PVT
    private static final float[] PVT_AUTO_BRIGHTNESS_NITS = new float[] {
        6.1f, 6.1f, 22.0f, 40.0f, 65.0f, 75.0f, 85.0f, 100.0f,
        118.3f, 149.1f, 170.1f, 235.1f, 272.6f, 306.3f, 355.7f, 395.2f,
        501.0f, 580.0f, 964.0f, 1273.0f
    };

    private MeizuCompatHelper() {}

    /**
     * Detects whether this m2392 unit carries the retail PVT panel (NT37290_BOE_PVT, gamma DBV)
     * or the non-PVT batch (NT37290_BOE, linear DBV). Mirrors Flyme BrightnessSynchronizer.isNewScreen().
     */
    public static boolean isPvtDisplayPanel() {
        Boolean cached = sIsPvtDisplayPanel;
        if (cached != null) {
            return cached;
        }
        boolean isPvt = false;
        String source = "default";
        String panelInfo = readFirstLine(PANEL_INFO_PATH);
        if (panelInfo != null && !panelInfo.isEmpty()) {
            isPvt = panelInfo.toUpperCase(Locale.ROOT).contains("PVT");
            source = "panel_info=" + panelInfo;
        } else {
            String cmdline = readFirstLine(CMDLINE_PATH);
            if (cmdline != null && !cmdline.isEmpty()) {
                isPvt = cmdline.toLowerCase(Locale.ROOT).contains("nt37290_boe_pvt");
                source = "cmdline";
            }
        }
        sIsPvtDisplayPanel = isPvt;
        Log.i(TAG, "Display panel batch: " + (isPvt ? "NT37290_BOE_PVT" : "NT37290_BOE")
                + " (" + source + ")");
        return isPvt;
    }

    /**
     * Redirects DisplayDeviceConfig to the sibling *_pvt.xml calibration file on NT37290_BOE_PVT
     * units while keeping the default XML on non-PVT NT37290_BOE units.
     */
    public static File resolveDisplayConfigFile(File configFile) {
        if (configFile == null || !isPvtDisplayPanel()) {
            return configFile;
        }
        String name = configFile.getName();
        if (!"display_id_4630946425541686403.xml".equals(name)
                && !"display_port_131.xml".equals(name)) {
            return configFile;
        }
        File pvtFile = new File(configFile.getParentFile(),
                name.substring(0, name.length() - 4) + "_pvt.xml");
        if (pvtFile.isFile()) {
            Log.i(TAG, "Using PVT DisplayDeviceConfig: " + pvtFile.getPath());
            return pvtFile;
        }
        return configFile;
    }

    /**
     * Selects stock Flyme 12.5.1 PVT auto-brightness nits curve on NT37290_BOE_PVT panels
     * while preserving the overlay's non-PVT curve on NT37290_BOE panels.
     */
    public static float[] resolveAutoBrightnessNits(float[] nits) {
        if (nits != null && nits.length == PVT_AUTO_BRIGHTNESS_NITS.length && isPvtDisplayPanel()) {
            return PVT_AUTO_BRIGHTNESS_NITS.clone();
        }
        return nits;
    }

    private static String readFirstLine(String path) {
        try (BufferedReader br = new BufferedReader(new FileReader(path))) {
            String line = br.readLine();
            return line != null ? line.trim() : null;
        } catch (Throwable ignored) {
            return null;
        }
    }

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
