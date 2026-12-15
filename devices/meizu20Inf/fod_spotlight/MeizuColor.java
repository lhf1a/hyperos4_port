package com.android.server.display;

import android.content.ContentResolver;
import android.content.Context;
import android.database.ContentObserver;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.hardware.display.DisplayManager;
import android.os.Binder;
import android.os.Handler;
import android.os.Process;
import android.provider.Settings;
import android.util.Log;
import android.view.Display;

import java.lang.reflect.Method;

/**
 * m2392: translate HyperOS screen schemes before they reach the FOD-only vendor HAL.
 * Use a separate DisplayTransformManager level between white balance (125) and
 * saturation (150); never replace the composite transform or accessibility levels.
 */
public final class MeizuColor implements SensorEventListener, DisplayManager.DisplayListener {
    private static final int LEVEL = 140, READING_LEVEL = 135;
    private static final int READING = 3, PAPER_COLOR = 31, RHYTHM = 54;
    private static final int AUTO_READING = 256;
    private static final int GAME = 19, GAME_LEVEL = 145;
    private static final String GAME_STYLE = "game_hdr_level";
    private static final int EXPERT = 26, TRUE_TONE = 32;
    private static MeizuColor instance;  // DisplayFeatureManagerService handler only
    private static boolean warned;

    private final Handler handler;
    private final ContentResolver resolver;
    private ContentObserver gameObserver;
    private final DisplayManager displays;
    private final SensorManager sensors;
    private final Object transforms;
    private final Method setMatrix;
    private static final int[] FACTORY = {0, 255, 255, 255, 0, 0, 0, 0, 220};
    private final int[] expert = FACTORY.clone();
    private int scheme = 2, temperature = 2;  // HAL: 0 vivid, 1 saturated, 2 original
    private boolean auto, listening;
    private int kelvin, strength, paperColor, minute = -1;
    private final Runnable commitReading = this::applyReading;
    private final Runnable commit = this::apply;

    private MeizuColor(Context context, Handler h) throws ReflectiveOperationException {
        handler = h;
        resolver = context.getContentResolver();
        displays = context.getSystemService(DisplayManager.class);
        sensors = context.getSystemService(SensorManager.class);
        Class<?> dtm = Class.forName("com.android.server.display.color.DisplayTransformManager");
        transforms = Class.forName("com.android.server.LocalServices")
                .getMethod("getService", Class.class).invoke(null, dtm);
        setMatrix = dtm.getMethod("setColorMatrix", int.class, float[].class);
    }

    // Preserve all HyperOS calls, including FOD. Only system_server selects the
    // profile; MISettings may preview individual expert cookies when it is active.
    public static void effect(Context context, Handler h, int mode, int value, int cookie) {
        if (h == null || (mode != EXPERT && mode != TRUE_TONE && mode != PAPER_COLOR
                && mode != RHYTHM && mode != GAME && (mode < 0 || mode > READING))) return;
        boolean local = Binder.getCallingPid() == Process.myPid();
        if (!local && mode != EXPERT) return;
        if (mode == EXPERT && (cookie < 0 || cookie > 9)) return;
        h.post(() -> {
            try {
                if (instance == null) {
                    MeizuColor color = new MeizuColor(context, h);
                    if (color.transforms == null) return;  // ColorDisplayService not started yet
                    instance = color;
                }
                if (mode == GAME) instance.updateGame(value);
                else instance.update(mode, value, cookie, local);
            } catch (ReflectiveOperationException | RuntimeException e) {
                warnOnce(e);
            }
        });
    }

    private void update(int mode, int value, int cookie, boolean local) {
        if (mode == READING || mode == PAPER_COLOR || mode == RHYTHM) {
            if (mode == READING) strength = clamp(value, 0, AUTO_READING);
            if (mode == PAPER_COLOR) paperColor = clamp(value, 0, 2);
            if (mode == RHYTHM) {
                // HyperOS packs app category in the upper half, local minute in the lower.
                int time = cookie & 0xffff;
                minute = value != 0 && time < 1440 ? time : -1;
            }
            updateWatch();
            // Coalesce the 120 Hz MiuiRampAnimator without delaying its final zero.
            if (!handler.hasCallbacks(commitReading)) handler.postDelayed(commitReading, 16);
            return;
        }
        if (mode == TRUE_TONE) {
            auto = value != 0;
        } else if (mode == EXPERT) {
            if (!local && scheme != EXPERT) return;
            scheme = EXPERT;
            updateExpert(expert, cookie, value);
        } else {
            scheme = mode;
            temperature = value;
        }
        updateWatch();
        // ExpertData is replayed as nine consecutive calls; submit only the last matrix.
        handler.removeCallbacks(commit);
        handler.post(commit);
    }

