package com.android.server.biometrics.sensors.fingerprint;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.PorterDuff;
import android.graphics.Rect;
import android.hardware.display.DisplayManager;
import android.os.PowerManager;
import android.os.SystemClock;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;
import android.util.Log;
import android.view.Display;
import android.view.Surface;
import android.view.SurfaceControl;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.lang.reflect.Method;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Hardware-exact pure-white optical FOD spotlight + brightness-compensated full-screen
 * dim layer for Meizu 20 INFINITY (m2392, Goodix GW9628 + NT37290_BOE Global HBM) on
 * HyperOS 4. Runs as a single 0%-idle-CPU POLLPRI daemon thread inside system_server.
 *
 * Driven by /sys/kernel/display_drivers/ofp_press_status (with kernel sysfs_notify):
 *   - Beneath the 280x280 pure-white spotlight circle (layer 0x7ffffff0), a 0-buffer
 *     hardware black ColorLayer (meizu_fod_dim, layer 0x7fffffef) attenuates the rest of
 *     the display so NT37290 Global HBM (DBV 0x0F46 ~= 1029 nits) does not visibly flash
 *     the whole screen:
 *       * Screen OFF (panel_status == 0 / STATE_OFF): alpha = 1.0 (pure black except spot)
 *       * AOD / Doze (STATE_DOZE / STATE_DOZE_SUSPEND): clamped >= 0.85 (keeps AOD dim)
 *       * Screen ON: alpha = 1 - (currentNits / 1028.6)^(1 / 2.2) using NT37290_BOE LUT
 *   - When triggered while panel_status == 0 (screen completely off), shows dim + spotlight
 *     first, then wakes the display cleanly via PowerManager.wakeUp() so vendor.meizu.fod_bridge
 *     can safely enable HBM and capture without flashing the lockscreen wallpaper.
 */
public final class MeizuFodSpotlight {
    private static final String TAG = "MeizuFodSpotlight";
    private static final String PRESS_PATH = "/sys/kernel/display_drivers/ofp_press_status";
    private static final String PANEL_PATH = "/sys/kernel/display_drivers/panel_status";
    private static final String BACKLIGHT_PATH =
            "/sys/class/backlight/panel0-backlight/brightness";

    // Hardware-exact m2392 GW9628 coordinates from stock Flyme framework-res:
    // config_udfps_sensor_props = [684, 2281, 132], fingerprint_down_mars = 275x275 solid white
    private static final int CENTER_X = 684;
    private static final int CENTER_Y = 2281;
    private static final int RADIUS = 136;
    private static final int SIZE = 280;
    private static final int TOP_LAYER = 0x7ffffff0;
    private static final int DIM_LAYER = TOP_LAYER - 1;
    private static final Rect FULL_DIM_CROP = new Rect(0, 0, 4096, 4096);
    private static final float[] BLACK_RGB = new float[] { 0.0f, 0.0f, 0.0f };

    // NT37290_BOE 12-bit (0..4095) normalized brightness -> nits LUT
    // (from devices/meizu20Inf/displayconfig/display_id_4630946425541686403.xml)
    private static final float[] BRIGHTNESS_POINTS = new float[] {
        0.000366256f, 0.000854597f, 0.001709402f, 0.004639805f, 0.005616606f,
        0.013431013f, 0.028083028f, 0.052503053f, 0.076923077f, 0.101343101f,
        0.135531136f, 0.184371184f, 0.247863248f, 0.330891331f, 0.379731380f,
        0.443223443f, 0.492063492f, 0.499877900f, 0.671550672f, 0.842490842f,
        1.000000000f
    };
    private static final float[] NITS_POINTS = new float[] {
        1.0f, 2.0f, 2.35f, 4.74f, 5.43f,
        12.84f, 27.2f, 50.74f, 74.32f, 98.91f,
        134.1f, 181.4f, 242.9f, 323.2f, 371.9f,
        435.2f, 484.0f, 491.6f, 689.0f, 886.0f,
        1086.0f
    };

    // NT37290 Global HBM command (51 0f 46 -> DBV 3910 / 4095 = 0.954823 -> 1028.6 nits)
    private static final double HBM_NITS = 1028.6;
    private static final double INV_GAMMA = 1.0 / 2.2;
    private static final float MAX_AWAKE_DIM_ALPHA = 0.95f;
    private static final float MIN_DOZE_DIM_ALPHA = 0.85f;
    private static final float MAX_DOZE_DIM_ALPHA = 0.97f;

