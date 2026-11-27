package com.android.camera;

import android.app.Activity;
import android.app.KeyguardManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.os.Bundle;
import android.provider.MediaStore;
import android.util.Log;

/**
 * Headless trampoline for HyperOS Lockscreen camera, hardware shortcuts
 * (ShortCutActionsUtils), and MiuiGallery camera button -> Flyme XjCamera (com.flyme.bxcamera).
 *
 * Declares NO launcher icon so only Flyme Camera appears in Launcher.
 */
public class Camera extends Activity {
    private static final String TAG = "FlymeCameraBridge";
    public static final String FLYME_CAMERA_PKG = "com.flyme.bxcamera";
    public static final String FLYME_CAMERA_ACT = "com.android.camera.CameraActivity";
    public static final String FLYME_SECURE_ACT = "com.android.camera.SecureCameraActivity";

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        forwardToFlymeCamera(this, getIntent());
        finish();
    }

    public static void forwardToFlymeCamera(Context ctx, Intent src) {
        KeyguardManager km = ctx.getSystemService(KeyguardManager.class);
        boolean locked = (km != null && km.isKeyguardLocked())
            || (src != null && (src.getBooleanExtra("ShowCameraWhenLocked", false)
                || src.getBooleanExtra("StartActivityWhenLocked", false)));

        String action = (src != null) ? src.getAction() : null;
        Intent dst = new Intent();
        if (locked) {
            dst.setAction(MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA_SECURE);
            dst.setComponent(new ComponentName(FLYME_CAMERA_PKG, FLYME_SECURE_ACT));
        } else {
            if (MediaStore.ACTION_VIDEO_CAPTURE.equals(action)
                    || MediaStore.INTENT_ACTION_VIDEO_CAMERA.equals(action)
                    || MediaStore.ACTION_IMAGE_CAPTURE.equals(action)
                    || MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA.equals(action)) {
                dst.setAction(action);
            } else {
                dst.setAction(MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA);
            }
            dst.setComponent(new ComponentName(FLYME_CAMERA_PKG, FLYME_CAMERA_ACT));
        }

        if (src != null && src.getExtras() != null) {
            dst.putExtras(src.getExtras());
        }
        dst.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
            | Intent.FLAG_ACTIVITY_CLEAR_TOP
            | Intent.FLAG_ACTIVITY_NO_ANIMATION);

        try {
            ctx.startActivity(dst);
        } catch (Throwable t) {
            Log.e(TAG, "Failed to launch Flyme Camera: " + t);
        }
    }
}
