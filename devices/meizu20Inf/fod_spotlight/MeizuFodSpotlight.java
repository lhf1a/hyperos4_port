package com.android.server.biometrics.sensors.fingerprint;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.PorterDuff;
import android.graphics.Rect;
import android.hardware.display.DisplayManager;
import android.os.IBinder;
import android.os.Parcel;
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
import java.io.BufferedReader;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileReader;
import java.lang.reflect.Method;
import java.util.Locale;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Hardware-exact pure-white optical FOD spotlight + brightness-compensated full-screen
 * dim layer for Meizu 20 INFINITY (m2392, Goodix GW9628 + NT37290_BOE Global HBM) on
 * HyperOS 4. Runs as a single 0%-idle-CPU POLLPRI daemon thread inside system_server.
 *
 * The vendor bridge owns touch, HBM and XJSD. Each ofp_press_status edge wakes this
 * thread; only acknowledge the current press after SurfaceFlinger commits BOTH layers.
 * HIDL results end illumination only. MIUI still receives the original Goodix events.
 */
public final class MeizuFodSpotlight {
    private static final String TAG = "MeizuFodSpotlight";
    private static final String PRESS_PATH = "/sys/kernel/display_drivers/ofp_press_status";
    private static final String PANEL_PATH = "/sys/kernel/display_drivers/panel_status";
    private static final String PANEL_INFO_PATH = "/sys/kernel/display_drivers/panel_info";
    private static final String CMDLINE_PATH = "/proc/cmdline";
    private static final String BACKLIGHT_PATH =
            "/sys/class/backlight/panel0-backlight/brightness";

    // Private ITouchFeature transactions shared with vendor_meizu_fod_bridge.cpp.
    private static final String TOUCH = "vendor.xiaomi.hw.touchfeature.ITouchFeature";
    private static final int FOD_GENERATION = 0x4d4601;
    private static final int FOD_READY = 0x4d4602;
    private static final int FOD_FINISH = 0x4d4603;
    private static volatile IBinder sBridge;
    private static volatile long sVisibleGeneration;
    private static PowerManager.WakeLock sWakeLock;
    private static Surface sFallbackSurface;

    // Hardware-exact m2392 GW9628 coordinates from stock Flyme framework-res:
    // config_udfps_sensor_props = [684, 2281, 132], fingerprint_down_mars = 275x275 solid white
    private static final float NATIVE_WIDTH = 1368f;
    private static final float NATIVE_HEIGHT = 3192f;
    private static final int CENTER_X = 684;
    private static final int CENTER_Y = 2281;
    private static final int RADIUS = 136;
    private static final int SIZE = 280;
    private static final int TOP_LAYER = 0x7ffffff0;
    private static final int DIM_LAYER = TOP_LAYER - 1;
    private static final Rect FULL_DIM_CROP = new Rect(0, 0, 4096, 4096);
    private static final float[] BLACK_RGB = new float[] { 0.0f, 0.0f, 0.0f };

    // Stock Flyme 12.5.1 NT37290_BOE (non-PVT) 12-bit (0..4095) normalized brightness -> nits LUT
    private static final float[] BRIGHTNESS_POINTS_STD = new float[] {
        0.000854597f, 0.003663004f, 0.007326007f, 0.024420024f, 0.043956044f,
        0.058608059f, 0.085470085f, 0.122100122f, 0.183150183f, 0.244200244f,
        0.305250305f, 0.366300366f, 0.488400488f, 0.610500611f, 0.732600733f,
        0.858363858f, 0.858608059f, 0.915750916f, 0.976800977f, 1.000000000f
    };
    private static final float[] NITS_POINTS_STD = new float[] {
        2.0f, 3.98f, 5.84f, 16.2f, 30.87f,
        40.2f, 60.13f, 85.2f, 123.7f, 164.5f,
        200.7f, 243.5f, 326.7f, 402.2f, 489.0f,
        580.4f, 585.5f, 831.0f, 1141.0f, 1273.0f
    };
    // DBV 0x0F46 (3910) on NT37290_BOE: linear interp (3750->831, 4000->1141) = 1029.4 nits
    private static final double HBM_NITS_STD = 1029.4;

