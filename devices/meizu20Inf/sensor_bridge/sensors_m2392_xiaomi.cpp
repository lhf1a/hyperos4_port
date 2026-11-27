// SPDX-License-Identifier: Apache-2.0
//
// Meizu 20 INFINITY (m2392, SM8550 QSH/SLPI sensors.ssc.so) <->
// Xiaomi HyperOS 4 MultiHAL 2.1 Virtual Sensor Wrapper Sub-HAL
//
// Wraps /vendor/lib64/sensors.ssc.so (ISensorsSubHal v2.1) and synthesizes
// Xiaomi's proprietary virtual sensors required by HyperOS 4 AOD, FOD pocket
// anti-accidental-touch, and auto-brightness:
//   - 0x000b0001: xiaomi.sensor.nonui  (type 0x1fa2653, Wakeup,     on-change)
//   - 0x000b0002: xiaomi.sensor.nonui  (type 0x1fa2653, Non-wakeup, on-change)
//   - 0x000b0003: xiaomi.sensor.aod    (type 0x1fa2655, Wakeup,     on-change)
//   - 0x000b0004: xiaomi.sensor.putup  (type 0x1fa2656, Wakeup,     on-change)
//
// Built without -fsanitize=cfi (matching stock sensors.dynamic_sensor_hal.so)
// and without libstdc++/libc++ ABI dependencies (-nostdlib++), matching the
// verified Android API-33 AArch64 MultiHAL 2.1 binary ABI.

#include <android/log.h>

#include <dlfcn.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define LOG_TAG "M2392XiaomiSensorHal"
#define ALOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define ALOGW(...) __android_log_print(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__)
#define ALOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

// ============================================================================
// Verified Android API-33 AArch64 HIDL & MultiHAL 2.1 Binary ABI Definitions
// ============================================================================
static constexpr uint32_t kSubHal21Version = 0x02010000u; // SUB_HAL_2_1_VERSION

static constexpr int32_t kResultOk               = 0;
static constexpr int32_t kResultBadValue         = -22; // -EINVAL
static constexpr int32_t kResultInvalidOperation = -38; // -ENOSYS

// Hardware sensor types (Android SensorType)
static constexpr int32_t kTypeMetaData  = 0;
static constexpr int32_t kTypeLight     = 5;
static constexpr int32_t kTypeProximity = 8;
static constexpr int32_t kTypeRaiseUp   = 65539; // m2392 uup raise_wakeup

// Xiaomi HyperOS 4 custom sensor types
static constexpr int32_t kTypeXiaomiNonUi = 0x1fa2653; // 33171027
static constexpr int32_t kTypeXiaomiAod   = 0x1fa2655; // 33171029
static constexpr int32_t kTypeXiaomiPutUp = 0x1fa2656; // 33171030

// SensorInfo::flags bits
static constexpr uint32_t kFlagWakeUp   = 0x00000001u;
static constexpr uint32_t kFlagOnChange = 0x00000002u;

// MetaDataEventType
static constexpr uint32_t kMetaDataFlushComplete = 1u;

// Virtual sensor handles (top byte MUST be 0x00 per MultiHAL SubHal contract)
static constexpr int32_t kHandleVirtNonUiWake    = 0x000b0001;
static constexpr int32_t kHandleVirtNonUiNonWake = 0x000b0002;
static constexpr int32_t kHandleVirtAodWake      = 0x000b0003;
static constexpr int32_t kHandleVirtPutUpWake    = 0x000b0004;

// Non-trivial destructors ensure AArch64 AAPCS indirect result via x8 and
// indirect by-value parameter passing, matching platform libc++ / HIDL types.
struct HidlReturnVoid {
    uint8_t status[32];
    uint8_t checkedStatus;
    uint8_t pad[7];
    HidlReturnVoid() {
        memset(this, 0, sizeof(*this));
        checkedStatus = 1;
    }
    ~HidlReturnVoid() {}
};
static_assert(sizeof(HidlReturnVoid) == 40, "Return<void> size");

struct HidlReturnBool {
    uint8_t status[32];
    uint8_t checkedStatus;
    uint8_t val;
    uint8_t pad[6];
    HidlReturnBool(bool v = false) {
        memset(this, 0, sizeof(*this));
        checkedStatus = 1;
        val = v ? 1 : 0;
    }
    ~HidlReturnBool() {}
};
static_assert(sizeof(HidlReturnBool) == 40, "Return<bool> size");

struct HidlReturnResult {
    uint8_t status[32];
    uint8_t checkedStatus;
    uint8_t pad[3];
    int32_t val;
    HidlReturnResult(int32_t r = 0) {
        memset(this, 0, sizeof(*this));
        checkedStatus = 1;
        val = r;
    }
    ~HidlReturnResult() {}
};
static_assert(sizeof(HidlReturnResult) == 40, "Return<Result> size");

// Matches libc++ std::__1::string SSO layout on 64-bit little-endian Android.
struct LibcxxString {
    uint8_t size_x2;
    char data[23];
    LibcxxString() { memset(this, 0, sizeof(*this)); }
    explicit LibcxxString(const char *s) {
        memset(this, 0, sizeof(*this));
        size_t n = strlen(s);
        if (n > 22) n = 22;
        size_x2 = (uint8_t)(n << 1);
        memcpy(data, s, n);
        data[n] = '\0';
    }
    ~LibcxxString() {}
};
static_assert(sizeof(LibcxxString) == 24, "std::__1::string size");

// Matches android::hardware::hidl_string (16 bytes)
struct HidlString {
    const char *mBuffer;
    uint32_t mSize;
    uint8_t mOwnsBuffer;
    uint8_t pad[3];
};
static_assert(sizeof(HidlString) == 16, "hidl_string size");

// Matches android::hardware::hidl_vec<T> (16 bytes)
template <typename T>
struct HidlVec {
    T *mBuffer;
    uint32_t mSize;
    uint8_t mOwnsBuffer;
    uint8_t pad[3];
};
static_assert(sizeof(HidlVec<int32_t>) == 16, "hidl_vec size");

// Matches android::hardware::sensors::V2_1::SensorInfo (112 bytes = 0x70)
struct SensorInfo21 {
    int32_t sensorHandle;        // +0x00
    int32_t pad0;                // +0x04
    HidlString name;             // +0x08
    HidlString vendor;           // +0x18
    int32_t version;             // +0x28
    int32_t type;                // +0x2c
    HidlString typeAsString;     // +0x30
    float maxRange;              // +0x40
    float resolution;            // +0x44
    float power;                 // +0x48
    int32_t minDelay;            // +0x4c
    uint32_t fifoReservedCount;  // +0x50
    uint32_t fifoMaxCount;       // +0x54
    HidlString requiredPerm;     // +0x58
    int32_t maxDelay;            // +0x68
    uint32_t flags;              // +0x6c
};
static_assert(sizeof(SensorInfo21) == 0x70, "V2_1::SensorInfo size");
static_assert(offsetof(SensorInfo21, name) == 0x08, "SensorInfo.name");
static_assert(offsetof(SensorInfo21, vendor) == 0x18, "SensorInfo.vendor");
static_assert(offsetof(SensorInfo21, type) == 0x2c, "SensorInfo.type");
static_assert(offsetof(SensorInfo21, typeAsString) == 0x30, "SensorInfo.typeAsString");
static_assert(offsetof(SensorInfo21, maxRange) == 0x40, "SensorInfo.maxRange");
static_assert(offsetof(SensorInfo21, requiredPerm) == 0x58, "SensorInfo.requiredPerm");
static_assert(offsetof(SensorInfo21, flags) == 0x6c, "SensorInfo.flags");

// Matches android::hardware::sensors::V2_1::Event (80 bytes = 0x50)
struct Event21 {
    int64_t timestamp;           // +0x00
    int32_t sensorHandle;        // +0x08
    int32_t sensorType;          // +0x0c
    union {
        float data[16];
        uint32_t metaWhat;
        uint8_t raw[64];
    } u;                         // +0x10..+0x4f
};
static_assert(sizeof(Event21) == 0x50, "V2_1::Event size");
static_assert(offsetof(Event21, sensorHandle) == 0x08, "Event.sensorHandle");
static_assert(offsetof(Event21, sensorType) == 0x0c, "Event.sensorType");
static_assert(offsetof(Event21, u) == 0x10, "Event.u");

