package com.xiaomi.finddevice.v2;

import android.app.Service;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Binder;
import android.os.IBinder;
import android.provider.Settings;
import android.text.TextUtils;

import com.xiaomi.security.devicecredential.ISecurityDeviceCredentialManager;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;

/**
 * Stub service for com.xiaomi.finddevice.action.BIND_SECURITY_DEVICE_CREDENTIAL.
 *
 * On m2392 (non-Xiaomi TEE), Xiaomi's vendor IMTService / miui.sedc daemon does not exist.
 * Without this bound service, SecurityDeviceCredentialAbility falls back to
 * SecurityDeviceCredentialManager.getService(), which loops forever every 500 ms calling
 * ServiceManager.getService("miui.sedc") — causing a 30 s timeout in AnalyticsCore
 * DeviceDetectManager.getDeviceValidationToken() (stalling Xiaomi App Store downloads in
 * "连接中") and permanently leaking 500 ms polling threads in com.miui.analytics and
 * com.miui.virtualsim.
 *
 * For com.miui.cloudbackup specifically, FidSignatureManager only queries
 * isThisDeviceSupported() and getSecurityDeviceId() (never sign()) to derive its local
 * MD5 device_token_v2. When isThisDeviceSupported() returns false, MIUICloudBackup falls
 * back to NetworkInterface.getByName("wlan0").getHardwareAddress(), which returns null on
 * modern Android and aborts BackupPrepareTask with UnknownDeviceInfoException. Scoped to
 * com.miui.cloudbackup alone, we return a stable per-device synthetic ID while keeping
 * isThisDeviceSupported()=false for all callers that expect TEE-signed credentials.
 */
public class SecurityDeviceCredentialService extends Service {
    private static final String PKG_CLOUD_BACKUP = "com.miui.cloudbackup";
    private static final String CLOUD_BACKUP_FID_PREFIX = "m2392-cloudbackup-fid:";

    private final ISecurityDeviceCredentialManager.Stub mBinder =
            new ISecurityDeviceCredentialManager.Stub() {
                @Override
                public boolean isThisDeviceSupported() {
                    return isCloudBackupCaller();
                }

                @Override
                public String getSecurityDeviceId() {
                    if (isCloudBackupCaller()) {
                        return buildCloudBackupDeviceId();
                    }
                    return "";
                }

                @Override
                public byte[] sign(int keyType, byte[] data, boolean reloadIfNecessary) {
                    return null;
                }

                @Override
                public void forceReload() {
                    throw new UnsupportedOperationException(
                            "Security device credential is not supported on m2392");
                }
            };

    private boolean isCloudBackupCaller() {
        PackageManager pm = getPackageManager();
        if (pm == null) {
            return false;
        }
        String[] pkgs = pm.getPackagesForUid(Binder.getCallingUid());
        if (pkgs == null) {
            return false;
        }
        for (String pkg : pkgs) {
            if (PKG_CLOUD_BACKUP.equals(pkg)) {
                return true;
            }
        }
        return false;
    }

    private String buildCloudBackupDeviceId() {
        String androidId = Settings.Secure.getString(
                getContentResolver(), Settings.Secure.ANDROID_ID);
        if (TextUtils.isEmpty(androidId)) {
            return "";
        }
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            byte[] digest = md.digest((CLOUD_BACKUP_FID_PREFIX + androidId)
                    .getBytes(StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder(digest.length * 2);
            for (byte b : digest) {
                sb.append(Character.forDigit((b >> 4) & 0xF, 16));
                sb.append(Character.forDigit(b & 0xF, 16));
            }
            return sb.toString();
        } catch (NoSuchAlgorithmException e) {
            return androidId;
        }
    }

    @Override
    public IBinder onBind(Intent intent) {
        return mBinder;
    }
}
