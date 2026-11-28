package com.android.camera;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Bundle;
import android.text.TextUtils;
import android.util.Log;

/**
 * Bridges Flyme XjCamera thumbnail clicks (action: com.meizu.gallery.action.CAMERA_VIEW,
 * extra: "Uri") to HyperOS Xiaomi Gallery (com.miui.gallery).
 */
public final class GalleryBridgeActivity extends Activity {
    private static final String TAG = "FlymeGalleryBridge";
    private static final String MIUI_GALLERY_PKG = "com.miui.gallery";
    private static final String ACTION_REVIEW = "com.android.camera.action.REVIEW";
    private static final String MEIZU_MEDIA_AUTHORITY = "com.meizu.media.gallery.store";

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Uri uri = extractUri(getIntent());
        if (uri != null) {
            String mime = resolveMime(uri);
            int flags = Intent.FLAG_ACTIVITY_NEW_TASK;
            if (checkCallingOrSelfUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    == PackageManager.PERMISSION_GRANTED) {
                flags |= Intent.FLAG_GRANT_READ_URI_PERMISSION;
            }

            if (!tryStart(ACTION_REVIEW, uri, mime, MIUI_GALLERY_PKG, flags)
                    && !tryStart(Intent.ACTION_VIEW, uri, mime, MIUI_GALLERY_PKG, flags)
                    && !tryStart(Intent.ACTION_VIEW, uri, mime, null, flags)) {
                Log.w(TAG, "Failed to open gallery for " + uri + " (" + mime + ")");
            }
        }
        finish();
    }

    private static Uri extractUri(Intent src) {
        if (src == null) {
            return null;
        }
        Uri uri = null;
        String uriStr = src.getStringExtra("Uri");
        if (!TextUtils.isEmpty(uriStr)) {
            uri = Uri.parse(uriStr);
        } else {
            uri = src.getData();
        }
        if (uri != null && MEIZU_MEDIA_AUTHORITY.equals(uri.getAuthority())) {
            uri = uri.buildUpon().authority("media").build();
        }
        return uri;
    }

    private String resolveMime(Uri uri) {
        try {
            String mime = getContentResolver().getType(uri);
            if (!TextUtils.isEmpty(mime)) {
                return mime;
            }
        } catch (Throwable t) {
            Log.w(TAG, "getType failed for " + uri + ": " + t);
        }
        return uri.toString().contains("/video/") ? "video/mp4" : "image/*";
    }

    private boolean tryStart(String action, Uri uri, String mime, String pkg, int flags) {
        Intent intent = new Intent(action);
        intent.setDataAndType(uri, mime);
        intent.addFlags(flags);
        if (pkg != null) {
            intent.setPackage(pkg);
        }
        try {
            startActivity(intent);
            return true;
        } catch (Throwable t) {
            Log.w(TAG, "tryStart(" + action + ", pkg=" + pkg + ") failed for " + uri + ": " + t);
            return false;
        }
    }
}