// Matches libc++ std::__1::vector<V2_1::Event> (24 bytes)
struct EventVec {
    Event21 *begin;
    Event21 *end;
    Event21 *cap;
};
static_assert(sizeof(EventVec) == 24, "std::vector<Event21> size");

// Matches libc++ std::__1::function<...> (48 bytes; __f_ at offset +0x20,
// operator() at vtable slot +0x30 verified in sensors.ssc.so 0x5c008..0x5c01c).
struct LibcxxFunction {
    alignas(16) uint8_t storage[32]; // +0x00..+0x1f
    void *f;                         // +0x20
    uint64_t pad;                    // +0x28
    LibcxxFunction() { memset(this, 0, sizeof(*this)); }
    ~LibcxxFunction() {}
};
static_assert(sizeof(LibcxxFunction) == 48, "std::__1::function size");
static_assert(offsetof(LibcxxFunction, f) == 0x20, "std::__1::function::__f_");

// Matches android::sp<T> (8 bytes)
template <typename T>
struct AndroidSp {
    T *ptr;
    AndroidSp() : ptr(nullptr) {}
    explicit AndroidSp(T *p) : ptr(p) {}
    ~AndroidSp() {}
};
static_assert(sizeof(AndroidSp<void>) == 8, "android::sp size");

// Platform symbols from libutils.so, libhidlbase.so, and
// android.hardware.sensors@2.0-ScopedWakelock.so
extern "C" {
void _ZN7android7RefBaseC2Ev(void *self);
void _ZN7android7RefBaseD2Ev(void *self);
void _ZN7android7RefBase10onFirstRefEv(void *self);
void _ZN7android7RefBase15onLastStrongRefEPKv(void *self, const void *id);
bool _ZN7android7RefBase20onIncStrongAttemptedEjPKv(void *self, uint32_t flags, const void *id);
void _ZN7android7RefBase13onLastWeakRefEPKv(void *self, const void *id);
void _ZNK7android7RefBase9incStrongEPKv(const void *self, const void *id);
void _ZNK7android7RefBase9decStrongEPKv(const void *self, const void *id);

void _ZN7android8hardware11hidl_stringC1Ev(HidlString *self);
void _ZN7android8hardware11hidl_stringC1EPKc(HidlString *self, const char *s);
void _ZN7android8hardware11hidl_stringD1Ev(HidlString *self);
void _ZN7android8hardware11hidl_string13setToExternalEPKcm(HidlString *self, const char *data, size_t size);

void _ZN7android8hardware7sensors4V2_014implementation14ScopedWakelockC1EOS4_(void *self, void *other);
void _ZN7android8hardware7sensors4V2_014implementation14ScopedWakelockD1Ev(void *self);
}

// Matches V2_0::implementation::ScopedWakelock (32 bytes)
struct ScopedWakelock {
    alignas(8) uint8_t raw[32];
    ScopedWakelock() { memset(raw, 0, sizeof(raw)); }
    ScopedWakelock(ScopedWakelock &&other) noexcept {
        memset(raw, 0, sizeof(raw));
        _ZN7android8hardware7sensors4V2_014implementation14ScopedWakelockC1EOS4_(this, &other);
    }
    ScopedWakelock(const ScopedWakelock &) = delete;
    ScopedWakelock &operator=(const ScopedWakelock &) = delete;
    ~ScopedWakelock() {
        _ZN7android8hardware7sensors4V2_014implementation14ScopedWakelockD1Ev(this);
    }
};
static_assert(sizeof(ScopedWakelock) == 32, "ScopedWakelock size");

// Placement new without <new> header (since -nostdlib++)
inline void *operator new(size_t, void *p) noexcept { return p; }

// Matches android::RefBase (16 bytes: vptr + weakref_impl* mRefs)
class AndroidRefBase {
public:
    AndroidRefBase() : mRefs(nullptr) {
        _ZN7android7RefBaseC2Ev(this);
    }
    virtual ~AndroidRefBase() {
        _ZN7android7RefBaseD2Ev(this);
    }
    virtual void onFirstRef() {
        _ZN7android7RefBase10onFirstRefEv(this);
    }
    virtual void onLastStrongRef(const void *id) {
        _ZN7android7RefBase15onLastStrongRefEPKv(this, id);
    }
    virtual bool onIncStrongAttempted(uint32_t flags, const void *id) {
        return _ZN7android7RefBase20onIncStrongAttemptedEjPKv(this, flags, id);
    }
    virtual void onLastWeakRef(const void *id) {
        _ZN7android7RefBase13onLastWeakRefEPKv(this, id);
    }
    void incStrong(const void *id) const {
        _ZNK7android7RefBase9incStrongEPKv(this, id);
    }
    void decStrong(const void *id) const {
        _ZNK7android7RefBase9decStrongEPKv(this, id);
    }
    static void operator delete(void *p) noexcept {
        free(p);
    }

protected:
    void *mRefs;
};
static_assert(sizeof(AndroidRefBase) == 16, "android::RefBase size");

// Matches android::hidl::base::V1_0::IBase virtual slot layout (+0x00..+0x60)
// Inherits virtually from AndroidRefBase so vptr[-3] (-0x18) holds exact vbase offset.
class HidlIBase : virtual public AndroidRefBase {
public:
    virtual bool isRemote() const { return false; }                                              // +0x00
    virtual HidlReturnVoid interfaceChain(LibcxxFunction cb) = 0;                                // +0x08
    virtual HidlReturnVoid debug(const void *fd, const void *options) = 0;                       // +0x10
    virtual HidlReturnVoid interfaceDescriptor(LibcxxFunction cb) = 0;                           // +0x18
    virtual HidlReturnVoid getHashChain(LibcxxFunction cb) = 0;                                  // +0x20
    virtual HidlReturnVoid setHALInstrumentation() = 0;                                          // +0x28
    virtual HidlReturnBool linkToDeath(const void *recipient, uint64_t cookie) = 0;              // +0x30
    virtual HidlReturnVoid ping() = 0;                                                           // +0x38
    virtual HidlReturnVoid getDebugInfo(LibcxxFunction cb) = 0;                                  // +0x40
    virtual HidlReturnVoid notifySyspropsChanged() = 0;                                          // +0x48
    virtual HidlReturnBool unlinkToDeath(const void *recipient) = 0;                             // +0x50
    virtual ~HidlIBase() {}                                                                      // +0x58, +0x60
};

// Matches V2_1::implementation::IHalProxyCallback (+0x68..+0x88)
class IHalProxyCallback21 : public HidlIBase {
public:
    virtual HidlReturnVoid onDynamicSensorsConnected(const void *sensorInfos) = 0;               // +0x68
    virtual HidlReturnVoid onDynamicSensorsDisconnected(const void *sensorHandles) = 0;          // +0x70
    virtual HidlReturnVoid onDynamicSensorsConnected_2_1(const void *sensorInfos) = 0;           // +0x78
    virtual void postEvents(const EventVec &events, ScopedWakelock wakelock) = 0;                // +0x80
    virtual ScopedWakelock createScopedWakelock(bool lock) = 0;                                  // +0x88
};

// Matches V2_1::implementation::ISensorsSubHal (+0x68..+0xd8)
class ISensorsSubHal21 : public HidlIBase {
public:
    virtual HidlReturnVoid getSensorsList(LibcxxFunction cb) = 0;                                // +0x68
    virtual HidlReturnResult setOperationMode(int32_t mode) = 0;                                 // +0x70
    virtual HidlReturnResult activate(int32_t sensorHandle, bool enabled) = 0;                   // +0x78
    virtual HidlReturnResult initialize_v20(const void *a, const void *b, const void *c) = 0;    // +0x80
    virtual HidlReturnResult batch(int32_t sensorHandle, int64_t periodNs, int64_t latNs) = 0;   // +0x88
    virtual HidlReturnResult flush(int32_t sensorHandle) = 0;                                    // +0x90
    virtual HidlReturnResult injectSensorData(const void *event) = 0;                            // +0x98
    virtual HidlReturnVoid registerDirectChannel(const void *mem, LibcxxFunction cb) = 0;        // +0xa0
    virtual HidlReturnResult unregisterDirectChannel(int32_t channelHandle) = 0;                 // +0xa8
    virtual HidlReturnVoid configDirectReport(int32_t sensorHandle, int32_t channelHandle,
                                              int32_t rate, LibcxxFunction cb) = 0;              // +0xb0
    virtual HidlReturnVoid getSensorsList_2_1(LibcxxFunction cb) = 0;                            // +0xb8
    virtual HidlReturnResult initialize_2_1(const void *a, const void *b, const void *c) = 0;    // +0xc0
    virtual HidlReturnResult injectSensorData_2_1(const Event21 &event) = 0;                     // +0xc8
    virtual LibcxxString getName() = 0;                                                          // +0xd0
    virtual HidlReturnResult initialize(const AndroidSp<IHalProxyCallback21> &cb) = 0;           // +0xd8
};

