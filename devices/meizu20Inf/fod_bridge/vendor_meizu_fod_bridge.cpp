// SPDX-License-Identifier: Apache-2.0
//
// Meizu 20 INFINITY (m2392, Goodix GW9628 HIDL 2.1 + NT37290_BOE Global HBM) <->
// Xiaomi HyperOS 4 (ITouchFeature + IDisplayFeature) Optical FOD Translation HAL
//
// Bridges HyperOS 4 FOD & double-tap-to-wake lifecycle (ITouchFeature mode 10 & mode 14,
// IDisplayFeature mode 17) and Goodix touchscreen events (/dev/input/event* "goodix_ts"
// EV_KEY 0x272 + MT coords) into Meizu's stock optical fingerprint & gesture pipeline:
//   1) /sys/devices/platform/mx-gs/gesture_control, goodix_ts.0/fod_en & gesture/double_en
//   2) /sys/kernel/display_drivers/{hbm,ofp_press_status,fp_result,panel_status}
//   3) vendor.xjsd.hardware.fingerprint@2.1::IXjsdFingerprint::sendCustomizedCommand(10, cmd)
//      (0x647 UI_READY -> scanout settle -> 0x600 FINGER_DOWN -> 0x601 FINGER_UP -> 0x648 UI_DISAPPEAR)

#include <android/binder_ibinder.h>
#include <android/binder_parcel.h>
#include <android/binder_status.h>
#include <android/log.h>

#include <algorithm>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define LOG_TAG "MeizuFodBridge"
#define ALOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define ALOGW(...) __android_log_print(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__)
#define ALOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

// ============================================================================
// Platform LL-NDK (libbinder_ndk.so) & Vendor HIDL (IXjsdFingerprint@2.1) ABI
// ============================================================================
struct LibcxxShortString {
    uint8_t size_x2;
    char data[23];
};
static_assert(sizeof(LibcxxShortString) == 24, "libc++ SSO string size");

// Non-trivial destructors force AArch64 AAPCS indirect result via x8, matching
// android::sp<T> and android::hardware::Return<int32_t>.
struct AndroidSp {
    void *ptr;
    AndroidSp() : ptr(nullptr) {}
    ~AndroidSp() {}
};
static_assert(sizeof(AndroidSp) == 8, "android::sp size");

struct HidlReturnI32 {
    uint8_t status[32];
    int32_t val;
    uint32_t pad;
    HidlReturnI32() { memset(this, 0, sizeof(*this)); }
    ~HidlReturnI32() {}
};
static_assert(sizeof(HidlReturnI32) == 40, "Return<int32_t> size");

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wreturn-type-c-linkage"
extern "C" {
binder_status_t AServiceManager_addService(AIBinder *binder, const char *instance);
void ABinderProcess_setThreadPoolMaxThreadCount(uint32_t numThreads);
void ABinderProcess_startThreadPool(void);
void ABinderProcess_joinThreadPool(void);
void AIBinder_markVintfStability(AIBinder *binder);

void _ZN7android8hardware22configureRpcThreadpoolEmb(size_t maxThreads, bool callerWillJoin);
AndroidSp _ZN6vendor4xjsd8hardware11fingerprint4V2_116IXjsdFingerprint10getServiceERKNSt3__112basic_stringIcNS5_11char_traitsIcEENS5_9allocatorIcEEEEb(
    const LibcxxShortString *name, bool getStub);
HidlReturnI32 _ZN6vendor4xjsd8hardware11fingerprint4V2_119BpHwXjsdFingerprint21sendCustomizedCommandEjj(
    void *self, uint32_t cmd, uint32_t extra);
}
#pragma clang diagnostic pop

// ============================================================================
// Constants
// ============================================================================
static const char *kTouchFeatureDescriptor   = "vendor.xiaomi.hw.touchfeature.ITouchFeature";
static const char *kTouchFeatureInstance     = "vendor.xiaomi.hw.touchfeature.ITouchFeature/default";
static const char *kDisplayFeatureDescriptor = "vendor.xiaomi.hardware.displayfeature_aidl.IDisplayFeature";
static const char *kDisplayFeatureInstance   = "vendor.xiaomi.hardware.displayfeature_aidl.IDisplayFeature/default";

// Verified from Flyme 12.5.1 services.jar (VendorMsg.smali) & fingerprint.kalama.so
static const uint32_t XJSD_CMD_TYPE     = 10;
static const uint32_t XJSD_FINGER_DOWN  = 0x600; // 1536
static const uint32_t XJSD_FINGER_UP    = 0x601; // 1537
static const uint32_t XJSD_UI_READY     = 0x647; // 1607
static const uint32_t XJSD_UI_DISAPPEAR = 0x648; // 1608

// Sysfs paths (m2392 k618 msm_drm.ko + goodix_ts.ko + mz_gesture_ts.ko)
static const char *kPathHbm            = "/sys/kernel/display_drivers/hbm";
static const char *kPathOfpPress       = "/sys/kernel/display_drivers/ofp_press_status";
static const char *kPathFpResult       = "/sys/kernel/display_drivers/fp_result";
static const char *kPathPanelStatus    = "/sys/kernel/display_drivers/panel_status";
static const char *kPathGoodixFodEn    = "/sys/devices/platform/goodix_ts.0/fod_en";
static const char *kPathGoodixDoubleEn = "/sys/devices/platform/goodix_ts.0/gesture/double_en";
static const char *kPathGestureControl = "/sys/devices/platform/mx-gs/gesture_control";

// ITouchFeature mode IDs (miui/util/ITouchFeature)
static const int32_t kTouchModeFod       = 10; // TOUCH_FOD_ENABLE
static const int32_t kTouchModeDoubleTap = 14; // TOUCH_DOUBLETAP_MODE
static const int32_t kTouchModeNonUi     = 17; // TOUCH_NONUI_MODE (0=off, 1/2=pocket)

