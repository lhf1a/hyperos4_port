package com.xiaomi.finddevice.v2;

import android.app.Service;
import android.content.Intent;
import android.os.IBinder;
import android.os.RemoteException;
import android.util.Log;

import miui.cloud.finddevice.FindDeviceInfo;
import miui.cloud.finddevice.FindDeviceInfoWithLockMessage;
import miui.cloud.finddevice.FindDeviceOperationResult;
import miui.cloud.finddevice.IFindDeviceInfoCallback;
import miui.cloud.finddevice.IFindDeviceInfoWithLockMessageCallback;
import miui.cloud.finddevice.IFindDeviceOperationResultCallback;
import miui.cloud.finddevice.IFindDeviceStatusManagerAsync;

public class FindDeviceStatusManagerService extends Service {
    private static final String TAG = "FindDeviceStub";

    private static final IFindDeviceStatusManagerAsync.Stub sBinder =
            new IFindDeviceStatusManagerAsync.Stub() {
                @Override
                public boolean getFindDeviceInfo(IFindDeviceInfoCallback cb) {
                    if (cb != null) {
                        try {
                            cb.onData(new FindDeviceInfo());
                        } catch (RemoteException e) {
                            Log.w(TAG, "getFindDeviceInfo callback failed", e);
                        }
                    }
                    return false;
                }

                @Override
                public boolean open(boolean isSilent, IFindDeviceOperationResultCallback cb) {
                    Log.i(TAG, "Refusing FindDevice open(silent=" + isSilent + ") on m2392");
                    if (cb != null) {
                        try {
                            cb.onData(FindDeviceOperationResult.buildAccessDeniedResult(
                                    "Find Device is disabled on m2392"));
                        } catch (RemoteException e) {
                            Log.w(TAG, "open callback failed", e);
                        }
                    }
                    return false;
                }

                @Override
                public boolean close(IFindDeviceOperationResultCallback cb) {
                    return replySuccess(cb);
                }

                @Override
                public boolean purge(IFindDeviceOperationResultCallback cb) {
                    return replySuccess(cb);
                }

                @Override
                public boolean unlock(IFindDeviceOperationResultCallback cb) {
                    return replySuccess(cb);
                }

                @Override
                public boolean ft(IFindDeviceOperationResultCallback cb) {
                    return replySuccess(cb);
                }

                @Override
                public boolean getFindDeviceInfoWithLockMessageFromServer(
                        IFindDeviceOperationResultCallback opCb,
                        IFindDeviceInfoWithLockMessageCallback infoCb) {
                    if (infoCb != null) {
                        try {
                            infoCb.onData(new FindDeviceInfoWithLockMessage());
                        } catch (RemoteException e) {
                            Log.w(TAG, "getFindDeviceInfoWithLockMessageFromServer infoCb failed", e);
                        }
                    }
                    return replySuccess(opCb);
                }

                @Override
                public boolean withdraw(IFindDeviceOperationResultCallback cb) {
                    return replySuccess(cb);
                }

                private boolean replySuccess(IFindDeviceOperationResultCallback cb) {
                    if (cb != null) {
                        try {
                            cb.onData(FindDeviceOperationResult.buildSuccessResult());
                        } catch (RemoteException e) {
                            Log.w(TAG, "operation callback failed", e);
                        }
                    }
                    return false;
                }
            };

    @Override
    public IBinder onBind(Intent intent) {
        return sBinder;
    }
}
