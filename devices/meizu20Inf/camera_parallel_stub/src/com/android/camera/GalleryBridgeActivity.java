package com.android.camera;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.text.TextUtils;
import android.util.Log;

/**
 * Bridges Flyme XjCamera thumbnail clicks (action: com.meizu.gallery.action.CAMERA_VIEW,
 * extra: "Uri") to HyperOS Xiaomi Gallery (com.miui.gallery) with generic ACTION_VIEW fallback.
 */
public final class GalleryBridgeActivity extends Activity {
    private static final String TAG = "FlymeGalleryBridge";
    private static final String MIUI_GALLERY_PKG = "com.miui.gallery";

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Intent src = getIntent();
        Uri uri = null;
        if (src != null) {
            String uriStr = src.getStringExtra("Uri");
            if (!TextUtils.isEmpty(uriStr)) {
                uri = Uri.parse(uriStr);
            } else {
                uri = src.getData();
            }
        }
        if (uri != null) {
            String mime = getContentResolver().getType(uri);
            if (TextUtils.isEmpty(mime)) {
                String s = uri.toString();
                mime = s.contains("/video/") ? "video/*" : "image/*";
            }
            Intent view = new Intent(Intent.ACTION_VIEW);
            view.setDataAndType(uri, mime);
            view.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
            view.setPackage(MIUI_GALLERY_PKG);
            try {
                startActivity(view);
            } catch (Throwable t) {
                view.setPackage(null);
                try {
                    startActivity(view);
                } catch (Throwable t2) {
                    Log.w(TAG, "Failed to open gallery for " + uri + ": " + t2);
                }
            }
        }
        finish();
    }
}