// mz_gesture_ts gesture_control little-endian u32 mask bits (mz_gesture_ts.c):
//   BIT(4)  = 0x00000010 -> key 0x270 (position 5, double-tap -> KEY_WAKEUP)
//   BIT(24) = 0x01000000 -> key 0x272 (position 25, optical FOD press/release)
//   BIT(31) = 0x80000000 -> master gesture_state enable when any gesture bit is set
static const uint32_t kGestureBitDoubleTap = (1u << 4);
static const uint32_t kGestureBitFod       = (1u << 24);
static const uint32_t kGestureBitEnable    = (1u << 31);

// Hardware-exact Optical FOD geometry on 1368x3192 NT37290_BOE
// (stock Flyme framework-res config_udfps_sensor_props = [684, 2281, 132]):
static const int32_t kScreenW    = 1368;
static const int32_t kScreenH    = 3192;
static const int32_t kFodCenterX = 684;
static const int32_t kFodCenterY = 2281;
static const int32_t kFodEnterR2 = 210 * 210;
static const int32_t kFodExitR2  = 240 * 240;

static const uint16_t kKeyMeizuFod = 0x272; // 626 from goodix_meizu.c

// Timing parameters
static const int32_t kPanelWakeTimeoutMs = 800;
static const int32_t kPanelWakePollMs    = 15;
static const int32_t kPostWakeFrameMs    = 45;
static const int32_t kOverlayTimeoutMs   = 180;
static const int32_t kHbmSettleNormalMs  = 35;
static const int32_t kHbmSettleAodMs     = 160;
static const int32_t kPressWatchdogMs    = 1500;
// goodix_meizu_normal_event drops five BTN_TOUCH frames on LP exit
// (21 ms measured). Bound the gap even if no further evdev events arrive.
static const int32_t kLpHandoffMs        = 48;

// ============================================================================
// Sysfs & Time Utilities
// ============================================================================
static bool writeSysfsStr(const char *path, const char *val) {
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        ALOGW("open(%s) failed: %s", path, strerror(errno));
        return false;
    }
    ssize_t n = write(fd, val, strlen(val));
    int err = errno;
    close(fd);
    if (n < 0) {
        if (err != EAGAIN) {
            ALOGW("write(%s, %s) failed: %s", path, val, strerror(err));
        }
        return false;
    }
    return true;
}

static bool writeSysfsStrOptional(const char *path, const char *val) {
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        return false;
    }
    ssize_t n = write(fd, val, strlen(val));
    close(fd);
    return n >= 0;
}

static bool writeSysfsBin(const char *path, const void *buf, size_t len) {
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        return false;
    }
    ssize_t n = write(fd, buf, len);
    int err = errno;
    close(fd);
    if (n != (ssize_t)len) {
        errno = err;
        return false;
    }
    return true;
}

static int readSysfsInt(const char *path, int fallback) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return fallback;
    char buf[32] = {0};
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return fallback;
    return atoi(buf);
}

static void addMsToTimespec(struct timespec *ts, int32_t ms) {
    clock_gettime(CLOCK_MONOTONIC, ts);
    ts->tv_sec += ms / 1000;
    ts->tv_nsec += (long)(ms % 1000) * 1000000L;
    if (ts->tv_nsec >= 1000000000L) {
        ts->tv_sec += 1;
        ts->tv_nsec -= 1000000000L;
    }
}

static int64_t nowMonotonicMs(void) {
    struct timespec ts{};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000LL + ts.tv_nsec / 1000000LL;
}

// ============================================================================
// IXjsdFingerprint@2.1 Client
// ============================================================================
struct XjsdClient {
    pthread_mutex_t lock;
    void *svc;
};

static XjsdClient gXjsd = { PTHREAD_MUTEX_INITIALIZER, nullptr };

static bool xjsdSend(uint32_t extra) {
    pthread_mutex_lock(&gXjsd.lock);
    for (int attempt = 0; attempt < 2; attempt++) {
        if (!gXjsd.svc) {
            LibcxxShortString inst{};
            inst.size_x2 = 7 << 1;
            memcpy(inst.data, "default", 8);
            AndroidSp sp = _ZN6vendor4xjsd8hardware11fingerprint4V2_116IXjsdFingerprint10getServiceERKNSt3__112basic_stringIcNS5_11char_traitsIcEENS5_9allocatorIcEEEEb(&inst, false);
            gXjsd.svc = sp.ptr;
            if (!gXjsd.svc) {
                ALOGW("IXjsdFingerprint::getService(\"default\") returned null");
                pthread_mutex_unlock(&gXjsd.lock);
                return false;
            }
            ALOGI("Connected to IXjsdFingerprint/default (%p)", gXjsd.svc);
        }

        HidlReturnI32 ret = _ZN6vendor4xjsd8hardware11fingerprint4V2_119BpHwXjsdFingerprint21sendCustomizedCommandEjj(
            gXjsd.svc, XJSD_CMD_TYPE, extra);
        int32_t exc = 0;
        memcpy(&exc, ret.status, sizeof(exc));
        if (exc == 0) {
            pthread_mutex_unlock(&gXjsd.lock);
            return true;
        }
        ALOGW("IXjsdFingerprint call(0x%x) transport error exc=%d; reconnecting", extra, exc);
        gXjsd.svc = nullptr;
    }
    pthread_mutex_unlock(&gXjsd.lock);
    return false;
}

// ============================================================================
// Touch FOD & Double-Tap Hardware Control Helpers (Unified mz_gesture_ts Mask)
// ============================================================================
struct GestureControlState {
    pthread_mutex_t lock;
    bool fodEnabled;
    bool doubleTapEnabled;
    int32_t nonUiMode;
    int lastWrittenFod;
    int lastWrittenDoubleTap;
};

