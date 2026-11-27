package com.xiaomi.security.devicecredential;

import android.os.Binder;
import android.os.IBinder;
import android.os.IInterface;
import android.os.Parcel;
import android.os.RemoteException;

/**
 * Minimal AIDL wire-compatible interface for Xiaomi SecurityDeviceCredentialAbility
 * (com.xiaomi.finddevice.action.BIND_SECURITY_DEVICE_CREDENTIAL).
 */
public interface ISecurityDeviceCredentialManager extends IInterface {
    String DESCRIPTOR = "com.xiaomi.security.devicecredential.ISecurityDeviceCredentialManager";

    boolean isThisDeviceSupported() throws RemoteException;

    String getSecurityDeviceId() throws RemoteException;

    byte[] sign(int keyType, byte[] data, boolean reloadIfNecessary) throws RemoteException;

    void forceReload() throws RemoteException;

    abstract class Stub extends Binder implements ISecurityDeviceCredentialManager {
        static final int TRANSACTION_isThisDeviceSupported = FIRST_CALL_TRANSACTION + 0;
        static final int TRANSACTION_getSecurityDeviceId = FIRST_CALL_TRANSACTION + 1;
        static final int TRANSACTION_sign = FIRST_CALL_TRANSACTION + 2;
        static final int TRANSACTION_forceReload = FIRST_CALL_TRANSACTION + 3;

        public Stub() {
            attachInterface(this, DESCRIPTOR);
        }

        @Override
        public IBinder asBinder() {
            return this;
        }

        @Override
        public boolean onTransact(int code, Parcel data, Parcel reply, int flags)
                throws RemoteException {
            if (code >= FIRST_CALL_TRANSACTION && code <= LAST_CALL_TRANSACTION) {
                data.enforceInterface(DESCRIPTOR);
            }
            if (code == INTERFACE_TRANSACTION) {
                reply.writeString(DESCRIPTOR);
                return true;
            }
            switch (code) {
                case TRANSACTION_isThisDeviceSupported: {
                    boolean result = isThisDeviceSupported();
                    reply.writeNoException();
                    reply.writeInt(result ? 1 : 0);
                    return true;
                }
                case TRANSACTION_getSecurityDeviceId: {
                    String result = getSecurityDeviceId();
                    reply.writeNoException();
                    reply.writeString(result);
                    return true;
                }
                case TRANSACTION_sign: {
                    int keyType = data.readInt();
                    byte[] payload = data.createByteArray();
                    boolean reloadIfNecessary = data.readInt() != 0;
                    byte[] result = sign(keyType, payload, reloadIfNecessary);
                    reply.writeNoException();
                    reply.writeByteArray(result);
                    return true;
                }
                case TRANSACTION_forceReload: {
                    forceReload();
                    reply.writeNoException();
                    return true;
                }
                default:
                    return super.onTransact(code, data, reply, flags);
            }
        }
    }
}