    // HyperOS emits mode 19 only on transitions of screen_game_mode bit 1.
    // While active, Game Booster may change just the style, without another HAL call.
    private void updateGame(int requested) throws ReflectiveOperationException {
        if ((Settings.System.getInt(resolver, "screen_game_mode", 0) & 2) == 0) {
            setMatrix.invoke(transforms, GAME_LEVEL, (Object) null);
            if (gameObserver != null) {
                resolver.unregisterContentObserver(gameObserver);
                gameObserver = null;
            }
            return;
        }
        if (gameObserver == null) {
            ContentObserver observer = new ContentObserver(handler) {
                @Override public void onChange(boolean selfChange) {
                    if (gameObserver != this) return; // queued before game exit
                    try {
                        updateGame(0);
                    } catch (ReflectiveOperationException | RuntimeException e) {
                        warnOnce(e);
                    }
                }
            };
            resolver.registerContentObserver(Settings.System.getUriFor(GAME_STYLE), false, observer);
            gameObserver = observer;
        }
        // Re-read after registration to cover a switch during the handler hop.
        int style = Settings.System.getInt(resolver, GAME_STYLE, requested);
        setMatrix.invoke(transforms, GAME_LEVEL, gameMatrix(style));
    }

    // m2392 Game Booster: 0 original, 1 vivid, 2 bright, 3 bright + vivid.
    // No fake HDR: unknown styles remove only the game transform.
    static float[] gameMatrix(int style) {
        if (style < 1 || style > 3) return null;
        float saturation = (style & 1) != 0 ? 1.22f : 1f;
        float gain = (style & 2) != 0 ? 1.20f : 1f;
        return rgbMatrix(1, 1, 1, saturation, gain, 0, 0);
    }

    private void updateWatch() {
        boolean follow = (auto && scheme != EXPERT) || strength == AUTO_READING;
        if (follow != watching) {
            watching = follow;
            if (follow) displays.registerDisplayListener(this, handler);
            else displays.unregisterDisplayListener(this);
            syncSensor();
        }
    }

    // MISettings RestoreExpertPreference sends cookie 9 once; the following
    // nine database writes do not send their individual values to the HAL.
    static void updateExpert(int[] values, int cookie, int value) {
        if (cookie == 9) System.arraycopy(FACTORY, 0, values, 0, FACTORY.length);
        else values[cookie] = value;
    }

    private boolean watching;
    private void syncSensor() {
        Display display = displays.getDisplay(Display.DEFAULT_DISPLAY);
        boolean need = watching && display != null && display.getState() == Display.STATE_ON;
        if (need == listening) return;
        if (!need) {
            sensors.unregisterListener(this);
            listening = false;
            kelvin = 0;
            apply();
            if (strength == AUTO_READING) applyReading();
            return;
        }
        // Stock Goodix GS6155 front CCT sensor, values[0] in K. No polling.
        Sensor cct = sensors.getDefaultSensor(65603);
        if (cct != null && "com.android.sensor.front_cct".equals(cct.getStringType())) {
            listening = sensors.registerListener(this, cct, 500000, handler);
        }
    }

    @Override public void onDisplayChanged(int id) {
        if (id == Display.DEFAULT_DISPLAY) syncSensor();
    }
    @Override public void onDisplayAdded(int id) {}
    @Override public void onDisplayRemoved(int id) {}
    @Override public void onAccuracyChanged(Sensor s, int accuracy) {}
    @Override public void onSensorChanged(SensorEvent event) {
        float k = event.values[0];
        if (!listening || !(k >= 1800 && k <= 12000)) return;
        if (Math.abs(k - kelvin) < 150) return;
        kelvin = Math.round(k);
        if (auto) apply();
        if (strength == AUTO_READING) applyReading();
    }

