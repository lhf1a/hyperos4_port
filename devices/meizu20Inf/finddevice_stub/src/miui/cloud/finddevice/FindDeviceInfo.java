package miui.cloud.finddevice;

import android.os.Parcel;
import android.os.Parcelable;

public class FindDeviceInfo implements Parcelable {
    public boolean isOpen;
    public boolean isLocked;
    public String sessionUserId;
    public String displayId;
    public String fid;
    public String email;
    public String phone;
    public String findToken;

    public FindDeviceInfo() {
    }

    private FindDeviceInfo(Parcel in) {
        readFromParcel(in);
    }

    public void readFromParcel(Parcel in) {
        isOpen = in.readInt() != 0;
        isLocked = in.readInt() != 0;
        sessionUserId = in.readString();
        displayId = in.readString();
        fid = in.readString();
        email = in.readString();
        phone = in.readString();
        findToken = in.readString();
    }

    @Override
    public void writeToParcel(Parcel dest, int flags) {
        dest.writeInt(isOpen ? 1 : 0);
        dest.writeInt(isLocked ? 1 : 0);
        dest.writeString(sessionUserId);
        dest.writeString(displayId);
        dest.writeString(fid);
        dest.writeString(email);
        dest.writeString(phone);
        dest.writeString(findToken);
    }

    @Override
    public int describeContents() {
        return 0;
    }

    public static final Parcelable.Creator<FindDeviceInfo> CREATOR =
            new Parcelable.Creator<FindDeviceInfo>() {
                @Override
                public FindDeviceInfo createFromParcel(Parcel source) {
                    return new FindDeviceInfo(source);
                }

                @Override
                public FindDeviceInfo[] newArray(int size) {
                    return new FindDeviceInfo[size];
                }
            };
}
