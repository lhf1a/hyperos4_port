package miui.cloud.finddevice;

import android.os.IBinder;
import android.os.IInterface;
import android.os.Parcel;
import android.os.RemoteException;

public interface IFindDeviceOperationResultCallback extends IInterface {
    String DESCRIPTOR = "miui.cloud.finddevice.IFindDeviceOperationResultCallback";

    void onData(FindDeviceOperationResult result) throws RemoteException;

    final class Proxy implements IFindDeviceOperationResultCallback {
        private final IBinder mRemote;

        private Proxy(IBinder remote) {
            mRemote = remote;
        }

        public static IFindDeviceOperationResultCallback asInterface(IBinder binder) {
            if (binder == null) {
                return null;
            }
            IInterface iin = binder.queryLocalInterface(DESCRIPTOR);
            if (iin instanceof IFindDeviceOperationResultCallback) {
                return (IFindDeviceOperationResultCallback) iin;
            }
            return new Proxy(binder);
        }

        @Override
        public IBinder asBinder() {
            return mRemote;
        }

        @Override
        public void onData(FindDeviceOperationResult result) throws RemoteException {
            Parcel data = Parcel.obtain(mRemote);
            try {
                data.writeInterfaceToken(DESCRIPTOR);
                data.writeTypedObject(result, 0);
                mRemote.transact(1, data, null, IBinder.FLAG_ONEWAY);
            } finally {
                data.recycle();
            }
        }
    }
}