static GestureControlState gGesture = { PTHREAD_MUTEX_INITIALIZER, false, false, 0, -1, -1 };

static void syncGoodixGestureControlLocked(void) {
    const bool blockedByPocket = (gGesture.nonUiMode != 0);

    // Keep kernel FOD_switch_enable (BIT 24) and Gesture_switch_enable (BIT 4)
    // aligned with the logical feature state even during pocket NonUI mode so
    // goodix_meizu_suspend() enters LP gesture mode instead of deep sleep with
    // IRQ disabled (STATE_OFF -> STATE_DOZE sends DRM_PANEL_EVENT_BLANK_LP,
    // which cannot wake a deep-suspended touch IC). Gate actual gesture key
    // emission (0x270/KEY_WAKEUP and 0x272) via mz_gesture_ts BIT(31)
    // (gesture_state), which drops all reports when 0.
    uint32_t hwMask = 0;
    if (gGesture.fodEnabled) {
        hwMask |= kGestureBitFod;
    }
    if (gGesture.doubleTapEnabled) {
        hwMask |= kGestureBitDoubleTap;
    }
    uint32_t control = hwMask;
    if (hwMask != 0 && !blockedByPocket) {
        control |= kGestureBitEnable;
    }

    // Write fod_en and double_en BEFORE gesture_control because goodix_ts's
    // double_en store calls mz_gesture_set_mask_bits(), which would re-set
    // BIT(31) (gesture_state=1) if written afterward.
    int fodVal = gGesture.fodEnabled ? 1 : 0;
    if (gGesture.lastWrittenFod != fodVal) {
        if (writeSysfsStr(kPathGoodixFodEn, fodVal ? "1" : "0")) {
            gGesture.lastWrittenFod = fodVal;
        }
    }
    int dtVal = gGesture.doubleTapEnabled ? 1 : 0;
    if (gGesture.lastWrittenDoubleTap != dtVal) {
        if (writeSysfsStrOptional(kPathGoodixDoubleEn, dtVal ? "1" : "0")) {
            gGesture.lastWrittenDoubleTap = dtVal;
        }
    }

    uint8_t le[4] = {
        (uint8_t)(control & 0xffu),
        (uint8_t)((control >> 8) & 0xffu),
        (uint8_t)((control >> 16) & 0xffu),
        (uint8_t)((control >> 24) & 0xffu),
    };
    if (!writeSysfsBin(kPathGestureControl, le, sizeof(le))) {
        ALOGW("write(%s, 0x%08x) failed: %s", kPathGestureControl, control, strerror(errno));
    }
}

static void syncGoodixGestureControl(void) {
    pthread_mutex_lock(&gGesture.lock);
    syncGoodixGestureControlLocked();
    pthread_mutex_unlock(&gGesture.lock);
}

static void setGoodixTpFod(bool enable) {
    pthread_mutex_lock(&gGesture.lock);
    gGesture.fodEnabled = enable;
    syncGoodixGestureControlLocked();
    pthread_mutex_unlock(&gGesture.lock);
}

static void setGoodixDoubleTap(bool enable, const char *source) {
    bool changed = false;
    pthread_mutex_lock(&gGesture.lock);
    if (gGesture.doubleTapEnabled != enable) {
        gGesture.doubleTapEnabled = enable;
        changed = true;
    }
    syncGoodixGestureControlLocked();
    pthread_mutex_unlock(&gGesture.lock);
    if (changed) {
        ALOGI("Double-tap wake %s (source=%s)", enable ? "ENABLED" : "DISABLED", source);
    }
}

// ============================================================================
// Optical FOD Capture State Machine (Dedicated Worker Thread)
// ============================================================================
struct FodState {
    pthread_mutex_t lock;
    pthread_cond_t cond;
    bool fodActive;
    bool nonUiBlocked;
    bool fingerPressed;
    uint64_t captureGen; // press currently owned by the worker, zero between presses
    int32_t frameMs;      // zero until SurfaceFlinger commits the dim + spotlight frame
    bool doze;
    bool success;
    bool hbmOn;
    bool fingerDownSent;
    uint64_t gen;
};

static FodState gFod;

static void fodInitState(void) {
    pthread_mutex_init(&gFod.lock, nullptr);
    pthread_condattr_t attr;
    pthread_condattr_init(&attr);
    pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
    pthread_cond_init(&gFod.cond, &attr);
    pthread_condattr_destroy(&attr);
    gFod.fodActive = false;
    gFod.nonUiBlocked = false;
    gFod.fingerPressed = false;
    gFod.captureGen = 0;
    gFod.frameMs = 0;
    gFod.doze = false;
    gFod.success = false;
    gFod.hbmOn = false;
    gFod.fingerDownSent = false;
    gFod.gen = 0;
}

static void setGoodixNonUiMode(int32_t mode, const char *source) {
    bool changed = false;
    pthread_mutex_lock(&gGesture.lock);
    if (gGesture.nonUiMode != mode) {
        gGesture.nonUiMode = mode;
        changed = true;
    }
    syncGoodixGestureControlLocked();
    pthread_mutex_unlock(&gGesture.lock);

    bool blocked = (mode != 0);
    pthread_mutex_lock(&gFod.lock);
    if (gFod.nonUiBlocked != blocked) {
        gFod.nonUiBlocked = blocked;
        if (blocked && gFod.fingerPressed) {
            gFod.fingerPressed = false;
            gFod.gen++;
            pthread_cond_broadcast(&gFod.cond);
        }
    }
    pthread_mutex_unlock(&gFod.lock);

    if (changed) {
        ALOGI("Pocket NonUI mode=%d (%s, source=%s)",
              mode, blocked ? "TOUCH_GESTURES_BLOCKED" : "TOUCH_GESTURES_RESTORED", source);
    }
}

