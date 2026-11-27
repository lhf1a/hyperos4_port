package meizu.os;

import android.os.Binder;
import android.os.IBinder;
import android.os.IInterface;
import android.os.Parcel;
import android.os.RemoteException;

/**
 * Flyme 12.5.1 wire-compatible meizu.os.IDeviceStateService AIDL interface,
 * bundled in meizu-brand-compat.jar for Flyme Wallet / Account / SmartCard apps.
 */
public interface IDeviceStateService extends IInterface {
    String DESCRIPTOR = "meizu.os.IDeviceStateService";

    int doCommand(int handle, byte[] rsaData) throws RemoteException;
    int doCommandWithSign(int handle, String sign) throws RemoteException;
    int doCheckState(int handle) throws RemoteException;
    int doGetInitNo(int handle, byte[] inData) throws RemoteException;
    int lockRecoveryUnchecked() throws RemoteException;
    int lockRecoveryUncheckedByHandle(int handle) throws RemoteException;
    boolean isCtsRunning() throws RemoteException;
    String getPsnAndChipId() throws RemoteException;
    String getRootNonce() throws RemoteException;
    byte[] getRootSignatureCode() throws RemoteException;
    int setRootSignatureCode(byte[] code) throws RemoteException;
    int getRootVersion() throws RemoteException;
    boolean isMzkvSupported() throws RemoteException;
    boolean isNeedReboot() throws RemoteException;

    class Default implements IDeviceStateService {
        @Override public int doCommand(int handle, byte[] rsaData) throws RemoteException { return 0; }
        @Override public int doCommandWithSign(int handle, String sign) throws RemoteException { return 0; }
        @Override public int doCheckState(int handle) throws RemoteException { return 0; }
        @Override public int doGetInitNo(int handle, byte[] inData) throws RemoteException { return 0; }
        @Override public int lockRecoveryUnchecked() throws RemoteException { return 0; }
        @Override public int lockRecoveryUncheckedByHandle(int handle) throws RemoteException { return 0; }
        @Override public boolean isCtsRunning() throws RemoteException { return false; }
        @Override public String getPsnAndChipId() throws RemoteException { return null; }
        @Override public String getRootNonce() throws RemoteException { return null; }
        @Override public byte[] getRootSignatureCode() throws RemoteException { return null; }
        @Override public int setRootSignatureCode(byte[] code) throws RemoteException { return 0; }
        @Override public int getRootVersion() throws RemoteException { return 0; }
        @Override public boolean isMzkvSupported() throws RemoteException { return false; }
        @Override public boolean isNeedReboot() throws RemoteException { return false; }
        @Override public IBinder asBinder() { return null; }
    }

    abstract class Stub extends Binder implements IDeviceStateService {
        static final int TRANSACTION_doCommand = IBinder.FIRST_CALL_TRANSACTION + 0;
        static final int TRANSACTION_doCommandWithSign = IBinder.FIRST_CALL_TRANSACTION + 1;
        static final int TRANSACTION_doCheckState = IBinder.FIRST_CALL_TRANSACTION + 2;
        static final int TRANSACTION_doGetInitNo = IBinder.FIRST_CALL_TRANSACTION + 3;
        static final int TRANSACTION_lockRecoveryUnchecked = IBinder.FIRST_CALL_TRANSACTION + 4;
        static final int TRANSACTION_lockRecoveryUncheckedByHandle = IBinder.FIRST_CALL_TRANSACTION + 5;
        static final int TRANSACTION_isCtsRunning = IBinder.FIRST_CALL_TRANSACTION + 6;
        static final int TRANSACTION_getPsnAndChipId = IBinder.FIRST_CALL_TRANSACTION + 7;
        static final int TRANSACTION_getRootNonce = IBinder.FIRST_CALL_TRANSACTION + 8;
        static final int TRANSACTION_getRootSignatureCode = IBinder.FIRST_CALL_TRANSACTION + 9;
        static final int TRANSACTION_setRootSignatureCode = IBinder.FIRST_CALL_TRANSACTION + 10;
        static final int TRANSACTION_getRootVersion = IBinder.FIRST_CALL_TRANSACTION + 11;
        static final int TRANSACTION_isMzkvSupported = IBinder.FIRST_CALL_TRANSACTION + 12;
        static final int TRANSACTION_isNeedReboot = IBinder.FIRST_CALL_TRANSACTION + 13;

