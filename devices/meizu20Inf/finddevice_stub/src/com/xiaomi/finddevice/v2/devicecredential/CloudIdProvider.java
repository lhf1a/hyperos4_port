package com.xiaomi.finddevice.v2.devicecredential;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.Uri;
import android.os.Binder;
import android.os.Bundle;
import android.os.Process;
import android.provider.Settings;
import android.text.TextUtils;
import android.util.Base64;
import android.util.Log;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;

/**
 * Compatibility provider for content://com.xiaomi.cloud.cloudidprovider.
 *
 * On HyperOS 4 (ro.miui.restrict_imei=1), CloudTelephonyManager across
 * MIUICloudService, MIUICloudBackup, MIUIMiCloudSync, and XiaomiSimActivateServiceCn
 * calls getCloudId on this authority to obtain the per-device cloud ID.
 * Stock MIUIFindDeviceCN computes Base64(SHA-1(android_id + "9261068627204299"))
 * + "@" + callingUserId.
 */
public class CloudIdProvider extends ContentProvider {
    private static final String TAG = "CloudIdProvider";
    private static final String METHOD_GET_CLOUD_ID = "getCloudId";
    private static final String KEY_RESULT_ID = "result_id";
    private static final String CLOUD_ID_SALT = "9261068627204299";
    private static final int PER_USER_RANGE = 100000;

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public Bundle call(String method, String arg, Bundle extras) {
        if (!METHOD_GET_CLOUD_ID.equals(method)) {
            Log.w(TAG, "Unsupported method: " + method);
            return null;
        }
        Context context = getContext();
        if (context == null) {
            return null;
        }
        int callingUid = Binder.getCallingUid();
        if (!isAuthorizedCaller(context, callingUid)) {
            Log.w(TAG, "Rejecting unauthorized getCloudId caller uid=" + callingUid
                    + " pkg=" + getCallingPackage());
            return null;
        }

        String cloudId = buildCloudId(context, callingUid / PER_USER_RANGE);
        if (TextUtils.isEmpty(cloudId)) {
            Log.e(TAG, "getCloudId failed: android_id unavailable");
            return null;
        }
        Bundle result = new Bundle();
        result.putString(KEY_RESULT_ID, cloudId);
        return result;
    }

    private static boolean isAuthorizedCaller(Context context, int callingUid) {
        int appId = callingUid % PER_USER_RANGE;
        if (appId == Process.ROOT_UID
                || appId == Process.SYSTEM_UID
                || appId == Process.PHONE_UID
                || appId == Process.SHELL_UID) {
            return true;
        }
        PackageManager pm = context.getPackageManager();
        if (pm == null) {
            return false;
        }
        String[] pkgs = pm.getPackagesForUid(callingUid);
        if (pkgs == null) {
            return false;
        }
        for (String pkg : pkgs) {
            try {
                ApplicationInfo info = pm.getApplicationInfo(pkg, 0);
                if ((info.flags & (ApplicationInfo.FLAG_SYSTEM
                        | ApplicationInfo.FLAG_UPDATED_SYSTEM_APP)) != 0) {
                    return true;
                }
            } catch (PackageManager.NameNotFoundException ignored) {
            }
        }
        return false;
    }

    private static String buildCloudId(Context context, int userId) {
        String androidId = Settings.Secure.getString(
                context.getContentResolver(), Settings.Secure.ANDROID_ID);
        if (TextUtils.isEmpty(androidId)) {
            return null;
        }
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-1");
            byte[] digest = md.digest((androidId + CLOUD_ID_SALT).getBytes(StandardCharsets.UTF_8));
            String encoded = Base64.encodeToString(digest, Base64.NO_WRAP);
            return encoded + "@" + userId;
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException("SHA-1 unavailable", e);
        }
    }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
        return null;
    }

    @Override
    public String getType(Uri uri) {
        return null;
    }

    @Override
    public Uri insert(Uri uri, ContentValues values) {
        return null;
    }

    @Override
    public int delete(Uri uri, String selection, String[] selectionArgs) {
        return 0;
    }

    @Override
    public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
        return 0;
    }
}