static void fodSetActive(bool active, const char *source) {
    bool changed = false;
    pthread_mutex_lock(&gFod.lock);
    if (gFod.fodActive != active) {
        gFod.fodActive = active;
        gFod.gen++;
        changed = true;
        if (!active) {
            gFod.fingerPressed = false;
        }
        pthread_cond_broadcast(&gFod.cond);
    }
    pthread_mutex_unlock(&gFod.lock);

    if (changed) {
        ALOGI("FOD session %s (source=%s)", active ? "START" : "STOP", source);
        setGoodixTpFod(active);
    }
}

static bool fodSetFingerPressed(bool pressed) {
    pthread_mutex_lock(&gFod.lock);
    if (pressed && gFod.nonUiBlocked) {
        pthread_mutex_unlock(&gFod.lock);
        return false;
    }
    if (gFod.fingerPressed != pressed) {
        gFod.fingerPressed = pressed;
        gFod.gen++;
        pthread_cond_broadcast(&gFod.cond);
    }
    pthread_mutex_unlock(&gFod.lock);
    return true;
}

static bool fodCurrentLocked(uint64_t gen) {
    return gFod.fodActive && gFod.fingerPressed && gFod.gen == gen;
}

// system_server observes ofp_press_status via POLLPRI. Bind its SF acknowledgement
// and capture completion to one generation, including across rapid lift/repress.
static uint64_t fodCaptureGeneration() {
    pthread_mutex_lock(&gFod.lock);
    const uint64_t gen = gFod.captureGen;
    pthread_mutex_unlock(&gFod.lock);
    return gen;
}

static void fodOverlayReady(uint64_t gen, int32_t frameMs, bool doze) {
    if (frameMs < 5 || frameMs > 34) return;
    pthread_mutex_lock(&gFod.lock);
    if (gen == gFod.captureGen && fodCurrentLocked(gen) && !gFod.frameMs) {
        gFod.frameMs = frameMs;
        gFod.doze = doze;
        pthread_cond_broadcast(&gFod.cond);
    }
    pthread_mutex_unlock(&gFod.lock);
}

// Only an error/cancel (-1) can terminate a capture before XJSD FINGER_DOWN.
// 0 = lift/non-match/enrollment step; 1 = match or final enrollment step.
static void fodCaptureFinished(uint64_t gen, int32_t result) {
    pthread_mutex_lock(&gFod.lock);
    if (gen == gFod.captureGen && fodCurrentLocked(gen) &&
        (gFod.fingerDownSent || result == -1)) {
        gFod.success = result == 1;
        gFod.fingerPressed = false;
        gFod.gen++;
        pthread_cond_broadcast(&gFod.cond);
    }
    pthread_mutex_unlock(&gFod.lock);
}

// Keep all waits cancellable on lift, session stop or pocket mode.
static bool fodWaitLocked(uint64_t gen, int32_t ms, bool untilReady = false) {
    struct timespec deadline;
    addMsToTimespec(&deadline, ms);
    while (fodCurrentLocked(gen) && !(untilReady && gFod.frameMs)) {
        if (pthread_cond_timedwait(&gFod.cond, &gFod.lock, &deadline) == ETIMEDOUT) break;
    }
    return fodCurrentLocked(gen) && (!untilReady || gFod.frameMs);
}

static int32_t postCommitMs(int32_t frameMs, bool doze) {
    // A commit is not a present fence. Give the AOD mask two more
    // scanout periods before the panel's direct global-HBM command.
    const int32_t first = std::clamp(frameMs + 4, 34, 48);
    return doze ? first + 2 * frameMs : std::clamp(frameMs * 3 / 4, 6, 12);
}

static int32_t captureSettleMs(int32_t frameMs, bool doze, bool panelOff, int mode) {
    // Move the time, do not add latency. frameMs was validated in [5,34],
    // leaving at least 92 ms after HBM. A cold wake has its own guard.
    if (doze && !panelOff) return kHbmSettleAodMs - 2 * frameMs;
    return (mode == 2 || doze) ? kHbmSettleAodMs : kHbmSettleNormalMs;
}

static int32_t postHbmOffMs(int32_t frameMs, bool doze, bool success) {
    int32_t cap = doze ? (success ? 12 : 20) : (success ? 4 : 8);
    return std::clamp(frameMs / 2, 3, cap);
}

