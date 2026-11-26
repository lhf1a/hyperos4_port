package miui.cloud.finddevice;

import android.os.Parcel;
import android.os.Parcelable;

public class FindDeviceOperationResult implements Parcelable {
    public final boolean success;
    public final int errno;
    public final int operationFailedCode;
    public String errorMsg;

    private FindDeviceOperationResult(boolean success, int errno, int operationFailedCode, String errorMsg) {
        this.success = success;
        this.errno = errno;
        this.operationFailedCode = operationFailedCode;
        this.errorMsg = errorMsg;
    }

    private FindDeviceOperationResult(Parcel in) {
        this.success = in.readInt() != 0;
        this.errno = in.readInt();
        this.operationFailedCode = in.readInt();
        this.errorMsg = in.readString();
    }

    public static FindDeviceOperationResult buildSuccessResult() {
        return new FindDeviceOperationResult(true, 0, 0, null);
    }

    public static FindDeviceOperationResult buildAccessDeniedResult(String msg) {
        return new FindDeviceOperationResult(false, -1, 0, msg);
    }

    @Override
    public void writeToParcel(Parcel dest, int flags) {
        dest.writeInt(success ? 1 : 0);
        dest.writeInt(errno);
        dest.writeInt(operationFailedCode);
        dest.writeString(errorMsg);
    }

    @Override
    public int describeContents() {
        return 0;
    }

    public static final Parcelable.Creator<FindDeviceOperationResult> CREATOR =
            new Parcelable.Creator<FindDeviceOperationResult>() {
                @Override
                public FindDeviceOperationResult createFromParcel(Parcel source) {
                    return new FindDeviceOperationResult(source);
                }

                @Override
                public FindDeviceOperationResult[] newArray(int size) {
                    return new FindDeviceOperationResult[size];
                }
            };
}
