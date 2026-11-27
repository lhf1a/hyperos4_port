package com.xiaomi.finddevice.v2;

import android.app.Service;
import android.content.Intent;
import android.os.IBinder;

import com.xiaomi.security.devicecredential.ISecurityDeviceCredentialManager;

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
 */
public class SecurityDeviceCredentialService extends Service {
    private static final ISecurityDeviceCredentialManager.Stub sBinder =
            new ISecurityDeviceCredentialManager.Stub() {
                @Override
                public boolean isThisDeviceSupported() {
                    return false;
                }

                @Override
                public String getSecurityDeviceId() {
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

    @Override
    public IBinder onBind(Intent intent) {
        return sBinder;
    }
}