// Enter and return with gFod.lock held. Never hold it across Binder or sysfs I/O.
static void fodCaptureLocked(uint64_t gen) {
    pthread_mutex_unlock(&gFod.lock);
    bool panelOff = readSysfsInt(kPathPanelStatus, 1) == 0;
    const int64_t wakeDeadline = nowMonotonicMs() + kPanelWakeTimeoutMs;
    writeSysfsStr(kPathFpResult, "0");
    bool signaled = writeSysfsStr(kPathOfpPress, "1");
    pthread_mutex_lock(&gFod.lock);
    if (!signaled || !fodWaitLocked(gen, panelOff ? kPanelWakeTimeoutMs : kOverlayTimeoutMs, true)) {
        return; // No committed dim layer: never turn on Global HBM.
    }

    if (panelOff) {
        // Keep HyperOS's screen-off wake path. SF may commit before the panel powers up.
        while (fodCurrentLocked(gen)) {
            pthread_mutex_unlock(&gFod.lock);
            bool awake = readSysfsInt(kPathPanelStatus, 0) != 0;
            pthread_mutex_lock(&gFod.lock);
            if (awake) break;
            if (nowMonotonicMs() >= wakeDeadline || !fodWaitLocked(gen, kPanelWakePollMs)) return;
        }
    }
    int32_t guard = panelOff ? kPostWakeFrameMs : postCommitMs(gFod.frameMs, gFod.doze);
    if (!fodWaitLocked(gen, guard)) return;

    pthread_mutex_unlock(&gFod.lock);
    bool enabled = writeSysfsStr(kPathHbm, "1");
    int mode = enabled ? readSysfsInt(kPathHbm, 1) : 0;
    pthread_mutex_lock(&gFod.lock);
    gFod.hbmOn = enabled;
    if (!enabled || !fodCurrentLocked(gen)) return;

    int32_t settle = captureSettleMs(gFod.frameMs, gFod.doze, panelOff, mode);
    pthread_mutex_unlock(&gFod.lock);
    bool ready = xjsdSend(XJSD_UI_READY);
    pthread_mutex_lock(&gFod.lock);
    const int64_t deadline = nowMonotonicMs() + kPressWatchdogMs;
    if (!ready || !fodWaitLocked(gen, settle)) return;

    pthread_mutex_unlock(&gFod.lock);
    bool awake = readSysfsInt(kPathPanelStatus, 0) != 0;
    pthread_mutex_lock(&gFod.lock);
    if (!awake || !fodCurrentLocked(gen)) return;
    gFod.fingerDownSent = true;
    pthread_mutex_unlock(&gFod.lock);
    bool sent = xjsdSend(XJSD_FINGER_DOWN);
    pthread_mutex_lock(&gFod.lock);
    int64_t remaining = deadline - nowMonotonicMs();
    if (sent && remaining > 0) fodWaitLocked(gen, static_cast<int32_t>(remaining));
}

static void *fodWorkerThread(void *) {
    pthread_mutex_lock(&gFod.lock);
    for (;;) {
        while (!gFod.fodActive || !gFod.fingerPressed) {
            pthread_cond_wait(&gFod.cond, &gFod.lock);
        }
        const uint64_t gen = gFod.gen;
        gFod.captureGen = gen;
        gFod.frameMs = 0;
        gFod.doze = false;
        gFod.success = false;
        fodCaptureLocked(gen);

        // Abort/timeout consumes this press only, never a newer touch. No retry
        // loop on a held finger if the overlay, HBM or XJSD is unavailable.
        if (gFod.gen == gen) gFod.fingerPressed = false;
        const bool success = gFod.success;
        const bool sendUp = gFod.fingerDownSent;
        const bool clearHbm = gFod.hbmOn;
        const int32_t guard = postHbmOffMs(gFod.frameMs, gFod.doze, success);
        gFod.captureGen = 0;
        gFod.fingerDownSent = false;
        gFod.hbmOn = false;
        pthread_mutex_unlock(&gFod.lock);

        if (success) writeSysfsStr(kPathFpResult, "1");
        if (sendUp) xjsdSend(XJSD_FINGER_UP);
        xjsdSend(XJSD_UI_DISAPPEAR);
        if (clearHbm) {
            writeSysfsStr(kPathHbm, "0");
            usleep(guard * 1000);
        }
        writeSysfsStr(kPathOfpPress, "0");
        pthread_mutex_lock(&gFod.lock);
    }
    return nullptr;
}

// ============================================================================
// Goodix Touchscreen Evdev Monitor Thread
// ============================================================================
static int openGoodixTsDevice(int32_t *outMaxX, int32_t *outMaxY) {
    char path[64];
    char name[128];
    for (int i = 0; i < 32; i++) {
        snprintf(path, sizeof(path), "/dev/input/event%d", i);
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;
        memset(name, 0, sizeof(name));
        if (ioctl(fd, EVIOCGNAME(sizeof(name) - 1), name) >= 0) {
            if (strstr(name, "goodix_ts") != nullptr) {
                struct input_absinfo absX{}, absY{};
                int32_t mx = kScreenW - 1;
                int32_t my = kScreenH - 1;
                if (ioctl(fd, EVIOCGABS(ABS_MT_POSITION_X), &absX) == 0 && absX.maximum > 0) {
                    mx = absX.maximum;
                }
                if (ioctl(fd, EVIOCGABS(ABS_MT_POSITION_Y), &absY) == 0 && absY.maximum > 0) {
                    my = absY.maximum;
                }
                *outMaxX = mx;
                *outMaxY = my;
                ALOGI("Opened %s (%s), abs_max=(%d, %d)", path, name, mx, my);
                return fd;
            }
        }
        close(fd);
    }
    return -1;
}

struct TouchSlot {
    bool active;
    int32_t x;
    int32_t y;
};

static bool fodDozeCaptureInFlight() {
    pthread_mutex_lock(&gFod.lock);
    // Waking for the dim frame can move the LP -> MT changeover into
    // the pre-HBM guard or sensor settle. Keep the same committed press;
    // key-only lifts still end immediately in evdevMonitorThread.
    const bool active = gFod.doze && gFod.frameMs > 0 &&
                        fodCurrentLocked(gFod.captureGen);
    pthread_mutex_unlock(&gFod.lock);
    return active;
}

