package meizu.os;

import android.content.Context;
import android.os.IBinder;
import android.os.RemoteException;

import java.lang.reflect.Method;

/**
 * Minimal Flyme DeviceStateManager client wrapper backed by the authentic
 * "device_states" system binder service.
 */
public class DeviceStateManager {
    private static final String SERVICE_NAME = "device_states";

    public enum RemoteHandle {
        None,
        Root,
        Unroot,
        Lock,
        Lock_Report_Loss,
        Unlock,
        Screen_Password
    }

    public Context mContext;

    public DeviceStateManager(Context context) {
        mContext = context;
    }

    private static IDeviceStateService getService() {
        try {
            Class<?> sm = Class.forName("android.os.ServiceManager");
            Method getSvc = sm.getMethod("getService", String.class);
            IBinder b = (IBinder) getSvc.invoke(null, SERVICE_NAME);
            return IDeviceStateService.Stub.asInterface(b);
        } catch (Throwable t) {
            return null;
        }
    }

    public static int doCheckState(int handle) {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? -3 : svc.doCheckState(handle);
        } catch (RemoteException e) {
            return -3;
        }
    }

    public static boolean isCtsRunningStatic() {
        try {
            Class<?> sp = Class.forName("android.os.SystemProperties");
            Method getBool = sp.getMethod("getBoolean", String.class, boolean.class);
            return Boolean.TRUE.equals(getBool.invoke(null, "persist.sys.cts_state", false));
        } catch (Throwable t) {
            return false;
        }
    }

    public int doCommand(int handle, byte[] rsaData) {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? -3 : svc.doCommand(handle, rsaData);
        } catch (RemoteException e) {
            return -3;
        }
    }

    public int doCommandWithSign(int handle, String sign) {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? -3 : svc.doCommandWithSign(handle, sign);
        } catch (RemoteException e) {
            return -3;
        }
    }

    public int doGetInitNo(int handle, byte[] inData) {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? -3 : svc.doGetInitNo(handle, inData);
        } catch (RemoteException e) {
            return -3;
        }
    }

    public int lockRecoveryUnchecked() {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? -3 : svc.lockRecoveryUnchecked();
        } catch (RemoteException e) {
            return -3;
        }
    }

    public int lockRecoveryUncheckedByHandle(int handle) {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? -3 : svc.lockRecoveryUncheckedByHandle(handle);
        } catch (RemoteException e) {
            return -3;
        }
    }

    public boolean isCtsRunning() {
        try {
            IDeviceStateService svc = getService();
            return svc != null && svc.isCtsRunning();
        } catch (RemoteException e) {
            return false;
        }
    }

    public String getPsnAndChipId() {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? null : svc.getPsnAndChipId();
        } catch (RemoteException e) {
            return null;
        }
    }

    public String getRootNonce() {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? null : svc.getRootNonce();
        } catch (RemoteException e) {
            return null;
        }
    }

    public byte[] getRootSignatureCode() {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? null : svc.getRootSignatureCode();
        } catch (RemoteException e) {
            return null;
        }
    }

    public int setRootSignatureCode(byte[] code) {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? -9 : svc.setRootSignatureCode(code);
        } catch (RemoteException e) {
            return -9;
        }
    }

    public int getRootVersion() {
        try {
            IDeviceStateService svc = getService();
            return svc == null ? -9 : svc.getRootVersion();
        } catch (RemoteException e) {
            return -9;
        }
    }

    public boolean isMzkvSupported() {
        try {
            IDeviceStateService svc = getService();
            return svc != null && svc.isMzkvSupported();
        } catch (RemoteException e) {
            return false;
        }
    }

    public boolean isNeedReboot() {
        try {
            IDeviceStateService svc = getService();
            return svc != null && svc.isNeedReboot();
        } catch (RemoteException e) {
            return false;
        }
    }

    public int getActivateStats() {
        return 1;
    }
}
