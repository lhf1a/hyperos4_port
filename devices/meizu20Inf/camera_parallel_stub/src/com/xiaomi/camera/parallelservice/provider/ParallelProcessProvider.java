package com.xiaomi.camera.parallelservice.provider;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;

import java.io.FileNotFoundException;

/**
 * Minimal ContentProvider stub for com.xiaomi.camera.parallelservice.provider.SpecialTypesProvider.
 *
 * HyperOS 4 MIUIGallery (libapp_gallery.so) unconditionally registers a ContentObserver and
 * queries content://com.xiaomi.camera.parallelservice.provider.SpecialTypesProvider/processing,
 * aborting via Rust Result::unwrap() when the authority does not exist (because stock MiuiCamera
 * is removed on non-Xiaomi devices).
 */
public final class ParallelProcessProvider extends ContentProvider {
    private static final String[] DEFAULT_COLUMNS = new String[] {
        "media_store_id",
        "media_path",
        "progress_status",
        "progress_percentage",
        "start_time",
        "no_gaussian",
        "progress_anim_type",
        "capture_timestamp",
        "date_taken",
        "jpeg_rotation",
    };

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public Cursor query(
            Uri uri,
            String[] projection,
            String selection,
            String[] selectionArgs,
            String sortOrder) {
        String[] cols = (projection != null && projection.length > 0)
                ? projection
                : DEFAULT_COLUMNS;
        return new MatrixCursor(cols, 0);
    }

    @Override
    public String getType(Uri uri) {
        return null;
    }

    @Override
    public Uri insert(Uri uri, ContentValues values) {
        return null;
    }

    @Override
    public int delete(Uri uri, String selection, String[] selectionArgs) {
        return 0;
    }

    @Override
    public int update(
            Uri uri,
            ContentValues values,
            String selection,
            String[] selectionArgs) {
        return 0;
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        throw new FileNotFoundException("No parallel processing media for " + uri);
    }

    @Override
    public Bundle call(String method, String arg, Bundle extras) {
        Bundle result = new Bundle();
        if ("version".equals(method)) {
            result.putInt("version", 1);
        } else if ("support_quickview_operation".equals(method)) {
            result.putBoolean("support_quickview_operation", false);
        } else if ("watermark_leica_supported".equals(method)) {
            result.putBoolean("watermark_leica_supported", false);
        }
        return result;
    }
}
