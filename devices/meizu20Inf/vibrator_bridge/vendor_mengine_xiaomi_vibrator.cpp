// SPDX-License-Identifier: Apache-2.0
//
// Meizu mEngine (AAC RichTap + PM8550B 179 Hz X-axis LRA) <->
// Xiaomi HyperOS 4 (IVibrator/vibratorfeature + IVibratorExt) Translation HAL
//
// Target: Meizu 20 INFINITY (m2392 / SM8550) running Linux 6.18 + Flyme 12.5.1
// vendor/odm + HyperOS 4 (Android 17).
//
// Pure C-ABI libbinder_ndk + dlopen("libaacvibrator.so") design:
//   - Zero C++ runtime/STL ABI coupling with VNDK 33 or Android 17 LL-NDK.
//   - Registers BOTH android.hardware.vibrator.IVibrator/vibratorfeature and
//     android.hardware.vibrator.IVibrator/default, each carrying the VINTF-stable
//     vendor.hardware.vibratorfeature.IVibratorExt extension binder.
//   - Routes all AOSP predefined effects, Xiaomi HyperOS 2.0 sys.haptic.* IDs,
//     Xiaomi ExtHaptic (160..255 incl. 0xc0), DynamicEffect/RichTap payloads,
//     AOSP compositions, and oneshot pulses through Meizu's calibrated
//     libaacvibrator.so + /odm/etc/aac_richtap.config + /dev/aac_richtap_dev,
//     with automatic /dev/input/event* FF fallback if RichTap is unavailable.

#include <android/binder_ibinder.h>
#include <android/binder_parcel.h>
#include <android/binder_status.h>
#include <android/log.h>

#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define LOG_TAG "MeizuXiaomiVibrator"
#define ALOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define ALOGW(...) __android_log_print(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__)
#define ALOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)
#define ALOGD(...) __android_log_print(ANDROID_LOG_DEBUG, LOG_TAG, __VA_ARGS__)

// Platform LL-NDK symbols present in /system/lib64/libbinder_ndk.so
extern "C" {
binder_status_t AServiceManager_addService(AIBinder *binder, const char *instance);
void ABinderProcess_setThreadPoolMaxThreadCount(uint32_t numThreads);
void ABinderProcess_startThreadPool(void);
void ABinderProcess_joinThreadPool(void);
void AIBinder_markVintfStability(AIBinder *binder);
binder_status_t AIBinder_setExtension(AIBinder *binder, AIBinder *ext);
}

// ============================================================================
// AIDL Interface Constants
// ============================================================================
static const char *kIVibratorDescriptor = "android.hardware.vibrator.IVibrator";
static const int32_t kIVibratorVersion = 2;
static const char *kIVibratorHash = "ea8742d6993e1a82917da38b9938e537aa7fcb54";

static const char *kIVibratorExtDescriptor = "vendor.hardware.vibratorfeature.IVibratorExt";
static const int32_t kIVibratorExtVersion = 1;
static const char *kIVibratorExtHash = "c89ccddc3b6396de786662badc42594f02ee4957";

static const char *kIVibratorCallbackDescriptor = "android.hardware.vibrator.IVibratorCallback";
static AIBinder_Class *gCallbackClass = nullptr;

enum IVibratorTx {
    TX_GET_CAPABILITIES = 1,
    TX_OFF = 2,
    TX_ON = 3,
    TX_PERFORM = 4,
    TX_GET_SUPPORTED_EFFECTS = 5,
    TX_SET_AMPLITUDE = 6,
    TX_SET_EXTERNAL_CONTROL = 7,
    TX_GET_COMPOSITION_DELAY_MAX = 8,
    TX_GET_COMPOSITION_SIZE_MAX = 9,
    TX_GET_SUPPORTED_PRIMITIVES = 10,
    TX_GET_PRIMITIVE_DURATION = 11,
    TX_COMPOSE = 12,
    TX_GET_SUPPORTED_ALWAYS_ON_EFFECTS = 13,
    TX_ALWAYS_ON_ENABLE = 14,
    TX_ALWAYS_ON_DISABLE = 15,
    TX_GET_RESONANT_FREQUENCY = 16,
    TX_GET_Q_FACTOR = 17,
    TX_GET_FREQUENCY_RESOLUTION = 18,
    TX_GET_FREQUENCY_MINIMUM = 19,
    TX_GET_BANDWIDTH_AMPLITUDE_MAP = 20,
    TX_GET_PWLE_PRIMITIVE_DURATION_MAX = 21,
    TX_GET_PWLE_COMPOSITION_SIZE_MAX = 22,
    TX_GET_SUPPORTED_BRAKING = 23,
    TX_COMPOSE_PWLE = 24,
    TX_GET_INTERFACE_HASH = 0x00fffffe,
    TX_GET_INTERFACE_VERSION = 0x00ffffff,
};

enum IVibratorExtTx {
    EXT_TX_PLAY = 1,
    EXT_TX_PAUSE = 2,
    EXT_TX_STOP = 3,
    EXT_TX_SEEK_TO = 4,
    EXT_TX_SET_AMPLITUDE_EXT = 5,
    EXT_TX_CONFIG_STRENGTH_FOR_EFFECT = 6,
    EXT_TX_SET_USAGE_EXT = 7,
    EXT_TX_GET_INTERFACE_HASH = 0x00fffffe,
    EXT_TX_GET_INTERFACE_VERSION = 0x00ffffff,
};

enum VibratorCaps {
    CAP_ON_CALLBACK = 1 << 0,
    CAP_PERFORM_CALLBACK = 1 << 1,
    CAP_AMPLITUDE_CONTROL = 1 << 2,
    CAP_COMPOSE_EFFECTS = 1 << 5,
    CAP_GET_RESONANT_FREQUENCY = 1 << 7,
    CAP_GET_Q_FACTOR = 1 << 8,
};

// AAC RichTap HE 1.0 constants (verified from Flyme 12.5.1 libaacvibrator.so)
static const int32_t HE_TYPE_CONTINUOUS = 0x1000;
static const int32_t HE_TYPE_TRANSIENT = 0x1001;
static const int32_t HE1_EVENT_INTS = 17; // 5 header ints + 12 curve ints (4 pts * 3)