// Raw vtable call helper (forwards untouched arguments including non-trivial
// LibcxxFunction pointers without invoking NDK libc++ copy/destroy semantics).
static inline void **vtableOf(void *obj) {
    return *reinterpret_cast<void ***>(obj);
}

static inline void refBaseIncStrong(void *hidlObj, const void *id) {
    if (!hidlObj) return;
    int64_t vbaseOff = *reinterpret_cast<int64_t *>(reinterpret_cast<uint8_t *>(vtableOf(hidlObj)) - 0x18);
    void *rb = reinterpret_cast<uint8_t *>(hidlObj) + vbaseOff;
    _ZNK7android7RefBase9incStrongEPKv(rb, id);
}

static inline void refBaseDecStrong(void *hidlObj, const void *id) {
    if (!hidlObj) return;
    int64_t vbaseOff = *reinterpret_cast<int64_t *>(reinterpret_cast<uint8_t *>(vtableOf(hidlObj)) - 0x18);
    void *rb = reinterpret_cast<uint8_t *>(hidlObj) + vbaseOff;
    _ZNK7android7RefBase9decStrongEPKv(rb, id);
}

static inline int64_t nowBoottimeNs() {
    struct timespec ts{};
    clock_gettime(CLOCK_BOOTTIME, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
}

// ============================================================================
// Minimal libc++ std::__1::function<void(const HidlVec<SensorInfo21>&)> Glue
// ============================================================================
struct SensorListCollector {
    SensorInfo21 *items;
    uint32_t count;
};

struct CollectorFuncImpl {
    void **vptr;
    SensorListCollector *collector;
};

static void *funcNoopClone(void *self) { return self; }
static void funcNoopCloneTo(void *, void *) {}
static void funcNoopDestroy(void *) {}

static void funcCollectSensorList(void *selfVoid, const HidlVec<SensorInfo21> *vec) {
    CollectorFuncImpl *self = reinterpret_cast<CollectorFuncImpl *>(selfVoid);
    if (!self || !self->collector || !vec || !vec->mBuffer || vec->mSize == 0) {
        return;
    }
    SensorListCollector *c = self->collector;
    c->items = reinterpret_cast<SensorInfo21 *>(calloc(vec->mSize, sizeof(SensorInfo21)));
    if (!c->items) {
        c->count = 0;
        return;
    }
    c->count = vec->mSize;
    for (uint32_t i = 0; i < vec->mSize; i++) {
        const SensorInfo21 &src = vec->mBuffer[i];
        SensorInfo21 &dst = c->items[i];
        memcpy(&dst, &src, sizeof(SensorInfo21));
        // Deep-copy hidl_strings so they outlive sensors.ssc.so's temporary hidl_vec.
        memset(&dst.name, 0, sizeof(dst.name));
        memset(&dst.vendor, 0, sizeof(dst.vendor));
        memset(&dst.typeAsString, 0, sizeof(dst.typeAsString));
        memset(&dst.requiredPerm, 0, sizeof(dst.requiredPerm));
        _ZN7android8hardware11hidl_stringC1EPKc(&dst.name, src.name.mBuffer ? src.name.mBuffer : "");
        _ZN7android8hardware11hidl_stringC1EPKc(&dst.vendor, src.vendor.mBuffer ? src.vendor.mBuffer : "");
        _ZN7android8hardware11hidl_stringC1EPKc(&dst.typeAsString, src.typeAsString.mBuffer ? src.typeAsString.mBuffer : "");
        _ZN7android8hardware11hidl_stringC1EPKc(&dst.requiredPerm, src.requiredPerm.mBuffer ? src.requiredPerm.mBuffer : "");
    }
}

// libc++ __function::__base vtable slots:
//  +0x00 __clone()
//  +0x08 __clone(__base*)
//  +0x10 destroy()
//  +0x18 destroy_deallocate()
//  +0x20 ~__base() D1
//  +0x28 ~__base() D0
//  +0x30 operator()(Arg)
static void *gCollectorFuncVtable[7] = {
    reinterpret_cast<void *>(&funcNoopClone),
    reinterpret_cast<void *>(&funcNoopCloneTo),
    reinterpret_cast<void *>(&funcNoopDestroy),
    reinterpret_cast<void *>(&funcNoopDestroy),
    reinterpret_cast<void *>(&funcNoopDestroy),
    reinterpret_cast<void *>(&funcNoopDestroy),
    reinterpret_cast<void *>(&funcCollectSensorList),
};

static inline void invokeSensorListCallback(const LibcxxFunction &cb,
                                            const HidlVec<SensorInfo21> *vec) {
    if (!cb.f) return;
    using Fn = void (*)(void *, const HidlVec<SensorInfo21> *);
    void **vt = vtableOf(cb.f);
    Fn fn = reinterpret_cast<Fn>(vt[6]); // offset +0x30
    fn(cb.f, vec);
}

static void initStaticSensorInfo(SensorInfo21 &dst,
                                 int32_t handle,
                                 const char *name,
                                 const char *vendor,
                                 int32_t type,
                                 const char *typeStr,
                                 float maxRange,
                                 float resolution,
                                 float power,
                                 int32_t minDelay,
                                 uint32_t flags) {
    memset(&dst, 0, sizeof(dst));
    dst.sensorHandle = handle;
    _ZN7android8hardware11hidl_stringC1EPKc(&dst.name, name);
    _ZN7android8hardware11hidl_stringC1EPKc(&dst.vendor, vendor);
    dst.version = 1;
    dst.type = type;
    _ZN7android8hardware11hidl_stringC1EPKc(&dst.typeAsString, typeStr);
    dst.maxRange = maxRange;
    dst.resolution = resolution;
    dst.power = power;
    dst.minDelay = minDelay;
    dst.fifoReservedCount = 0;
    dst.fifoMaxCount = 0;
    _ZN7android8hardware11hidl_stringC1EPKc(&dst.requiredPerm, "");
    dst.maxDelay = 0;
    dst.flags = flags;
}

static void destroySensorInfoStrings(SensorInfo21 &info) {
    _ZN7android8hardware11hidl_stringD1Ev(&info.name);
    _ZN7android8hardware11hidl_stringD1Ev(&info.vendor);
    _ZN7android8hardware11hidl_stringD1Ev(&info.typeAsString);
    _ZN7android8hardware11hidl_stringD1Ev(&info.requiredPerm);
}

// ============================================================================
// Async Event Queue (Decouples activate()/flush() synthetic posts from HalProxy)
// ============================================================================
struct QueuedEvent {
    Event21 ev;
    bool wakeup;
};

static constexpr size_t kAsyncQueueCap = 64;

struct AsyncEventQueue {
    pthread_mutex_t lock;
    pthread_cond_t cond;
    QueuedEvent ring[kAsyncQueueCap];
    size_t head;
    size_t tail;
    size_t count;
    bool started;
    pthread_t tid;
};

// ============================================================================
// Underlying Hardware Sensor Tracking & Virtual Sensor State Machine
// ============================================================================
enum HwSlot {
    HW_PROX_WAKE    = 0, // stk3376x Proximity Sensor Wakeup
    HW_PROX_NONWAKE = 1, // stk3376x Proximity Sensor Non-wakeup
    HW_LIGHT        = 2, // stk3376x Ambient Light Sensor Non-wakeup
    HW_RAISE_WAKE   = 3, // uup raise_wakeup (65539)
    HW_SLOT_COUNT   = 4,
};

struct HwSensorState {
    int32_t handle;
    float maxRange;
    bool isWakeup;
    bool fwActive;
    int32_t virtRefCount;
    bool realActive;
    int64_t fwPeriodNs;
    int64_t fwLatencyNs;
    int64_t virtPeriodNs;
    int64_t virtLatencyNs;
    bool hasLastEvent;
    Event21 lastEvent;
};

// Quantized AOD state matching MiuiDozeScreenBrightnessController$4:
//   2 = Prox NEAR (immediate AOD off)
//   3 = Dark ambient (uncovered, 5-min off timeout)
//   4 = Bright ambient (uncovered, high AOD brightness)
//   5 = Dim/Normal ambient (uncovered, low AOD brightness)
static constexpr int32_t kAodStateUnknown = 0;
static constexpr int32_t kAodStateNear    = 2;
static constexpr int32_t kAodStateDark    = 3;
static constexpr int32_t kAodStateBright  = 4;
static constexpr int32_t kAodStateNormal  = 5;

// Lux hysteresis thresholds (stk3376x lux readings)
static constexpr float kLuxDarkEnter   = 1.5f;
static constexpr float kLuxDarkExit    = 4.0f;
static constexpr float kLuxBrightEnter = 120.0f;
static constexpr float kLuxBrightExit  = 80.0f;

static constexpr int64_t kDefaultVirtPeriodNs = 200000000LL; // 200 ms

struct XiaomiSensorEngine {
    pthread_mutex_t lock;
    ISensorsSubHal21 *realSubHal;
    IHalProxyCallback21 *realCb;

    HwSensorState hw[HW_SLOT_COUNT];

    // Virtual sensor activation state
    bool nonUiWakeActive;
    bool nonUiNonWakeActive;
    bool aodWakeActive;
    bool putUpWakeActive;

    // Cached physical measurements
    bool hasProxWake;
    bool proxWakeNear;
    bool hasProxNonWake;
    bool proxNonWakeNear;
    bool hasLux;
    float lastLux;

    // Last emitted virtual sensor values (for on-change deduplication)
    int32_t lastNonUiWakeVal;    // -1 = unset, 0 = far, 2 = near
    int32_t lastNonUiNonWakeVal; // -1 = unset, 0 = far, 2 = near
    int32_t lastAodState;        // 0 = unset, 2/3/4/5

    AsyncEventQueue asyncQ;
};

static XiaomiSensorEngine gEngine;

static void engineInit() {
    memset(&gEngine, 0, sizeof(gEngine));
    pthread_mutex_init(&gEngine.lock, nullptr);
    pthread_mutex_init(&gEngine.asyncQ.lock, nullptr);
    pthread_cond_init(&gEngine.asyncQ.cond, nullptr);

    for (int i = 0; i < HW_SLOT_COUNT; i++) {
        gEngine.hw[i].handle = -1;
        gEngine.hw[i].maxRange = 5.0f;
        gEngine.hw[i].fwPeriodNs = 0;
        gEngine.hw[i].fwLatencyNs = 0;
        gEngine.hw[i].virtPeriodNs = kDefaultVirtPeriodNs;
        gEngine.hw[i].virtLatencyNs = 0;
    }
    gEngine.hw[HW_PROX_WAKE].isWakeup = true;
    gEngine.hw[HW_RAISE_WAKE].isWakeup = true;

    gEngine.lastNonUiWakeVal = -1;
    gEngine.lastNonUiNonWakeVal = -1;
    gEngine.lastAodState = kAodStateUnknown;
}

static bool isProxNear(float distance, float maxRange) {
    float thresh = maxRange > 0.0f ? (maxRange * 0.8f) : 4.0f;
    if (thresh > 4.0f) thresh = 4.0f;
    if (thresh < 0.5f) thresh = 0.5f;
    return distance < thresh;
}

static int32_t computeAodLightState(float lux, int32_t prevState) {
    if (prevState == kAodStateDark) {
        if (lux < kLuxDarkExit) return kAodStateDark;
    } else {
        if (lux <= kLuxDarkEnter) return kAodStateDark;
    }
    if (prevState == kAodStateBright) {
        if (lux > kLuxBrightExit) return kAodStateBright;
    } else {
        if (lux >= kLuxBrightEnter) return kAodStateBright;
    }
    return kAodStateNormal;
}

static Event21 makeScalarEvent(int32_t handle, int32_t type, float val, int64_t tsNs) {
    Event21 ev{};
    memset(&ev, 0, sizeof(ev));
    ev.timestamp = tsNs;
    ev.sensorHandle = handle;
    ev.sensorType = type;
    ev.u.data[0] = val;
    return ev;
}

static Event21 makeFlushCompleteEvent(int32_t handle) {
    Event21 ev{};
    memset(&ev, 0, sizeof(ev));
    ev.timestamp = 0;
    ev.sensorHandle = handle;
    ev.sensorType = kTypeMetaData;
    ev.u.metaWhat = kMetaDataFlushComplete;
    return ev;
}

static void postSingleToRealCb(IHalProxyCallback21 *cb, const Event21 &ev, bool wakeup) {
    if (!cb) return;
    Event21 buf[1] = {ev};
    EventVec vec{buf, buf + 1, buf + 1};
    ScopedWakelock wl = cb->createScopedWakelock(wakeup);
    cb->postEvents(vec, static_cast<ScopedWakelock &&>(wl));
}

static void postBatchToRealCb(IHalProxyCallback21 *cb, Event21 *buf, size_t count, bool wakeup) {
    if (!cb || count == 0) return;
    EventVec vec{buf, buf + count, buf + count};
    ScopedWakelock wl = cb->createScopedWakelock(wakeup);
    cb->postEvents(vec, static_cast<ScopedWakelock &&>(wl));
}

static void *asyncWorkerMain(void *) {
    AsyncEventQueue &q = gEngine.asyncQ;
    for (;;) {
        QueuedEvent batch[16];
        size_t n = 0;

        pthread_mutex_lock(&q.lock);
        while (q.count == 0) {
            pthread_cond_wait(&q.cond, &q.lock);
        }
        while (q.count > 0 && n < 16) {
            batch[n++] = q.ring[q.head];
            q.head = (q.head + 1) % kAsyncQueueCap;
            q.count--;
        }
        pthread_mutex_unlock(&q.lock);

        pthread_mutex_lock(&gEngine.lock);
        IHalProxyCallback21 *cb = gEngine.realCb;
        if (cb) refBaseIncStrong(cb, &gEngine.asyncQ);
        pthread_mutex_unlock(&gEngine.lock);

        if (cb) {
            for (size_t i = 0; i < n; i++) {
                postSingleToRealCb(cb, batch[i].ev, batch[i].wakeup);
            }
            refBaseDecStrong(cb, &gEngine.asyncQ);
        }
    }
    return nullptr;
}

static void ensureAsyncWorkerStarted() {
    AsyncEventQueue &q = gEngine.asyncQ;
    pthread_mutex_lock(&q.lock);
    if (!q.started) {
        if (pthread_create(&q.tid, nullptr, asyncWorkerMain, nullptr) == 0) {
            pthread_detach(q.tid);
            q.started = true;
        } else {
            ALOGE("Failed to start async event worker: %s", strerror(errno));
        }
    }
    pthread_mutex_unlock(&q.lock);
}

static void enqueueAsyncEvent(const Event21 &ev, bool wakeup) {
    ensureAsyncWorkerStarted();
    AsyncEventQueue &q = gEngine.asyncQ;
    pthread_mutex_lock(&q.lock);
    if (q.count < kAsyncQueueCap) {
        q.ring[q.tail] = QueuedEvent{ev, wakeup};
        q.tail = (q.tail + 1) % kAsyncQueueCap;
        q.count++;
        pthread_cond_signal(&q.cond);
    } else {
        ALOGW("Async event queue full; dropping handle=0x%x", ev.sensorHandle);
    }
    pthread_mutex_unlock(&q.lock);
}

static int findHwSlotByHandleLocked(int32_t handle) {
    if (handle < 0) return -1;
    for (int i = 0; i < HW_SLOT_COUNT; i++) {
        if (gEngine.hw[i].handle == handle) return i;
    }
    return -1;
}

// Reconcile desired hardware batch/activate state outside gEngine.lock.
struct HwAction {
    int32_t handle;
    bool needBatch;
    int64_t periodNs;
    int64_t latencyNs;
    bool needActivate;
    bool activateVal;
};

static HwAction computeHwActionLocked(int slot) {
    HwAction act{};
    act.handle = gEngine.hw[slot].handle;
    if (act.handle < 0) return act;

    HwSensorState &s = gEngine.hw[slot];
    bool wantActive = s.fwActive || (s.virtRefCount > 0);
    if (wantActive) {
        int64_t p = s.virtPeriodNs;
        int64_t l = s.virtLatencyNs;
        if (s.fwActive && s.fwPeriodNs > 0) {
            if (s.virtRefCount == 0 || s.fwPeriodNs < p) p = s.fwPeriodNs;
            if (s.virtRefCount == 0 || s.fwLatencyNs < l) l = s.fwLatencyNs;
        } else if (s.fwActive && s.virtRefCount == 0) {
            p = s.fwPeriodNs;
            l = s.fwLatencyNs;
        }
        act.needBatch = (!s.realActive);
        act.periodNs = p;
        act.latencyNs = l;
    }
    if (wantActive != s.realActive) {
        act.needActivate = true;
        act.activateVal = wantActive;
        s.realActive = wantActive;
        if (!wantActive) {
            s.hasLastEvent = false;
            if (slot == HW_PROX_WAKE) {
                gEngine.hasProxWake = false;
            } else if (slot == HW_PROX_NONWAKE) {
                gEngine.hasProxNonWake = false;
            } else if (slot == HW_LIGHT) {
                gEngine.hasLux = false;
            }
        }
    }
    return act;
}

static int32_t applyHwActionUnlocked(const HwAction &act) {
    if (act.handle < 0 || !gEngine.realSubHal) return kResultOk;
    if (act.needBatch) {
        (void)gEngine.realSubHal->batch(act.handle, act.periodNs, act.latencyNs);
    }
    if (act.needActivate) {
        HidlReturnResult r = gEngine.realSubHal->activate(act.handle, act.activateVal);
        return r.val;
    }
    return kResultOk;
}

// ============================================================================
// ProxyCallback: Intercepts sensors.ssc.so -> HalProxyCallback events
// ============================================================================
class ProxyCallback : public IHalProxyCallback21 {
public:
    ProxyCallback() {}
    ~ProxyCallback() override {}

    bool isRemote() const override { return false; }

    HidlReturnVoid interfaceChain(LibcxxFunction cb) override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->interfaceChain(static_cast<LibcxxFunction &&>(cb)) : HidlReturnVoid();
    }
    HidlReturnVoid debug(const void *fd, const void *options) override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->debug(fd, options) : HidlReturnVoid();
    }
    HidlReturnVoid interfaceDescriptor(LibcxxFunction cb) override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->interfaceDescriptor(static_cast<LibcxxFunction &&>(cb)) : HidlReturnVoid();
    }
    HidlReturnVoid getHashChain(LibcxxFunction cb) override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->getHashChain(static_cast<LibcxxFunction &&>(cb)) : HidlReturnVoid();
    }
    HidlReturnVoid setHALInstrumentation() override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->setHALInstrumentation() : HidlReturnVoid();
    }
    HidlReturnBool linkToDeath(const void *recipient, uint64_t cookie) override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->linkToDeath(recipient, cookie) : HidlReturnBool(false);
    }
    HidlReturnVoid ping() override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->ping() : HidlReturnVoid();
    }
    HidlReturnVoid getDebugInfo(LibcxxFunction cb) override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->getDebugInfo(static_cast<LibcxxFunction &&>(cb)) : HidlReturnVoid();
    }
    HidlReturnVoid notifySyspropsChanged() override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->notifySyspropsChanged() : HidlReturnVoid();
    }
    HidlReturnBool unlinkToDeath(const void *recipient) override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->unlinkToDeath(recipient) : HidlReturnBool(false);
    }
    HidlReturnVoid onDynamicSensorsConnected(const void *sensorInfos) override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->onDynamicSensorsConnected(sensorInfos) : HidlReturnVoid();
    }
    HidlReturnVoid onDynamicSensorsDisconnected(const void *sensorHandles) override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->onDynamicSensorsDisconnected(sensorHandles) : HidlReturnVoid();
    }
    HidlReturnVoid onDynamicSensorsConnected_2_1(const void *sensorInfos) override {
        IHalProxyCallback21 *r = gEngine.realCb;
        return r ? r->onDynamicSensorsConnected_2_1(sensorInfos) : HidlReturnVoid();
    }

    void postEvents(const EventVec &events, ScopedWakelock wakelock) override {
        IHalProxyCallback21 *realCb = gEngine.realCb;
        if (!realCb) return;

        size_t inCount = (events.begin && events.end >= events.begin)
                             ? (size_t)(events.end - events.begin)
                             : 0;
        if (inCount == 0) {
            realCb->postEvents(events, static_cast<ScopedWakelock &&>(wakelock));
            return;
        }

        // Fast-path: check if any event in this batch belongs to a tracked hw slot.
        Event21 wakeSynth[16];
        size_t wakeSynthCount = 0;
        Event21 nonWakeSynth[16];
        size_t nonWakeSynthCount = 0;
        bool needFilter = false;

        pthread_mutex_lock(&gEngine.lock);
        for (size_t i = 0; i < inCount; i++) {
            const Event21 &ev = events.begin[i];
            int slot = findHwSlotByHandleLocked(ev.sensorHandle);
            if (slot < 0) continue;

            if (!gEngine.hw[slot].fwActive) {
                needFilter = true;
            }
            if (ev.sensorType == kTypeMetaData) {
                continue;
            }

            gEngine.hw[slot].hasLastEvent = true;
            gEngine.hw[slot].lastEvent = ev;

            if (slot == HW_PROX_WAKE) {
                bool near = isProxNear(ev.u.data[0], gEngine.hw[HW_PROX_WAKE].maxRange);
                bool prevHad = gEngine.hasProxWake;
                bool prevNear = gEngine.proxWakeNear;
                gEngine.hasProxWake = true;
                gEngine.proxWakeNear = near;

                if (gEngine.nonUiWakeActive) {
                    int32_t newVal = near ? 2 : 0;
                    if (newVal != gEngine.lastNonUiWakeVal && wakeSynthCount < 16) {
                        gEngine.lastNonUiWakeVal = newVal;
                        wakeSynth[wakeSynthCount++] = makeScalarEvent(
                            kHandleVirtNonUiWake, kTypeXiaomiNonUi, (float)newVal, ev.timestamp);
                        ALOGI("nonui(wake): %s (prox=%.1f)", near ? "NEAR(2)" : "FAR(0)", ev.u.data[0]);
                    }
                }
                if (gEngine.aodWakeActive) {
                    int32_t newAod = near
                        ? kAodStateNear
                        : (gEngine.hasLux ? computeAodLightState(gEngine.lastLux, gEngine.lastAodState)
                                          : kAodStateNormal);
                    if (newAod != gEngine.lastAodState && wakeSynthCount < 16) {
                        gEngine.lastAodState = newAod;
                        wakeSynth[wakeSynthCount++] = makeScalarEvent(
                            kHandleVirtAodWake, kTypeXiaomiAod, (float)newAod, ev.timestamp);
                        ALOGI("aod(wake): state=%d (prox=%.1f, lux=%.1f)",
                              newAod, ev.u.data[0], gEngine.hasLux ? gEngine.lastLux : -1.0f);
                    }
                }
                // On pocket exit (NEAR -> FAR), pulse PutUp=3 if active so FOD icon restores.
                if (gEngine.putUpWakeActive && prevHad && prevNear && !near && wakeSynthCount < 16) {
                    wakeSynth[wakeSynthCount++] = makeScalarEvent(
                        kHandleVirtPutUpWake, kTypeXiaomiPutUp, 3.0f, ev.timestamp);
                }
            } else if (slot == HW_PROX_NONWAKE) {
                bool near = isProxNear(ev.u.data[0], gEngine.hw[HW_PROX_NONWAKE].maxRange);
                gEngine.hasProxNonWake = true;
                gEngine.proxNonWakeNear = near;

                if (gEngine.nonUiNonWakeActive) {
                    int32_t newVal = near ? 2 : 0;
                    if (newVal != gEngine.lastNonUiNonWakeVal && nonWakeSynthCount < 16) {
                        gEngine.lastNonUiNonWakeVal = newVal;
                        nonWakeSynth[nonWakeSynthCount++] = makeScalarEvent(
                            kHandleVirtNonUiNonWake, kTypeXiaomiNonUi, (float)newVal, ev.timestamp);
                    }
                }
            } else if (slot == HW_LIGHT) {
                float lux = ev.u.data[0];
                gEngine.hasLux = true;
                gEngine.lastLux = lux;

                if (gEngine.aodWakeActive && (!gEngine.hasProxWake || !gEngine.proxWakeNear)) {
                    int32_t newAod = computeAodLightState(lux, gEngine.lastAodState);
                    if (newAod != gEngine.lastAodState && wakeSynthCount < 16) {
                        gEngine.lastAodState = newAod;
                        wakeSynth[wakeSynthCount++] = makeScalarEvent(
                            kHandleVirtAodWake, kTypeXiaomiAod, (float)newAod, ev.timestamp);
                        ALOGI("aod(wake): state=%d (lux=%.1f)", newAod, lux);
                    }
                }
            } else if (slot == HW_RAISE_WAKE) {
                if (gEngine.putUpWakeActive &&
                    (!gEngine.hasProxWake || !gEngine.proxWakeNear) &&
                    ev.u.data[0] > 0.5f && wakeSynthCount < 16) {
                    wakeSynth[wakeSynthCount++] = makeScalarEvent(
                        kHandleVirtPutUpWake, kTypeXiaomiPutUp, 3.0f, ev.timestamp);
                }
            }
        }

        // Build filtered hardware batch while still holding gEngine.lock if needed
        Event21 stackFwd[32];
        Event21 *heapFwd = nullptr;
        Event21 *fwdBuf = nullptr;
        size_t fwdCount = 0;

        if (needFilter) {
            if (inCount <= 32) {
                fwdBuf = stackFwd;
            } else {
                heapFwd = reinterpret_cast<Event21 *>(malloc(inCount * sizeof(Event21)));
                fwdBuf = heapFwd;
            }
            if (fwdBuf) {
                for (size_t i = 0; i < inCount; i++) {
                    const Event21 &ev = events.begin[i];
                    int slot = findHwSlotByHandleLocked(ev.sensorHandle);
                    if (slot < 0 || gEngine.hw[slot].fwActive) {
                        fwdBuf[fwdCount++] = ev;
                    }
                }
            }
        }
        pthread_mutex_unlock(&gEngine.lock);

        // Deliver hardware events using the original ScopedWakelock
        if (!needFilter) {
            realCb->postEvents(events, static_cast<ScopedWakelock &&>(wakelock));
        } else if (fwdBuf && fwdCount > 0) {
            EventVec fwdVec{fwdBuf, fwdBuf + fwdCount, fwdBuf + fwdCount};
            realCb->postEvents(fwdVec, static_cast<ScopedWakelock &&>(wakelock));
        }
        if (heapFwd) {
            free(heapFwd);
        }

        // Deliver synthesized virtual sensor events with matching wakelock semantics
        if (wakeSynthCount > 0) {
            postBatchToRealCb(realCb, wakeSynth, wakeSynthCount, true);
        }
        if (nonWakeSynthCount > 0) {
            postBatchToRealCb(realCb, nonWakeSynth, nonWakeSynthCount, false);
        }
    }

    ScopedWakelock createScopedWakelock(bool lock) override {
        return gEngine.realCb->createScopedWakelock(lock);
    }
};

