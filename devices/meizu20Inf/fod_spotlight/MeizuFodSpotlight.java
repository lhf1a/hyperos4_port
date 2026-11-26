package com.android.server.biometrics.sensors.fingerprint;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.PorterDuff;
import android.os.PowerManager;
import android.os.SystemClock;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;
import android.util.Log;
import android.view.Surface;
import android.view.SurfaceControl;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.lang.reflect.Method;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Hardware-exact pure-white optical FOD spotlight layer for Meizu 20 INFINITY (m2392)
 * on HyperOS 4. Runs as a single 0%-idle-CPU POLLPRI daemon thread inside system_server.
 *
 * Driven by /sys/kernel/display_drivers/ofp_press_status (with kernel sysfs_notify).
 * When triggered while panel_status == 0 (screen completely off), wakes the display cleanly
 * via PowerManager.wakeUp() so vendor.meizu.fod_bridge can safely enable HBM and capture.
 */
public final class MeizuFodSpotlight {
    private static final String TAG = "MeizuFodSpotlight";
    private static final String PRESS_PATH = "/sys/kernel/display_drivers/ofp_press_status";
    private static final String PANEL_PATH = "/sys/kernel/display_drivers/panel_status";

    // Hardware-exact m2392 GW9628 coordinates from stock Flyme framework-res:
    // config_udfps_sensor_props = [684, 2281, 132], fingerprint_down_mars = 275x275 solid white
    private static final int CENTER_X = 684;
    private static final int CENTER_Y = 2281;
    private static final int RADIUS = 136;
    private static final int SIZE = 280;
    private static final int TOP_LAYER = 0x7ffffff0;

    private static final AtomicBoolean STARTED = new AtomicBoolean(false);

    private MeizuFodSpotlight() {}

    public static void startOnce() {
        if (!STARTED.compareAndSet(false, true)) {
            return;
        }
        Thread t = new Thread(MeizuFodSpotlight::runLoop, "MeizuFodSpotlight");
        t.setDaemon(true);
        t.setPriority(Thread.MAX_PRIORITY);
        t.start();
    }

    private static int readSysfsInt(String path, int fallback) {
        byte[] buf = new byte[16];
        try (FileInputStream fis = new FileInputStream(path)) {
            int n = fis.read(buf);
            if (n > 0) {
                char c = (char) buf[0];
                if (c >= '0' && c <= '9') {
                    return c - '0';
                }
            }
        } catch (Throwable ignored) {}
        return fallback;
    }

    private static int readFdState(FileDescriptor fd, byte[] buf) {
        try {
            Os.lseek(fd, 0, OsConstants.SEEK_SET);
            int n = Os.read(fd, buf, 0, buf.length);
            if (n > 0 && buf[0] == '1') {
                return 1;
            }
        } catch (Throwable ignored) {}
        return 0;
    }

    private static void wakeDisplayIfOff() {
        if (readSysfsInt(PANEL_PATH, 1) != 0) {
            return;
        }
        try {
            Class<?> atCls = Class.forName("android.app.ActivityThread");
            Object at = atCls.getMethod("currentActivityThread").invoke(null);
            if (at == null) return;
            Context ctx = (Context) atCls.getMethod("getSystemContext").invoke(at);
            if (ctx == null) return;
            PowerManager pm = ctx.getSystemService(PowerManager.class);
            if (pm == null) return;
            Method wakeUp = PowerManager.class.getMethod(
                    "wakeUp", long.class, int.class, String.class);
            wakeUp.invoke(pm, SystemClock.uptimeMillis(), 0, "meizu_fod");
            Log.i(TAG, "Woke display from screen-off for optical FOD");
        } catch (Throwable t) {
            Log.w(TAG, "wakeDisplayIfOff failed", t);
        }
    }

    private static void applyTx(SurfaceControl.Transaction tx, Method applySync) {
        if (applySync != null) {
            try {
                applySync.invoke(tx, Boolean.TRUE);
                return;
            } catch (Throwable ignored) {}
        }
        tx.apply();
    }

