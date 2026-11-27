package com.meizu.server;

import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Binder;
import android.os.IBinder;
import android.os.Parcel;
import android.os.RemoteException;
import android.util.Log;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.lang.reflect.Method;
import java.util.Collections;
import java.util.List;

/**
 * Authentic system_server implementation of Flyme's "device_states" binder service
 * (wire descriptor: "meizu.os.IDeviceStateService").
 *
 * Evaluates REAL system, hardware, and TEE security state without spoofing:
 *   - Flyme bootloader/kernel root properties (ro.boot.mz_rooted, ro.flyme.root.state)
 *   - Real su binaries and root manager packages
 *   - Hardware secure chip indicator (/proc/mz_info/sec)
 *   - Live Keystore2 -> KeyMint TEE & StrongBox security levels
 *   - Live HIDL TEE HAL registrations via hwservicemanager (IFAA, SOTER, QSEE/StarCore)
 */
public final class MeizuDeviceStateService extends Binder {
    private static final String TAG = "MeizuDeviceStateService";
    public static final String SERVICE_NAME = "device_states";
    public static final String DESCRIPTOR = "meizu.os.IDeviceStateService";

    private static final int TX_DO_COMMAND = IBinder.FIRST_CALL_TRANSACTION + 0;
    private static final int TX_DO_COMMAND_WITH_SIGN = IBinder.FIRST_CALL_TRANSACTION + 1;
    private static final int TX_DO_CHECK_STATE = IBinder.FIRST_CALL_TRANSACTION + 2;
    private static final int TX_DO_GET_INIT_NO = IBinder.FIRST_CALL_TRANSACTION + 3;
    private static final int TX_LOCK_RECOVERY_UNCHECKED = IBinder.FIRST_CALL_TRANSACTION + 4;
    private static final int TX_LOCK_RECOVERY_UNCHECKED_BY_HANDLE = IBinder.FIRST_CALL_TRANSACTION + 5;
    private static final int TX_IS_CTS_RUNNING = IBinder.FIRST_CALL_TRANSACTION + 6;
    private static final int TX_GET_PSN_AND_CHIP_ID = IBinder.FIRST_CALL_TRANSACTION + 7;
    private static final int TX_GET_ROOT_NONCE = IBinder.FIRST_CALL_TRANSACTION + 8;
    private static final int TX_GET_ROOT_SIGNATURE_CODE = IBinder.FIRST_CALL_TRANSACTION + 9;
    private static final int TX_SET_ROOT_SIGNATURE_CODE = IBinder.FIRST_CALL_TRANSACTION + 10;
    private static final int TX_GET_ROOT_VERSION = IBinder.FIRST_CALL_TRANSACTION + 11;
    private static final int TX_IS_MZKV_SUPPORTED = IBinder.FIRST_CALL_TRANSACTION + 12;
    private static final int TX_IS_NEED_REBOOT = IBinder.FIRST_CALL_TRANSACTION + 13;

    private static final int HANDLE_ROOT = 1;

    private static final String KEYSTORE2_SERVICE = "android.system.keystore2.IKeystoreService/default";
    private static final String KEYSTORE2_DESCRIPTOR = "android.system.keystore2.IKeystoreService";
    private static final int KEYSTORE2_TX_GET_SECURITY_LEVEL = IBinder.FIRST_CALL_TRANSACTION + 0;
    private static final int SECURITY_LEVEL_TRUSTED_ENVIRONMENT = 1;
    private static final int SECURITY_LEVEL_STRONGBOX = 2;

    private static final String HW_SERVICEMANAGER_IFACE = "android.hidl.manager@1.0::IServiceManager";
    private static final int HW_SERVICEMANAGER_TX_LIST = 4;

    private static final String[] SU_PATHS = {
        "/system/bin/su",
        "/system/xbin/su",
        "/vendor/bin/su",
        "/product/bin/su",
        "/system_ext/bin/su",
        "/odm/bin/su",
        "/sbin/su",
        "/su/bin/su",
        "/system/app/Superuser.apk",
    };

    private static final String[] ROOT_MANAGER_PKGS = {
        "com.topjohnwu.magisk",
        "me.weishu.kernelsu",
        "me.bmax.apatch",
        "eu.chainfire.supersu",
        "com.koushikdutta.superuser",
    };

    private final Context mContext;
    private volatile String mLastSummary = null;