// ============================================================================
// WrapperSubHal: MultiHAL 2.1 Sub-HAL exported as sensorsHalGetSubHal_2_1
// ============================================================================
class WrapperSubHal : public ISensorsSubHal21 {
public:
    WrapperSubHal() {}
    ~WrapperSubHal() override {}

    bool isRemote() const override { return false; }

    HidlReturnVoid interfaceChain(LibcxxFunction cb) override {
        return gEngine.realSubHal->interfaceChain(static_cast<LibcxxFunction &&>(cb));
    }
    HidlReturnVoid debug(const void *fd, const void *options) override {
        return gEngine.realSubHal->debug(fd, options);
    }
    HidlReturnVoid interfaceDescriptor(LibcxxFunction cb) override {
        return gEngine.realSubHal->interfaceDescriptor(static_cast<LibcxxFunction &&>(cb));
    }
    HidlReturnVoid getHashChain(LibcxxFunction cb) override {
        return gEngine.realSubHal->getHashChain(static_cast<LibcxxFunction &&>(cb));
    }
    HidlReturnVoid setHALInstrumentation() override {
        return gEngine.realSubHal->setHALInstrumentation();
    }
    HidlReturnBool linkToDeath(const void *recipient, uint64_t cookie) override {
        return gEngine.realSubHal->linkToDeath(recipient, cookie);
    }
    HidlReturnVoid ping() override {
        return gEngine.realSubHal->ping();
    }
    HidlReturnVoid getDebugInfo(LibcxxFunction cb) override {
        return gEngine.realSubHal->getDebugInfo(static_cast<LibcxxFunction &&>(cb));
    }
    HidlReturnVoid notifySyspropsChanged() override {
        return gEngine.realSubHal->notifySyspropsChanged();
    }
    HidlReturnBool unlinkToDeath(const void *recipient) override {
        return gEngine.realSubHal->unlinkToDeath(recipient);
    }

