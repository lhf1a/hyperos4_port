package com.android.se;

import android.content.Context;
import android.content.Intent;
import android.os.Binder;
import android.util.Log;

import java.lang.reflect.Constructor;
import java.lang.reflect.Method;

/**
 * Flyme SecureElement compatibility hooks invoked from HyperOS 4 SecureElement.apk:
 *   1) Lazy-initializes Flyme's MzEseAccess (which enables DCEP setting mp_dcep_rls=1
 *      and verifies calling packages against Flyme's VistorList / Meizu / Dcep / Tms certs).
 *   2) Emits `com.meizu.nfc.action.SET_DEFAULT_CARD` when an eSE default-card APDU
 *      (INS=0xF0, P1=0x01) succeeds with SW=9000, matching Flyme Terminal.transmitInternal().
 */
public final class MzTerminalCompat {
    private static final String TAG = "MzTerminalCompat";
    private static final char[] HEX = "0123456789ABCDEF".toCharArray();

    private static volatile Object sMzEseAccess;
    private static volatile Method sCheckPackageAccess;

    private MzTerminalCompat() {}

    public static void init(Context ctx) {
        ensureAccess(ctx);
    }

    private static Object ensureAccess(Context ctx) {
        Object inst = sMzEseAccess;
        if (inst != null || ctx == null) {
            return inst;
        }
        synchronized (MzTerminalCompat.class) {
            if (sMzEseAccess != null) {
                return sMzEseAccess;
            }
            try {
                Context appCtx = ctx.getApplicationContext();
                if (appCtx == null) {
                    appCtx = ctx;
                }
                Class<?> cls = Class.forName("com.android.se.MzEseAccess");
                Constructor<?> ctor = cls.getConstructor(Context.class);
                Object created = ctor.newInstance(appCtx);
                Method chk = cls.getDeclaredMethod("checkPackageAccess", String.class);
                chk.setAccessible(true);
                sCheckPackageAccess = chk;
                sMzEseAccess = created;
            } catch (Throwable t) {
                Log.w(TAG, "Failed to initialize MzEseAccess: " + t);
            }
            return sMzEseAccess;
        }
    }

    public static boolean hasFullAccess(Context ctx, String pkgName) {
        if (ctx == null) {
            return false;
        }
        try {
            String targetPkg = pkgName;
            if (targetPkg == null || targetPkg.isEmpty()) {
                String[] pkgs = ctx.getPackageManager().getPackagesForUid(Binder.getCallingUid());
                if (pkgs != null && pkgs.length > 0) {
                    targetPkg = pkgs[0];
                }
            }
            if (targetPkg == null || targetPkg.isEmpty()) {
                return false;
            }
            Object access = ensureAccess(ctx);
            Method chk = sCheckPackageAccess;
            if (access == null || chk == null) {
                return false;
            }
            Object res = chk.invoke(access, targetPkg);
            return Boolean.TRUE.equals(res);
        } catch (Throwable t) {
            Log.w(TAG, "hasFullAccess check failed: " + t);
            return false;
        }
    }

    public static void maybeBroadcastSetDefaultCard(
            Context ctx, String termName, byte[] cmd, byte[] resp) {
        if (ctx == null || termName == null || !termName.startsWith("eSE")) {
            return;
        }
        if (cmd == null || cmd.length < 5 || resp == null || resp.length != 2) {
            return;
        }
        int ins = cmd[1] & 0xff;
        int p1 = cmd[2] & 0xff;
        if (ins != 0xF0 || p1 != 0x01) {
            return;
        }
        int sw1 = resp[0] & 0xff;
        int sw2 = resp[1] & 0xff;
        if (sw1 != 0x90 || sw2 != 0x00) {
            return;
        }
        try {
            int p2 = cmd[3] & 0xff;
            int aidByteLen = cmd[4] & 0xff;
            int availBytes = Math.max(0, cmd.length - 5);
            int copyBytes = Math.min(aidByteLen, availBytes);
            String aidHex = toHex(cmd, 5, copyBytes);

            Intent intent = new Intent("com.meizu.nfc.action.SET_DEFAULT_CARD");
            intent.putExtra("com.meizu.nfc.EXTRA_AID", aidHex);
            intent.putExtra("com.meizu.nfc.EXTRA_IS_DEFAULT_CARD", p2 == 1);
            ctx.sendBroadcast(intent);
        } catch (Throwable t) {
            Log.w(TAG, "Failed to broadcast SET_DEFAULT_CARD: " + t);
        }
    }

    private static String toHex(byte[] buf, int off, int len) {
        char[] out = new char[len * 2];
        for (int i = 0; i < len; i++) {
            int b = buf[off + i] & 0xff;
            out[i * 2] = HEX[b >>> 4];
            out[i * 2 + 1] = HEX[b & 0x0f];
        }
        return new String(out);
    }
}