// ============================================================================
// Utility helpers
// ============================================================================
static inline float clampf(float v, float lo, float hi) {
    if (isnan(v)) return lo;
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static inline int32_t clampi(int32_t v, int32_t lo, int32_t hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static int64_t nowMonotonicNs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
}

static binder_status_t writeOkStatus(AParcel *out) {
    AStatus *st = AStatus_newOk();
    binder_status_t ret = AParcel_writeStatusHeader(out, st);
    AStatus_delete(st);
    return ret;
}

static binder_status_t writeUnsupportedStatus(AParcel *out, const char *msg) {
    AStatus *st = AStatus_fromExceptionCodeWithMessage(EX_UNSUPPORTED_OPERATION, msg);
    binder_status_t ret = AParcel_writeStatusHeader(out, st);
    AStatus_delete(st);
    return ret;
}

static binder_status_t writeIllegalArgStatus(AParcel *out, const char *msg) {
    AStatus *st = AStatus_fromExceptionCodeWithMessage(EX_ILLEGAL_ARGUMENT, msg);
    binder_status_t ret = AParcel_writeStatusHeader(out, st);
    AStatus_delete(st);
    return ret;
}

static void notifyVibratorCallback(AIBinder *cb) {
    if (!cb || !gCallbackClass) return;
    if (!AIBinder_associateClass(cb, gCallbackClass)) {
        ALOGW("AIBinder_associateClass failed for IVibratorCallback");
        return;
    }
    AParcel *in = nullptr;
    AParcel *out = nullptr;
    binder_status_t st = AIBinder_prepareTransaction(cb, &in);
    if (st == STATUS_OK) {
        st = AIBinder_transact(cb, FIRST_CALL_TRANSACTION, &in, &out, FLAG_ONEWAY);
        if (st != STATUS_OK) {
            ALOGW("IVibratorCallback::onComplete transact failed: %d", st);
        }
        if (out) AParcel_delete(out);
    } else {
        ALOGW("IVibratorCallback prepareTransaction failed: %d", st);
    }
}

// ============================================================================
// Persistent Completion Callback Worker Thread (zero per-click thread spawns)
// ============================================================================
struct CompletionScheduler {
    pthread_mutex_t lock;
    pthread_cond_t cond;
    pthread_t thread;
    bool running;
    AIBinder *pendingCb;
    int64_t deadlineNs;
    uint64_t seq;
};

static CompletionScheduler gScheduler;

static void *completionThreadMain(void *arg) {
    (void)arg;
    pthread_mutex_lock(&gScheduler.lock);
    while (gScheduler.running) {
        if (!gScheduler.pendingCb) {
            pthread_cond_wait(&gScheduler.cond, &gScheduler.lock);
            continue;
        }
        int64_t now = nowMonotonicNs();
        if (now >= gScheduler.deadlineNs) {
            AIBinder *cb = gScheduler.pendingCb;
            gScheduler.pendingCb = nullptr;
            pthread_mutex_unlock(&gScheduler.lock);
            notifyVibratorCallback(cb);
            AIBinder_decStrong(cb);
            pthread_mutex_lock(&gScheduler.lock);
            continue;
        }
        struct timespec ts;
        ts.tv_sec = (time_t)(gScheduler.deadlineNs / 1000000000LL);
        ts.tv_nsec = (long)(gScheduler.deadlineNs % 1000000000LL);
        pthread_cond_timedwait(&gScheduler.cond, &gScheduler.lock, &ts);
    }
    pthread_mutex_unlock(&gScheduler.lock);
    return nullptr;
}

static void schedulerInit(void) {
    pthread_mutex_init(&gScheduler.lock, nullptr);
    pthread_condattr_t attr;
    pthread_condattr_init(&attr);
    pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
    pthread_cond_init(&gScheduler.cond, &attr);
    pthread_condattr_destroy(&attr);
    gScheduler.running = true;
    gScheduler.pendingCb = nullptr;
    gScheduler.deadlineNs = 0;
    gScheduler.seq = 0;
    pthread_create(&gScheduler.thread, nullptr, completionThreadMain, nullptr);
}

static void schedulerCancel(bool fireImmediately) {
    AIBinder *oldCb = nullptr;
    pthread_mutex_lock(&gScheduler.lock);
    oldCb = gScheduler.pendingCb;
    gScheduler.pendingCb = nullptr;
    gScheduler.seq++;
    pthread_cond_signal(&gScheduler.cond);
    pthread_mutex_unlock(&gScheduler.lock);
    if (oldCb) {
        if (fireImmediately) notifyVibratorCallback(oldCb);
        AIBinder_decStrong(oldCb);
    }
}

static void schedulerArm(AIBinder *cb, int32_t delayMs) {
    if (!cb) return;
    AIBinder_incStrong(cb);
    AIBinder *oldCb = nullptr;
    int32_t safeMs = delayMs < 1 ? 1 : delayMs;
    pthread_mutex_lock(&gScheduler.lock);
    oldCb = gScheduler.pendingCb;
    gScheduler.pendingCb = cb;
    gScheduler.deadlineNs = nowMonotonicNs() + (int64_t)safeMs * 1000000LL;
    gScheduler.seq++;
    pthread_cond_signal(&gScheduler.cond);
    pthread_mutex_unlock(&gScheduler.lock);
    if (oldCb) {
        notifyVibratorCallback(oldCb);
        AIBinder_decStrong(oldCb);
    }
}

// ============================================================================
// Meizu mEngine Backend: libaacvibrator.so (RichTap) + input FF fallback
// ============================================================================
typedef int (*fn_aac_init)(uint32_t *devFlag);
typedef void (*fn_aac_looper_start)(void);
typedef int (*fn_aac_looper_on)(uint32_t ms);
typedef int (*fn_aac_looper_post)(const int32_t *pattern, int32_t len, int32_t interval,
                                  int32_t loop, int32_t amplitude, int32_t freq);
typedef int (*fn_aac_looper_stop_he)(void);
typedef int (*fn_aac_looper_prebaked)(uint32_t id, int32_t strength);
typedef int (*fn_aac_set_amplitude)(int32_t amp);
typedef int (*fn_aac_dynamic_scale)(int32_t scale);
typedef int (*fn_aac_stop)(int32_t *outStoppedId);
typedef int (*fn_aac_get_f0)(void);

struct HapticBackend {
    pthread_mutex_t lock;

    // libaacvibrator.so handle & symbols
    void *dlHandle;
    bool aacReady;
    fn_aac_init init;
    fn_aac_looper_start looperStart;
    fn_aac_looper_on looperOn;
    fn_aac_looper_post looperPost;
    fn_aac_looper_stop_he looperStopHe;
    fn_aac_looper_prebaked looperPrebaked;
    fn_aac_set_amplitude setAmplitude;
    fn_aac_dynamic_scale dynamicScale;
    fn_aac_stop stop;
    fn_aac_get_f0 getF0;

    // Fallback /dev/input/event* FF device
    int ffFd;
    int ffEffectId;

    // Motor physical parameters
    float resonantFreqHz;
    float qFactor;

    // Xiaomi HyperOS 4 intensity / policy state
    float globalIntensity;       // Settings slider (0.0 .. 1.0 with slide_version=2.0)
    float externalAmplitude;     // IVibrator::setAmplitude (0.0 .. 1.0)
    float bclScale;              // Battery Current Limiter (flag=3)
    float weakenScale;           // Camera/recording weaken (flag=4)
    bool disabled;               // Haptic feedback disable toggle (flag=2)

    // Temporary one-shot overrides from VibratorManagerServiceImpl
    bool hasTempIntensity;
    float tempIntensity;
    int64_t tempIntensityTsNs;

    bool hasEffectStrength;
    int32_t pendingEffectId;
    float pendingEffectStrength;
    int64_t pendingEffectTsNs;

    int32_t currentUsage;
    uint8_t lastHwGain;
};

static HapticBackend gBackend;

static int openInputFfDevice(void) {
    DIR *dir = opendir("/dev/input");
    if (!dir) return -1;
    struct dirent *de;
    int foundFd = -1;
    while ((de = readdir(dir)) != nullptr) {
        if (strncmp(de->d_name, "event", 5) != 0) continue;
        char path[128];
        snprintf(path, sizeof(path), "/dev/input/%s", de->d_name);
        int fd = open(path, O_RDWR | O_CLOEXEC);
        if (fd < 0) continue;
        char name[128] = {0};
        if (ioctl(fd, EVIOCGNAME(sizeof(name) - 1), name) >= 0) {
            if (strstr(name, "qcom-hv-haptics") != nullptr ||
                strstr(name, "haptics") != nullptr) {
                foundFd = fd;
                ALOGI("Opened fallback FF device %s (%s)", path, name);
                break;
            }
        }
        close(fd);
    }
    closedir(dir);
    return foundFd;
}

static void ffStopLocked(void) {
    if (gBackend.ffFd < 0) return;
    if (gBackend.ffEffectId >= 0) {
        struct input_event play = {};
        play.type = EV_FF;
        play.code = (uint16_t)gBackend.ffEffectId;
        play.value = 0;
        (void)write(gBackend.ffFd, &play, sizeof(play));
        (void)ioctl(gBackend.ffFd, EVIOCRMFF, gBackend.ffEffectId);
        gBackend.ffEffectId = -1;
    }
}

static void ffPlayConstantLocked(int32_t ms, uint8_t hwAmp) {
    if (gBackend.ffFd < 0) {
        gBackend.ffFd = openInputFfDevice();
        if (gBackend.ffFd < 0) return;
    }
    ffStopLocked();

    // Scale gain safely (hwAmp 0..255 -> 0..0x7fff)
    uint16_t gain = (uint16_t)(((uint32_t)hwAmp * 0x7fffU) / 255U);
    struct input_event gainEv = {};
    gainEv.type = EV_FF;
    gainEv.code = FF_GAIN;
    gainEv.value = gain;
    (void)write(gBackend.ffFd, &gainEv, sizeof(gainEv));

    struct ff_effect eff = {};
    eff.type = FF_CONSTANT;
    eff.id = -1;
    eff.replay.length = (uint16_t)clampi(ms, 5, 10000);
    eff.replay.delay = 0;
    eff.u.constant.level = (int16_t)clampi((int32_t)gain, 0x0800, 0x7fff);
    if (ioctl(gBackend.ffFd, EVIOCSFF, &eff) < 0) {
        ALOGW("FF fallback EVIOCSFF failed: %s", strerror(errno));
        return;
    }
    gBackend.ffEffectId = eff.id;

    struct input_event play = {};
    play.type = EV_FF;
    play.code = (uint16_t)eff.id;
    play.value = 1;
    (void)write(gBackend.ffFd, &play, sizeof(play));
}

static bool initAacLocked(void) {
    if (gBackend.aacReady) return true;

    // Ensure environment variables point to Meizu's calibrated RichTap assets
    setenv("RICHTAP_DEVICE_PATH", "/dev/aac_richtap_dev", 0);
    setenv("ENV_RICHTAP_CONFIG_PATH", "/odm/etc/aac_richtap.config", 0);

    // Wait briefly if /dev/aac_richtap_dev is still appearing during early boot
    for (int i = 0; i < 15; i++) {
        if (access("/dev/aac_richtap_dev", R_OK | W_OK) == 0) break;
        usleep(100000);
    }

    if (!gBackend.dlHandle) {
        gBackend.dlHandle = dlopen("/vendor/lib64/libaacvibrator.so", RTLD_NOW);
        if (!gBackend.dlHandle) {
            ALOGE("dlopen libaacvibrator.so failed: %s", dlerror());
            return false;
        }
    }

    gBackend.init = (fn_aac_init)dlsym(gBackend.dlHandle, "aac_vibra_init");
    gBackend.looperStart = (fn_aac_looper_start)dlsym(gBackend.dlHandle, "_Z22aac_vibra_looper_startv");
    gBackend.looperOn = (fn_aac_looper_on)dlsym(gBackend.dlHandle, "_Z19aac_vibra_looper_onj");
    gBackend.looperPost = (fn_aac_looper_post)dlsym(gBackend.dlHandle, "_Z21aac_vibra_looper_postPKiiiiii");
    gBackend.looperStopHe = (fn_aac_looper_stop_he)dlsym(gBackend.dlHandle, "_Z30aac_vibra_looper_stopPerformHev");
    gBackend.looperPrebaked = (fn_aac_looper_prebaked)dlsym(gBackend.dlHandle, "_Z32aac_vibra_looper_prebaked_effectji");
    gBackend.setAmplitude = (fn_aac_set_amplitude)dlsym(gBackend.dlHandle, "aac_vibra_setAmplitude");
    gBackend.dynamicScale = (fn_aac_dynamic_scale)dlsym(gBackend.dlHandle, "aac_vibra_dynamic_scale");
    gBackend.stop = (fn_aac_stop)dlsym(gBackend.dlHandle, "aac_vibra_stop");
    gBackend.getF0 = (fn_aac_get_f0)dlsym(gBackend.dlHandle, "aac_vibra_getF0");

    if (!gBackend.init || !gBackend.looperStart || !gBackend.looperPost || !gBackend.setAmplitude) {
        ALOGE("Missing required symbols in libaacvibrator.so");
        return false;
    }

    uint32_t devFlag = 0;
    int rc = gBackend.init(&devFlag);
    if (rc != 0) {
        ALOGE("aac_vibra_init failed rc=%d (dev=/dev/aac_richtap_dev)", rc);
        return false;
    }

    gBackend.looperStart();
    gBackend.aacReady = true;

    if (gBackend.getF0) {
        int f0x10 = gBackend.getF0();
        if (f0x10 >= 1000 && f0x10 <= 3000) {
            gBackend.resonantFreqHz = (float)f0x10 / 10.0f;
        }
    }

    ALOGI("Meizu mEngine AAC RichTap ready (devFlag=%u, f0=%.1f Hz, config=/odm/etc/aac_richtap.config)",
          devFlag, gBackend.resonantFreqHz);
    return true;
}

static void backendInit(void) {
    memset(&gBackend, 0, sizeof(gBackend));
    pthread_mutex_init(&gBackend.lock, nullptr);
    gBackend.ffFd = -1;
    gBackend.ffEffectId = -1;
    gBackend.resonantFreqHz = 179.0f;
    gBackend.qFactor = 12.0f;
    gBackend.globalIntensity = 0.75f;
    gBackend.externalAmplitude = 0.75f;
    gBackend.bclScale = 1.0f;
    gBackend.weakenScale = 1.0f;
    gBackend.disabled = false;
    gBackend.lastHwGain = 0;

    pthread_mutex_lock(&gBackend.lock);
    if (!initAacLocked()) {
        ALOGW("AAC RichTap init deferred; opening input FF fallback");
        gBackend.ffFd = openInputFfDevice();
    }
    pthread_mutex_unlock(&gBackend.lock);
}

// ============================================================================
// Intensity & Perceptual Gain Computation
// ============================================================================
// Computes effective hardware amplitude (0..255) for PM8550B 8.6V LRA.
// Using perceptual gamma (1.25) keeps low/mid settings crisp and gentle while
// reserving full 8.6V headroom for heavy alerts/ringtones.
static uint8_t computeHwGainLocked(float effectScale, bool isContinuousLong, bool *shouldSkip) {
    *shouldSkip = false;
    if (gBackend.disabled) {
        *shouldSkip = true;
        return 0;
    }

    int64_t now = nowMonotonicNs();
    float baseIntensity = gBackend.globalIntensity;

    // Apply transient intensity override if recent (< 250ms)
    if (gBackend.hasTempIntensity) {
        if ((now - gBackend.tempIntensityTsNs) < 250000000LL) {
            baseIntensity = gBackend.tempIntensity;
        }
        gBackend.hasTempIntensity = false;
    }

    if (baseIntensity <= 0.005f || effectScale <= 0.005f) {
        *shouldSkip = true;
        return 0;
    }

    // Normalize slider (0..1.0 typical; allow up to 1.5 for legacy slide_version)
    float normBase = clampf(baseIntensity, 0.0f, 1.5f);
    float shaped = powf(clampf(normBase, 0.0f, 1.0f), 1.25f);
    if (normBase > 1.0f) {
        shaped = clampf(1.0f + (normBase - 1.0f) * 0.25f, 1.0f, 1.15f);
    }

    float combined = shaped * clampf(effectScale, 0.0f, 1.25f) *
                     gBackend.bclScale * gBackend.weakenScale;

    // Keep UI transients comfortably scaled below raw 8.6V saturation so typing
    // feels crisp & snappy like Flyme mEngine rather than harsh/boomy.
    float maxCeiling = isContinuousLong ? 245.0f : 225.0f;
    float minFloor = 24.0f;
    float raw = minFloor + clampf(combined, 0.0f, 1.15f) * (maxCeiling - minFloor);
    return (uint8_t)clampi((int32_t)lroundf(raw), 20, 255);
}

static void applyHwGainLocked(uint8_t hwGain) {
    if (!gBackend.aacReady) return;
    if (hwGain != gBackend.lastHwGain) {
        if (gBackend.setAmplitude) gBackend.setAmplitude((int32_t)hwGain);
        if (gBackend.dynamicScale) gBackend.dynamicScale((int32_t)hwGain);
        gBackend.lastHwGain = hwGain;
    }
}

static void stopAllLocked(void) {
    if (gBackend.aacReady) {
        if (gBackend.looperStopHe) gBackend.looperStopHe();
        if (gBackend.stop) {
            int32_t stoppedId = 0;
            gBackend.stop(&stoppedId);
        }
    }
    ffStopLocked();
}

// ============================================================================
// Meizu mEngine Calibrated HE 1.0 Waveform Primitives
// Derived directly from Meizu 20 INFINITY /vendor/etc/aac/*.he curves
// ============================================================================
struct MEngineEvent {
    int32_t type;        // HE_TYPE_TRANSIENT or HE_TYPE_CONTINUOUS
    int32_t relTimeMs;
    int32_t intensity;   // 1..100
    int32_t frequency;   // 0..100 (higher = sharper/crisper)
    int32_t durationMs;  // continuous duration; 0 for transient
};

struct MEnginePattern {
    int32_t count;
    int32_t nominalDurMs;
    MEngineEvent events[4];
};

static int32_t playHeEventsLocked(const MEngineEvent *events, int32_t count,
                                  int32_t nominalDurMs, uint8_t hwGain,
                                  int32_t loopCount, int32_t intervalMs) {
    if (count <= 0 || count > 16) return nominalDurMs;

    if (!gBackend.aacReady) {
        initAacLocked();
    }

    if (!gBackend.aacReady || !gBackend.looperPost) {
        // Graceful fallback to PM8550B input FF
        ffPlayConstantLocked(clampi(nominalDurMs, 8, 5000), hwGain);
        return nominalDurMs;
    }

    int32_t buf[1 + 16 * HE1_EVENT_INTS];
    memset(buf, 0, sizeof(buf));
    int32_t idx = 0;
    buf[idx++] = 1; // HE 1.0 header prefix

    for (int32_t i = 0; i < count; i++) {
        const MEngineEvent &e = events[i];
        buf[idx++] = e.type;
        buf[idx++] = clampi(e.relTimeMs, 0, 5000);
        buf[idx++] = clampi(e.intensity, 1, 100);
        buf[idx++] = clampi(e.frequency, 0, 100);
        if (e.type == HE_TYPE_CONTINUOUS) {
            int32_t dur = clampi(e.durationMs, 10, 5000);
            buf[idx++] = dur;
            // Smooth 4-point envelope (ramp-in -> sustain -> fade-out)
            buf[idx++] = 0;                 buf[idx++] = 70;  buf[idx++] = 0;
            buf[idx++] = dur / 5;           buf[idx++] = 100; buf[idx++] = 0;
            buf[idx++] = (dur * 4) / 5;     buf[idx++] = 100; buf[idx++] = 0;
            buf[idx++] = dur;               buf[idx++] = 15;  buf[idx++] = 0;
        } else {
            buf[idx++] = 0; // transient duration
            idx += 12;      // 12 zero curve ints
        }
    }

    applyHwGainLocked(hwGain);
    int32_t loops = loopCount < 1 ? 1 : loopCount;
    int32_t dur = gBackend.looperPost(buf, idx, intervalMs < 0 ? 0 : intervalMs,
                                      loops, (int32_t)hwGain, 0);
    if (dur <= 0) dur = nominalDurMs;
    return dur;
}

// Semantic translation table: Xiaomi HyperOS 4 / AOSP effectId -> Meizu mEngine
static MEnginePattern translateXiaomiEffectToMEngine(int32_t effectId) {
    MEnginePattern p = {};
    switch (effectId) {
        // ---- AOSP Standard Predefined Effects (0..5, 21) ----
        case 0: // EFFECT_CLICK / tap.normal (Meizu D_click.he)
            p.count = 1; p.nominalDurMs = 15;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 82, 75, 0};
            return p;

        case 1: // EFFECT_DOUBLE_CLICK / alert (Meizu 81_fingerprint_error.he)
            p.count = 2; p.nominalDurMs = 82;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 86, 70, 0};
            p.events[1] = {HE_TYPE_TRANSIENT, 58, 92, 56, 0};
            return p;

        case 2: // EFFECT_TICK / tap.light / clock_tick (Meizu 4_dot.he)
            p.count = 1; p.nominalDurMs = 10;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 56, 82, 0};
            return p;

        case 3: // EFFECT_THUD / popup.normal (Meizu 10_back.he)
            p.count = 1; p.nominalDurMs = 20;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 82, 48, 0};
            return p;

        case 4: // EFFECT_POP / popup.light (Meizu 11_gesture.he)
            p.count = 1; p.nominalDurMs = 14;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 72, 68, 0};
            return p;

        case 5: // EFFECT_HEAVY_CLICK / long.press (Meizu 3_press.he)
            p.count = 1; p.nominalDurMs = 24;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 96, 50, 0};
            return p;

        case 21: // EFFECT_TEXTURE_TICK / micro detent (Meizu 7_volume.he)
            p.count = 1; p.nominalDurMs = 9;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 44, 84, 0};
            return p;

        // ---- Xiaomi HyperOS 2.0 sys.haptic.* Mapped Effects (10..28) ----
        case 10: // sys.haptic.down (virtual key press)
            p.count = 1; p.nominalDurMs = 13;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 68, 76, 0};
            return p;

        case 11: // sys.haptic.up (virtual key release)
            p.count = 1; p.nominalDurMs = 9;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 44, 84, 0};
            return p;

        case 12: // sys.haptic.flick (Meizu 11_gesture.he)
            p.count = 1; p.nominalDurMs = 14;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 74, 72, 0};
            return p;

        case 13: // sys.haptic.flick.light (Meizu 8_character_index.he)
            p.count = 1; p.nominalDurMs = 10;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 52, 80, 0};
            return p;

        case 14: // sys.haptic.switch / zaxis_switch (Meizu 6_widget_sync.he)
            p.count = 1; p.nominalDurMs = 15;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 84, 70, 0};
            return p;

        case 15: // sys.haptic.mesh.heavy
            p.count = 1; p.nominalDurMs = 14;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 78, 62, 0};
            return p;

        case 16: // sys.haptic.mesh.normal
            p.count = 1; p.nominalDurMs = 11;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 58, 74, 0};
            return p;

        case 17: // sys.haptic.mesh.light
            p.count = 1; p.nominalDurMs = 8;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 40, 84, 0};
            return p;

        case 18: // sys.haptic.pickup (lift/grab crisp double-step)
            p.count = 2; p.nominalDurMs = 42;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 55, 62, 0};
            p.events[1] = {HE_TYPE_TRANSIENT, 26, 82, 78, 0};
            return p;

        case 19: // sys.haptic.scroll.edge / boundary_spatial (Meizu 1_back.he)
            p.count = 1; p.nominalDurMs = 20;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 86, 48, 0};
            return p;

        case 20: // sys.haptic.trigger.drawer / boundary_time
            p.count = 1; p.nominalDurMs = 17;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 78, 58, 0};
            return p;

        case 22: // sys.haptic.hold (Meizu 3_press.he)
            p.count = 1; p.nominalDurMs = 22;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 90, 52, 0};
            return p;

        case 23: // sys.haptic.keyboard — crisp, light mechanical key tick (Meizu A_simple_password / 4_dot)
            p.count = 1; p.nominalDurMs = 10;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 56, 82, 0};
            return p;

        case 24: // sys.haptic.button_large (Meizu 6_widget_sync.he)
            p.count = 1; p.nominalDurMs = 18;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 88, 58, 0};
            return p;

        case 25: // sys.haptic.button_middle (Meizu D_click.he)
            p.count = 1; p.nominalDurMs = 14;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 72, 72, 0};
            return p;

        case 26: // sys.haptic.button_small (Meizu 4_dot.he)
            p.count = 1; p.nominalDurMs = 10;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 54, 80, 0};
            return p;

        case 27: // sys.haptic.gear_light (Meizu 7_volume.he)
            p.count = 1; p.nominalDurMs = 9;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 46, 84, 0};
            return p;

        case 28: // sys.haptic.gear_heavy (Meizu B_homescreen_icon_snap.he)
            p.count = 1; p.nominalDurMs = 14;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 80, 68, 0};
            return p;

        // ---- Xiaomi ExtHaptic / Haptic 2.0 Extended Effects (160..255) ----
        case 192: // 0xC0 — Settings Haptic 2.0 feature gate & crisp click
            p.count = 1; p.nominalDurMs = 15;
            p.events[0] = {HE_TYPE_TRANSIENT, 0, 82, 75, 0};
            return p;

        default:
            if (effectId >= 160 && effectId <= 175) {
                // Fine picker / slider / scroll ticks
                p.count = 1; p.nominalDurMs = 10;
                p.events[0] = {HE_TYPE_TRANSIENT, 0, 54, 80, 0};
            } else if (effectId >= 176 && effectId <= 191) {
                // Camera shutter / icon snap (Meizu C_camera / B_homescreen_icon_snap)
                p.count = 1; p.nominalDurMs = 15;
                p.events[0] = {HE_TYPE_TRANSIENT, 0, 88, 90, 0};
            } else if (effectId >= 193 && effectId <= 210) {
                // HyperOS 2.0 UI feedback (control center, toggles, gestures)
                p.count = 1; p.nominalDurMs = 16;
                p.events[0] = {HE_TYPE_TRANSIENT, 0, 78, 68, 0};
            } else if (effectId >= 211 && effectId <= 235) {
                // Rich notification / confirmation double-tap
                p.count = 2; p.nominalDurMs = 75;
                p.events[0] = {HE_TYPE_TRANSIENT, 0, 75, 72, 0};
                p.events[1] = {HE_TYPE_TRANSIENT, 50, 88, 60, 0};
            } else {
                // Safe crisp medium click fallback
                p.count = 1; p.nominalDurMs = 14;
                p.events[0] = {HE_TYPE_TRANSIENT, 0, 68, 74, 0};
            }
            return p;
    }
}

