package com.android.camera.snap;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

import com.android.camera.Camera;

/**
 * Forwards HyperOS BaseMiuiPhoneWindowManager hardware snap key broadcast to Flyme Camera.
 */
public final class SnapKeyReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        Camera.forwardToFlymeCamera(context, intent);
    }
}
