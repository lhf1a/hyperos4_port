package miui.cloud.finddevice;

import android.os.Parcel;
import android.os.Parcelable;

public class FindDeviceInfoWithLockMessage implements Parcelable {
    public final FindDeviceInfo findDeviceInfo;
    public final LockMessage lockMessage;

    public FindDeviceInfoWithLockMessage() {
        this.findDeviceInfo = new FindDeviceInfo();
        this.lockMessage = new LockMessage();
    }

    private FindDeviceInfoWithLockMessage(Parcel in) {
        this();
        readFromParcel(in);
    }

    public void readFromParcel(Parcel in) {
        findDeviceInfo.readFromParcel(in);
        lockMessage.readFromParcel(in);
    }

    @Override
    public void writeToParcel(Parcel dest, int flags) {
        findDeviceInfo.writeToParcel(dest, flags);
        lockMessage.writeToParcel(dest);
    }

    @Override
    public int describeContents() {
        return 0;
    }

    public static final Parcelable.Creator<FindDeviceInfoWithLockMessage> CREATOR =
            new Parcelable.Creator<FindDeviceInfoWithLockMessage>() {
                @Override
                public FindDeviceInfoWithLockMessage createFromParcel(Parcel source) {
                    return new FindDeviceInfoWithLockMessage(source);
                }

                @Override
                public FindDeviceInfoWithLockMessage[] newArray(int size) {
                    return new FindDeviceInfoWithLockMessage[size];
                }
            };
}