    private static void runLoop() {
        Log.i(TAG, "Starting MeizuFodSpotlight thread in system_server");
        SurfaceControl sc = null;
        Surface surface = null;

        // Wait until SurfaceFlinger is ready after boot
        while (sc == null) {
            try {
                sc = new SurfaceControl.Builder()
                        .setName("meizu_fod_spotlight")
                        .setBufferSize(SIZE, SIZE)
                        .setFormat(PixelFormat.RGBA_8888)
                        .build();
                surface = new Surface(sc);
                Canvas c = surface.lockCanvas(null);
                c.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR);
                Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
                p.setColor(0xFFFFFFFF);
                p.setStyle(Paint.Style.FILL);
                c.drawCircle(SIZE / 2.0f, SIZE / 2.0f, (float) RADIUS, p);
                surface.unlockCanvasAndPost(c);
            } catch (Throwable t) {
                if (surface != null) {
                    try { surface.release(); } catch (Throwable ignored) {}
                    surface = null;
                }
                if (sc != null) {
                    try { sc.release(); } catch (Throwable ignored) {}
                    sc = null;
                }
                SystemClock.sleep(250);
            }
        }

        Method setTrusted = null;
        Method applySync = null;
        try {
            setTrusted = SurfaceControl.Transaction.class.getMethod(
                    "setTrustedOverlay", SurfaceControl.class, boolean.class);
        } catch (Throwable ignored) {}
        try {
            applySync = SurfaceControl.Transaction.class.getMethod("apply", boolean.class);
        } catch (Throwable ignored) {}

        final int posX = CENTER_X - SIZE / 2;
        final int posY = CENTER_Y - SIZE / 2;

        try (SurfaceControl.Transaction tx = new SurfaceControl.Transaction()) {
            tx.setPosition(sc, (float) posX, (float) posY);
            tx.setLayer(sc, TOP_LAYER);
            tx.setAlpha(sc, 1.0f);
            if (setTrusted != null) {
                try { setTrusted.invoke(tx, sc, Boolean.TRUE); } catch (Throwable ignored) {}
            }
            tx.setVisibility(sc, false);
            applyTx(tx, applySync);
        } catch (Throwable t) {
            Log.e(TAG, "Failed initial spotlight transaction", t);
        }

        Log.i(TAG, "Spotlight SurfaceControl ready pos=(" + posX + "," + posY
                + ") size=" + SIZE + " r=" + RADIUS);

        int lastState = 0;
        byte[] buf = new byte[16];

        while (true) {
            FileDescriptor fd = null;
            try {
                fd = Os.open(PRESS_PATH, OsConstants.O_RDONLY, 0);
                StructPollfd pfd = new StructPollfd();
                pfd.fd = fd;
                pfd.events = (short) (OsConstants.POLLPRI | OsConstants.POLLERR);
                StructPollfd[] pfds = new StructPollfd[] { pfd };

                // Initial dummy read clears pending sysfs POLLPRI edge
                int cur = readFdState(fd, buf);
                while (true) {
                    if (cur != lastState) {
                        boolean show = (cur == 1);
                        try (SurfaceControl.Transaction tx = new SurfaceControl.Transaction()) {
                            tx.setPosition(sc, (float) posX, (float) posY);
                            tx.setLayer(sc, TOP_LAYER);
                            tx.setAlpha(sc, 1.0f);
                            tx.setVisibility(sc, show);
                            applyTx(tx, applySync);
                        }
                        lastState = cur;
                        if (show) {
                            wakeDisplayIfOff();
                        }
                    }

                    pfd.revents = 0;
                    try {
                        Os.poll(pfds, -1);
                    } catch (ErrnoException ee) {
                        if (ee.errno == OsConstants.EINTR) {
                            continue;
                        }
                        throw ee;
                    }
                    cur = readFdState(fd, buf);
                }
            } catch (Throwable t) {
                Log.w(TAG, "Sysfs poll error on " + PRESS_PATH + "; retrying", t);
                if (fd != null) {
                    try { Os.close(fd); } catch (Throwable ignored) {}
                }
                SystemClock.sleep(500);
            }
        }
    }
}