    public MeizuDeviceStateService(Context context) {
        mContext = context;
        attachInterface(null, DESCRIPTOR);
    }

    @Override
    protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
        if (code == INTERFACE_TRANSACTION) {
            reply.writeString(DESCRIPTOR);
            return true;
        }
        switch (code) {
            case TX_DO_COMMAND: {
                data.enforceInterface(DESCRIPTOR);
                data.readInt();
                data.createByteArray();
                reply.writeNoException();
                reply.writeInt(-1);
                return true;
            }
            case TX_DO_COMMAND_WITH_SIGN: {
                data.enforceInterface(DESCRIPTOR);
                data.readInt();
                data.readString();
                reply.writeNoException();
                reply.writeInt(-1);
                return true;
            }
            case TX_DO_CHECK_STATE: {
                data.enforceInterface(DESCRIPTOR);
                int handle = data.readInt();
                int result = doCheckState(handle);
                reply.writeNoException();
                reply.writeInt(result);
                return true;
            }
            case TX_DO_GET_INIT_NO: {
                data.enforceInterface(DESCRIPTOR);
                data.readInt();
                data.createByteArray();
                reply.writeNoException();
                reply.writeInt(-1);
                return true;
            }
            case TX_LOCK_RECOVERY_UNCHECKED: {
                data.enforceInterface(DESCRIPTOR);
                reply.writeNoException();
                reply.writeInt(-1);
                return true;
            }
            case TX_LOCK_RECOVERY_UNCHECKED_BY_HANDLE: {
                data.enforceInterface(DESCRIPTOR);
                data.readInt();
                reply.writeNoException();
                reply.writeInt(-1);
                return true;
            }
            case TX_IS_CTS_RUNNING: {
                data.enforceInterface(DESCRIPTOR);
                boolean running = getSysPropBool("persist.sys.cts_state", false);
                reply.writeNoException();
                reply.writeInt(running ? 1 : 0);
                return true;
            }
            case TX_GET_PSN_AND_CHIP_ID: {
                data.enforceInterface(DESCRIPTOR);
                String psnChip = getPsnAndChipId();
                reply.writeNoException();
                reply.writeString(psnChip);
                return true;
            }
            case TX_GET_ROOT_NONCE: {
                data.enforceInterface(DESCRIPTOR);
                reply.writeNoException();
                reply.writeString(null);
                return true;
            }
            case TX_GET_ROOT_SIGNATURE_CODE: {
                data.enforceInterface(DESCRIPTOR);
                reply.writeNoException();
                reply.writeByteArray(null);
                return true;
            }
            case TX_SET_ROOT_SIGNATURE_CODE: {
                data.enforceInterface(DESCRIPTOR);
                data.createByteArray();
                reply.writeNoException();
                reply.writeInt(-1);
                return true;
            }
            case TX_GET_ROOT_VERSION: {
                data.enforceInterface(DESCRIPTOR);
                reply.writeNoException();
                reply.writeInt(2);
                return true;
            }
            case TX_IS_MZKV_SUPPORTED: {
                data.enforceInterface(DESCRIPTOR);
                boolean supported = new File("/dev/socket/mzkv_sock").exists()
                    || new File("/dev/block/by-name/mzkv").exists();
                reply.writeNoException();
                reply.writeInt(supported ? 1 : 0);
                return true;
            }
            case TX_IS_NEED_REBOOT: {
                data.enforceInterface(DESCRIPTOR);
                reply.writeNoException();
                reply.writeInt(0);
                return true;
            }
            default:
                return super.onTransact(code, data, reply, flags);
        }
    }

    /**
     * Evaluates authentic device security state for Flyme handle queries.
     * For handle == 1 (RemoteHandle.Root):
     *   returns 1 if rooted or hardware/TEE security stack is compromised/unavailable;
     *   returns 0 ONLY if all real checks pass.
     */
    private int doCheckState(int handle) {
        if (handle != HANDLE_ROOT) {
            return 0;
        }

        final long token = Binder.clearCallingIdentity();
        try {
            // 1. Authentic Flyme bootloader & runtime root flags (matches stock doCheckRootStateRpmb)
            String bootMzRooted = getSysProp("ro.boot.mz_rooted", "");
            boolean propMzRooted = "1".equals(bootMzRooted) || "rooted".equalsIgnoreCase(bootMzRooted);
            String flymeRootState = getSysProp("ro.flyme.root.state", "0");
            boolean propFlymeRooted = "1".equals(flymeRootState);

            // 2. Real su binary & root manager detection
            String foundSu = findSuBinary();
            String foundRootPkg = findRootManagerPackage();

            // 3. Real hardware secure chip verification (/proc/mz_info/sec)
            String secInfo = readFirstLine("/proc/mz_info/sec");
            boolean secChipOk = (secInfo != null) && secInfo.contains("Secure Chip");

            // 4. Real Keystore2 -> KeyMint TEE & StrongBox hardware security levels
            boolean keymintTeeLive = checkKeystore2SecurityLevel(SECURITY_LEVEL_TRUSTED_ENVIRONMENT);
            boolean hasStrongBoxFeature = mContext != null
                && mContext.getPackageManager() != null
                && mContext.getPackageManager().hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE);
            boolean strongBoxLive = checkKeystore2SecurityLevel(SECURITY_LEVEL_STRONGBOX);
            boolean strongBoxOk = !hasStrongBoxFeature || strongBoxLive;

            // 5. Real IFAA, SOTER, and QSEE/StarCore TEE HAL presence via hwservicemanager
            List<String> hwServices = listHidlServices();
            boolean ifaaLive = false;
            boolean soterLive = false;
            boolean qseeLive = false;
            for (String svc : hwServices) {
                if (svc.contains("vendor.meizu.hardware.ifaa@") && svc.contains("IIFAADaemon")) {
                    ifaaLive = true;
                } else if (svc.contains("vendor.qti.hardware.soter@") && svc.contains("ISoter")) {
                    soterLive = true;
                } else if (svc.contains("IQSEECom") || svc.contains("IStarCore")) {
                    qseeLive = true;
                }
            }
            boolean teeHalOk = (ifaaLive || soterLive) && qseeLive;

            boolean compromised = propMzRooted
                || propFlymeRooted
                || (foundSu != null)
                || (foundRootPkg != null)
                || !secChipOk
                || !keymintTeeLive
                || !strongBoxOk
                || !teeHalOk;

            int result = compromised ? 1 : 0;
            String summary = "result=" + result
                + " mz_rooted=" + (bootMzRooted.isEmpty() ? "unset" : bootMzRooted)
                + " flyme_root=" + flymeRootState
                + " su=" + (foundSu != null ? foundSu : "none")
                + " rootPkg=" + (foundRootPkg != null ? foundRootPkg : "none")
                + " secChip=" + secChipOk
                + " keymintTee=" + keymintTeeLive
                + " strongbox=" + (hasStrongBoxFeature ? (strongBoxLive ? "live" : "dead") : (strongBoxLive ? "live" : "absent"))
                + " ifaa=" + ifaaLive
                + " soter=" + soterLive
                + " qsee=" + qseeLive;

            if (!summary.equals(mLastSummary)) {
                mLastSummary = summary;
                Log.i(TAG, "doCheckState(1): " + summary);
            }
            return result;
        } catch (Throwable t) {
            Log.e(TAG, "doCheckState(" + handle + ") failed, failing closed", t);
            return 1;
        } finally {
            Binder.restoreCallingIdentity(token);
        }
    }

    private String getPsnAndChipId() {
        final long token = Binder.clearCallingIdentity();
        try {
            String psn = readFirstLine("/proc/mz_info/psn");
            String chipId = readFirstLine("/proc/mz_info/chipid");
            if (psn == null && chipId == null) {
                return null;
            }
            return (psn != null ? psn : "") + "_" + (chipId != null ? chipId : "");
        } finally {
            Binder.restoreCallingIdentity(token);
        }
    }

    private String findSuBinary() {
        for (String path : SU_PATHS) {
            if (new File(path).exists()) {
                return path;
            }
        }
        String envPath = System.getenv("PATH");
        if (envPath != null) {
            for (String dir : envPath.split(":")) {
                if (dir == null || dir.isEmpty()) {
                    continue;
                }
                File f = new File(dir, "su");
                if (f.exists()) {
                    return f.getPath();
                }
            }
        }
        return null;
    }

    private String findRootManagerPackage() {
        if (mContext == null) {
            return null;
        }
        PackageManager pm = mContext.getPackageManager();
        if (pm == null) {
            return null;
        }
        for (String pkg : ROOT_MANAGER_PKGS) {
            try {
                pm.getPackageInfo(pkg, 0);
                return pkg;
            } catch (PackageManager.NameNotFoundException ignored) {
                // Not installed
            } catch (Throwable ignored) {
                // Ignore transient PM error
            }
        }
        return null;
    }

    private static boolean checkKeystore2SecurityLevel(int securityLevel) {
        IBinder ks = checkService(KEYSTORE2_SERVICE);
        if (ks == null || !ks.pingBinder()) {
            return false;
        }
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(KEYSTORE2_DESCRIPTOR);
            data.writeInt(securityLevel);
            if (!ks.transact(KEYSTORE2_TX_GET_SECURITY_LEVEL, data, reply, 0)) {
                return false;
            }
            reply.readException();
            IBinder secLevelBinder = reply.readStrongBinder();
            return secLevelBinder != null && secLevelBinder.pingBinder();
        } catch (Throwable t) {
            return false;
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    @SuppressWarnings("unchecked")
    private static List<String> listHidlServices() {
        // 1. Prefer generated android.hidl.manager.V1_0.IServiceManager if present on bootclasspath
        try {
            Class<?> smCls = Class.forName("android.hidl.manager.V1_0.IServiceManager");
            Object sm = smCls.getMethod("getService").invoke(null);
            if (sm != null) {
                Object res = smCls.getMethod("list").invoke(sm);
                if (res instanceof List) {
                    return (List<String>) res;
                }
            }
        } catch (Throwable ignored) {
            // Fall through to raw HwBinder transact
        }

        // 2. Fallback: raw HwBinder.getService + HwParcel TX 4 (list)
        try {
            Class<?> hwBinderCls = Class.forName("android.os.HwBinder");
            Class<?> iHwBinderCls = Class.forName("android.os.IHwBinder");
            Class<?> hwParcelCls = Class.forName("android.os.HwParcel");
            Object smBinder = hwBinderCls
                .getMethod("getService", String.class, String.class, boolean.class)
                .invoke(null, HW_SERVICEMANAGER_IFACE, "default", Boolean.FALSE);
            if (smBinder == null) {
                return Collections.emptyList();
            }
            Object req = hwParcelCls.getConstructor().newInstance();
            Object rep = hwParcelCls.getConstructor().newInstance();
            try {
                hwParcelCls.getMethod("writeInterfaceToken", String.class)
                    .invoke(req, HW_SERVICEMANAGER_IFACE);
                iHwBinderCls.getMethod("transact", int.class, hwParcelCls, hwParcelCls, int.class)
                    .invoke(smBinder, HW_SERVICEMANAGER_TX_LIST, req, rep, 0);
                hwParcelCls.getMethod("verifySuccess").invoke(rep);
                hwParcelCls.getMethod("releaseTemporaryStorage").invoke(req);
                Object vec = hwParcelCls.getMethod("readStringVector").invoke(rep);
                if (vec instanceof List) {
                    return (List<String>) vec;
                }
            } finally {
                hwParcelCls.getMethod("release").invoke(rep);
            }
        } catch (Throwable t) {
            Log.w(TAG, "listHidlServices failed: " + t);
        }
        return Collections.emptyList();
    }

    private static IBinder checkService(String name) {
        try {
            Class<?> sm = Class.forName("android.os.ServiceManager");
            Method m = sm.getMethod("checkService", String.class);
            return (IBinder) m.invoke(null, name);
        } catch (Throwable t) {
            return null;
        }
    }

    private static String getSysProp(String key, String def) {
        try {
            Class<?> sp = Class.forName("android.os.SystemProperties");
            Method m = sp.getMethod("get", String.class, String.class);
            String v = (String) m.invoke(null, key, def);
            return v != null ? v : def;
        } catch (Throwable t) {
            return def;
        }
    }

    private static boolean getSysPropBool(String key, boolean def) {
        try {
            Class<?> sp = Class.forName("android.os.SystemProperties");
            Method m = sp.getMethod("getBoolean", String.class, boolean.class);
            Object v = m.invoke(null, key, def);
            return v instanceof Boolean ? (Boolean) v : def;
        } catch (Throwable t) {
            return def;
        }
    }

    private static String readFirstLine(String path) {
        File f = new File(path);
        if (!f.exists()) {
            return null;
        }
        try (BufferedReader br = new BufferedReader(new FileReader(f))) {
            String line = br.readLine();
            return line != null ? line.trim() : "";
        } catch (Throwable t) {
            Log.w(TAG, "Failed reading " + path + ": " + t);
            return null;
        }
    }
}
