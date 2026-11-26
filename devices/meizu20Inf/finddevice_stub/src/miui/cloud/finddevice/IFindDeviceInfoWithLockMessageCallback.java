package miui.cloud.finddevice;

import android.os.IBinder;
import android.os.IInterface;
import android.os.Parcel;
import android.os.RemoteException;

public interface IFindDeviceInfoWithLockMessageCallback extends IInterface {
    String DESCRIPTOR = "miui.cloud.finddevice.IFindDeviceInfoWithLockMessageCallback";

    void onData(FindDeviceInfoWithLockMessage info) throws RemoteException;

    final class Proxy implements IFindDeviceInfoWithLockMessageCallback {
        private final IBinder mRemote;

        private Proxy(IBinder remote) {
            mRemote = remote;
        }

        public static IFindDeviceInfoWithLockMessageCallback asInterface(IBinder binder) {
            if (binder == null) {
                return null;
            }
            IInterface iin = binder.queryLocalInterface(DESCRIPTOR);
            if (iin instanceof IFindDeviceInfoWithLockMessageCallback) {
                return (IFindDeviceInfoWithLockMessageCallback) iin;
            }
            return new Proxy(binder);
        }

        @Override
        public IBinder asBinder() {
            return mRemote;
        }

        @Override
        public void onData(FindDeviceInfoWithLockMessage info) throws RemoteException {
            Parcel data = Parcel.obtain(mRemote);
            try {
                data.writeInterfaceToken(DESCRIPTOR);
                data.writeTypedObject(info, 0);
                mRemote.transact(1, data, null, IBinder.FLAG_ONEWAY);
            } finally {
                data.recycle();
            }
        }
    }
}