    HidlReturnVoid getSensorsList(LibcxxFunction) override {
        return HidlReturnVoid();
    }

    HidlReturnResult setOperationMode(int32_t mode) override {
        return gEngine.realSubHal->setOperationMode(mode);
    }

    HidlReturnResult activate(int32_t sensorHandle, bool enabled) override {
        if (sensorHandle == kHandleVirtNonUiWake ||
            sensorHandle == kHandleVirtNonUiNonWake ||
            sensorHandle == kHandleVirtAodWake ||
            sensorHandle == kHandleVirtPutUpWake) {
            return activateVirtual(sensorHandle, enabled);
        }

        HwAction act{};
        bool replayCached = false;
        Event21 cachedEv{};
        bool cachedWake = false;

        pthread_mutex_lock(&gEngine.lock);
        int slot = findHwSlotByHandleLocked(sensorHandle);
        if (slot >= 0) {
            bool wasFw = gEngine.hw[slot].fwActive;
            bool wasReal = gEngine.hw[slot].realActive;
            gEngine.hw[slot].fwActive = enabled;
            act = computeHwActionLocked(slot);
            if (enabled && !wasFw && wasReal && gEngine.hw[slot].hasLastEvent) {
                replayCached = true;
                cachedEv = gEngine.hw[slot].lastEvent;
                cachedEv.timestamp = nowBoottimeNs();
                cachedWake = gEngine.hw[slot].isWakeup;
            }
            pthread_mutex_unlock(&gEngine.lock);

            int32_t rc = applyHwActionUnlocked(act);
            if (rc == kResultOk && replayCached) {
                enqueueAsyncEvent(cachedEv, cachedWake);
            }
            return HidlReturnResult(rc);
        }
        pthread_mutex_unlock(&gEngine.lock);

        return gEngine.realSubHal->activate(sensorHandle, enabled);
    }