static void *evdevMonitorThread(void *) {
    ALOGI("Goodix evdev monitor thread started");
    for (;;) {
        int32_t maxX = kScreenW - 1;
        int32_t maxY = kScreenH - 1;
        int fd = openGoodixTsDevice(&maxX, &maxY);
        if (fd < 0) {
            usleep(500000);
            continue;
        }

        TouchSlot slots[16];
        memset(slots, 0, sizeof(slots));
        int curSlot = 0;
        bool btnTouchDown = false;
        bool keyFodDown = false;
        bool keyFodEdgeDown = false;
        bool coordFodDown = false;
        bool reportedDown = false;
        bool keyFodEdgeUp = false;
        uint32_t startedSlots = 0; // new tracking IDs in this SYN_REPORT only
        int64_t handoffUntil = 0;

        struct pollfd pfd;
        pfd.fd = fd;
        pfd.events = POLLIN;

        for (;;) {
            int timeout = -1;
            if (handoffUntil) {
                const int64_t left = handoffUntil - nowMonotonicMs();
                if (left <= 0) {
                    fodSetFingerPressed(false);
                    reportedDown = coordFodDown = false;
                    for (auto &slot : slots) slot.active = false;
                    handoffUntil = 0;
                } else {
                    timeout = static_cast<int>(left);
                }
            }
            int prc = poll(&pfd, 1, timeout);
            if (prc == 0) continue; // expire against the original monotonic deadline
            if (prc < 0) {
                if (errno == EINTR) continue;
                ALOGW("evdev poll error: %s", strerror(errno));
                break;
            }
            if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) {
                ALOGW("evdev hangup/error, reopening");
                break;
            }

            struct input_event evs[64];
            ssize_t bytes = read(fd, evs, sizeof(evs));
            if (bytes < 0) {
                if (errno == EAGAIN || errno == EINTR) continue;
                ALOGW("evdev read error: %s", strerror(errno));
                break;
            }

            size_t count = (size_t)bytes / sizeof(struct input_event);
            for (size_t i = 0; i < count; i++) {
                const struct input_event &ev = evs[i];
                if (ev.type == EV_KEY) {
                    if (ev.code == kKeyMeizuFod) {
                        bool down = (ev.value != 0);
                        if (down && !keyFodDown) {
                            if (handoffUntil) {
                                // An actual new LP press must get its own generation.
                                fodSetFingerPressed(false);
                                reportedDown = coordFodDown = false;
                                handoffUntil = 0;
                            }
                            keyFodEdgeDown = true;
                        }
                        if (!down && keyFodDown) keyFodEdgeUp = true;
                        keyFodDown = down;
                    } else if (ev.code == BTN_TOUCH) {
                        btnTouchDown = (ev.value != 0);
                        if (!btnTouchDown) {
                            for (int s = 0; s < 16; s++) slots[s].active = false;
                        }
                    }
                } else if (ev.type == EV_ABS) {
                    if (ev.code == ABS_MT_SLOT) {
                        if (ev.value >= 0 && ev.value < 16) curSlot = ev.value;
                    } else if (ev.code == ABS_MT_TRACKING_ID) {
                        slots[curSlot].active = (ev.value >= 0);
                        if (ev.value >= 0) startedSlots |= 1u << curSlot;
                    } else if (ev.code == ABS_MT_POSITION_X) {
                        slots[curSlot].x = (int32_t)(((int64_t)ev.value * kScreenW) / (maxX + 1));
                    } else if (ev.code == ABS_MT_POSITION_Y) {
                        slots[curSlot].y = (int32_t)(((int64_t)ev.value * kScreenH) / (maxY + 1));
                    }
                } else if (ev.type == EV_SYN && ev.code == SYN_REPORT) {
                    // On resume the LP slot can end and a *new* normal MT slot
                    // start in the same frame as 0x272 UP, before BTN_TOUCH.
                    // Never keep a stale LP slot on a genuine key-only lift.
                    if (keyFodEdgeUp && !keyFodDown && !btnTouchDown) {
                        const bool transfer = reportedDown && startedSlots &&
                                              fodDozeCaptureInFlight();
                        for (int s = 0; s < 16; ++s) {
                            if (!transfer || !(startedSlots & (1u << s))) slots[s].active = false;
                        }
                        handoffUntil = transfer ? nowMonotonicMs() + kLpHandoffMs : 0;
                    }
                    keyFodEdgeUp = false;
                    startedSlots = 0;
                    if (btnTouchDown || keyFodDown) handoffUntil = 0;
                    bool inZone = false;
                    if (btnTouchDown || handoffUntil) {
                        int32_t r2Thresh = coordFodDown ? kFodExitR2 : kFodEnterR2;
                        for (int s = 0; s < 16; s++) {
                            if (!slots[s].active) continue;
                            int32_t dx = slots[s].x - kFodCenterX;
                            int32_t dy = slots[s].y - kFodCenterY;
                            if (dx * dx + dy * dy <= r2Thresh) {
                                inZone = true;
                                break;
                            }
                        }
                    }

                    if (!inZone) handoffUntil = 0;
                    coordFodDown = inZone;
                    bool nowDown = keyFodDown || coordFodDown;
                    if (nowDown != reportedDown || (keyFodEdgeDown && nowDown)) {
                        if (fodSetFingerPressed(nowDown)) {
                            reportedDown = nowDown;
                        } else if (!nowDown) {
                            reportedDown = false;
                        }
                    }
                    keyFodEdgeDown = false;
                }
            }
        }
        close(fd);
        fodSetFingerPressed(false);
        usleep(500000);
    }
    return nullptr;
}

// ============================================================================
// AIDL Helper & Service 1: vendor.xiaomi.hw.touchfeature.ITouchFeature
// ============================================================================
static binder_status_t writeOkStatus(AParcel *out) {
    AStatus *st = AStatus_newOk();
    binder_status_t ret = AParcel_writeStatusHeader(out, st);
    AStatus_delete(st);
    return ret;
}