// ============================================================================
// Xiaomi DynamicEffect.encapsulate() v1.0 -> Meizu AAC RichTap HE 1.0 Translator
// ============================================================================
static int32_t playDynamicEffectLocked(const int32_t *data, int32_t count,
                                       int32_t loop, int64_t intervalMs) {
    if (!data || count <= 0) return 0;

    bool skip = false;
    uint8_t hwGain = computeHwGainLocked(1.0f, true, &skip);
    if (skip) return 0;

    if (!gBackend.aacReady) initAacLocked();

    // Case A: Already raw AAC RichTap HE 1.0 or HE 2.0 payload
    if (data[0] == HE_TYPE_CONTINUOUS || data[0] == HE_TYPE_TRANSIENT ||
        data[0] == 1 || data[0] == 2) {
        if (gBackend.aacReady && gBackend.looperPost) {
            applyHwGainLocked(hwGain);
            int32_t loops = loop >= 0 ? (loop + 1) : 1;
            int32_t dur = gBackend.looperPost(data, count, (int32_t)clampi((int32_t)intervalMs, 0, 10000),
                                              loops, (int32_t)hwGain, 0);
            return dur > 0 ? dur : 30;
        }
    }

    // Case B: Xiaomi DynamicEffect.encapsulate() v1.0 format:
    // [totalLen, version(0/1), globalIntensity, globalSharpness, globalCurveCnt,
    //   gCurves..., effectCnt, effects...]
    if (count >= 6 && data[0] == count && (data[1] == 0 || data[1] == 1)) {
        int32_t pos = 2;
        int32_t globalIntensity = clampi(data[pos++], 1, 100);
        int32_t globalSharpness = clampi(data[pos++], 0, 100);
        (void)globalSharpness;
        int32_t gCurveCnt = data[pos++];
        if (gCurveCnt < 0 || gCurveCnt > 32) return 0;
        for (int32_t c = 0; c < gCurveCnt; c++) {
            if (pos + 3 > count) return 0;
            pos += 2; // type, relTime
            int32_t ptCnt = data[pos++];
            if (ptCnt < 0 || pos + ptCnt * 2 > count) return 0;
            pos += ptCnt * 2;
        }
        if (pos >= count) return 0;
        int32_t effCnt = data[pos++];
        if (effCnt <= 0) return 0;
        if (effCnt > 16) effCnt = 16;

        int32_t heBuf[1 + 16 * HE1_EVENT_INTS];
        memset(heBuf, 0, sizeof(heBuf));
        int32_t outIdx = 0;
        heBuf[outIdx++] = 1; // HE 1.0 prefix
        int32_t maxEndMs = 15;

        for (int32_t e = 0; e < effCnt; e++) {
            if (pos + 6 > count) break;
            int32_t eType = data[pos++];      // 0 = transient, 1 = continuous
            int32_t eRel = clampi(data[pos++], 0, 50000);
            int32_t eInt = clampi((data[pos++] * globalIntensity) / 100, 1, 100);
            int32_t eSharp = clampi(data[pos++], 0, 100);
            int32_t eDur = clampi(data[pos++], 0, 5000);
            int32_t cCnt = data[pos++];
            if (cCnt < 0 || cCnt > 16) break;

            // Extract optional intensity/sharpness curves for continuous events
            int32_t ptTimes[4] = {0, eDur / 3, (eDur * 2) / 3, eDur};
            int32_t ptInts[4] = {100, 100, 100, 20};
            int32_t ptFreqs[4] = {0, 0, 0, 0};
            bool hasIntCurve = false;

            for (int32_t c = 0; c < cCnt; c++) {
                if (pos + 3 > count) { pos = count; break; }
                int32_t cType = data[pos++]; // 0 = INTENSITY, 1 = SHARPNESS
                (void)data[pos++];           // relTime
                int32_t ptCnt = data[pos++];
                if (ptCnt < 0 || pos + ptCnt * 2 > count) { pos = count; break; }
                if (ptCnt > 0) {
                    for (int32_t k = 0; k < 4; k++) {
                        int32_t src = (ptCnt == 1) ? 0 : (k * (ptCnt - 1)) / 3;
                        int32_t t = data[pos + src * 2];
                        int32_t v = data[pos + src * 2 + 1];
                        if (cType == 0) {
                            ptTimes[k] = clampi(t, 0, eDur > 0 ? eDur : 5000);
                            ptInts[k] = clampi(v, 0, 100);
                            hasIntCurve = true;
                        } else if (cType == 1) {
                            ptFreqs[k] = clampi(v - eSharp, -100, 100);
                        }
                    }
                }
                pos += ptCnt * 2;
            }

            heBuf[outIdx++] = (eType == 1) ? HE_TYPE_CONTINUOUS : HE_TYPE_TRANSIENT;
            heBuf[outIdx++] = eRel;
            heBuf[outIdx++] = eInt;
            heBuf[outIdx++] = eSharp;
            if (eType == 1) {
                int32_t dur = clampi(eDur, 10, 5000);
                heBuf[outIdx++] = dur;
                if (!hasIntCurve) {
                    ptTimes[0] = 0;         ptInts[0] = 75;
                    ptTimes[1] = dur / 5;   ptInts[1] = 100;
                    ptTimes[2] = dur * 4/5; ptInts[2] = 100;
                    ptTimes[3] = dur;       ptInts[3] = 20;
                }
                for (int32_t k = 0; k < 4; k++) {
                    heBuf[outIdx++] = ptTimes[k];
                    heBuf[outIdx++] = ptInts[k];
                    heBuf[outIdx++] = ptFreqs[k];
                }
                if (eRel + dur > maxEndMs) maxEndMs = eRel + dur;
            } else {
                heBuf[outIdx++] = 0;
                outIdx += 12;
                if (eRel + 20 > maxEndMs) maxEndMs = eRel + 20;
            }
        }

        if (outIdx > 1 && gBackend.aacReady && gBackend.looperPost) {
            applyHwGainLocked(hwGain);
            int32_t loops = loop >= 0 ? (loop + 1) : 1;
            int32_t dur = gBackend.looperPost(heBuf, outIdx,
                                              (int32_t)clampi((int32_t)intervalMs, 0, 10000),
                                              loops, (int32_t)hwGain, 0);
            return dur > 0 ? dur : maxEndMs;
        }
        ffPlayConstantLocked(maxEndMs, hwGain);
        return maxEndMs;
    }

    // Fallback for unrecognized dynamic blob: gentle short click
    MEnginePattern p = translateXiaomiEffectToMEngine(0);
    return playHeEventsLocked(p.events, p.count, p.nominalDurMs, hwGain, 1, 0);
}