    HidlReturnResult initialize_v20(const void *, const void *, const void *) override {
        return HidlReturnResult(kResultInvalidOperation);
    }

    HidlReturnResult batch(int32_t sensorHandle, int64_t samplingPeriodNs,
                           int64_t maxReportLatencyNs) override {
        if (sensorHandle == kHandleVirtNonUiWake ||
            sensorHandle == kHandleVirtNonUiNonWake ||
            sensorHandle == kHandleVirtAodWake ||
            sensorHandle == kHandleVirtPutUpWake) {
            return HidlReturnResult(kResultOk);
        }

        pthread_mutex_lock(&gEngine.lock);
        int slot = findHwSlotByHandleLocked(sensorHandle);
        if (slot >= 0) {
            HwSensorState &s = gEngine.hw[slot];
            s.fwPeriodNs = samplingPeriodNs;
            s.fwLatencyNs = maxReportLatencyNs;
            int64_t effPeriod = samplingPeriodNs;
            int64_t effLat = maxReportLatencyNs;
            if (s.virtRefCount > 0) {
                if (effPeriod <= 0 || s.virtPeriodNs < effPeriod) effPeriod = s.virtPeriodNs;
                if (s.virtLatencyNs < effLat) effLat = s.virtLatencyNs;
            }
            pthread_mutex_unlock(&gEngine.lock);
            return gEngine.realSubHal->batch(sensorHandle, effPeriod, effLat);
        }
        pthread_mutex_unlock(&gEngine.lock);

        return gEngine.realSubHal->batch(sensorHandle, samplingPeriodNs, maxReportLatencyNs);
    }