    private static final AtomicBoolean STARTED = new AtomicBoolean(false);
    private static volatile Context sSystemContext;
    private static volatile DisplayManager sDisplayManager;
    private static volatile Method sGetBrightnessMethod;
    private static volatile boolean sGetBrightnessChecked;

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

    private static Context getSystemContext() {
        Context ctx = sSystemContext;
        if (ctx != null) {
            return ctx;
        }
        try {
            Class<?> atCls = Class.forName("android.app.ActivityThread");
            Object at = atCls.getMethod("currentActivityThread").invoke(null);
            if (at == null) return null;
            ctx = (Context) atCls.getMethod("getSystemContext").invoke(at);
            if (ctx != null) {
                sSystemContext = ctx;
            }
        } catch (Throwable ignored) {}
        return ctx;
    }

    private static DisplayManager getDisplayManager() {
        DisplayManager dm = sDisplayManager;
        if (dm != null) {
            return dm;
        }
        Context ctx = getSystemContext();
        if (ctx == null) return null;
        dm = ctx.getSystemService(DisplayManager.class);
        if (dm != null) {
            sDisplayManager = dm;
        }
        return dm;
    }

    private static int readSysfsInt(String path, int fallback) {
        byte[] buf = new byte[32];
        try (FileInputStream fis = new FileInputStream(path)) {
            int n = fis.read(buf);
            if (n > 0) {
                int val = 0;
                boolean found = false;
                for (int i = 0; i < n; i++) {
                    char c = (char) buf[i];
                    if (c >= '0' && c <= '9') {
                        val = val * 10 + (c - '0');
                        found = true;
                    } else if (found) {
                        break;
                    }
                }
                if (found) {
                    return val;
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

    private static float getNormalizedBrightness(DisplayManager dm) {
        if (dm != null) {
            if (!sGetBrightnessChecked) {
                sGetBrightnessChecked = true;
                try {
                    sGetBrightnessMethod = DisplayManager.class.getMethod(
                            "getBrightness", int.class);
                } catch (Throwable ignored) {}
            }
            Method m = sGetBrightnessMethod;
            if (m != null) {
                try {
                    Object res = m.invoke(dm, Display.DEFAULT_DISPLAY);
                    if (res instanceof Float) {
                        float b = (Float) res;
                        if (!Float.isNaN(b) && b >= 0.0f && b <= 1.0f) {
                            return b;
                        }
                    }
                } catch (Throwable ignored) {}
            }
        }
        int bl = readSysfsInt(BACKLIGHT_PATH, -1);
        if (bl >= 0) {
            return Math.min(1.0f, bl / 4095.0f);
        }
        return 0.15f;
    }

    private static float brightnessToNits(float b) {
        if (b <= BRIGHTNESS_POINTS[0]) {
            return NITS_POINTS[0];
        }
        int last = BRIGHTNESS_POINTS.length - 1;
        if (b >= BRIGHTNESS_POINTS[last]) {
            return NITS_POINTS[last];
        }
        for (int i = 1; i <= last; i++) {
            if (b <= BRIGHTNESS_POINTS[i]) {
                float x0 = BRIGHTNESS_POINTS[i - 1];
                float x1 = BRIGHTNESS_POINTS[i];
                float y0 = NITS_POINTS[i - 1];
                float y1 = NITS_POINTS[i];
                float t = (b - x0) / (x1 - x0);
                return y0 + t * (y1 - y0);
            }
        }
        return NITS_POINTS[last];
    }

    private static float computeDimAlpha(boolean panelOff) {
        if (panelOff) {
            // Keep screen completely pitch-black while waking from screen-off so the
            // lockscreen wallpaper never flashes during Global HBM capture.
            return 1.0f;
        }
        DisplayManager dm = getDisplayManager();
        int displayState = Display.STATE_ON;
        if (dm != null) {
            try {
                Display d = dm.getDisplay(Display.DEFAULT_DISPLAY);
                if (d != null) {
                    displayState = d.getState();
                }
            } catch (Throwable ignored) {}
        }
        if (displayState == Display.STATE_OFF) {
            return 1.0f;
        }

        float b = getNormalizedBrightness(dm);
        float nits = brightnessToNits(b);
        double ratio = Math.max(0.0, Math.min(1.0, nits / HBM_NITS));
        float alpha = (float) (1.0 - Math.pow(ratio, INV_GAMMA));

        if (displayState == Display.STATE_DOZE || displayState == Display.STATE_DOZE_SUSPEND) {
            if (alpha < MIN_DOZE_DIM_ALPHA) alpha = MIN_DOZE_DIM_ALPHA;
            if (alpha > MAX_DOZE_DIM_ALPHA) alpha = MAX_DOZE_DIM_ALPHA;
            return alpha;
        }

        if (alpha < 0.0f) alpha = 0.0f;
        if (alpha > MAX_AWAKE_DIM_ALPHA) alpha = MAX_AWAKE_DIM_ALPHA;
        return alpha;
    }

    private static void wakeDisplayIfOff() {
        if (readSysfsInt(PANEL_PATH, 1) != 0) {
            return;
        }
        try {
            Context ctx = getSystemContext();
            if (ctx == null) return;
            PowerManager pm = ctx.getSystemService(PowerManager.class);
            if (pm == null) return;
            Method wakeUp = PowerManager.class.getMethod(
                    "wakeUp", long.class, int.class, String.class);
            wakeUp.invoke(pm, SystemClock.uptimeMillis(), 0, "meizu_fod");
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

    private static SurfaceControl createDimColorLayer(
            Method setColorLayer, Method setColor, Method setTrusted, Method applySync) {
        if (setColorLayer == null || setColor == null) {
            return null;
        }
        SurfaceControl dimSc = null;
        try {
            SurfaceControl.Builder builder = new SurfaceControl.Builder()
                    .setName("meizu_fod_dim");
            setColorLayer.invoke(builder);
            dimSc = builder.build();
            try (SurfaceControl.Transaction tx = new SurfaceControl.Transaction()) {
                setColor.invoke(tx, dimSc, BLACK_RGB);
                tx.setCrop(dimSc, FULL_DIM_CROP);
                tx.setLayer(dimSc, DIM_LAYER);
                tx.setAlpha(dimSc, 0.0f);
                if (setTrusted != null) {
                    try { setTrusted.invoke(tx, dimSc, Boolean.TRUE); } catch (Throwable ignored) {}
                }
                tx.setVisibility(dimSc, false);
                applyTx(tx, applySync);
            }
            return dimSc;
        } catch (Throwable t) {
            Log.w(TAG, "Failed to create meizu_fod_dim ColorLayer", t);
            if (dimSc != null) {
                try { dimSc.release(); } catch (Throwable ignored) {}
            }
            return null;
        }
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
        Method setColorLayer = null;
        Method setColor = null;
        try {
            setTrusted = SurfaceControl.Transaction.class.getMethod(
                    "setTrustedOverlay", SurfaceControl.class, boolean.class);
        } catch (Throwable ignored) {}
        try {
            applySync = SurfaceControl.Transaction.class.getMethod("apply", boolean.class);
        } catch (Throwable ignored) {}
        try {
            setColorLayer = SurfaceControl.Builder.class.getMethod("setColorLayer");
        } catch (Throwable ignored) {}
        try {
            setColor = SurfaceControl.Transaction.class.getMethod(
                    "setColor", SurfaceControl.class, float[].class);
        } catch (Throwable ignored) {}

        SurfaceControl dimSc = createDimColorLayer(setColorLayer, setColor, setTrusted, applySync);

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

        Log.i(TAG, "Spotlight ready pos=(" + posX + "," + posY + ") size=" + SIZE
                + " r=" + RADIUS + " dimLayer=" + (dimSc != null));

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
                        boolean panelOff = show && (readSysfsInt(PANEL_PATH, 1) == 0);
                        float dimAlpha = show ? computeDimAlpha(panelOff) : 0.0f;

                        try (SurfaceControl.Transaction tx = new SurfaceControl.Transaction()) {
                            if (dimSc != null) {
                                if (show && dimAlpha > 0.005f) {
                                    tx.setLayer(dimSc, DIM_LAYER);
                                    tx.setAlpha(dimSc, dimAlpha);
                                    tx.setVisibility(dimSc, true);
                                } else {
                                    tx.setVisibility(dimSc, false);
                                }
                            }
                            tx.setPosition(sc, (float) posX, (float) posY);
                            tx.setLayer(sc, TOP_LAYER);
                            tx.setAlpha(sc, 1.0f);
                            tx.setVisibility(sc, show);
                            applyTx(tx, applySync);
                        }
                        lastState = cur;
                        if (panelOff) {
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