// ============================================================================
// Supported Effects & Primitives Tables
// ============================================================================
static const int32_t kSupportedEffects[] = {
    // AOSP predefined effects
    0, 1, 2, 3, 4, 5, 21,
    // Xiaomi HyperOS 2.0 sys.haptic.* IDs
    10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 22, 23, 24, 25, 26, 27, 28,
    // Xiaomi ExtHaptic / Haptic 2.0 IDs (incl. 192 / 0xC0 for Settings Haptic UI)
    160, 161, 162, 163, 164, 165, 166, 167, 168, 169,
    170, 171, 172, 173, 174, 175, 176, 177, 178, 179,
    180, 181, 182, 183, 184, 185, 186, 187, 188, 189,
    190, 191, 192, 193, 194, 195, 196, 197, 198, 199,
    200, 201, 202, 203, 204, 205, 206, 207, 208, 209,
    210, 211, 212, 213, 214, 215, 216, 217, 218, 219,
    220,
};

static const int32_t kSupportedPrimitives[] = {
    1, // CLICK
    2, // THUD
    3, // SPIN
    4, // QUICK_RISE
    5, // SLOW_RISE
    6, // QUICK_FALL
    7, // LIGHT_TICK
    8, // LOW_TICK
};

static int32_t primitiveDurationMs(int32_t primitive) {
    switch (primitive) {
        case 1: return 15;  // CLICK
        case 2: return 22;  // THUD
        case 3: return 65;  // SPIN
        case 4: return 45;  // QUICK_RISE
        case 5: return 110; // SLOW_RISE
        case 6: return 45;  // QUICK_FALL
        case 7: return 10;  // LIGHT_TICK
        case 8: return 14;  // LOW_TICK
        default: return 15;
    }
}

