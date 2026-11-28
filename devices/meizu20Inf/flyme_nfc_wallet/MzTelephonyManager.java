package android.telephony;

import android.app.Application;
import android.content.Context;
import android.text.TextUtils;

import java.lang.reflect.Method;

/**
 * Minimal Flyme MzTelephonyManager compatibility class bundled in meizu-brand-compat.jar
 * (loaded ONLY by Flyme Wallet / UnionPay / SmartCard / MzAccount / MzPay / XjCamera).
 *
 * Delegates getDeviceId() to TelephonyManager.getImei(0) / getImei() / getDeviceId()
 * using the app's own READ_PRIVILEGED_PHONE_STATE permission (whitelisted in
 * MiPermissionManagerServiceImpl.sAllowedList by MeizuCompatHelper).
 */
public final class MzTelephonyManager {
    private MzTelephonyManager() {}

    public static String getDeviceId() {
        return getDeviceId(currentAppContext(), 0);
    }

    public static String getDeviceId(Context context) {
        return getDeviceId(context, 0);
    }

    @SuppressWarnings("deprecation")
    public static String getDeviceId(Context context, int slotIndex) {
        Context ctx = (context != null) ? context : currentAppContext();
        if (ctx == null) {
            return null;
        }
        try {
            TelephonyManager tm = (TelephonyManager) ctx.getSystemService(Context.TELEPHONY_SERVICE);
            if (tm == null) {
                return null;
            }
            try {
                String imei = tm.getImei(slotIndex);
                if (!TextUtils.isEmpty(imei)) {
                    return imei;
                }
            } catch (Throwable ignored) {
            }
            try {
                String imei = tm.getImei();
                if (!TextUtils.isEmpty(imei)) {
                    return imei;
                }
            } catch (Throwable ignored) {
            }
            try {
                String id = tm.getDeviceId();
                if (!TextUtils.isEmpty(id)) {
                    return id;
                }
            } catch (Throwable ignored) {
            }
        } catch (Throwable ignored) {
        }
        return null;
    }

    private static Context currentAppContext() {
        try {
            Class<?> at = Class.forName("android.app.ActivityThread");
            Method m = at.getMethod("currentApplication");
            Object app = m.invoke(null);
            if (app instanceof Application) {
                return (Application) app;
            }
        } catch (Throwable ignored) {
        }
        return null;
    }
}
