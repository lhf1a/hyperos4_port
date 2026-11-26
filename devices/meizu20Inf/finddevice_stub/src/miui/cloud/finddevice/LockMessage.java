package miui.cloud.finddevice;

import android.os.Parcel;

public class LockMessage {
    public String prompt;
    public String phone;

    public LockMessage() {
    }

    public LockMessage(String prompt, String phone) {
        this.prompt = prompt;
        this.phone = phone;
    }

    public void readFromParcel(Parcel in) {
        prompt = in.readString();
        phone = in.readString();
    }

    public void writeToParcel(Parcel dest) {
        dest.writeString(prompt);
        dest.writeString(phone);
    }
}