    // Stock Flyme 12.5.1 NT37290_BOE_PVT (retail PVT) gamma 12-bit (0..4095) -> nits LUT
    private static final float[] BRIGHTNESS_POINTS_PVT = new float[] {
        0.000854597f, 0.001953602f, 0.012210012f, 0.024420024f, 0.048840049f,
        0.061050061f, 0.073260073f, 0.085470085f, 0.097680098f, 0.109890110f,
        0.122100122f, 0.134310134f, 0.146520147f, 0.158730159f, 0.170940171f,
        0.183150183f, 0.195360195f, 0.207570208f, 0.219780220f, 0.231990232f,
        0.244200244f, 0.268620269f, 0.293040293f, 0.317460317f, 0.341880342f,
        0.366300366f, 0.402930403f, 0.439560440f, 0.476190476f, 0.512820513f,
        0.549450549f, 0.586080586f, 0.622710623f, 0.659340659f, 0.695970696f,
        0.732600733f, 0.769230769f, 0.805860806f, 0.842490842f, 0.858363858f,
        1.000000000f
    };
    private static final float[] NITS_POINTS_PVT = new float[] {
        1.8f, 2.007f, 2.311f, 2.71f, 3.651f,
        4.271f, 5.032f, 5.847f, 6.91f, 8.543f,
        10.17f, 11.88f, 14.02f, 16.29f, 18.78f,
        21.64f, 23.75f, 29.01f, 34.09f, 38.87f,
        43.1f, 51.19f, 58.01f, 69.37f, 81.02f,
        91.72f, 111.6f, 134.7f, 160.9f, 190.6f,
        220.9f, 254.0f, 292.2f, 332.7f, 374.0f,
        419.3f, 466.2f, 516.2f, 570.2f, 595.2f,
        1273.0f
    };
    // DBV 0x0F46 (3910) on NT37290_BOE_PVT: linear interp (3515->595.2, 4095->1273.0) = 1056.8 nits
    private static final double HBM_NITS_PVT = 1056.8;
    private static final double INV_GAMMA = 1.0 / 2.2;

    private static volatile Boolean sIsPvtPanel;
    private static final float MAX_AWAKE_DIM_ALPHA = 0.93f;
    private static final float MIN_DOZE_DIM_ALPHA = 0.95f;
    private static final float MAX_DOZE_DIM_ALPHA = 0.98f;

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

    private static float getHardwareNormalizedBrightness(DisplayManager dm, int displayState) {
        // Framework brightness can lead panel DBV during ramps, Extra Dim and AOD.
        int bl = readSysfsInt(BACKLIGHT_PATH, -1);
        if (bl > 0) {
            return Math.min(1.0f, bl / 4095.0f);
        }
        if (dm != null) {
            if (!sGetBrightnessChecked) {
                sGetBrightnessChecked = true;
                try {
                    sGetBrightnessMethod = DisplayManager.class.getMethod("getBrightness", int.class);
                } catch (Throwable ignored) {}
            }
            Method m = sGetBrightnessMethod;
            if (m != null) {
                try {
                    Object res = m.invoke(dm, Display.DEFAULT_DISPLAY);
                    if (res instanceof Float) {
                        float b = (Float) res;
                        if (!Float.isNaN(b) && b > 0.0f && b <= 1.0f) {
                            return b;
                        }
                    }
                } catch (Throwable ignored) {}
            }
        }
        return isDozeState(displayState) ? 0.004f : 0.15f;
    }

    private static boolean isPvtPanel() {
        Boolean cached = sIsPvtPanel;
        if (cached != null) {
            return cached;
        }
        boolean pvt = false;
        String info = readFirstLine(PANEL_INFO_PATH);
        if (info != null && !info.isEmpty()) {
            pvt = info.toUpperCase(Locale.ROOT).contains("PVT");
        } else {
            String cmdline = readFirstLine(CMDLINE_PATH);
            if (cmdline != null && !cmdline.isEmpty()) {
                pvt = cmdline.toLowerCase(Locale.ROOT).contains("nt37290_boe_pvt");
            }
        }
        sIsPvtPanel = pvt;
        Log.i(TAG, "FOD dim LUT selected: " + (pvt ? "NT37290_BOE_PVT" : "NT37290_BOE"));
        return pvt;
    }

    private static String readFirstLine(String path) {
        try (BufferedReader br = new BufferedReader(new FileReader(path))) {
            String line = br.readLine();
            return line != null ? line.trim() : null;
        } catch (Throwable ignored) {
            return null;
        }
    }

    private static float brightnessToNits(float b) {
        boolean pvt = isPvtPanel();
        float[] xs = pvt ? BRIGHTNESS_POINTS_PVT : BRIGHTNESS_POINTS_STD;
        float[] ys = pvt ? NITS_POINTS_PVT : NITS_POINTS_STD;
        if (b <= xs[0]) {
            return ys[0];
        }
        int last = xs.length - 1;
        if (b >= xs[last]) {
            return ys[last];
        }
        for (int i = 1; i <= last; i++) {
            if (b <= xs[i]) {
                float x0 = xs[i - 1];
                float x1 = xs[i];
                float y0 = ys[i - 1];
                float y1 = ys[i];
                float t = (b - x0) / (x1 - x0);
                return y0 + t * (y1 - y0);
            }
        }
        return ys[last];
    }