enum TouchFeatureTx {
    TF_GET_MODE_CUR_VALUE        = 1,
    TF_GET_MODE_DEF_VALUE        = 2,
    TF_GET_MODE_MAX_VALUE        = 3,
    TF_GET_MODE_MIN_VALUE        = 4,
    TF_GET_MODE_VALUES           = 5,
    TF_GET_TOUCH_EVENT           = 6,
    TF_MODE_RESET                = 7,
    TF_SET_MODE_EDGE_VALUE       = 8,
    TF_SET_MODE_VALUE            = 9,
    TF_GET_MODE_CUR_VALUE_STRING = 10,
    TF_GET_MODE_WHITELIST        = 11,
    TF_REGISTER                  = 12,
    TF_UNREGISTER                = 13,
    TF_SET_MODE_PACKAGENAME      = 14,
    // Private system_server <-> MeizuFodSpotlight handshake, not Xiaomi touch modes.
    TF_FOD_GENERATION            = 0x4d4601,
    TF_FOD_READY                 = 0x4d4602,
    TF_FOD_FINISH                = 0x4d4603,
    TF_GET_INTERFACE_HASH        = 0x00fffffe,
    TF_GET_INTERFACE_VERSION     = 0x00ffffff,
};

static pthread_mutex_t gTouchModeLock = PTHREAD_MUTEX_INITIALIZER;
static int32_t gTouchModes[64] = {0};

static int32_t getTouchModeDef(int32_t mode) {
    switch (mode) {
        case kTouchModeFod:
        case kTouchModeDoubleTap:
        default:
            return 0;
    }
}

static int32_t getTouchModeMin(int32_t mode) {
    switch (mode) {
        case kTouchModeFod:
        case kTouchModeDoubleTap:
        default:
            return 0;
    }
}

static int32_t getTouchModeMax(int32_t mode) {
    switch (mode) {
        case kTouchModeNonUi:
            return 2;
        case kTouchModeFod:
        case kTouchModeDoubleTap:
        default:
            return 1;
    }
}

static void *stubOnCreate(void *) { return nullptr; }
static void stubOnDestroy(void *) {}

static binder_status_t touchFeatureOnTransact(
        AIBinder *, transaction_code_t code, const AParcel *in, AParcel *out) {
    switch (code) {
        case TF_FOD_GENERATION:
        case TF_FOD_READY:
        case TF_FOD_FINISH: {
            if (AIBinder_getCallingUid() != 1000) return STATUS_PERMISSION_DENIED;
            if (code == TF_FOD_GENERATION) {
                binder_status_t st = writeOkStatus(out);
                return st == STATUS_OK ? AParcel_writeInt64(out, fodCaptureGeneration()) : st;
            }
            int64_t gen;
            int32_t value;
            if (AParcel_readInt64(in, &gen) != STATUS_OK || gen <= 0 ||
                AParcel_readInt32(in, &value) != STATUS_OK) return STATUS_BAD_VALUE;
            if (code == TF_FOD_READY) {
                int32_t doze;
                if (AParcel_readInt32(in, &doze) != STATUS_OK) return STATUS_BAD_VALUE;
                fodOverlayReady(gen, value, doze != 0);
            } else {
                if (value < -1 || value > 1) return STATUS_BAD_VALUE;
                fodCaptureFinished(gen, value);
            }
            return STATUS_OK; // one-way notifications from system_server
        }

        case TF_GET_MODE_CUR_VALUE: {
            int32_t touchId = 0, mode = 0;
            (void)AParcel_readInt32(in, &touchId);
            (void)AParcel_readInt32(in, &mode);
            int32_t val = 0;
            pthread_mutex_lock(&gTouchModeLock);
            if (mode >= 0 && mode < 64) val = gTouchModes[mode];
            pthread_mutex_unlock(&gTouchModeLock);
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32(out, val) : st;
        }

        case TF_GET_MODE_DEF_VALUE: {
            int32_t touchId = 0, mode = 0;
            (void)AParcel_readInt32(in, &touchId);
            (void)AParcel_readInt32(in, &mode);
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32(out, getTouchModeDef(mode)) : st;
        }

        case TF_GET_MODE_MIN_VALUE: {
            int32_t touchId = 0, mode = 0;
            (void)AParcel_readInt32(in, &touchId);
            (void)AParcel_readInt32(in, &mode);
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32(out, getTouchModeMin(mode)) : st;
        }

        case TF_GET_MODE_MAX_VALUE: {
            int32_t touchId = 0, mode = 0;
            (void)AParcel_readInt32(in, &touchId);
            (void)AParcel_readInt32(in, &mode);
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32(out, getTouchModeMax(mode)) : st;
        }

        case TF_GET_MODE_VALUES: {
            int32_t touchId = 0, mode = 0;
            (void)AParcel_readInt32(in, &touchId);
            (void)AParcel_readInt32(in, &mode);
            int32_t cur = 0;
            pthread_mutex_lock(&gTouchModeLock);
            if (mode >= 0 && mode < 64) cur = gTouchModes[mode];
            pthread_mutex_unlock(&gTouchModeLock);
            int32_t vals[4] = {
                cur, getTouchModeDef(mode), getTouchModeMax(mode), getTouchModeMin(mode)
            };
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32Array(out, vals, 4) : st;
        }

        case TF_GET_TOUCH_EVENT:
        case TF_GET_MODE_CUR_VALUE_STRING:
        case TF_GET_MODE_WHITELIST: {
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeString(out, "", 0) : st;
        }

        case TF_MODE_RESET: {
            int32_t touchId = 0, mode = 0;
            (void)AParcel_readInt32(in, &touchId);
            (void)AParcel_readInt32(in, &mode);
            int32_t defVal = getTouchModeDef(mode);
            pthread_mutex_lock(&gTouchModeLock);
            if (mode >= 0 && mode < 64) gTouchModes[mode] = defVal;
            pthread_mutex_unlock(&gTouchModeLock);
            if (mode == kTouchModeFod) {
                fodSetActive(false, "ITouchFeature.reset(10)");
            } else if (mode == kTouchModeDoubleTap) {
                setGoodixDoubleTap(false, "ITouchFeature.reset(14)");
            } else if (mode == kTouchModeNonUi) {
                setGoodixNonUiMode(0, "ITouchFeature.reset(17)");
            }
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32(out, 0) : st;
        }

        case TF_SET_MODE_VALUE: {
            int32_t touchId = 0, mode = 0, value = 0;
            binder_status_t st = AParcel_readInt32(in, &touchId);
            if (st != STATUS_OK) return st;
            st = AParcel_readInt32(in, &mode);
            if (st != STATUS_OK) return st;
            st = AParcel_readInt32(in, &value);
            if (st != STATUS_OK) return st;

            int32_t stored = (mode == kTouchModeFod || mode == kTouchModeDoubleTap)
                                 ? (value != 0 ? 1 : 0)
                                 : value;
            pthread_mutex_lock(&gTouchModeLock);
            if (mode >= 0 && mode < 64) gTouchModes[mode] = stored;
            pthread_mutex_unlock(&gTouchModeLock);

            if (mode == kTouchModeFod) {
                fodSetActive(stored != 0, "ITouchFeature.setTouchMode(10)");
            } else if (mode == kTouchModeDoubleTap) {
                setGoodixDoubleTap(stored != 0, "ITouchFeature.setTouchMode(14)");
            } else if (mode == kTouchModeNonUi) {
                setGoodixNonUiMode(stored, "ITouchFeature.setTouchMode(17)");
            }
            st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32(out, 0) : st;
        }

        case TF_SET_MODE_EDGE_VALUE:
        case TF_REGISTER:
        case TF_UNREGISTER: {
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32(out, 0) : st;
        }

        case TF_SET_MODE_PACKAGENAME:
            return writeOkStatus(out);

        case TF_GET_INTERFACE_VERSION: {
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32(out, 1) : st;
        }

        case TF_GET_INTERFACE_HASH: {
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeString(out, "", 0) : st;
        }

        default: {
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32(out, 0) : st;
        }
    }
}

