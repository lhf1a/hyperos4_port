package miui.cloud.finddevice;

import android.os.Binder;
import android.os.IBinder;
import android.os.IInterface;
import android.os.Parcel;
import android.os.RemoteException;

public interface IFindDeviceStatusManagerAsync extends IInterface {
    String DESCRIPTOR = "miui.cloud.finddevice.IFindDeviceStatusManagerAsync";

    boolean getFindDeviceInfo(IFindDeviceInfoCallback cb) throws RemoteException;
    boolean open(boolean isSilent, IFindDeviceOperationResultCallback cb) throws RemoteException;
    boolean close(IFindDeviceOperationResultCallback cb) throws RemoteException;
    boolean purge(IFindDeviceOperationResultCallback cb) throws RemoteException;
    boolean unlock(IFindDeviceOperationResultCallback cb) throws RemoteException;
    boolean ft(IFindDeviceOperationResultCallback cb) throws RemoteException;
    boolean getFindDeviceInfoWithLockMessageFromServer(
            IFindDeviceOperationResultCallback opCb,
            IFindDeviceInfoWithLockMessageCallback infoCb) throws RemoteException;
    boolean withdraw(IFindDeviceOperationResultCallback cb) throws RemoteException;

    abstract class Stub extends Binder implements IFindDeviceStatusManagerAsync {
        static final int TRANSACTION_getFindDeviceInfo = 1;
        static final int TRANSACTION_open = 2;
        static final int TRANSACTION_close = 3;
        static final int TRANSACTION_purge = 4;
        static final int TRANSACTION_unlock = 5;
        static final int TRANSACTION_ft = 6;
        static final int TRANSACTION_getFindDeviceInfoWithLockMessageFromServer = 7;
        static final int TRANSACTION_withdraw = 8;

        public Stub() {
            attachInterface(this, DESCRIPTOR);
        }

        @Override
        public IBinder asBinder() {
            return this;
        }

        @Override
        protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
            if (code == INTERFACE_TRANSACTION) {
                reply.writeString(DESCRIPTOR);
                return true;
            }
            if (code >= FIRST_CALL_TRANSACTION && code <= LAST_CALL_TRANSACTION) {
                data.enforceInterface(DESCRIPTOR);
            }
            switch (code) {
                case TRANSACTION_getFindDeviceInfo: {
                    IFindDeviceInfoCallback cb =
                            IFindDeviceInfoCallback.Proxy.asInterface(data.readStrongBinder());
                    data.enforceNoDataAvail();
                    boolean res = getFindDeviceInfo(cb);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                case TRANSACTION_open: {
                    boolean silent = data.readBoolean();
                    IFindDeviceOperationResultCallback cb =
                            IFindDeviceOperationResultCallback.Proxy.asInterface(data.readStrongBinder());
                    data.enforceNoDataAvail();
                    boolean res = open(silent, cb);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                case TRANSACTION_close: {
                    IFindDeviceOperationResultCallback cb =
                            IFindDeviceOperationResultCallback.Proxy.asInterface(data.readStrongBinder());
                    data.enforceNoDataAvail();
                    boolean res = close(cb);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                case TRANSACTION_purge: {
                    IFindDeviceOperationResultCallback cb =
                            IFindDeviceOperationResultCallback.Proxy.asInterface(data.readStrongBinder());
                    data.enforceNoDataAvail();
                    boolean res = purge(cb);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                case TRANSACTION_unlock: {
                    IFindDeviceOperationResultCallback cb =
                            IFindDeviceOperationResultCallback.Proxy.asInterface(data.readStrongBinder());
                    data.enforceNoDataAvail();
                    boolean res = unlock(cb);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                case TRANSACTION_ft: {
                    IFindDeviceOperationResultCallback cb =
                            IFindDeviceOperationResultCallback.Proxy.asInterface(data.readStrongBinder());
                    data.enforceNoDataAvail();
                    boolean res = ft(cb);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                case TRANSACTION_getFindDeviceInfoWithLockMessageFromServer: {
                    IFindDeviceOperationResultCallback opCb =
                            IFindDeviceOperationResultCallback.Proxy.asInterface(data.readStrongBinder());
                    IFindDeviceInfoWithLockMessageCallback infoCb =
                            IFindDeviceInfoWithLockMessageCallback.Proxy.asInterface(data.readStrongBinder());
                    data.enforceNoDataAvail();
                    boolean res = getFindDeviceInfoWithLockMessageFromServer(opCb, infoCb);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                case TRANSACTION_withdraw: {
                    IFindDeviceOperationResultCallback cb =
                            IFindDeviceOperationResultCallback.Proxy.asInterface(data.readStrongBinder());
                    data.enforceNoDataAvail();
                    boolean res = withdraw(cb);
                    reply.writeNoException();
                    reply.writeBoolean(res);
                    return true;
                }
                default:
                    return super.onTransact(code, data, reply, flags);
            }
        }
    }
}