    private void apply() {
        try {
            setMatrix.invoke(transforms, LEVEL, matrix(scheme, temperature, auto ? kelvin : 0, expert));
        } catch (ReflectiveOperationException | RuntimeException e) {
            warnOnce(e);
        }
    }

    private void applyReading() {
        try {
            setMatrix.invoke(transforms, READING_LEVEL, readingMatrix(strength, paperColor, minute, kelvin));
        } catch (ReflectiveOperationException | RuntimeException e) {
            warnOnce(e);
        }
    }

    // Independent from the user profile. A zero level removes this layer only.
    // Framework handles the daily schedule and the paper texture overlay.
    static float[] readingMatrix(int level, int color, int minute, int cct) {
        if (level <= 0) return null;
        if (level == AUTO_READING) {
            level = cct > 0 ? clamp(155 + (4800 - cct) / 30, 70, 225) : 155;
        }
        float t = level / 255f;
        if (minute >= 0) {
            // Smooth daylight modulation; do not schedule another timer.
            t *= 1f + .18f * (float) Math.cos(2 * Math.PI * minute / 1440);
        }
        t = Math.min(t, 1f);
        float sat = color == 2 ? 0 : color == 1 ? .45f : 1;
        float red = .2126f * (1 - sat), green = .7152f * (1 - sat), blue = .0722f * (1 - sat);
        float g = 1f - .28f * t, b = 1f - .68f * t;
        return new float[] {
                red + sat, red * g, red * b, 0,
                green, (green + sat) * g, green * b, 0,
                blue, blue * g, (blue + sat) * b, 0,
                0, 0, 0, 1
        };
    }

    private static void warnOnce(Exception e) {
        if (!warned) Log.w("MeizuColor", "Display transform unavailable", e);
        warned = true;
    }

    private static int clamp(int n, int min, int max) {
        return Math.max(min, Math.min(n, max));
    }

    // Column-major, linear RGB. Original/neutral removes our level entirely.
    // Expert gamut and gamma are visual approximations, not Xiaomi panel LUTs.
    static float[] matrix(int mode, int temp, int cct, int[] p) {
        float r = 1, g = 1, b = 1, gain = 1, bias = 0;
        double angle = 0;
        float sat = mode == 0 ? 1.10f : mode == 1 ? 1.24f : 1;
        if (mode == EXPERT) {
            float[] gamut = {1.10f, 1.18f, 1f, 1.24f};
            sat = gamut[clamp(p[0], 0, 3)] * (1 + clamp(p[5], -50, 50) / 100f);
            r = clamp(p[1], 50, 255) / 255f;
            g = clamp(p[2], 50, 255) / 255f;
            b = clamp(p[3], 50, 255) / 255f;
            angle = Math.toRadians(clamp(p[4], -180, 180));
            float contrast = clamp(p[7], -100, 100) / 200f;
            gain = (1 + contrast) * (1 + clamp(p[6], -255, 255) / 510f)
                    * (220f / clamp(p[8], 170, 270));
            bias = -0.18f * contrast;
        } else {
            float warmth = cct > 0 ? clamp(6500 - cct, -3000, 3000) / 3000f
                    : temp == 1 ? 1 : temp == 3 ? -1 : 0;
            if (mode == 2 && warmth == 0) return null;
            r += .16f * Math.min(0, warmth);
            g -= .055f * Math.abs(warmth);
            b -= .22f * Math.max(0, warmth);
        }
        return rgbMatrix(r, g, b, sat, gain, bias, angle);
    }

    private static float[] rgbMatrix(float r, float g, float b, float sat, float gain,
                                     float bias, double angle) {
        // Hue rotation about neutral grey, followed by Rec.709 saturation and RGB gains.
        float[] luma = {.2126f, .7152f, .0722f}, rgb = {r, g, b};
        float cos = (float) Math.cos(angle), sin = (float) Math.sin(angle) / 1.7320508f;
        float[] m = new float[16];
        for (int col = 0; col < 3; ++col) {
            for (int row = 0; row < 3; ++row) {
                float rotation = (1 - cos) / 3 + (row == col ? cos :
                        (row + 1) % 3 == col ? -sin : sin);
                m[4 * col + row] = rgb[row] * gain * (sat * rotation + (1 - sat) * luma[col]);
            }
        }
        m[12] = m[13] = m[14] = bias;
        m[15] = 1;
        return m;
    }
}