// ============================================================================
// IVibratorExt Binder Transaction Handler (vendor.hardware.vibratorfeature)
// ============================================================================
static void *extOnCreate(void *args) { return args; }
static void extOnDestroy(void *userData) { (void)userData; }

static binder_status_t extOnTransact(AIBinder *binder, transaction_code_t code,
                                     const AParcel *in, AParcel *out) {
    (void)binder;
    switch (code) {
        case EXT_TX_PLAY: {
            int32_t *data = nullptr;
            int32_t dataLen = 0;
            // Read length first or use AParcel_readInt32Array
            // Note: AParcel_readInt32Array invokes allocator with length.
            struct ArrCapture {
                int32_t *buf;
                int32_t len;
            } cap = {nullptr, 0};
            auto allocFn = [](void *arrayData, int32_t length, int32_t **outBuf) -> bool {
                ArrCapture *c = (ArrCapture *)arrayData;
                c->len = length;
                if (length <= 0) {
                    c->buf = nullptr;
                    *outBuf = nullptr;
                    return true;
                }
                if (length > 4096) return false;
                c->buf = (int32_t *)calloc((size_t)length, sizeof(int32_t));
                if (!c->buf) return false;
                *outBuf = c->buf;
                return true;
            };
            binder_status_t st = AParcel_readInt32Array(in, &cap, allocFn);
            if (st != STATUS_OK) { free(cap.buf); return st; }
            data = cap.buf;
            dataLen = cap.len;

            int32_t loop = 0;
            int64_t interval = 0;
            int32_t effectId = 0;
            st = AParcel_readInt32(in, &loop);
            if (st == STATUS_OK) st = AParcel_readInt64(in, &interval);
            if (st == STATUS_OK) st = AParcel_readInt32(in, &effectId);
            if (st != STATUS_OK) { free(data); return st; }

            pthread_mutex_lock(&gBackend.lock);
            int32_t dur = playDynamicEffectLocked(data, dataLen, loop, interval);
            pthread_mutex_unlock(&gBackend.lock);
            ALOGD("IVibratorExt::play len=%d loop=%d interval=%lld id=%d -> %dms",
                  dataLen, loop, (long long)interval, effectId, dur);
            free(data);
            return writeOkStatus(out);
        }

        case EXT_TX_PAUSE:
        case EXT_TX_STOP: {
            schedulerCancel(false);
            pthread_mutex_lock(&gBackend.lock);
            stopAllLocked();
            pthread_mutex_unlock(&gBackend.lock);
            return writeOkStatus(out);
        }

        case EXT_TX_SEEK_TO: {
            int64_t pos = 0;
            (void)AParcel_readInt64(in, &pos);
            return writeOkStatus(out);
        }

        case EXT_TX_SET_AMPLITUDE_EXT: {
            float amp = 1.0f;
            int32_t flag = 0;
            binder_status_t st = AParcel_readFloat(in, &amp);
            if (st == STATUS_OK) st = AParcel_readInt32(in, &flag);
            if (st != STATUS_OK) return st;

            pthread_mutex_lock(&gBackend.lock);
            switch (flag) {
                case 0: // Settings haptic_feedback_infinite_intensity slider
                    gBackend.globalIntensity = clampf(amp, 0.0f, 1.5f);
                    gBackend.disabled = (amp <= 0.001f);
                    ALOGI("setAmplitudeExt(global): %.3f", gBackend.globalIntensity);
                    break;
                case 1: // Per-vibration temporary intensity
                    gBackend.tempIntensity = clampf(amp, 0.0f, 1.5f);
                    gBackend.hasTempIntensity = true;
                    gBackend.tempIntensityTsNs = nowMonotonicNs();
                    break;
                case 2: // Disable toggle
                    gBackend.disabled = (amp <= 0.001f);
                    ALOGI("setAmplitudeExt(disable): disabled=%d (amp=%.3f)", gBackend.disabled, amp);
                    break;
                case 3: // BCL throttle
                    gBackend.bclScale = clampf(amp, 0.1f, 1.0f);
                    break;
                case 4: // Camera / recording weaken
                    gBackend.weakenScale = clampf(amp, 0.1f, 1.0f);
                    break;
                default:
                    gBackend.globalIntensity = clampf(amp, 0.0f, 1.5f);
                    break;
            }
            pthread_mutex_unlock(&gBackend.lock);
            return writeOkStatus(out);
        }

        case EXT_TX_CONFIG_STRENGTH_FOR_EFFECT: {
            int32_t effectId = 0;
            float strength = 1.0f;
            binder_status_t st = AParcel_readInt32(in, &effectId);
            if (st == STATUS_OK) st = AParcel_readFloat(in, &strength);
            if (st != STATUS_OK) return st;

            pthread_mutex_lock(&gBackend.lock);
            gBackend.pendingEffectId = effectId;
            gBackend.pendingEffectStrength = clampf(strength, 0.0f, 1.5f);
            gBackend.hasEffectStrength = true;
            gBackend.pendingEffectTsNs = nowMonotonicNs();
            pthread_mutex_unlock(&gBackend.lock);
            return writeOkStatus(out);
        }

        case EXT_TX_SET_USAGE_EXT: {
            int32_t usage = 0;
            (void)AParcel_readInt32(in, &usage);
            pthread_mutex_lock(&gBackend.lock);
            gBackend.currentUsage = usage;
            pthread_mutex_unlock(&gBackend.lock);
            return writeOkStatus(out);
        }

        case EXT_TX_GET_INTERFACE_VERSION: {
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeInt32(out, kIVibratorExtVersion);
        }

        case EXT_TX_GET_INTERFACE_HASH: {
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeString(out, kIVibratorExtHash, (int32_t)strlen(kIVibratorExtHash));
        }

        default:
            return STATUS_UNKNOWN_TRANSACTION;
    }
}