// ============================================================================
// Service 2: vendor.xiaomi.hardware.displayfeature_aidl.IDisplayFeature
// ============================================================================
enum DisplayFeatureTx {
    DF_REGISTER_CALLBACK     = 2,
    DF_SET_FEATURE           = 7,
    DF_GET_INTERFACE_HASH    = 0x00fffffe,
    DF_GET_INTERFACE_VERSION = 0x00ffffff,
};

static binder_status_t displayFeatureOnTransact(
        AIBinder *, transaction_code_t code, const AParcel *in, AParcel *out) {
    switch (code) {
        case DF_SET_FEATURE: {
            int32_t displayId = 0, mode = 0, value = 0, cookie = 0;
            (void)AParcel_readInt32(in, &displayId);
            (void)AParcel_readInt32(in, &mode);
            (void)AParcel_readInt32(in, &value);
            (void)AParcel_readInt32(in, &cookie);
            return writeOkStatus(out);
        }

        case DF_REGISTER_CALLBACK:
            return writeOkStatus(out);

        case DF_GET_INTERFACE_VERSION: {
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeInt32(out, 1) : st;
        }

        case DF_GET_INTERFACE_HASH: {
            binder_status_t st = writeOkStatus(out);
            return st == STATUS_OK ? AParcel_writeString(out, "", 0) : st;
        }

        default:
            return writeOkStatus(out);
    }
}

// ============================================================================
// Entry Point
// ============================================================================
int main(void) {
    ALOGI("Starting Meizu 20 INFINITY <-> HyperOS 4 Optical FOD Bridge HAL");

    _ZN7android8hardware22configureRpcThreadpoolEmb(2, false);

    ABinderProcess_setThreadPoolMaxThreadCount(4);
    ABinderProcess_startThreadPool();

    fodInitState();

    pthread_t workerTid, evdevTid;
    if (pthread_create(&workerTid, nullptr, fodWorkerThread, nullptr) != 0) {
        ALOGE("Failed to start FOD worker thread: %s", strerror(errno));
        return 1;
    }
    if (pthread_create(&evdevTid, nullptr, evdevMonitorThread, nullptr) != 0) {
        ALOGE("Failed to start Goodix evdev monitor thread: %s", strerror(errno));
        return 1;
    }

    AIBinder_Class *tfClass = AIBinder_Class_define(
        kTouchFeatureDescriptor, stubOnCreate, stubOnDestroy, touchFeatureOnTransact);
    AIBinder_Class *dfClass = AIBinder_Class_define(
        kDisplayFeatureDescriptor, stubOnCreate, stubOnDestroy, displayFeatureOnTransact);
    if (!tfClass || !dfClass) {
        ALOGE("Failed to define AIDL binder classes");
        return 1;
    }

    // Synchronize initial mz_gesture_ts / goodix_ts state before accepting AIDL
    // requests so clients (TouchWakeUpFeatureManager / Keyguard) cannot be clobbered.
    syncGoodixGestureControl();

    AIBinder *tfBinder = AIBinder_new(tfClass, nullptr);
    if (tfBinder) {
        AIBinder_markVintfStability(tfBinder);
        binder_status_t st = AServiceManager_addService(tfBinder, kTouchFeatureInstance);
        if (st == STATUS_OK) {
            ALOGI("Registered %s", kTouchFeatureInstance);
        } else {
            ALOGE("Failed to register %s: %d", kTouchFeatureInstance, st);
        }
    }

    AIBinder *dfBinder = AIBinder_new(dfClass, nullptr);
    if (dfBinder) {
        AIBinder_markVintfStability(dfBinder);
        binder_status_t st = AServiceManager_addService(dfBinder, kDisplayFeatureInstance);
        if (st == STATUS_OK) {
            ALOGI("Registered %s", kDisplayFeatureInstance);
        } else {
            ALOGE("Failed to register %s: %d", kDisplayFeatureInstance, st);
        }
    }

    ABinderProcess_joinThreadPool();
    return 0;
}
