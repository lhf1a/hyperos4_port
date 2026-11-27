package com.meizu.compat;

import android.app.Activity;
import android.app.AppComponentFactory;
import android.app.Application;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.ContentProvider;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.os.Build;
import android.util.Log;

import java.lang.reflect.Field;

/**
 * Per-process Build.BRAND / Build.MANUFACTURER compatibility factory loaded ONLY for
 * Flyme Wallet / UnionPay TSM / SmartCard / MzAccount / MzPay via shared library
 * `com.meizu.brand.compat` (/system/framework/meizu-brand-compat.jar).
 *
 * Runs before Application.<clinit> or ContentProvider.onCreate without modifying
 * BOOTCLASSPATH, global ro.product.brand, or the target APKs' original signatures.
 */
public final class MeizuAppComponentFactory extends AppComponentFactory {
    private static final String TAG = "MeizuBrandCompat";
    private static final String[] DELEGATE_CANDIDATES = {
        "androidx.core.app.CoreComponentFactory",
        "android.support.v4.app.CoreComponentFactory",
    };

    private static volatile boolean sSpoofed;
    private volatile boolean mDelegateResolved;
    private volatile AppComponentFactory mDelegate;

    static {
        applyBuildSpoof();
    }

    public MeizuAppComponentFactory() {
        applyBuildSpoof();
    }

    private static void applyBuildSpoof() {
        if (sSpoofed) {
            return;
        }
        sSpoofed = true;
        setBuildStringField("BRAND", "meizu");
        setBuildStringField("MANUFACTURER", "meizu");
    }

    private static void setBuildStringField(String fieldName, String value) {
        try {
            Field f = Build.class.getField(fieldName);
            f.setAccessible(true);
            f.set(null, value);
        } catch (Throwable t) {
            Log.w(TAG, "Failed to override Build." + fieldName + ": " + t);
        }
    }

    private AppComponentFactory resolveDelegate(ClassLoader cl) {
        if (mDelegateResolved) {
            return mDelegate;
        }
        synchronized (this) {
            if (mDelegateResolved) {
                return mDelegate;
            }
            if (cl != null) {
                for (String name : DELEGATE_CANDIDATES) {
                    try {
                        Class<?> cls = cl.loadClass(name);
                        if (AppComponentFactory.class.isAssignableFrom(cls)) {
                            mDelegate = (AppComponentFactory) cls.getDeclaredConstructor().newInstance();
                            break;
                        }
                    } catch (Throwable ignored) {
                    }
                }
            }
            mDelegateResolved = true;
            return mDelegate;
        }
    }

    @Override
    public ClassLoader instantiateClassLoader(ClassLoader cl, ApplicationInfo aInfo) {
        applyBuildSpoof();
        AppComponentFactory d = resolveDelegate(cl);
        if (d != null) {
            return d.instantiateClassLoader(cl, aInfo);
        }
        return super.instantiateClassLoader(cl, aInfo);
    }

    @Override
    public Application instantiateApplication(ClassLoader cl, String className)
            throws InstantiationException, IllegalAccessException, ClassNotFoundException {
        applyBuildSpoof();
        AppComponentFactory d = resolveDelegate(cl);
        if (d != null) {
            return d.instantiateApplication(cl, className);
        }
        return super.instantiateApplication(cl, className);
    }

    @Override
    public Activity instantiateActivity(ClassLoader cl, String className, Intent intent)
            throws InstantiationException, IllegalAccessException, ClassNotFoundException {
        AppComponentFactory d = resolveDelegate(cl);
        if (d != null) {
            return d.instantiateActivity(cl, className, intent);
        }
        return super.instantiateActivity(cl, className, intent);
    }

    @Override
    public BroadcastReceiver instantiateReceiver(ClassLoader cl, String className, Intent intent)
            throws InstantiationException, IllegalAccessException, ClassNotFoundException {
        AppComponentFactory d = resolveDelegate(cl);
        if (d != null) {
            return d.instantiateReceiver(cl, className, intent);
        }
        return super.instantiateReceiver(cl, className, intent);
    }

    @Override
    public Service instantiateService(ClassLoader cl, String className, Intent intent)
            throws InstantiationException, IllegalAccessException, ClassNotFoundException {
        AppComponentFactory d = resolveDelegate(cl);
        if (d != null) {
            return d.instantiateService(cl, className, intent);
        }
        return super.instantiateService(cl, className, intent);
    }

    @Override
    public ContentProvider instantiateProvider(ClassLoader cl, String className)
            throws InstantiationException, IllegalAccessException, ClassNotFoundException {
        AppComponentFactory d = resolveDelegate(cl);
        if (d != null) {
            return d.instantiateProvider(cl, className);
        }
        return super.instantiateProvider(cl, className);
    }
}