// ============================================================================
// IVibrator V2 Binder Transaction Handler (android.hardware.vibrator)
// ============================================================================
static void *vibOnCreate(void *args) { return args; }
static void vibOnDestroy(void *userData) { (void)userData; }

static binder_status_t vibOnTransact(AIBinder *binder, transaction_code_t code,
                                     const AParcel *in, AParcel *out) {
    (void)binder;
    switch (code) {
        case TX_GET_CAPABILITIES: {
            int32_t caps = CAP_ON_CALLBACK | CAP_PERFORM_CALLBACK |
                           CAP_AMPLITUDE_CONTROL | CAP_COMPOSE_EFFECTS |
                           CAP_GET_RESONANT_FREQUENCY | CAP_GET_Q_FACTOR;
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeInt32(out, caps);
        }

        case TX_OFF: {
            schedulerCancel(false);
            pthread_mutex_lock(&gBackend.lock);
            stopAllLocked();
            pthread_mutex_unlock(&gBackend.lock);
            return writeOkStatus(out);
        }

        case TX_ON: {
            int32_t timeoutMs = 0;
            AIBinder *callback = nullptr;
            binder_status_t st = AParcel_readInt32(in, &timeoutMs);
            if (st == STATUS_OK) st = AParcel_readStrongBinder(in, &callback);
            if (st != STATUS_OK) {
                if (callback) AIBinder_decStrong(callback);
                return st;
            }
            if (timeoutMs <= 0) {
                if (callback) AIBinder_decStrong(callback);
                return writeIllegalArgStatus(out, "timeoutMs must be > 0");
            }

            pthread_mutex_lock(&gBackend.lock);
            bool skip = false;
            bool isLong = (timeoutMs > 35);
            float scale = gBackend.externalAmplitude;
            uint8_t hwGain = computeHwGainLocked(scale, isLong, &skip);

            if (!skip) {
                if (!gBackend.aacReady) initAacLocked();
                if (!isLong) {
                    // Short oneshot pulse (e.g. 3rd-party IME or UI tap): crisp LRA transient
                    MEngineEvent ev = {
                        HE_TYPE_TRANSIENT, 0,
                        clampi(45 + timeoutMs * 2, 48, 92),
                        76, 0
                    };
                    (void)playHeEventsLocked(&ev, 1, timeoutMs, hwGain, 1, 0);
                } else if (gBackend.aacReady && gBackend.looperPost && timeoutMs <= 5000) {
                    // Medium/long pulse: calibrated smooth continuous waveform
                    MEngineEvent ev = {
                        HE_TYPE_CONTINUOUS, 0,
                        clampi((int32_t)lroundf(clampf(scale, 0.25f, 1.0f) * 95.0f), 25, 95),
                        50, timeoutMs
                    };
                    (void)playHeEventsLocked(&ev, 1, timeoutMs, hwGain, 1, 0);
                } else if (gBackend.aacReady && gBackend.looperOn) {
                    applyHwGainLocked(hwGain);
                    gBackend.looperOn((uint32_t)timeoutMs);
                } else {
                    ffPlayConstantLocked(timeoutMs, hwGain);
                }
            }
            pthread_mutex_unlock(&gBackend.lock);

            if (callback) {
                schedulerArm(callback, skip ? 1 : timeoutMs);
                AIBinder_decStrong(callback);
            }
            return writeOkStatus(out);
        }

        case TX_PERFORM: {
            int32_t effect = 0;
            int8_t strengthEnum = 1; // MEDIUM
            AIBinder *callback = nullptr;
            binder_status_t st = AParcel_readInt32(in, &effect);
            if (st == STATUS_OK) st = AParcel_readByte(in, &strengthEnum);
            if (st == STATUS_OK) st = AParcel_readStrongBinder(in, &callback);
            if (st != STATUS_OK) {
                if (callback) AIBinder_decStrong(callback);
                return st;
            }

            float strengthScale = 0.80f;
            if (strengthEnum <= 0) strengthScale = 0.55f;      // LIGHT
            else if (strengthEnum == 1) strengthScale = 0.80f; // MEDIUM
            else strengthScale = 1.00f;                        // STRONG

            pthread_mutex_lock(&gBackend.lock);
            int64_t now = nowMonotonicNs();
            if (gBackend.hasEffectStrength && gBackend.pendingEffectId == effect &&
                (now - gBackend.pendingEffectTsNs) < 250000000LL) {
                strengthScale = gBackend.pendingEffectStrength;
                gBackend.hasEffectStrength = false;
            }

            bool skip = false;
            uint8_t hwGain = computeHwGainLocked(strengthScale, false, &skip);
            MEnginePattern pat = translateXiaomiEffectToMEngine(effect);
            int32_t durationMs = pat.nominalDurMs;

            if (!skip) {
                durationMs = playHeEventsLocked(pat.events, pat.count, pat.nominalDurMs,
                                                hwGain, 1, 0);
            }
            pthread_mutex_unlock(&gBackend.lock);

            if (callback) {
                schedulerArm(callback, skip ? 1 : durationMs);
                AIBinder_decStrong(callback);
            }

            st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeInt32(out, durationMs);
        }

        case TX_GET_SUPPORTED_EFFECTS: {
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            int32_t count = (int32_t)(sizeof(kSupportedEffects) / sizeof(kSupportedEffects[0]));
            return AParcel_writeInt32Array(out, kSupportedEffects, count);
        }

        case TX_SET_AMPLITUDE: {
            float amp = 1.0f;
            binder_status_t st = AParcel_readFloat(in, &amp);
            if (st != STATUS_OK) return st;
            if (amp <= 0.0f || amp > 1.0f) {
                return writeIllegalArgStatus(out, "amplitude must be in (0.0, 1.0]");
            }
            pthread_mutex_lock(&gBackend.lock);
            gBackend.externalAmplitude = amp;
            bool skip = false;
            uint8_t hwGain = computeHwGainLocked(amp, true, &skip);
            if (!skip) applyHwGainLocked(hwGain);
            pthread_mutex_unlock(&gBackend.lock);
            return writeOkStatus(out);
        }

        case TX_SET_EXTERNAL_CONTROL: {
            bool enabled = false;
            (void)AParcel_readBool(in, &enabled);
            return writeUnsupportedStatus(out, "External control not supported");
        }

        case TX_GET_COMPOSITION_DELAY_MAX: {
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeInt32(out, 1000);
        }

        case TX_GET_COMPOSITION_SIZE_MAX: {
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeInt32(out, 16);
        }

        case TX_GET_SUPPORTED_PRIMITIVES: {
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            int32_t count = (int32_t)(sizeof(kSupportedPrimitives) / sizeof(kSupportedPrimitives[0]));
            return AParcel_writeInt32Array(out, kSupportedPrimitives, count);
        }

        case TX_GET_PRIMITIVE_DURATION: {
            int32_t primitive = 0;
            binder_status_t st = AParcel_readInt32(in, &primitive);
            if (st != STATUS_OK) return st;
            st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeInt32(out, primitiveDurationMs(primitive));
        }

        case TX_COMPOSE: {
            int32_t count = 0;
            binder_status_t st = AParcel_readInt32(in, &count);
            if (st != STATUS_OK) return st;
            if (count <= 0 || count > 16) {
                return writeIllegalArgStatus(out, "Invalid composition size");
            }

            MEngineEvent events[16];
            int32_t evCount = 0;
            int32_t curTimeMs = 0;

            for (int32_t i = 0; i < count; i++) {
                int32_t nonNull = 0;
                st = AParcel_readInt32(in, &nonNull);
                if (st != STATUS_OK) return st;
                if (!nonNull) continue;

                int32_t startPos = AParcel_getDataPosition(in);
                int32_t parcelableSize = 0;
                st = AParcel_readInt32(in, &parcelableSize);
                if (st != STATUS_OK || parcelableSize < 4) return STATUS_BAD_VALUE;

                int32_t delayMs = 0;
                int32_t primitive = 1;
                float scale = 1.0f;
                (void)AParcel_readInt32(in, &delayMs);
                (void)AParcel_readInt32(in, &primitive);
                (void)AParcel_readFloat(in, &scale);
                AParcel_setDataPosition(in, startPos + parcelableSize);

                curTimeMs += clampi(delayMs, 0, 1000);
                int32_t inten = clampi((int32_t)lroundf(clampf(scale, 0.05f, 1.0f) * 95.0f), 15, 100);
                MEngineEvent ev = {HE_TYPE_TRANSIENT, curTimeMs, inten, 75, 0};
                int32_t dur = primitiveDurationMs(primitive);
                switch (primitive) {
                    case 2: ev.frequency = 45; break; // THUD
                    case 3: ev.type = HE_TYPE_CONTINUOUS; ev.frequency = 60; ev.durationMs = dur; break;
                    case 4: ev.type = HE_TYPE_CONTINUOUS; ev.frequency = 70; ev.durationMs = dur; break;
                    case 5: ev.type = HE_TYPE_CONTINUOUS; ev.frequency = 55; ev.durationMs = dur; break;
                    case 6: ev.type = HE_TYPE_CONTINUOUS; ev.frequency = 45; ev.durationMs = dur; break;
                    case 7: ev.frequency = 86; ev.intensity = clampi((inten * 65) / 100, 15, 80); break;
                    case 8: ev.frequency = 50; ev.intensity = clampi((inten * 75) / 100, 15, 90); break;
                    default: ev.frequency = 76; break; // CLICK
                }
                events[evCount++] = ev;
                curTimeMs += dur;
            }

            AIBinder *callback = nullptr;
            st = AParcel_readStrongBinder(in, &callback);
            if (st != STATUS_OK) {
                if (callback) AIBinder_decStrong(callback);
                return st;
            }

            pthread_mutex_lock(&gBackend.lock);
            bool skip = false;
            uint8_t hwGain = computeHwGainLocked(1.0f, curTimeMs > 35, &skip);
            int32_t totalDur = curTimeMs > 10 ? curTimeMs : 15;
            if (!skip && evCount > 0) {
                totalDur = playHeEventsLocked(events, evCount, totalDur, hwGain, 1, 0);
            }
            pthread_mutex_unlock(&gBackend.lock);

            if (callback) {
                schedulerArm(callback, skip ? 1 : totalDur);
                AIBinder_decStrong(callback);
            }
            return writeOkStatus(out);
        }

        case TX_GET_SUPPORTED_ALWAYS_ON_EFFECTS:
        case TX_ALWAYS_ON_ENABLE:
        case TX_ALWAYS_ON_DISABLE:
        case TX_GET_FREQUENCY_RESOLUTION:
        case TX_GET_FREQUENCY_MINIMUM:
        case TX_GET_BANDWIDTH_AMPLITUDE_MAP:
        case TX_GET_PWLE_PRIMITIVE_DURATION_MAX:
        case TX_GET_PWLE_COMPOSITION_SIZE_MAX:
        case TX_GET_SUPPORTED_BRAKING:
        case TX_COMPOSE_PWLE:
            return writeUnsupportedStatus(out, "Operation not supported");

        case TX_GET_RESONANT_FREQUENCY: {
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeFloat(out, gBackend.resonantFreqHz);
        }

        case TX_GET_Q_FACTOR: {
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeFloat(out, gBackend.qFactor);
        }

        case TX_GET_INTERFACE_VERSION: {
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeInt32(out, kIVibratorVersion);
        }

        case TX_GET_INTERFACE_HASH: {
            binder_status_t st = writeOkStatus(out);
            if (st != STATUS_OK) return st;
            return AParcel_writeString(out, kIVibratorHash, (int32_t)strlen(kIVibratorHash));
        }

        default:
            return STATUS_UNKNOWN_TRANSACTION;
    }
}