    private static boolean isDozeState(int state) {
        return state == Display.STATE_DOZE || state == Display.STATE_DOZE_SUSPEND
                || state == Display.STATE_ON_SUSPEND;
    }

    private static float computeDimAlpha(boolean panelOff, int displayState, DisplayManager dm) {
        if (panelOff || displayState == Display.STATE_OFF) {
            return 1.0f;
        }
        float b = getHardwareNormalizedBrightness(dm, displayState);
        float nits = brightnessToNits(b);
        double hbmNits = isPvtPanel() ? HBM_NITS_PVT : HBM_NITS_STD;
        double ratio = Math.max(0.0, Math.min(1.0, nits / hbmNits));
        float alpha = (float) (1.0 - Math.pow(ratio, INV_GAMMA));

        if (isDozeState(displayState)) {
            if (alpha < MIN_DOZE_DIM_ALPHA) alpha = MIN_DOZE_DIM_ALPHA;
            if (alpha > MAX_DOZE_DIM_ALPHA) alpha = MAX_DOZE_DIM_ALPHA;
            return alpha;
        }

        // During early AOD fade-in (policy=DOZE, bl<=100 / ~14 nits before hardware LP1),
        // keep a stronger dim floor so the AOD clock never brightens under 1029-nit HBM.
        if (b > 0.0f && b <= (100.0f / 4095.0f) && alpha < 0.91f) {
            alpha = 0.91f;
        }
        if (alpha < 0.0f) alpha = 0.0f;
        if (alpha > MAX_AWAKE_DIM_ALPHA) alpha = MAX_AWAKE_DIM_ALPHA;
        return alpha;
    }