        public Stub() {
            attachInterface(this, DESCRIPTOR);
        }

        public static IDeviceStateService asInterface(IBinder obj) {
            if (obj == null) {
                return null;
            }
            IInterface iin = obj.queryLocalInterface(DESCRIPTOR);
            if (iin instanceof IDeviceStateService) {
                return (IDeviceStateService) iin;
            }
            return new Proxy(obj);
        }

        @Override
        public IBinder asBinder() {
            return this;
        }

        @Override
        public boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
            if (code == INTERFACE_TRANSACTION) {
                reply.writeString(DESCRIPTOR);
                return true;
            }
            switch (code) {
                case TRANSACTION_doCommand: {
                    data.enforceInterface(DESCRIPTOR);
                    int handle = data.readInt();
                    byte[] rsaData = data.createByteArray();
                    int res = doCommand(handle, rsaData);
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TRANSACTION_doCommandWithSign: {
                    data.enforceInterface(DESCRIPTOR);
                    int handle = data.readInt();
                    String sign = data.readString();
                    int res = doCommandWithSign(handle, sign);
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TRANSACTION_doCheckState: {
                    data.enforceInterface(DESCRIPTOR);
                    int handle = data.readInt();
                    int res = doCheckState(handle);
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TRANSACTION_doGetInitNo: {
                    data.enforceInterface(DESCRIPTOR);
                    int handle = data.readInt();
                    byte[] inData = data.createByteArray();
                    int res = doGetInitNo(handle, inData);
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TRANSACTION_lockRecoveryUnchecked: {
                    data.enforceInterface(DESCRIPTOR);
                    int res = lockRecoveryUnchecked();
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TRANSACTION_lockRecoveryUncheckedByHandle: {
                    data.enforceInterface(DESCRIPTOR);
                    int handle = data.readInt();
                    int res = lockRecoveryUncheckedByHandle(handle);
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TRANSACTION_isCtsRunning: {
                    data.enforceInterface(DESCRIPTOR);
                    boolean res = isCtsRunning();
                    reply.writeNoException();
                    reply.writeInt(res ? 1 : 0);
                    return true;
                }
                case TRANSACTION_getPsnAndChipId: {
                    data.enforceInterface(DESCRIPTOR);
                    String res = getPsnAndChipId();
                    reply.writeNoException();
                    reply.writeString(res);
                    return true;
                }
                case TRANSACTION_getRootNonce: {
                    data.enforceInterface(DESCRIPTOR);
                    String res = getRootNonce();
                    reply.writeNoException();
                    reply.writeString(res);
                    return true;
                }
                case TRANSACTION_getRootSignatureCode: {
                    data.enforceInterface(DESCRIPTOR);
                    byte[] res = getRootSignatureCode();
                    reply.writeNoException();
                    reply.writeByteArray(res);
                    return true;
                }
                case TRANSACTION_setRootSignatureCode: {
                    data.enforceInterface(DESCRIPTOR);
                    byte[] codeBytes = data.createByteArray();
                    int res = setRootSignatureCode(codeBytes);
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TRANSACTION_getRootVersion: {
                    data.enforceInterface(DESCRIPTOR);
                    int res = getRootVersion();
                    reply.writeNoException();
                    reply.writeInt(res);
                    return true;
                }
                case TRANSACTION_isMzkvSupported: {
                    data.enforceInterface(DESCRIPTOR);
                    boolean res = isMzkvSupported();
                    reply.writeNoException();
                    reply.writeInt(res ? 1 : 0);
                    return true;
                }
                case TRANSACTION_isNeedReboot: {
                    data.enforceInterface(DESCRIPTOR);
                    boolean res = isNeedReboot();
                    reply.writeNoException();
                    reply.writeInt(res ? 1 : 0);
                    return true;
                }
                default:
                    return super.onTransact(code, data, reply, flags);
            }
        }

        private static class Proxy implements IDeviceStateService {
            private final IBinder mRemote;

            Proxy(IBinder remote) {
                mRemote = remote;
            }

            @Override
            public IBinder asBinder() {
                return mRemote;
            }

            public String getInterfaceDescriptor() {
                return DESCRIPTOR;
            }

            @Override
            public int doCommand(int handle, byte[] rsaData) throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    data.writeInt(handle);
                    data.writeByteArray(rsaData);
                    mRemote.transact(TRANSACTION_doCommand, data, reply, 0);
                    reply.readException();
                    return reply.readInt();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public int doCommandWithSign(int handle, String sign) throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    data.writeInt(handle);
                    data.writeString(sign);
                    mRemote.transact(TRANSACTION_doCommandWithSign, data, reply, 0);
                    reply.readException();
                    return reply.readInt();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public int doCheckState(int handle) throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    data.writeInt(handle);
                    mRemote.transact(TRANSACTION_doCheckState, data, reply, 0);
                    reply.readException();
                    return reply.readInt();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public int doGetInitNo(int handle, byte[] inData) throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    data.writeInt(handle);
                    data.writeByteArray(inData);
                    mRemote.transact(TRANSACTION_doGetInitNo, data, reply, 0);
                    reply.readException();
                    return reply.readInt();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public int lockRecoveryUnchecked() throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    mRemote.transact(TRANSACTION_lockRecoveryUnchecked, data, reply, 0);
                    reply.readException();
                    return reply.readInt();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public int lockRecoveryUncheckedByHandle(int handle) throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    data.writeInt(handle);
                    mRemote.transact(TRANSACTION_lockRecoveryUncheckedByHandle, data, reply, 0);
                    reply.readException();
                    return reply.readInt();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public boolean isCtsRunning() throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    mRemote.transact(TRANSACTION_isCtsRunning, data, reply, 0);
                    reply.readException();
                    return reply.readInt() != 0;
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public String getPsnAndChipId() throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    mRemote.transact(TRANSACTION_getPsnAndChipId, data, reply, 0);
                    reply.readException();
                    return reply.readString();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public String getRootNonce() throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    mRemote.transact(TRANSACTION_getRootNonce, data, reply, 0);
                    reply.readException();
                    return reply.readString();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public byte[] getRootSignatureCode() throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    mRemote.transact(TRANSACTION_getRootSignatureCode, data, reply, 0);
                    reply.readException();
                    return reply.createByteArray();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public int setRootSignatureCode(byte[] code) throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    data.writeByteArray(code);
                    mRemote.transact(TRANSACTION_setRootSignatureCode, data, reply, 0);
                    reply.readException();
                    return reply.readInt();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public int getRootVersion() throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    mRemote.transact(TRANSACTION_getRootVersion, data, reply, 0);
                    reply.readException();
                    return reply.readInt();
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public boolean isMzkvSupported() throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    mRemote.transact(TRANSACTION_isMzkvSupported, data, reply, 0);
                    reply.readException();
                    return reply.readInt() != 0;
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }

            @Override
            public boolean isNeedReboot() throws RemoteException {
                Parcel data = Parcel.obtain();
                Parcel reply = Parcel.obtain();
                try {
                    data.writeInterfaceToken(DESCRIPTOR);
                    mRemote.transact(TRANSACTION_isNeedReboot, data, reply, 0);
                    reply.readException();
                    return reply.readInt() != 0;
                } finally {
                    reply.recycle();
                    data.recycle();
                }
            }
        }
    }
}