    HidlReturnResult flush(int32_t sensorHandle) override {
        if (sensorHandle == kHandleVirtNonUiWake ||
            sensorHandle == kHandleVirtNonUiNonWake ||
            sensorHandle == kHandleVirtAodWake ||
            sensorHandle == kHandleVirtPutUpWake) {
            bool active = false;
            bool wakeup = true;
            pthread_mutex_lock(&gEngine.lock);
            if (sensorHandle == kHandleVirtNonUiWake) {
                active = gEngine.nonUiWakeActive;
                wakeup = true;
            } else if (sensorHandle == kHandleVirtNonUiNonWake) {
                active = gEngine.nonUiNonWakeActive;
                wakeup = false;
            } else if (sensorHandle == kHandleVirtAodWake) {
                active = gEngine.aodWakeActive;
                wakeup = true;
            } else if (sensorHandle == kHandleVirtPutUpWake) {
                active = gEngine.putUpWakeActive;
                wakeup = true;
            }
            pthread_mutex_unlock(&gEngine.lock);

            if (!active) {
                return HidlReturnResult(kResultBadValue);
            }
            enqueueAsyncEvent(makeFlushCompleteEvent(sensorHandle), wakeup);
            return HidlReturnResult(kResultOk);
        }

        return gEngine.realSubHal->flush(sensorHandle);
    }

    HidlReturnResult injectSensorData(const void *) override {
        return HidlReturnResult(kResultInvalidOperation);
    }

    HidlReturnVoid registerDirectChannel(const void *mem, LibcxxFunction cb) override {
        return gEngine.realSubHal->registerDirectChannel(mem, static_cast<LibcxxFunction &&>(cb));
    }

    HidlReturnResult unregisterDirectChannel(int32_t channelHandle) override {
        return gEngine.realSubHal->unregisterDirectChannel(channelHandle);
    }

    HidlReturnVoid configDirectReport(int32_t sensorHandle, int32_t channelHandle,
                                      int32_t rate, LibcxxFunction cb) override {
        return gEngine.realSubHal->configDirectReport(
            sensorHandle, channelHandle, rate, static_cast<LibcxxFunction &&>(cb));
    }

    HidlReturnVoid getSensorsList_2_1(LibcxxFunction cb) override {
        SensorListCollector collector{nullptr, 0};
        CollectorFuncImpl funcImpl{gCollectorFuncVtable, &collector};
        LibcxxFunction localCb;
        localCb.f = &funcImpl;

        (void)gEngine.realSubHal->getSensorsList_2_1(static_cast<LibcxxFunction &&>(localCb));

        // Discover underlying hardware handles by type + wakeup flag
        pthread_mutex_lock(&gEngine.lock);
        for (uint32_t i = 0; i < collector.count; i++) {
            const SensorInfo21 &s = collector.items[i];
            bool wake = (s.flags & kFlagWakeUp) != 0;
            if (s.type == kTypeProximity && wake && gEngine.hw[HW_PROX_WAKE].handle < 0) {
                gEngine.hw[HW_PROX_WAKE].handle = s.sensorHandle;
                gEngine.hw[HW_PROX_WAKE].maxRange = s.maxRange;
            } else if (s.type == kTypeProximity && !wake && gEngine.hw[HW_PROX_NONWAKE].handle < 0) {
                gEngine.hw[HW_PROX_NONWAKE].handle = s.sensorHandle;
                gEngine.hw[HW_PROX_NONWAKE].maxRange = s.maxRange;
            } else if (s.type == kTypeLight && !wake && gEngine.hw[HW_LIGHT].handle < 0) {
                gEngine.hw[HW_LIGHT].handle = s.sensorHandle;
                gEngine.hw[HW_LIGHT].maxRange = s.maxRange;
            } else if (s.type == kTypeRaiseUp && wake && gEngine.hw[HW_RAISE_WAKE].handle < 0) {
                gEngine.hw[HW_RAISE_WAKE].handle = s.sensorHandle;
                gEngine.hw[HW_RAISE_WAKE].maxRange = s.maxRange;
            }
        }
        bool hasProxWake    = gEngine.hw[HW_PROX_WAKE].handle >= 0;
        bool hasProxNonWake = gEngine.hw[HW_PROX_NONWAKE].handle >= 0;
        bool hasLight       = gEngine.hw[HW_LIGHT].handle >= 0;
        bool hasRaise       = gEngine.hw[HW_RAISE_WAKE].handle >= 0;
        ALOGI("Discovered hw sensors: prox_wake=0x%x prox_nw=0x%x light=0x%x raise=0x%x (total hw=%u)",
              gEngine.hw[HW_PROX_WAKE].handle,
              gEngine.hw[HW_PROX_NONWAKE].handle,
              gEngine.hw[HW_LIGHT].handle,
              gEngine.hw[HW_RAISE_WAKE].handle,
              collector.count);
        pthread_mutex_unlock(&gEngine.lock);

        uint32_t extra = 0;
        if (hasProxWake) extra++;              // nonui wakeup
        if (hasProxNonWake) extra++;           // nonui non-wakeup
        if (hasProxWake && hasLight) extra++;  // aod wakeup
        if (hasProxWake || hasRaise) extra++;  // putup wakeup

        uint32_t total = collector.count + extra;
        SensorInfo21 *combined = reinterpret_cast<SensorInfo21 *>(
            calloc(total > 0 ? total : 1, sizeof(SensorInfo21)));
        if (!combined) {
            ALOGE("OOM allocating combined sensor list (%u entries)", total);
            HidlVec<SensorInfo21> empty{nullptr, 0, 0, {0, 0, 0}};
            invokeSensorListCallback(cb, &empty);
            if (collector.items) {
                for (uint32_t i = 0; i < collector.count; i++) {
                    destroySensorInfoStrings(collector.items[i]);
                }
                free(collector.items);
            }
            return HidlReturnVoid();
        }

        // Move hardware entries into combined array
        for (uint32_t i = 0; i < collector.count; i++) {
            memcpy(&combined[i], &collector.items[i], sizeof(SensorInfo21));
        }
        free(collector.items);
        collector.items = nullptr;

        uint32_t idx = collector.count;
        if (hasProxWake) {
            initStaticSensorInfo(combined[idx++],
                                 kHandleVirtNonUiWake,
                                 "Xiaomi NonUI Sensor Wakeup",
                                 "Xiaomi",
                                 kTypeXiaomiNonUi,
                                 "xiaomi.sensor.nonui",
                                 2.0f, 1.0f, 0.1f, 0,
                                 kFlagOnChange | kFlagWakeUp);
        }
        if (hasProxNonWake) {
            initStaticSensorInfo(combined[idx++],
                                 kHandleVirtNonUiNonWake,
                                 "Xiaomi NonUI Sensor Non-wakeup",
                                 "Xiaomi",
                                 kTypeXiaomiNonUi,
                                 "xiaomi.sensor.nonui",
                                 2.0f, 1.0f, 0.1f, 0,
                                 kFlagOnChange);
        }
        if (hasProxWake && hasLight) {
            initStaticSensorInfo(combined[idx++],
                                 kHandleVirtAodWake,
                                 "Xiaomi AOD Sensor Wakeup",
                                 "Xiaomi",
                                 kTypeXiaomiAod,
                                 "xiaomi.sensor.aod",
                                 5.0f, 1.0f, 0.15f, 0,
                                 kFlagOnChange | kFlagWakeUp);
        }
        if (hasProxWake || hasRaise) {
            initStaticSensorInfo(combined[idx++],
                                 kHandleVirtPutUpWake,
                                 "Xiaomi PutUp Sensor Wakeup",
                                 "Xiaomi",
                                 kTypeXiaomiPutUp,
                                 "xiaomi.sensor.putup",
                                 3.0f, 1.0f, 0.1f, 0,
                                 kFlagOnChange | kFlagWakeUp);
        }

        HidlVec<SensorInfo21> outVec{combined, idx, /*mOwnsBuffer=*/0, {0, 0, 0}};
        invokeSensorListCallback(cb, &outVec);

        for (uint32_t i = 0; i < idx; i++) {
            destroySensorInfoStrings(combined[i]);
        }
        free(combined);
        return HidlReturnVoid();
    }

    HidlReturnResult initialize_2_1(const void *, const void *, const void *) override {
        return HidlReturnResult(kResultInvalidOperation);
    }

    HidlReturnResult injectSensorData_2_1(const Event21 &event) override {
        if (event.sensorHandle == kHandleVirtNonUiWake ||
            event.sensorHandle == kHandleVirtNonUiNonWake ||
            event.sensorHandle == kHandleVirtAodWake ||
            event.sensorHandle == kHandleVirtPutUpWake) {
            return HidlReturnResult(kResultInvalidOperation);
        }
        return gEngine.realSubHal->injectSensorData_2_1(event);
    }

