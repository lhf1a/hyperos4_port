package com.meizu.m2392.aodguard;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.SystemClock;
import android.provider.Settings;
import android.util.Log;

import java.util.Calendar;

/**
 * Enforces the MIUI/HyperOS "timing style" AOD window (secure settings
 * aod_start / aod_end, minutes since midnight; doze_always_on=1 and
 * aod_show_style=1 select the mode).
 *
 * Root cause this guards against (com.miui.aod MiuiShowStyleController):
 * for a wrap-around window (aod_start > aod_end, e.g. 09:50 -> 01:00) the
 * evening in-window case computes mHideTime = aod_end - now as a NEGATIVE
 * value; scheduleTimingStyle() only arms the hide alarm when mHideTime > 0
 * and only hides immediately when mHideTime == 0, so no alarm is ever armed
 * for the aod_end boundary. Full-screen AOD then keeps rendering every
 * minute through the night (measured ~220-280 mA vs ~45-90 mA quiet).
 *
 * MIUIAod re-evaluates the schedule only on a real doze restart (screen
 * off transition); external settings writes and uiMode changes do not.
 * This guard therefore power-cycles the screen (input keyevent 26 twice)
 * shortly after each boundary while the device is dozing, which forces the
 * doze machine to restart and MIUIAod to re-apply the schedule. Its own
 * alarms use setAndAllowWhileIdle so they still fire under Doze (the donor
 * AlarmTimeout uses plain setExact(ELAPSED_REALTIME), which Doze defers to
 * maintenance windows — measured 1.5-2.5 h late or missed entirely).
 */
final class AodScheduleGuard {
    private static final String TAG = "AodScheduleGuard";
    private static final String PREFS = "aod_schedule_guard";
    private static final long SAFETY_OUT_WINDOW_MS = 3L * 3600_000L;
    private static final long SAFETY_IN_WINDOW_MS = 6L * 3600_000L;
    private static final int BOUNDARY_WINDOW_MIN = 15;
    private static final int BOOT_CATCHUP_MAX_MIN = 120;
    private static final int MAX_CHECK_DELAY_MIN = 180;

    private AodScheduleGuard() {
    }

    static void onEvent(Context context, boolean boot) {
        try {
            evaluate(context, boot);
        } catch (Throwable t) {
            Log.w(TAG, "evaluate failed", t);
        } finally {
            try {
                scheduleNext(context);
            } catch (Throwable t) {
                Log.w(TAG, "scheduleNext failed", t);
            }
        }
    }

    private static void evaluate(Context context, boolean boot) {
        int aodEnable = Settings.Secure.getInt(
                context.getContentResolver(), "doze_always_on", 0);
        int showStyle = Settings.Secure.getInt(
                context.getContentResolver(), "aod_show_style", 0);
        if (aodEnable != 1 || showStyle != 1) {
            // Timing-style AOD inactive: nothing to enforce.
            return;
        }
        int start = Settings.Secure.getInt(
                context.getContentResolver(), "aod_start", 420);
        int end = Settings.Secure.getInt(
                context.getContentResolver(), "aod_end", 1380);
        if (start < 0 || start > 1439 || end < 0 || end > 1439) {
            return;
        }

        Calendar cal = Calendar.getInstance();
        int now = cal.get(Calendar.HOUR_OF_DAY) * 60 + cal.get(Calendar.MINUTE);
        boolean inWindow = start > end
                ? (now >= start || now <= end)
                : (now >= start && now <= end);

        int sinceStart = floorMod(now - start, 1440);
        int sinceEnd = floorMod(now - end, 1440);
        int sinceBoundary = Math.min(sinceStart, sinceEnd);

        SharedPreferences prefs =
                context.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        long lastCycle = prefs.getLong("last_cycle_ms", 0L);
        long nowMs = System.currentTimeMillis();

        boolean doCycle = false;
        String reason = null;
        if (sinceBoundary <= BOUNDARY_WINDOW_MIN) {
            doCycle = true;
            reason = "boundary+" + sinceBoundary + "min";
        } else if (boot && sinceBoundary <= BOOT_CATCHUP_MAX_MIN) {
            doCycle = true;
            reason = "boot-catchup+" + sinceBoundary + "min";
        } else if (!inWindow && nowMs - lastCycle > SAFETY_OUT_WINDOW_MS) {
            doCycle = true;
            reason = "safety-out-window";
        } else if (inWindow && nowMs - lastCycle > SAFETY_IN_WINDOW_MS) {
            doCycle = true;
            reason = "safety-in-window";
        }
        if (!doCycle) {
            return;
        }

        android.os.PowerManager pm =
                context.getSystemService(android.os.PowerManager.class);
        if (pm != null && pm.isInteractive()) {
            // Screen already on: the next screen-off transition will
            // re-evaluate the schedule naturally; skip the flash.
            return;
        }

        Log.i(TAG, "enforcing AOD schedule (" + reason + "): start=" + start
                + " end=" + end + " now=" + now + " inWindow=" + inWindow);
        if (powerCycleScreen()) {
            prefs.edit().putLong("last_cycle_ms", nowMs).apply();
        }
    }

    /** Screen off -> on -> off: forces the doze machine restart that makes
     *  com.miui.aod re-run its schedule check (verified on m2392). */
    private static boolean powerCycleScreen() {
        try {
            Runtime.getRuntime().exec(new String[] { "input", "keyevent", "26" });
            Thread.sleep(900L);
            Runtime.getRuntime().exec(new String[] { "input", "keyevent", "26" });
            return true;
        } catch (Throwable t) {
            Log.w(TAG, "power cycle failed (INJECT_EVENTS granted?)", t);
            return false;
        }
    }

    private static void scheduleNext(Context context) {
        Calendar cal = Calendar.getInstance();
        int now = cal.get(Calendar.HOUR_OF_DAY) * 60 + cal.get(Calendar.MINUTE);
        int start;
        int end;
        try {
            start = Settings.Secure.getInt(
                    context.getContentResolver(), "aod_start", 420);
            end = Settings.Secure.getInt(
                    context.getContentResolver(), "aod_end", 1380);
        } catch (Throwable t) {
            start = 420;
            end = 1380;
        }
        int nextMin = Math.min(floorMod(start - now, 1440),
                floorMod(end - now, 1440));
        int delayMin = Math.min(nextMin + 2, MAX_CHECK_DELAY_MIN);
        if (delayMin <= 0) {
            delayMin = 1;
        }
        Intent intent = new Intent(context, AlarmReceiver.class);
        PendingIntent pi = PendingIntent.getBroadcast(context, 0, intent,
                PendingIntent.FLAG_IMMUTABLE);
        AlarmManager am = context.getSystemService(AlarmManager.class);
        if (am == null) {
            return;
        }
        am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP,
                SystemClock.elapsedRealtime() + delayMin * 60_000L, pi);
    }

    private static int floorMod(int v, int m) {
        int r = v % m;
        return r < 0 ? r + m : r;
    }
}