// ============================================================================
// Service Entry Point
// ============================================================================
static AIBinder *createVibratorWithExt(AIBinder_Class *vibClass, AIBinder_Class *extClass) {
    AIBinder *vib = AIBinder_new(vibClass, nullptr);
    AIBinder *ext = AIBinder_new(extClass, nullptr);
    if (!vib || !ext) {
        if (vib) AIBinder_decStrong(vib);
        if (ext) AIBinder_decStrong(ext);
        return nullptr;
    }
    AIBinder_markVintfStability(vib);
    AIBinder_markVintfStability(ext);
    binder_status_t st = AIBinder_setExtension(vib, ext);
    AIBinder_decStrong(ext); // vib holds a strong reference to ext
    if (st != STATUS_OK) {
        ALOGE("AIBinder_setExtension failed: %d", st);
        AIBinder_decStrong(vib);
        return nullptr;
    }
    return vib;
}

int main(void) {
    ALOGI("Starting Meizu mEngine <-> Xiaomi HyperOS 4 Vibrator Translation HAL");

    ABinderProcess_setThreadPoolMaxThreadCount(4);
    ABinderProcess_startThreadPool();

    schedulerInit();
    backendInit();

    AIBinder_Class *vibClass = AIBinder_Class_define(
        kIVibratorDescriptor, vibOnCreate, vibOnDestroy, vibOnTransact);
    AIBinder_Class *extClass = AIBinder_Class_define(
        kIVibratorExtDescriptor, extOnCreate, extOnDestroy, extOnTransact);
    gCallbackClass = AIBinder_Class_define(
        kIVibratorCallbackDescriptor, extOnCreate, extOnDestroy,
        [](AIBinder *, transaction_code_t, const AParcel *, AParcel *) -> binder_status_t {
            return STATUS_UNKNOWN_TRANSACTION;
        });

    if (!vibClass || !extClass || !gCallbackClass) {
        ALOGE("Failed to define AIDL binder classes");
        return 1;
    }

    // 1) Primary HyperOS 4 service: android.hardware.vibrator.IVibrator/vibratorfeature
    AIBinder *featureBinder = createVibratorWithExt(vibClass, extClass);
    if (featureBinder) {
        binder_status_t st = AServiceManager_addService(
            featureBinder, "android.hardware.vibrator.IVibrator/vibratorfeature");
        if (st == STATUS_OK) {
            ALOGI("Registered android.hardware.vibrator.IVibrator/vibratorfeature (+IVibratorExt)");
        } else {
            ALOGE("Failed to register IVibrator/vibratorfeature: %d", st);
        }
    }

    // 2) Standard AOSP / Settings service: android.hardware.vibrator.IVibrator/default
    AIBinder *defaultBinder = createVibratorWithExt(vibClass, extClass);
    if (defaultBinder) {
        binder_status_t st = AServiceManager_addService(
            defaultBinder, "android.hardware.vibrator.IVibrator/default");
        if (st == STATUS_OK) {
            ALOGI("Registered android.hardware.vibrator.IVibrator/default (+IVibratorExt)");
        } else {
            ALOGE("Failed to register IVibrator/default: %d", st);
        }
    }

    ABinderProcess_joinThreadPool();
    return 0;
}