    LibcxxString getName() override {
        return LibcxxString("m2392-Xiaomi-SubHAL");
    }

    HidlReturnResult initialize(const AndroidSp<IHalProxyCallback21> &cb) override {
        static ProxyCallback *sProxyCb = nullptr;
        if (!sProxyCb) {
            void *mem = calloc(1, sizeof(ProxyCallback));
            sProxyCb = new (mem) ProxyCallback();
            // Pin refcount permanently so sensors.ssc.so can safely incStrong/decStrong.
            sProxyCb->incStrong(&sProxyCb);
        }

        pthread_mutex_lock(&gEngine.lock);
        IHalProxyCallback21 *oldCb = gEngine.realCb;
        IHalProxyCallback21 *newCb = cb.ptr;
        if (newCb) refBaseIncStrong(newCb, &gEngine);
        gEngine.realCb = newCb;
        if (oldCb) refBaseDecStrong(oldCb, &gEngine);
        pthread_mutex_unlock(&gEngine.lock);

        ensureAsyncWorkerStarted();
        ALOGI("Initializing real sensors.ssc.so with ProxyCallback (%p -> %p)", sProxyCb, newCb);

        AndroidSp<IHalProxyCallback21> proxySp(sProxyCb);
        return gEngine.realSubHal->initialize(proxySp);
    }

private:
    HidlReturnResult activateVirtual(int32_t handle, bool enabled) {
        HwAction acts[2]{};
        int actCount = 0;
        bool emitInitial = false;
        Event21 initEv{};
        bool initWake = true;

        pthread_mutex_lock(&gEngine.lock);
        if (handle == kHandleVirtNonUiWake) {
            if (gEngine.nonUiWakeActive != enabled) {
                gEngine.nonUiWakeActive = enabled;
                gEngine.lastNonUiWakeVal = -1;
                if (gEngine.hw[HW_PROX_WAKE].handle >= 0) {
                    gEngine.hw[HW_PROX_WAKE].virtRefCount += enabled ? 1 : -1;
                    acts[actCount++] = computeHwActionLocked(HW_PROX_WAKE);
                }
                if (enabled && gEngine.hasProxWake) {
                    int32_t val = gEngine.proxWakeNear ? 2 : 0;
                    gEngine.lastNonUiWakeVal = val;
                    emitInitial = true;
                    initEv = makeScalarEvent(handle, kTypeXiaomiNonUi, (float)val, nowBoottimeNs());
                    initWake = true;
                }
            }
        } else if (handle == kHandleVirtNonUiNonWake) {
            if (gEngine.nonUiNonWakeActive != enabled) {
                gEngine.nonUiNonWakeActive = enabled;
                gEngine.lastNonUiNonWakeVal = -1;
                if (gEngine.hw[HW_PROX_NONWAKE].handle >= 0) {
                    gEngine.hw[HW_PROX_NONWAKE].virtRefCount += enabled ? 1 : -1;
                    acts[actCount++] = computeHwActionLocked(HW_PROX_NONWAKE);
                }
                if (enabled && gEngine.hasProxNonWake) {
                    int32_t val = gEngine.proxNonWakeNear ? 2 : 0;
                    gEngine.lastNonUiNonWakeVal = val;
                    emitInitial = true;
                    initEv = makeScalarEvent(handle, kTypeXiaomiNonUi, (float)val, nowBoottimeNs());
                    initWake = false;
                }
            }
        } else if (handle == kHandleVirtAodWake) {
            if (gEngine.aodWakeActive != enabled) {
                gEngine.aodWakeActive = enabled;
                gEngine.lastAodState = kAodStateUnknown;
                if (gEngine.hw[HW_PROX_WAKE].handle >= 0) {
                    gEngine.hw[HW_PROX_WAKE].virtRefCount += enabled ? 1 : -1;
                    acts[actCount++] = computeHwActionLocked(HW_PROX_WAKE);
                }
                if (gEngine.hw[HW_LIGHT].handle >= 0) {
                    gEngine.hw[HW_LIGHT].virtRefCount += enabled ? 1 : -1;
                    acts[actCount++] = computeHwActionLocked(HW_LIGHT);
                }
                if (enabled && gEngine.hasProxWake) {
                    if (gEngine.proxWakeNear) {
                        gEngine.lastAodState = kAodStateNear;
                        emitInitial = true;
                        initEv = makeScalarEvent(handle, kTypeXiaomiAod, (float)kAodStateNear, nowBoottimeNs());
                        initWake = true;
                    } else if (gEngine.hasLux) {
                        int32_t st = computeAodLightState(gEngine.lastLux, kAodStateUnknown);
                        gEngine.lastAodState = st;
                        emitInitial = true;
                        initEv = makeScalarEvent(handle, kTypeXiaomiAod, (float)st, nowBoottimeNs());
                        initWake = true;
                    }
                }
            }
        } else if (handle == kHandleVirtPutUpWake) {
            if (gEngine.putUpWakeActive != enabled) {
                gEngine.putUpWakeActive = enabled;
                if (gEngine.hw[HW_RAISE_WAKE].handle >= 0) {
                    gEngine.hw[HW_RAISE_WAKE].virtRefCount += enabled ? 1 : -1;
                    acts[actCount++] = computeHwActionLocked(HW_RAISE_WAKE);
                }
                if (enabled) {
                    // Mark device as moving initially so MiuiGxzwIconView restores
                    // the FOD icon cleanly after exiting pocket NonUI mode.
                    emitInitial = true;
                    initEv = makeScalarEvent(handle, kTypeXiaomiPutUp, 1.0f, nowBoottimeNs());
                    initWake = true;
                }
            }
        }
        pthread_mutex_unlock(&gEngine.lock);

        int32_t rc = kResultOk;
        for (int i = 0; i < actCount; i++) {
            int32_t r = applyHwActionUnlocked(acts[i]);
            if (r != kResultOk) rc = r;
        }
        if (emitInitial) {
            enqueueAsyncEvent(initEv, initWake);
        }
        return HidlReturnResult(rc);
    }
};

// ============================================================================
// MultiHAL 2.1 Sub-HAL Entrypoint
// ============================================================================
extern "C" __attribute__((visibility("default")))
ISensorsSubHal21 *sensorsHalGetSubHal_2_1(uint32_t *version) {
    static pthread_mutex_t sInitLock = PTHREAD_MUTEX_INITIALIZER;
    static WrapperSubHal *sWrapper = nullptr;

    pthread_mutex_lock(&sInitLock);
    if (!sWrapper) {
        engineInit();

        void *dl = dlopen("/vendor/lib64/sensors.ssc.so", RTLD_NOW | RTLD_LOCAL);
        if (!dl) {
            ALOGE("dlopen(/vendor/lib64/sensors.ssc.so) failed: %s", dlerror());
            pthread_mutex_unlock(&sInitLock);
            return nullptr;
        }
        using GetSubHalFn = ISensorsSubHal21 *(*)(uint32_t *);
        GetSubHalFn getReal = reinterpret_cast<GetSubHalFn>(dlsym(dl, "sensorsHalGetSubHal_2_1"));
        if (!getReal) {
            ALOGE("dlsym(sensorsHalGetSubHal_2_1) in sensors.ssc.so failed: %s", dlerror());
            pthread_mutex_unlock(&sInitLock);
            return nullptr;
        }

        uint32_t realVer = 0;
        ISensorsSubHal21 *realSubHal = getReal(&realVer);
        if (!realSubHal || realVer != kSubHal21Version) {
            ALOGE("sensors.ssc.so returned invalid subhal=%p ver=0x%x", realSubHal, realVer);
            pthread_mutex_unlock(&sInitLock);
            return nullptr;
        }
        gEngine.realSubHal = realSubHal;

        void *mem = calloc(1, sizeof(WrapperSubHal));
        sWrapper = new (mem) WrapperSubHal();
        sWrapper->incStrong(&sWrapper);
        ALOGI("Loaded m2392 Xiaomi MultiHAL 2.1 wrapper (realSubHal=%p, wrapper=%p)",
              realSubHal, sWrapper);
    }
    pthread_mutex_unlock(&sInitLock);

    if (version) {
        *version = kSubHal21Version;
    }
    return sWrapper;
}