    // Keep the CPU awake through capture. The display wake follows the dim transaction.
    private static void holdWakeLock(boolean hold) {
        try {
            if (hold) {
                if (sWakeLock == null) {
                    Context context = getSystemContext();
                    if (context == null) return;
                    PowerManager pm = context.getSystemService(PowerManager.class);
                    if (pm == null) return;
                    sWakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, TAG + ":FOD");
                    sWakeLock.setReferenceCounted(false);
                }
                sWakeLock.acquire(2500L); // panel wake + bridge watchdog
            } else if (sWakeLock != null && sWakeLock.isHeld()) {
                sWakeLock.release();
            }
        } catch (Throwable ignored) {}
    }

    // A legacy bridge returns only an OK status. Render its spotlight (-1)
    // without sending it any new events. Zero means the press was cancelled.
    private static long captureGeneration() {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            IBinder binder = sBridge;
            if (binder == null || !binder.isBinderAlive()) {
                binder = (IBinder) Class.forName("android.os.ServiceManager")
                        .getMethod("checkService", String.class).invoke(null, TOUCH + "/default");
                if (binder == null) return -1;
                sBridge = binder;
            }
            data.writeInterfaceToken(TOUCH);
            if (!binder.transact(FOD_GENERATION, data, reply, 0)) return -1;
            reply.readException();
            return reply.dataAvail() >= 8 ? reply.readLong() : -1;
        } catch (Throwable ignored) {
            sBridge = null;
            return -1;
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    // Never block a SurfaceFlinger or fingerprint callback waiting for the HAL.
    private static void notifyBridge(int code, long gen, int value, boolean doze) {
        IBinder binder = sBridge;
        if (gen <= 0 || binder == null) return;
        Parcel data = Parcel.obtain();
        try {
            data.writeInterfaceToken(TOUCH);
            data.writeLong(gen);
            data.writeInt(value);
            if (code == FOD_READY) data.writeInt(doze ? 1 : 0);
            binder.transact(code, data, null, IBinder.FLAG_ONEWAY);
        } catch (Throwable ignored) {
            // The bridge times out without enabling HBM if the ack is lost.
        } finally {
            data.recycle();
        }
    }

    // Observe rather than remap: FingerprintServiceStubImpl needs (6,2)/(6,3) for MIUI.
    public static void onHidlAcquired(int acquired, int vendor) {
        if (acquired == 6 && vendor == 3) notifyBridge(FOD_FINISH, sVisibleGeneration, 0, false);
    }

    public static void onHidlAuthenticated(int fingerId) {
        notifyBridge(FOD_FINISH, sVisibleGeneration, fingerId != 0 ? 1 : 0, false);
    }

    public static void onHidlEnrollResult(int remaining) {
        notifyBridge(FOD_FINISH, sVisibleGeneration, remaining == 0 ? 1 : 0, false);
    }

    public static void onHidlError() {
        notifyBridge(FOD_FINISH, sVisibleGeneration, -1, false);
    }

    private static void wakeDisplayForCapture(boolean doze) {
        // In DOZE_SUSPEND the panel can be on while scanout is stopped.
        // Request refresh after submitting the dim frame, not on FINGER_DOWN.
        if ((!doze && readSysfsInt(PANEL_PATH, 1) != 0) || readSysfsInt(PRESS_PATH, 0) != 1) {
            return;
        }
        try {
            Context ctx = getSystemContext();
            if (ctx == null) return;
            PowerManager pm = ctx.getSystemService(PowerManager.class);
            if (pm == null || pm.isInteractive()) return;
            Method wakeUp = PowerManager.class.getMethod(
                    "wakeUp", long.class, int.class, String.class);
            wakeUp.invoke(pm, SystemClock.uptimeMillis(), 0, "meizu_fod");
        } catch (Throwable t) {
            Log.w(TAG, "wakeDisplayForCapture failed", t);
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
                tx.setOpaque(dimSc, false);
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

    private static void showOverlay(SurfaceControl spot, SurfaceControl dim, long gen) {
        boolean panelOff = readSysfsInt(PANEL_PATH, 1) == 0;
        DisplayManager dm = getDisplayManager();
        int state = Display.STATE_ON;
        float scaleX = 1f, scaleY = 1f, rate = 120f;
        try {
            Display display = dm == null ? null : dm.getDisplay(Display.DEFAULT_DISPLAY);
            if (display != null) {
                state = display.getState();
                Display.Mode mode = display.getMode();
                if (mode != null) {
                    if (mode.getPhysicalWidth() > 0 && mode.getPhysicalHeight() > 0) {
                        scaleX = mode.getPhysicalWidth() / NATIVE_WIDTH;
                        scaleY = mode.getPhysicalHeight() / NATIVE_HEIGHT;
                    }
                    float hz = mode.getRefreshRate();
                    if (hz >= 24f && hz <= 240f) rate = hz;
                }
            }
        } catch (Throwable ignored) {}
        boolean doze = isDozeState(state);
        holdWakeLock(panelOff || doze);
        int frameMs = (int) Math.ceil(1000.0 / (doze ? 30f : Math.max(30f, rate)));
        float alpha = computeDimAlpha(panelOff, state, dm);
        try (SurfaceControl.Transaction tx = new SurfaceControl.Transaction()) {
            tx.setAlpha(dim, alpha);
            tx.setVisibility(dim, alpha > 0.005f);
            tx.setPosition(spot, (CENTER_X - SIZE / 2f) * scaleX, (CENTER_Y - SIZE / 2f) * scaleY);
            tx.setScale(spot, scaleX, scaleY);
            tx.setVisibility(spot, true);
            // The worker owns the deadline. Keep the poll thread free to hide the
            // overlay immediately if the finger lifts before the transaction commits.
            tx.addTransactionCommittedListener(Runnable::run,
                    () -> notifyBridge(FOD_READY, gen, frameMs, doze));
            tx.apply();
        }
        sVisibleGeneration = gen;
        if (panelOff || doze) wakeDisplayForCapture(doze);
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

        if (dimSc == null) {
            // Match PixelOS on builds without the hidden ColorLayer API.
            try {
                dimSc = new SurfaceControl.Builder().setName("meizu_fod_dim")
                        .setBufferSize(1, 1).setFormat(PixelFormat.RGBA_8888).build();
                sFallbackSurface = new Surface(dimSc);
                Canvas c = sFallbackSurface.lockCanvas(null);
                c.drawColor(Color.BLACK);
                sFallbackSurface.unlockCanvasAndPost(c);
                try (SurfaceControl.Transaction tx = new SurfaceControl.Transaction()) {
                    tx.setLayer(dimSc, DIM_LAYER);
                    tx.setScale(dimSc, 4096f, 4096f);
                    tx.setOpaque(dimSc, false);
                    tx.setVisibility(dimSc, false);
                    applyTx(tx, applySync);
                }
            } catch (Throwable t) {
                Log.e(TAG, "Cannot safely illuminate without a dim layer", t);
                if (sFallbackSurface != null) sFallbackSurface.release();
                if (dimSc != null) dimSc.release();
                surface.release();
                sc.release();
                return;
            }
        }

        try (SurfaceControl.Transaction tx = new SurfaceControl.Transaction()) {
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
        isPvtPanel();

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
                    // sysfs can coalesce a rapid up/down to another "1". Compare
                    // generations, not just the boolean, so each press gets its own ack.
                    long gen = cur == 1 ? captureGeneration() : 0;
                    if (gen != sVisibleGeneration) {
                        if (gen != 0) {
                            showOverlay(sc, dimSc, gen);
                        } else {
                            try (SurfaceControl.Transaction tx = new SurfaceControl.Transaction()) {
                                tx.setVisibility(dimSc, false);
                                tx.setVisibility(sc, false);
                                applyTx(tx, applySync);
                            }
                            sVisibleGeneration = 0;
                            holdWakeLock(false);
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
