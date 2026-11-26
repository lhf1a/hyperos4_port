package com.xiaomi.finddevice.v2;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.UriMatcher;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;

public class FindDeviceStatusManagerProvider extends ContentProvider {
    public static final String AUTHORITY = "com.xiaomi.finddevice.provider";

    private static final int TYPE_IS_OPEN = 1;
    private static final int TYPE_IS_LAST_STATUS_OPEN = 2;
    private static final int TYPE_IS_LOCKED = 3;
    private static final int TYPE_IS_LAST_STATUS_LOCKED = 4;
    private static final int TYPE_LAST_SESSION_USER_ID = 5;

    private static final UriMatcher sUriMatcher = new UriMatcher(UriMatcher.NO_MATCH);

    static {
        sUriMatcher.addURI(AUTHORITY, "isOpen", TYPE_IS_OPEN);
        sUriMatcher.addURI(AUTHORITY, "isLastStatusOpen", TYPE_IS_LAST_STATUS_OPEN);
        sUriMatcher.addURI(AUTHORITY, "isLocked", TYPE_IS_LOCKED);
        sUriMatcher.addURI(AUTHORITY, "isLastStatusLocked", TYPE_IS_LAST_STATUS_LOCKED);
        sUriMatcher.addURI(AUTHORITY, "lastSessionUserId", TYPE_LAST_SESSION_USER_ID);
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
        switch (sUriMatcher.match(uri)) {
            case TYPE_IS_OPEN:
                return intCursor("isOpen", 0);
            case TYPE_IS_LAST_STATUS_OPEN:
                return intCursor("isLastStatusOpen", 0);
            case TYPE_IS_LOCKED:
                return intCursor("isLocked", 0);
            case TYPE_IS_LAST_STATUS_LOCKED:
                return intCursor("isLastStatusLocked", 0);
            case TYPE_LAST_SESSION_USER_ID: {
                MatrixCursor c = new MatrixCursor(new String[]{"lastSessionUserId"}, 1);
                c.addRow(new Object[]{null});
                return c;
            }
            default:
                return null;
        }
    }

    private static MatrixCursor intCursor(String column, int value) {
        MatrixCursor c = new MatrixCursor(new String[]{column}, 1);
        c.addRow(new Object[]{value});
        return c;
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
    public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
        return 0;
    }
}
