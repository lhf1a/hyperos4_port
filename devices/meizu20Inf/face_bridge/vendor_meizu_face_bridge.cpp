// SPDX-License-Identifier: Apache-2.0
//
// Meizu 20 INFINITY (m2392, SenseTime QSEE TA stapp64 + Front Camera "1")
// Native AIDL android.hardware.biometrics.face.IFace/default (V3) HAL Bridge
//
// Exposes standard AOSP AIDL IFace/ISession (V3) directly to HyperOS 4
// FaceService, Settings (MiuiNormalCameraMultiFaceInput), and MiuiSystemUI
// (MiuiFaceUnlockManager):
//   - QSEECom (/vendor/lib64/libQSEEComAPI.so) -> /vendor/firmware/stapp64
//   - DMA-BUF (/dev/dma_heap/qcom,qseecom) for zero-copy frame handoff to TEE
//   - Vendor Camera2 NDK (/vendor/lib64/libcamera2ndk_vendor.so) +
//     AImageReader (libmediandk.so) on front camera "1" (640x480 YUV_420_888
//     packed as NV21 format=7, orientation=8/ROT270), simultaneously feeding
//     Settings' preview Surface NativeHandle during enrollment.

#include <android/binder_ibinder.h>
#include <android/binder_parcel.h>
#include <android/binder_status.h>
#include <android/log.h>

#include <camera/NdkCameraCaptureSession.h>
#include <camera/NdkCameraDevice.h>
#include <camera/NdkCameraError.h>
#include <camera/NdkCameraManager.h>
#include <camera/NdkCaptureRequest.h>
#include <media/NdkImage.h>
#include <media/NdkImageReader.h>

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <linux/dma-heap.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/random.h>
#include <time.h>
#include <unistd.h>

#define LOG_TAG "MeizuFaceBridge"
#define ALOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define ALOGW(...) __android_log_print(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__)
#define ALOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

// ============================================================================
// Vendor NDK / LL-NDK Declarations
// ============================================================================
struct native_handle {
    int version;
    int numFds;
    int numInts;
    int data[0];
};
typedef struct native_handle native_handle_t;

extern "C" {
binder_status_t AServiceManager_addService(AIBinder *binder, const char *instance);
void ABinderProcess_setThreadPoolMaxThreadCount(uint32_t numThreads);
void ABinderProcess_startThreadPool(void);
void ABinderProcess_joinThreadPool(void);
void AIBinder_markVintfStability(AIBinder *binder);
media_status_t AImageReader_getWindowNativeHandle(AImageReader *reader, native_handle_t **handle);
}

// ============================================================================
// AIDL Constants (android.hardware.biometrics.face V3 & common V3)
// ============================================================================
static const char *kFaceDescriptor         = "android.hardware.biometrics.face.IFace";
static const char *kFaceInstance           = "android.hardware.biometrics.face.IFace/default";
static const char *kSessionDescriptor      = "android.hardware.biometrics.face.ISession";
static const char *kCallbackDescriptor     = "android.hardware.biometrics.face.ISessionCallback";
static const char *kCancelDescriptor       = "android.hardware.biometrics.common.ICancellationSignal";

static const int32_t kFaceInterfaceVersion = 3;
static const char *kFaceInterfaceHash      = "74b0b7cb149ee205b12cd2254d216725c6e5429c";
static const int32_t kCommonVersion        = 3;
static const char *kCommonHash             = "8a6cd86630181a4df6f20056259ec200ffe39209";

static const uint32_t kTxGetInterfaceVersion = 0x00ffffffu;
static const uint32_t kTxGetInterfaceHash    = 0x00fffffeu;

// IFace transactions
static const uint32_t kTxFaceGetSensorProps = 1;
static const uint32_t kTxFaceCreateSession  = 2;

// ISession transactions (V3)
static const uint32_t kTxSessGenerateChallenge            = 1;
static const uint32_t kTxSessRevokeChallenge              = 2;
static const uint32_t kTxSessGetEnrollmentConfig          = 3;
static const uint32_t kTxSessEnroll                       = 4;
static const uint32_t kTxSessAuthenticate                 = 5;
static const uint32_t kTxSessDetectInteraction            = 6;
static const uint32_t kTxSessEnumerateEnrollments         = 7;
static const uint32_t kTxSessRemoveEnrollments            = 8;
static const uint32_t kTxSessGetFeatures                  = 9;
static const uint32_t kTxSessSetFeature                   = 10;
static const uint32_t kTxSessGetAuthenticatorId           = 11;
static const uint32_t kTxSessInvalidateAuthenticatorId    = 12;
static const uint32_t kTxSessResetLockout                 = 13;
static const uint32_t kTxSessClose                        = 14;
static const uint32_t kTxSessAuthenticateWithContext      = 15;
static const uint32_t kTxSessEnrollWithContext            = 16;
static const uint32_t kTxSessDetectInteractionWithContext = 17;
static const uint32_t kTxSessOnContextChanged             = 18;

// ISessionCallback transactions (V3, all synchronous)
static const uint32_t kTxCbOnChallengeGenerated       = 1;
static const uint32_t kTxCbOnChallengeRevoked         = 2;
static const uint32_t kTxCbOnAuthenticationFrame      = 3;
static const uint32_t kTxCbOnEnrollmentFrame          = 4;
static const uint32_t kTxCbOnError                    = 5;
static const uint32_t kTxCbOnEnrollmentProgress       = 6;
static const uint32_t kTxCbOnAuthenticationSucceeded  = 7;
static const uint32_t kTxCbOnAuthenticationFailed     = 8;
static const uint32_t kTxCbOnLockoutCleared           = 11;
static const uint32_t kTxCbOnEnrollmentsEnumerated    = 13;
static const uint32_t kTxCbOnFeaturesRetrieved        = 14;
static const uint32_t kTxCbOnFeatureSet               = 15;
static const uint32_t kTxCbOnEnrollmentsRemoved       = 16;
static const uint32_t kTxCbOnAuthenticatorIdRetrieved = 17;
static const uint32_t kTxCbOnAuthenticatorIdInvalid   = 18;
static const uint32_t kTxCbOnSessionClosed            = 19;

// ICancellationSignal transaction (oneway)
static const uint32_t kTxCancel = 1;

// Biometric Face AIDL enums
static const int8_t kStrengthConvenience = 0;
static const int8_t kFaceSensorTypeRgb   = 1;

static const int8_t kErrorHwUnavailable   = 1;
static const int8_t kErrorUnableToProcess = 2;
static const int8_t kErrorTimeout         = 3;
static const int8_t kErrorNoSpace         = 4;
static const int8_t kErrorCanceled        = 5;

// AIDL android.hardware.biometrics.face.AcquiredInfo enum values
// (NOTE: AIDL enum is +1 relative to framework FACE_ACQUIRED_* because UNKNOWN=0, GOOD=1)
static const int8_t kAcqInsufficient = 2;  // -> FACE_ACQUIRED_INSUFFICIENT (1)
static const int8_t kAcqTooBright    = 3;  // -> FACE_ACQUIRED_TOO_BRIGHT (2)
static const int8_t kAcqTooDark      = 4;  // -> FACE_ACQUIRED_TOO_DARK (3)
static const int8_t kAcqTooClose     = 5;  // -> FACE_ACQUIRED_TOO_CLOSE (4)
static const int8_t kAcqTooFar       = 6;  // -> FACE_ACQUIRED_TOO_FAR (5)
static const int8_t kAcqTooHigh      = 7;  // -> FACE_ACQUIRED_TOO_HIGH (6)
static const int8_t kAcqTooLow       = 8;  // -> FACE_ACQUIRED_TOO_LOW (7)
static const int8_t kAcqTooRight     = 9;  // -> FACE_ACQUIRED_TOO_RIGHT (8)
static const int8_t kAcqTooLeft      = 10; // -> FACE_ACQUIRED_TOO_LEFT (9)
static const int8_t kAcqPoorGaze     = 11; // -> FACE_ACQUIRED_POOR_GAZE (10)
static const int8_t kAcqNotDetected  = 12; // -> FACE_ACQUIRED_NOT_DETECTED (11)
static const int8_t kAcqFaceObscured = 20; // -> FACE_ACQUIRED_FACE_OBSCURED (19)
static const int8_t kAcqVendor       = 23; // -> FACE_ACQUIRED_VENDOR (22)

// HyperOS Settings (NewMultiFaceEnrollFragment) vendor help codes
static const int32_t kMiVendorCameraOpen = 1001;
static const int32_t kMiVendorFaceStep   = 19;

// Camera & SenseTime constants (Meizu 20 INFINITY m2392)
static const char *kFrontCameraId    = "1";
static const int32_t kCamWidth       = 640;
static const int32_t kCamHeight      = 480;
static const uint32_t kStFmtNv21     = 7; // verified from stapp64.b01 0x1a51a4
static const uint32_t kStOriRot270   = 8; // front camera sensor orientation = 270
static const int32_t kSensorId       = 1;
static const int32_t kMaxEnrollments = 2;

static const int64_t kEnrollTimeoutMs = 30000;
static const int64_t kAuthTimeoutMs   = 5000;

// ============================================================================
// Time & Random Utilities
// ============================================================================
static int64_t uptimeMs() {
    struct timespec ts;
    clock_gettime(CLOCK_BOOTTIME, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int64_t monotonicMs() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int64_t randomNonZeroInt64() {
    int64_t v = 0;
    for (int i = 0; i < 8 && v == 0; ++i) {
        if (getrandom(&v, sizeof(v), 0) != (ssize_t)sizeof(v)) {
            v = ((int64_t)monotonicMs() << 20) ^ (int64_t)getpid() ^ 0x5a3c9e17LL;
        }
    }
    return v ? v : 1;
}

// ============================================================================
// AParcel Stable Parcelable Helpers
// ============================================================================
static binder_status_t writeStatusOk(AParcel *p) {
    AStatus *st = AStatus_newOk();
    binder_status_t rc = AParcel_writeStatusHeader(p, st);
    AStatus_delete(st);
    return rc;
}

static binder_status_t writeCStr(AParcel *p, const char *s) {
    if (!s) return AParcel_writeString(p, nullptr, -1);
    return AParcel_writeString(p, s, (int32_t)strlen(s));
}

static int32_t beginParcelable(AParcel *p) {
    int32_t startPos = AParcel_getDataPosition(p);
    AParcel_writeInt32(p, 0);
    return startPos;
}

static void endParcelable(AParcel *p, int32_t startPos) {
    int32_t endPos = AParcel_getDataPosition(p);
    AParcel_setDataPosition(p, startPos);
    AParcel_writeInt32(p, endPos - startPos);
    AParcel_setDataPosition(p, endPos);
}

static bool skipTypedParcelable(const AParcel *p) {
    int32_t presence = 0;
    if (AParcel_readInt32(p, &presence) != STATUS_OK) return false;
    if (presence == 0) return true;
    int32_t startPos = AParcel_getDataPosition(p);
    int32_t size = 0;
    if (AParcel_readInt32(p, &size) != STATUS_OK || size < 4) return false;
    return AParcel_setDataPosition(p, startPos + size) == STATUS_OK;
}

struct ByteVec {
    int8_t *data;
    int32_t len;
};

static bool allocByteVec(void *ctx, int32_t len, int8_t **outBuf) {
    ByteVec *v = (ByteVec *)ctx;
    if (len < 0) {
        v->data = nullptr;
        v->len = -1;
        *outBuf = nullptr;
        return true;
    }
    v->len = len;
    if (len == 0) {
        v->data = nullptr;
        *outBuf = nullptr;
        return true;
    }
    v->data = (int8_t *)malloc((size_t)len);
    *outBuf = v->data;
    return v->data != nullptr;
}

struct Int32Vec {
    int32_t *data;
    int32_t len;
};

static bool allocInt32Vec(void *ctx, int32_t len, int32_t **outBuf) {
    Int32Vec *v = (Int32Vec *)ctx;
    if (len < 0) {
        v->data = nullptr;
        v->len = -1;
        *outBuf = nullptr;
        return true;
    }
    v->len = len;
    if (len == 0) {
        v->data = nullptr;
        *outBuf = nullptr;
        return true;
    }
    v->data = (int32_t *)malloc((size_t)len * sizeof(int32_t));
    *outBuf = v->data;
    return v->data != nullptr;
}

static void freeNativeHandle(native_handle_t *nh) {
    if (!nh) return;
    for (int i = 0; i < nh->numFds; ++i) {
        if (nh->data[i] >= 0) close(nh->data[i]);
    }
    free(nh);
}

// Reads nullable android.hardware.common.NativeHandle into an owned native_handle_t*.
static bool readTypedNativeHandle(const AParcel *p, native_handle_t **outNh) {
    *outNh = nullptr;
    int32_t presence = 0;
    if (AParcel_readInt32(p, &presence) != STATUS_OK) return false;
    if (presence == 0) return true;

    int32_t startPos = AParcel_getDataPosition(p);
    int32_t size = 0;
    if (AParcel_readInt32(p, &size) != STATUS_OK || size < 4) return false;

    int32_t numFds = 0;
    if (AParcel_readInt32(p, &numFds) != STATUS_OK || numFds < -1 || numFds > 64) {
        AParcel_setDataPosition(p, startPos + size);
        return false;
    }
    int fds[64];
    int actualFds = (numFds > 0) ? numFds : 0;
    for (int i = 0; i < actualFds; ++i) fds[i] = -1;

    for (int i = 0; i < actualFds; ++i) {
        int fd = -1;
        if (AParcel_readParcelFileDescriptor(p, &fd) != STATUS_OK) {
            for (int j = 0; j < i; ++j) {
                if (fds[j] >= 0) close(fds[j]);
            }
            AParcel_setDataPosition(p, startPos + size);
            return false;
        }
        fds[i] = fd;
    }

    Int32Vec ints = {nullptr, 0};
    if (AParcel_readInt32Array(p, &ints, allocInt32Vec) != STATUS_OK) {
        for (int j = 0; j < actualFds; ++j) {
            if (fds[j] >= 0) close(fds[j]);
        }
        free(ints.data);
        AParcel_setDataPosition(p, startPos + size);
        return false;
    }
    int actualInts = (ints.len > 0) ? ints.len : 0;

    AParcel_setDataPosition(p, startPos + size);

    if (actualFds == 0 && actualInts == 0) {
        free(ints.data);
        return true;
    }

    size_t bytes = sizeof(native_handle_t) + (size_t)(actualFds + actualInts) * sizeof(int);
    native_handle_t *nh = (native_handle_t *)malloc(bytes);
    if (!nh) {
        for (int j = 0; j < actualFds; ++j) {
            if (fds[j] >= 0) close(fds[j]);
        }
        free(ints.data);
        return false;
    }
    nh->version = (int)sizeof(native_handle_t);
    nh->numFds = actualFds;
    nh->numInts = actualInts;
    for (int i = 0; i < actualFds; ++i) nh->data[i] = fds[i];
    for (int i = 0; i < actualInts; ++i) nh->data[actualFds + i] = ints.data[i];
    free(ints.data);
    *outNh = nh;
    return true;
}

// ============================================================================
// SenseTime QSEECom Client (stapp64)
// ============================================================================
struct QSEECom_handle {
    unsigned char *ion_sbuffer;
};

struct QSEECom_ion_fd_data {
    int32_t fd;
    uint32_t cmd_buf_offset;
};

struct QSEECom_ion_fd_info {
    struct QSEECom_ion_fd_data data[4];
};

typedef int (*fn_QSEECom_start_app)(struct QSEECom_handle **, const char *, const char *, uint32_t);
typedef int (*fn_QSEECom_shutdown_app)(struct QSEECom_handle **);
typedef int (*fn_QSEECom_send_modified_cmd_64)(struct QSEECom_handle *, void *, uint32_t, void *, uint32_t, struct QSEECom_ion_fd_info *);
typedef int (*fn_QSEECom_set_bandwidth)(struct QSEECom_handle *, bool);

class StappClient {
public:
    bool init() {
        if (handle_) return true;
        lib_ = dlopen("/vendor/lib64/libQSEEComAPI.so", RTLD_NOW);
        if (!lib_) {
            ALOGE("dlopen libQSEEComAPI.so failed: %s", dlerror());
            return false;
        }
        startApp_ = (fn_QSEECom_start_app)dlsym(lib_, "QSEECom_start_app");
        shutdownApp_ = (fn_QSEECom_shutdown_app)dlsym(lib_, "QSEECom_shutdown_app");
        sendModCmd_ = (fn_QSEECom_send_modified_cmd_64)dlsym(lib_, "QSEECom_send_modified_cmd_64");
        setBw_ = (fn_QSEECom_set_bandwidth)dlsym(lib_, "QSEECom_set_bandwidth");
        if (!startApp_ || !shutdownApp_ || !sendModCmd_) {
            ALOGE("missing QSEECom symbols");
            return false;
        }

        int rc = -1;
        for (int attempt = 0; attempt < 5; ++attempt) {
            rc = startApp_(&handle_, "/vendor/firmware", "stapp64", 1024);
            if (rc == 0 && handle_) break;
            ALOGW("QSEECom_start_app(stapp64) attempt %d failed: %d", attempt + 1, rc);
            usleep(200000);
        }
        if (rc != 0 || !handle_) {
            ALOGE("Failed to start stapp64 TA: %d", rc);
            return false;
        }

        setBandwidth(true);
        uint8_t rsp[64] = {};
        int r0 = simpleCmd(0, false, 0, rsp);
        setBandwidth(false);
        ALOGI("stapp64 started and initialized: cmd0=%d", r0);
        return r0 == 0;
    }

    void setBandwidth(bool high) {
        if (handle_ && setBw_) setBw_(handle_, high);
    }

    bool allocFrameBuf(uint32_t dataLen) {
        size_t need = ((size_t)dataLen + 0x30 + 0xfff) & ~(size_t)0xfff;
        if (dmabufFd_ >= 0 && dmabufVa_ && dmabufSize_ >= need) return true;
        freeFrameBuf();
        if (heapFd_ < 0) {
            heapFd_ = open("/dev/dma_heap/qcom,qseecom", O_RDONLY | O_CLOEXEC);
            if (heapFd_ < 0) {
                ALOGE("open /dev/dma_heap/qcom,qseecom failed: %s", strerror(errno));
                return false;
            }
        }
        struct dma_heap_allocation_data alloc = {};
        alloc.len = need;
        alloc.fd_flags = O_RDWR | O_CLOEXEC;
        if (ioctl(heapFd_, DMA_HEAP_IOCTL_ALLOC, &alloc) != 0) {
            ALOGE("DMA_HEAP_IOCTL_ALLOC(%zu) failed: %s", need, strerror(errno));
            return false;
        }
        void *va = mmap(nullptr, need, PROT_READ | PROT_WRITE, MAP_SHARED, alloc.fd, 0);
        if (va == MAP_FAILED) {
            ALOGE("mmap dmabuf failed: %s", strerror(errno));
            close(alloc.fd);
            return false;
        }
        dmabufFd_ = alloc.fd;
        dmabufVa_ = va;
        dmabufSize_ = need;
        return true;
    }

    void freeFrameBuf() {
        if (dmabufVa_ && dmabufVa_ != MAP_FAILED) {
            munmap(dmabufVa_, dmabufSize_);
        }
        dmabufVa_ = nullptr;
        dmabufSize_ = 0;
        if (dmabufFd_ >= 0) {
            close(dmabufFd_);
            dmabufFd_ = -1;
        }
    }

    int simpleCmd(uint32_t cmd, bool hasArg, uint32_t arg, uint8_t rspOut[64]) {
        if (!handle_) return -1;
        uint8_t *req = handle_->ion_sbuffer;
        uint8_t *rsp = req + 64;
        memset(req, 0, 1024);
        *(uint32_t *)(req + 0) = cmd;
        *(int32_t *)(rsp + 0) = -1;
        if (hasArg) *(uint32_t *)(req + 20) = arg;

        struct QSEECom_ion_fd_info ifd = {};
        int rc = sendModCmd_(handle_, req, 64, rsp, 64, &ifd);
        if (rspOut) memcpy(rspOut, rsp, 64);
        if (rc != 0) {
            ALOGE("simpleCmd(%u) transport err=%d", cmd, rc);
            return -4;
        }
        return *(int32_t *)(rsp + 0);
    }

    int enumerate(int32_t outIds[kMaxEnrollments], int32_t *outCount, int64_t *outAuthId) {
        uint8_t rsp[64] = {};
        setBandwidth(true);
        int ret = simpleCmd(20, false, 0, rsp);
        setBandwidth(false);
        int32_t count = 0;
        if (ret == 0) {
            uint32_t f1 = *(uint32_t *)(rsp + 8);
            uint32_t f2 = *(uint32_t *)(rsp + 16);
            uint64_t aid = *(uint64_t *)(rsp + 24);
            if (f1 != 0) outIds[count++] = (int32_t)f1;
            if (f2 != 0 && f2 != f1) outIds[count++] = (int32_t)f2;
            if (outAuthId) *outAuthId = (int64_t)aid;
        } else if (outAuthId) {
            *outAuthId = 0;
        }
        if (outCount) *outCount = count;
        return ret;
    }

    int setUserId() {
        uint8_t rsp[64] = {};
        setBandwidth(true);
        int ret = simpleCmd(21, false, 0, rsp);
        setBandwidth(false);
        return ret;
    }

    int removeFace(int32_t faceId) {
        uint8_t rsp[64] = {};
        setBandwidth(true);
        int ret = simpleCmd(6, true, (uint32_t)faceId, rsp);
        setBandwidth(false);
        return ret;
    }

    int sendFrame(uint32_t cmd, const uint8_t *nv21, uint32_t len,
                  uint32_t width, uint32_t height, uint32_t orientation,
                  uint64_t *outFaceId, uint64_t *outRemaining, uint64_t *outAuthId) {
        if (!handle_ || !allocFrameBuf(len)) return -4;

        struct dma_buf_sync sync = {};
        sync.flags = DMA_BUF_SYNC_START | DMA_BUF_SYNC_RW;
        ioctl(dmabufFd_, DMA_BUF_IOCTL_SYNC, &sync);
        memcpy(dmabufVa_, nv21, len);
        sync.flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_RW;
        ioctl(dmabufFd_, DMA_BUF_IOCTL_SYNC, &sync);

        uint8_t *req = handle_->ion_sbuffer;
        uint8_t *rsp = req + 64;
        memset(req, 0, 1024);
        *(uint32_t *)(req + 0) = cmd;
        *(uint64_t *)(req + 8) = 0;
        *(uint32_t *)(req + 16) = len;
        *(uint32_t *)(req + 20) = kStFmtNv21;
        *(uint32_t *)(req + 24) = width;
        *(uint32_t *)(req + 28) = height;
        *(uint32_t *)(req + 32) = orientation;
        *(int32_t *)(rsp + 0) = -1;

        struct QSEECom_ion_fd_info ifd = {};
        ifd.data[0].fd = dmabufFd_;
        ifd.data[0].cmd_buf_offset = 8;

        int rc = sendModCmd_(handle_, req, 64, rsp, 64, &ifd);
        if (rc != 0) {
            ALOGE("sendFrame(cmd=%u) transport err=%d", cmd, rc);
            return -4;
        }
        int32_t status = *(int32_t *)(rsp + 0);
        if (outAuthId) *outAuthId = *(uint64_t *)(rsp + 24);
        if (outFaceId) *outFaceId = *(uint64_t *)(rsp + 32);
        if (outRemaining) *outRemaining = *(uint64_t *)(rsp + 40);
        return status;
    }

private:
    void *lib_ = nullptr;
    fn_QSEECom_start_app startApp_ = nullptr;
    fn_QSEECom_shutdown_app shutdownApp_ = nullptr;
    fn_QSEECom_send_modified_cmd_64 sendModCmd_ = nullptr;
    fn_QSEECom_set_bandwidth setBw_ = nullptr;
    struct QSEECom_handle *handle_ = nullptr;
    int heapFd_ = -1;
    int dmabufFd_ = -1;
    void *dmabufVa_ = nullptr;
    size_t dmabufSize_ = 0;
};

static int8_t mapSenseTimeToAcquired(int32_t stErr) {
    switch (stErr) {
        case 1:   return kAcqNotDetected;
        case 3:
        case -36: return kAcqPoorGaze;
        case 4:
        case 102: return kAcqInsufficient;
        case 103:
        case 104:
        case 105:
        case 106:
        case 122:
        case 127: return kAcqFaceObscured;
        case 113: return kAcqTooLow;
        case 114: return kAcqTooHigh;
        case 115: return kAcqTooRight;
        case 116: return kAcqTooLeft;
        case 120: return kAcqTooFar;
        case 121: return kAcqTooClose;
        case 123: return kAcqTooDark;
        case 124: return kAcqTooBright;
        default:  return kAcqInsufficient;
    }
}

// ============================================================================
// Front Camera "1" Capture Helper (libcamera2ndk_vendor + AImageReader)
// ============================================================================
class FaceCamera {
public:
    FaceCamera() {
        pthread_mutex_init(&mtx_, nullptr);
        pthread_condattr_t attr;
        pthread_condattr_init(&attr);
        pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
        pthread_cond_init(&cv_, &attr);
        pthread_condattr_destroy(&attr);
        nv21Size_ = (uint32_t)(kCamWidth * kCamHeight * 3 / 2);
        frameBuf_ = (uint8_t *)malloc(nv21Size_);
    }

    ~FaceCamera() {
        stop();
        free(frameBuf_);
        pthread_cond_destroy(&cv_);
        pthread_mutex_destroy(&mtx_);
    }

    bool start(const native_handle_t *previewHandle) {
        stop();

        pthread_mutex_lock(&mtx_);
        frameSeq_ = 0;
        camErr_ = false;
        aborted_ = false;
        pthread_mutex_unlock(&mtx_);

        media_status_t mst = AImageReader_new(kCamWidth, kCamHeight, AIMAGE_FORMAT_YUV_420_888, 4, &reader_);
        if (mst != AMEDIA_OK || !reader_) {
            ALOGE("AImageReader_new failed: %d", mst);
            stop();
            return false;
        }
        AImageReader_ImageListener listener = { this, &FaceCamera::onImageAvailable };
        AImageReader_setImageListener(reader_, &listener);

        native_handle_t *readerNh = nullptr;
        mst = AImageReader_getWindowNativeHandle(reader_, &readerNh);
        if (mst != AMEDIA_OK || !readerNh) {
            ALOGE("AImageReader_getWindowNativeHandle failed: %d", mst);
            stop();
            return false;
        }

        mgr_ = ACameraManager_create();
        if (!mgr_) {
            ALOGE("ACameraManager_create failed");
            stop();
            return false;
        }

        ACameraDevice_StateCallbacks devCb = { this, &FaceCamera::onDevDisconn, &FaceCamera::onDevError };
        camera_status_t cst = ACameraManager_openCamera(mgr_, kFrontCameraId, &devCb, &dev_);
        if (cst != ACAMERA_OK || !dev_) {
            ALOGE("ACameraManager_openCamera(%s) failed: %d", kFrontCameraId, cst);
            stop();
            return false;
        }

        cst = ACaptureSessionOutputContainer_create(&container_);
        if (cst != ACAMERA_OK || !container_) {
            ALOGE("ACaptureSessionOutputContainer_create failed: %d", cst);
            stop();
            return false;
        }

        cst = ACaptureSessionOutput_create((ACameraWindowType *)readerNh, &readerOut_);
        if (cst != ACAMERA_OK || !readerOut_) {
            ALOGE("ACaptureSessionOutput_create(reader) failed: %d", cst);
            stop();
            return false;
        }
        ACaptureSessionOutputContainer_add(container_, readerOut_);

        if (previewHandle) {
            cst = ACaptureSessionOutput_create((ACameraWindowType *)previewHandle, &previewOut_);
            if (cst == ACAMERA_OK && previewOut_) {
                ACaptureSessionOutputContainer_add(container_, previewOut_);
            } else {
                ALOGW("ACaptureSessionOutput_create(preview) failed: %d, continuing without preview", cst);
                previewOut_ = nullptr;
            }
        }

        ACameraCaptureSession_stateCallbacks sessCb = {
            this, &FaceCamera::onSessClosed, &FaceCamera::onSessReady, &FaceCamera::onSessActive
        };
        cst = ACameraDevice_createCaptureSession(dev_, container_, &sessCb, &sess_);
        if (cst != ACAMERA_OK || !sess_) {
            ALOGE("ACameraDevice_createCaptureSession failed: %d", cst);
            stop();
            return false;
        }

        cst = ACameraDevice_createCaptureRequest(dev_, TEMPLATE_PREVIEW, &req_);
        if (cst != ACAMERA_OK || !req_) {
            ALOGE("ACameraDevice_createCaptureRequest failed: %d", cst);
            stop();
            return false;
        }

        cst = ACameraOutputTarget_create((ACameraWindowType *)readerNh, &readerTarget_);
        if (cst != ACAMERA_OK || !readerTarget_) {
            ALOGE("ACameraOutputTarget_create(reader) failed: %d", cst);
            stop();
            return false;
        }
        ACaptureRequest_addTarget(req_, readerTarget_);

        if (previewHandle && previewOut_) {
            cst = ACameraOutputTarget_create((ACameraWindowType *)previewHandle, &previewTarget_);
            if (cst == ACAMERA_OK && previewTarget_) {
                ACaptureRequest_addTarget(req_, previewTarget_);
            } else {
                ALOGW("ACameraOutputTarget_create(preview) failed: %d", cst);
                previewTarget_ = nullptr;
            }
        }

        int seqId = 0;
        cst = ACameraCaptureSession_setRepeatingRequest(sess_, nullptr, 1, &req_, &seqId);
        if (cst != ACAMERA_OK) {
            ALOGE("ACameraCaptureSession_setRepeatingRequest failed: %d", cst);
            stop();
            return false;
        }

        ALOGI("Front camera %s started (%dx%d, preview=%d)", kFrontCameraId, kCamWidth, kCamHeight,
              previewTarget_ ? 1 : 0);
        return true;
    }

    void wakeAbort() {
        pthread_mutex_lock(&mtx_);
        aborted_ = true;
        pthread_cond_broadcast(&cv_);
        pthread_mutex_unlock(&mtx_);
    }

    // Waits for a newer frame (seq > lastSeq) up to timeoutMs.
    // Returns 1 if frame copied into dstOut, 0 on timeout, -1 on camera error/abort.
    int waitFrame(uint64_t *lastSeq, uint8_t *dstOut, int32_t timeoutMs) {
        struct timespec ts;
        clock_gettime(CLOCK_MONOTONIC, &ts);
        ts.tv_sec += timeoutMs / 1000;
        ts.tv_nsec += (timeoutMs % 1000) * 1000000L;
        if (ts.tv_nsec >= 1000000000L) {
            ts.tv_sec += 1;
            ts.tv_nsec -= 1000000000L;
        }

        pthread_mutex_lock(&mtx_);
        while (!aborted_ && !camErr_ && frameSeq_ == *lastSeq) {
            int rc = pthread_cond_timedwait(&cv_, &mtx_, &ts);
            if (rc == ETIMEDOUT) break;
        }
        if (aborted_ || camErr_) {
            pthread_mutex_unlock(&mtx_);
            return -1;
        }
        if (frameSeq_ == *lastSeq) {
            pthread_mutex_unlock(&mtx_);
            return 0;
        }
        *lastSeq = frameSeq_;
        memcpy(dstOut, frameBuf_, nv21Size_);
        pthread_mutex_unlock(&mtx_);
        return 1;
    }

    void stop() {
        if (reader_) {
            AImageReader_ImageListener empty = { nullptr, nullptr };
            AImageReader_setImageListener(reader_, &empty);
        }
        if (sess_) {
            ACameraCaptureSession_stopRepeating(sess_);
            ACameraCaptureSession_abortCaptures(sess_);
            ACameraCaptureSession_close(sess_);
            sess_ = nullptr;
        }
        if (req_) {
            if (previewTarget_) ACaptureRequest_removeTarget(req_, previewTarget_);
            if (readerTarget_) ACaptureRequest_removeTarget(req_, readerTarget_);
            ACaptureRequest_free(req_);
            req_ = nullptr;
        }
        if (previewTarget_) {
            ACameraOutputTarget_free(previewTarget_);
            previewTarget_ = nullptr;
        }
        if (readerTarget_) {
            ACameraOutputTarget_free(readerTarget_);
            readerTarget_ = nullptr;
        }
        if (container_) {
            if (previewOut_) ACaptureSessionOutputContainer_remove(container_, previewOut_);
            if (readerOut_) ACaptureSessionOutputContainer_remove(container_, readerOut_);
            ACaptureSessionOutputContainer_free(container_);
            container_ = nullptr;
        }
        if (previewOut_) {
            ACaptureSessionOutput_free(previewOut_);
            previewOut_ = nullptr;
        }
        if (readerOut_) {
            ACaptureSessionOutput_free(readerOut_);
            readerOut_ = nullptr;
        }
        if (dev_) {
            ACameraDevice_close(dev_);
            dev_ = nullptr;
        }
        if (mgr_) {
            ACameraManager_delete(mgr_);
            mgr_ = nullptr;
        }
        if (reader_) {
            AImageReader_delete(reader_);
            reader_ = nullptr;
        }
    }

    uint32_t nv21Size() const { return nv21Size_; }

private:
    static void onImageAvailable(void *ctx, AImageReader *reader) {
        FaceCamera *self = (FaceCamera *)ctx;
        AImage *img = nullptr;
        if (AImageReader_acquireLatestImage(reader, &img) != AMEDIA_OK || !img) return;

        int32_t w = 0, h = 0;
        AImage_getWidth(img, &w);
        AImage_getHeight(img, &h);
        if (w == kCamWidth && h == kCamHeight && self->frameBuf_) {
            uint8_t *yData = nullptr, *uData = nullptr, *vData = nullptr;
            int yLen = 0, uLen = 0, vLen = 0;
            int32_t yRow = 0, uRow = 0, vRow = 0, uPix = 0, vPix = 0;
            AImage_getPlaneData(img, 0, &yData, &yLen);
            AImage_getPlaneData(img, 1, &uData, &uLen);
            AImage_getPlaneData(img, 2, &vData, &vLen);
            AImage_getPlaneRowStride(img, 0, &yRow);
            AImage_getPlaneRowStride(img, 1, &uRow);
            AImage_getPlaneRowStride(img, 2, &vRow);
            AImage_getPlanePixelStride(img, 1, &uPix);
            AImage_getPlanePixelStride(img, 2, &vPix);

            if (yData && uData && vData) {
                pthread_mutex_lock(&self->mtx_);
                uint8_t *dst = self->frameBuf_;
                if (yRow == w && vRow == w && vPix == 2 && (vData + 1 == uData) &&
                    yLen >= w * h && vLen >= (w * h / 2 - 1)) {
                    // Fast path: native CamX NV21 layout
                    memcpy(dst, yData, (size_t)(w * h));
                    memcpy(dst + w * h, vData, (size_t)(w * h / 2 - 1));
                    dst[w * h + w * h / 2 - 1] = uData[w * h / 2 - 2];
                } else {
                    for (int r = 0; r < h; ++r) {
                        memcpy(dst + r * w, yData + r * yRow, (size_t)w);
                    }
                    uint8_t *uvDst = dst + w * h;
                    for (int r = 0; r < h / 2; ++r) {
                        const uint8_t *vSrc = vData + r * vRow;
                        const uint8_t *uSrc = uData + r * uRow;
                        for (int c = 0; c < w / 2; ++c) {
                            *uvDst++ = vSrc[c * vPix];
                            *uvDst++ = uSrc[c * uPix];
                        }
                    }
                }
                self->frameSeq_++;
                pthread_cond_signal(&self->cv_);
                pthread_mutex_unlock(&self->mtx_);
            }
        }
        AImage_delete(img);
    }

    static void onDevDisconn(void *ctx, ACameraDevice *) {
        FaceCamera *self = (FaceCamera *)ctx;
        ALOGW("Front camera disconnected");
        pthread_mutex_lock(&self->mtx_);
        self->camErr_ = true;
        pthread_cond_broadcast(&self->cv_);
        pthread_mutex_unlock(&self->mtx_);
    }

    static void onDevError(void *ctx, ACameraDevice *, int err) {
        FaceCamera *self = (FaceCamera *)ctx;
        ALOGE("Front camera error: %d", err);
        pthread_mutex_lock(&self->mtx_);
        self->camErr_ = true;
        pthread_cond_broadcast(&self->cv_);
        pthread_mutex_unlock(&self->mtx_);
    }

    static void onSessClosed(void *, ACameraCaptureSession *) {}
    static void onSessReady(void *, ACameraCaptureSession *) {}
    static void onSessActive(void *, ACameraCaptureSession *) {}

    pthread_mutex_t mtx_;
    pthread_cond_t cv_;
    uint8_t *frameBuf_ = nullptr;
    uint32_t nv21Size_ = 0;
    uint64_t frameSeq_ = 0;
    bool camErr_ = false;
    bool aborted_ = false;

    AImageReader *reader_ = nullptr;
    ACameraManager *mgr_ = nullptr;
    ACameraDevice *dev_ = nullptr;
    ACaptureSessionOutputContainer *container_ = nullptr;
    ACaptureSessionOutput *readerOut_ = nullptr;
    ACaptureSessionOutput *previewOut_ = nullptr;
    ACameraCaptureSession *sess_ = nullptr;
    ACaptureRequest *req_ = nullptr;
    ACameraOutputTarget *readerTarget_ = nullptr;
    ACameraOutputTarget *previewTarget_ = nullptr;
};

// ============================================================================
// ISessionCallback Client Proxy (AIBinder)
// ============================================================================
static void cbFinishTransact(AIBinder *cb, uint32_t tx, AParcel **in) {
    AParcel *out = nullptr;
    binder_status_t rc = AIBinder_transact(cb, tx, in, &out, 0);
    if (rc != STATUS_OK) {
        ALOGW("ISessionCallback tx=%u failed: %d", tx, rc);
    } else if (out) {
        AStatus *st = nullptr;
        if (AParcel_readStatusHeader(out, &st) == STATUS_OK && st) {
            if (!AStatus_isOk(st)) {
                ALOGW("ISessionCallback tx=%u remote status err=%d msg=%s",
                      tx, AStatus_getExceptionCode(st),
                      AStatus_getMessage(st) ? AStatus_getMessage(st) : "");
            }
            AStatus_delete(st);
        }
    }
    if (out) AParcel_delete(out);
}

static void cbTransactVoid(AIBinder *cb, uint32_t tx) {
    if (!cb) return;
    AParcel *in = nullptr;
    if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
    cbFinishTransact(cb, tx, &in);
}

static void cbTransactInt64(AIBinder *cb, uint32_t tx, int64_t val) {
    if (!cb) return;
    AParcel *in = nullptr;
    if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
    AParcel_writeInt64(in, val);
    cbFinishTransact(cb, tx, &in);
}

static void cbOnError(AIBinder *cb, int8_t err, int32_t vendorCode) {
    if (!cb) return;
    AParcel *in = nullptr;
    if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
    AParcel_writeByte(in, err);
    AParcel_writeInt32(in, vendorCode);
    cbFinishTransact(cb, kTxCbOnError, &in);
}

static void cbOnEnrollmentProgress(AIBinder *cb, int32_t enrollmentId, int32_t remaining) {
    if (!cb) return;
    AParcel *in = nullptr;
    if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
    AParcel_writeInt32(in, enrollmentId);
    AParcel_writeInt32(in, remaining);
    cbFinishTransact(cb, kTxCbOnEnrollmentProgress, &in);
}

static void writeBaseFrame(AParcel *p, int8_t acquiredInfo, int32_t vendorCode) {
    AParcel_writeInt32(p, 1); // non-null BaseFrame
    int32_t start = beginParcelable(p);
    AParcel_writeByte(p, acquiredInfo);
    AParcel_writeInt32(p, vendorCode);
    AParcel_writeFloat(p, 0.0f); // pan
    AParcel_writeFloat(p, 0.0f); // tilt
    AParcel_writeFloat(p, 0.0f); // distance
    AParcel_writeBool(p, false); // isCancellable
    endParcelable(p, start);
}

static void cbOnEnrollmentFrame(AIBinder *cb, int8_t acquiredInfo, int32_t vendorCode) {
    if (!cb) return;
    AParcel *in = nullptr;
    if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
    AParcel_writeInt32(in, 1); // non-null EnrollmentFrame
    int32_t start = beginParcelable(in);
    AParcel_writeInt32(in, 0); // null Cell
    AParcel_writeByte(in, 0);  // EnrollmentStage::UNKNOWN
    writeBaseFrame(in, acquiredInfo, vendorCode);
    endParcelable(in, start);
    cbFinishTransact(cb, kTxCbOnEnrollmentFrame, &in);
}

static void cbOnAuthenticationFrame(AIBinder *cb, int8_t acquiredInfo, int32_t vendorCode) {
    if (!cb) return;
    AParcel *in = nullptr;
    if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
    AParcel_writeInt32(in, 1); // non-null AuthenticationFrame
    int32_t start = beginParcelable(in);
    writeBaseFrame(in, acquiredInfo, vendorCode);
    endParcelable(in, start);
    cbFinishTransact(cb, kTxCbOnAuthenticationFrame, &in);
}

static void cbOnAuthenticationSucceeded(AIBinder *cb, int32_t enrollmentId,
                                        int64_t challenge, int64_t authenticatorId) {
    if (!cb) return;
    AParcel *in = nullptr;
    if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
    AParcel_writeInt32(in, enrollmentId);

    // HardwareAuthToken (non-null)
    AParcel_writeInt32(in, 1);
    int32_t hatStart = beginParcelable(in);
    AParcel_writeInt64(in, challenge);
    AParcel_writeInt64(in, 0);               // userId
    AParcel_writeInt64(in, authenticatorId); // authenticatorId
    AParcel_writeInt32(in, 0);               // HardwareAuthenticatorType::NONE (CONVENIENCE)
    // Timestamp (non-null)
    AParcel_writeInt32(in, 1);
    int32_t tsStart = beginParcelable(in);
    AParcel_writeInt64(in, uptimeMs());
    endParcelable(in, tsStart);
    // 32-byte zero MAC (non-null so HardwareAuthTokenUtils.toByteArray never fails)
    int8_t zeroMac[32] = {};
    AParcel_writeByteArray(in, zeroMac, 32);
    endParcelable(in, hatStart);

    cbFinishTransact(cb, kTxCbOnAuthenticationSucceeded, &in);
}

static void cbOnInt32Array(AIBinder *cb, uint32_t tx, const int32_t *vals, int32_t count) {
    if (!cb) return;
    AParcel *in = nullptr;
    if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
    AParcel_writeInt32Array(in, vals, count);
    cbFinishTransact(cb, tx, &in);
}

static void cbOnFeaturesRetrieved(AIBinder *cb, const int8_t *feats, int32_t count) {
    if (!cb) return;
    AParcel *in = nullptr;
    if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
    AParcel_writeByteArray(in, feats, count);
    cbFinishTransact(cb, kTxCbOnFeaturesRetrieved, &in);
}

static void cbOnFeatureSet(AIBinder *cb, int8_t feature) {
    if (!cb) return;
    AParcel *in = nullptr;
    if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
    AParcel_writeByte(in, feature);
    cbFinishTransact(cb, kTxCbOnFeatureSet, &in);
}

// ============================================================================
// Worker Queue & Face Engine State
// ============================================================================
enum WorkType {
    WORK_SET_USER,
    WORK_GEN_CHALLENGE,
    WORK_REVOKE_CHALLENGE,
    WORK_ENROLL,
    WORK_AUTHENTICATE,
    WORK_DETECT,
    WORK_ENUMERATE,
    WORK_REMOVE,
    WORK_GET_FEATURES,
    WORK_SET_FEATURE,
    WORK_GET_AUTH_ID,
    WORK_INVALIDATE_AUTH_ID,
    WORK_RESET_LOCKOUT,
    WORK_CLOSE,
};

struct WorkItem {
    WorkType type;
    uint64_t opId;
    AIBinder *cb; // owned strong ref
    int64_t arg64;
    int8_t feature;
    bool enabled;
    native_handle_t *previewHandle; // owned, freed by worker
    int32_t removeIds[8];
    int32_t removeCount;
    WorkItem *next;
};

static StappClient g_stapp;
static FaceCamera g_camera;
static pthread_mutex_t g_qMtx = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_qCv = PTHREAD_COND_INITIALIZER;
static WorkItem *g_qHead = nullptr;
static WorkItem *g_qTail = nullptr;
static uint64_t g_nextOpId = 1;
static uint64_t g_activeOpId = 0;
static uint64_t g_cancelledOpId = 0;
static int64_t g_activeChallenge = 0;
static int64_t g_cachedAuthId = 0;
static bool g_featRequireAttention = true;
static bool g_featRequireDiversity = false;

static AIBinder_Class *g_faceClass = nullptr;
static AIBinder_Class *g_sessionClass = nullptr;
static AIBinder_Class *g_cancelClass = nullptr;
static AIBinder_Class *g_cbClass = nullptr;
static AIBinder_DeathRecipient *g_cbDeathRecipient = nullptr;

static bool isOpCancelled(uint64_t opId) {
    pthread_mutex_lock(&g_qMtx);
    bool c = (g_cancelledOpId == opId) || (g_activeOpId != opId);
    pthread_mutex_unlock(&g_qMtx);
    return c;
}

static void requestCancelOp(uint64_t opId) {
    pthread_mutex_lock(&g_qMtx);
    if (opId == 0 || g_activeOpId == opId) {
        g_cancelledOpId = (opId != 0) ? opId : g_activeOpId;
    }
    pthread_mutex_unlock(&g_qMtx);
    g_camera.wakeAbort();
}

static void enqueueWork(WorkItem *item) {
    pthread_mutex_lock(&g_qMtx);
    item->next = nullptr;
    if (g_qTail) {
        g_qTail->next = item;
    } else {
        g_qHead = item;
    }
    g_qTail = item;
    pthread_cond_signal(&g_qCv);
    pthread_mutex_unlock(&g_qMtx);
}

static WorkItem *allocWork(WorkType type, AIBinder *cb, uint64_t opId) {
    WorkItem *w = (WorkItem *)calloc(1, sizeof(WorkItem));
    w->type = type;
    w->opId = opId;
    w->cb = cb;
    if (cb) AIBinder_incStrong(cb);
    return w;
}

static void freeWork(WorkItem *w) {
    if (!w) return;
    if (w->previewHandle) freeNativeHandle(w->previewHandle);
    if (w->cb) AIBinder_decStrong(w->cb);
    free(w);
}

static void doEnroll(WorkItem *w) {
    uint64_t opId = w->opId;
    AIBinder *cb = w->cb;
    uint8_t *frame = (uint8_t *)malloc(g_camera.nv21Size());
    if (!frame) {
        cbOnError(cb, kErrorHwUnavailable, 0);
        return;
    }

    if (!g_stapp.init()) {
        free(frame);
        cbOnError(cb, kErrorHwUnavailable, 0);
        return;
    }

    // Check enrollment capacity before opening camera
    int32_t existing[kMaxEnrollments] = {};
    int32_t existingCount = 0;
    g_stapp.enumerate(existing, &existingCount, &g_cachedAuthId);
    if (existingCount >= kMaxEnrollments) {
        ALOGW("Enroll rejected: already %d/%d faces enrolled", existingCount, kMaxEnrollments);
        free(frame);
        cbOnError(cb, kErrorNoSpace, 0);
        return;
    }

    if (!g_camera.start(w->previewHandle)) {
        free(frame);
        cbOnError(cb, kErrorHwUnavailable, 0);
        return;
    }

    // Notify HyperOS Settings that preview camera is open
    cbOnEnrollmentFrame(cb, kAcqVendor, kMiVendorCameraOpen);

    g_stapp.setBandwidth(true);
    int64_t startMs = monotonicMs();
    int64_t lastHintMs = 0;
    uint64_t lastSeq = 0;
    bool sentFaceStep = false;
    bool finished = false;
    int frameCount = 0;

    while (!isOpCancelled(opId)) {
        int64_t elapsed = monotonicMs() - startMs;
        if (elapsed >= kEnrollTimeoutMs) {
            ALOGW("Enroll timed out after %lldms (%d frames)", (long long)elapsed, frameCount);
            g_camera.stop();
            g_stapp.setBandwidth(false);
            g_stapp.freeFrameBuf();
            free(frame);
            cbOnError(cb, kErrorTimeout, 0);
            return;
        }

        int got = g_camera.waitFrame(&lastSeq, frame, 250);
        if (got < 0) {
            if (isOpCancelled(opId)) break;
            ALOGE("Camera aborted during enroll");
            g_camera.stop();
            g_stapp.setBandwidth(false);
            g_stapp.freeFrameBuf();
            free(frame);
            cbOnError(cb, kErrorHwUnavailable, 0);
            return;
        }
        if (got == 0) continue;

        frameCount++;
        uint64_t enrolledId = 0, remaining = 0, authId = 0;
        int ret = g_stapp.sendFrame(2 /*enroll*/, frame, g_camera.nv21Size(),
                                    kCamWidth, kCamHeight, kStOriRot270,
                                    &enrolledId, &remaining, &authId);

        if (ret == 0) {
            ALOGI("Enroll frame %d succeeded: faceId=%llu remaining=%llu authId=0x%llx",
                  frameCount, (unsigned long long)enrolledId,
                  (unsigned long long)remaining, (unsigned long long)authId);
            if (!sentFaceStep) {
                cbOnEnrollmentFrame(cb, kAcqVendor, kMiVendorFaceStep);
                sentFaceStep = true;
            }
            if (remaining == 0) {
                if (enrolledId == 0 || authId == 0) {
                    int32_t ids[kMaxEnrollments] = {};
                    int32_t cnt = 0;
                    int64_t aid = 0;
                    g_stapp.setBandwidth(false);
                    g_stapp.enumerate(ids, &cnt, &aid);
                    if (aid != 0) g_cachedAuthId = aid;
                    if (enrolledId == 0 && cnt > 0) enrolledId = (uint64_t)ids[cnt - 1];
                } else {
                    g_cachedAuthId = (int64_t)authId;
                }
                if (enrolledId == 0) enrolledId = 1;

                // Keep camera preview alive during Settings' 400ms enterFaceInputStepAnimation
                // so the preview smoothly shrinks into the circular scan frame before completion.
                for (int i = 0; i < 9 && !isOpCancelled(opId); ++i) {
                    usleep(50000);
                }

                // Stop camera before reporting completion so Settings transitions cleanly
                g_camera.stop();
                g_stapp.setBandwidth(false);
                g_stapp.freeFrameBuf();
                free(frame);

                if (isOpCancelled(opId)) {
                    cbOnError(cb, kErrorCanceled, 0);
                    return;
                }
                cbOnEnrollmentProgress(cb, (int32_t)enrolledId, 0);
                finished = true;
                break;
            } else {
                int64_t now = monotonicMs();
                if (now - lastHintMs >= 250) {
                    cbOnEnrollmentFrame(cb, kAcqVendor, kMiVendorFaceStep);
                    lastHintMs = now;
                }
            }
        } else if (ret == -2001) {
            ALOGE("Enroll fatal stapp64 err=%d", ret);
            g_camera.stop();
            g_stapp.setBandwidth(false);
            g_stapp.freeFrameBuf();
            free(frame);
            cbOnError(cb, kErrorUnableToProcess, 0);
            return;
        } else {
            int64_t now = monotonicMs();
            if (now - lastHintMs >= 350) {
                int8_t acq = mapSenseTimeToAcquired(ret);
                cbOnEnrollmentFrame(cb, acq, 0);
                lastHintMs = now;
            }
        }
    }

    if (!finished) {
        g_camera.stop();
        g_stapp.setBandwidth(false);
        g_stapp.freeFrameBuf();
        free(frame);
        ALOGI("Enroll cancelled (frames=%d)", frameCount);
        cbOnError(cb, kErrorCanceled, 0);
    }
}

static void doAuthenticate(WorkItem *w) {
    uint64_t opId = w->opId;
    AIBinder *cb = w->cb;
    int64_t challenge = w->arg64;

    if (!g_stapp.init()) {
        cbOnError(cb, kErrorHwUnavailable, 0);
        return;
    }

    int32_t ids[kMaxEnrollments] = {};
    int32_t cnt = 0;
    int64_t authId = 0;
    g_stapp.enumerate(ids, &cnt, &authId);
    if (authId != 0) g_cachedAuthId = authId;
    if (cnt <= 0) {
        ALOGW("Authenticate called with 0 enrolled faces");
        cbOnError(cb, kErrorUnableToProcess, 0);
        return;
    }

    uint8_t *frame = (uint8_t *)malloc(g_camera.nv21Size());
    if (!frame) {
        cbOnError(cb, kErrorHwUnavailable, 0);
        return;
    }

    if (!g_camera.start(nullptr)) {
        free(frame);
        cbOnError(cb, kErrorHwUnavailable, 0);
        return;
    }

    g_stapp.setBandwidth(true);
    int64_t startMs = monotonicMs();
    int64_t lastHintMs = 0;
    uint64_t lastSeq = 0;
    int frameCount = 0;
    int mismatchCount = 0;
    bool finished = false;

    while (!isOpCancelled(opId)) {
        int64_t elapsed = monotonicMs() - startMs;
        if (elapsed >= kAuthTimeoutMs) {
            ALOGI("Auth timed out after %lldms (%d frames, mismatches=%d)",
                  (long long)elapsed, frameCount, mismatchCount);
            g_camera.stop();
            g_stapp.setBandwidth(false);
            g_stapp.freeFrameBuf();
            free(frame);
            if (mismatchCount > 0) {
                cbOnError(cb, kErrorTimeout, 0);
            } else {
                cbOnError(cb, kErrorTimeout, 0);
            }
            return;
        }

        int got = g_camera.waitFrame(&lastSeq, frame, 200);
        if (got < 0) {
            if (isOpCancelled(opId)) break;
            ALOGE("Camera aborted during auth");
            g_camera.stop();
            g_stapp.setBandwidth(false);
            g_stapp.freeFrameBuf();
            free(frame);
            cbOnError(cb, kErrorHwUnavailable, 0);
            return;
        }
        if (got == 0) continue;

        frameCount++;
        uint64_t matchedId = 0, dummyRem = 0, rspAuthId = 0;
        int ret = g_stapp.sendFrame(3 /*verify*/, frame, g_camera.nv21Size(),
                                    kCamWidth, kCamHeight, kStOriRot270,
                                    &matchedId, &dummyRem, &rspAuthId);

        if (ret == 0) {
            if (matchedId == 0) matchedId = (uint64_t)ids[0];
            if (rspAuthId != 0) g_cachedAuthId = (int64_t)rspAuthId;
            g_camera.stop();
            g_stapp.setBandwidth(false);
            g_stapp.freeFrameBuf();
            free(frame);
            ALOGI("Auth succeeded: faceId=%llu in %lldms (%d frames)",
                  (unsigned long long)matchedId, (long long)(monotonicMs() - startMs), frameCount);
            cbOnAuthenticationSucceeded(cb, (int32_t)matchedId, challenge, g_cachedAuthId);
            finished = true;
            break;
        } else if (ret == -2001) {
            g_camera.stop();
            g_stapp.setBandwidth(false);
            g_stapp.freeFrameBuf();
            free(frame);
            cbOnError(cb, kErrorUnableToProcess, 0);
            return;
        } else {
            // Non-zero during verify: distinguish genuine face mismatch vs positioning hint
            int8_t acq = mapSenseTimeToAcquired(ret);
            if (ret != 1 && acq == kAcqInsufficient) {
                mismatchCount++;
                if (mismatchCount >= 10) {
                    ALOGI("Auth failed after %d mismatch frames (last stErr=%d)", mismatchCount, ret);
                    g_camera.stop();
                    g_stapp.setBandwidth(false);
                    g_stapp.freeFrameBuf();
                    free(frame);
                    cbTransactVoid(cb, kTxCbOnAuthenticationFailed);
                    return;
                }
            }
            int64_t now = monotonicMs();
            if (now - lastHintMs >= 400) {
                cbOnAuthenticationFrame(cb, acq, 0);
                lastHintMs = now;
            }
        }
    }

    if (!finished) {
        g_camera.stop();
        g_stapp.setBandwidth(false);
        g_stapp.freeFrameBuf();
        free(frame);
        ALOGI("Auth cancelled (%d frames)", frameCount);
        cbOnError(cb, kErrorCanceled, 0);
    }
}

static void *workerThreadMain(void *) {
    while (true) {
        pthread_mutex_lock(&g_qMtx);
        while (!g_qHead) {
            pthread_cond_wait(&g_qCv, &g_qMtx);
        }
        WorkItem *w = g_qHead;
        g_qHead = w->next;
        if (!g_qHead) g_qTail = nullptr;
        pthread_mutex_unlock(&g_qMtx);

        switch (w->type) {
            case WORK_SET_USER:
                if (g_stapp.init()) {
                    g_stapp.setUserId();
                    int32_t ids[kMaxEnrollments] = {};
                    int32_t cnt = 0;
                    g_stapp.enumerate(ids, &cnt, &g_cachedAuthId);
                    ALOGI("Session active user ready: enrolled=%d authId=0x%llx",
                          cnt, (unsigned long long)g_cachedAuthId);
                }
                break;

            case WORK_GEN_CHALLENGE:
                g_activeChallenge = randomNonZeroInt64();
                cbTransactInt64(w->cb, kTxCbOnChallengeGenerated, g_activeChallenge);
                break;

            case WORK_REVOKE_CHALLENGE:
                g_activeChallenge = 0;
                cbTransactInt64(w->cb, kTxCbOnChallengeRevoked, w->arg64);
                break;

            case WORK_ENROLL:
                doEnroll(w);
                break;

            case WORK_AUTHENTICATE:
                doAuthenticate(w);
                break;

            case WORK_DETECT:
                cbOnError(w->cb, kErrorUnableToProcess, 0);
                break;

            case WORK_ENUMERATE: {
                int32_t ids[kMaxEnrollments] = {};
                int32_t cnt = 0;
                if (g_stapp.init()) {
                    g_stapp.enumerate(ids, &cnt, &g_cachedAuthId);
                }
                ALOGI("enumerateEnrollments -> %d face(s)", cnt);
                cbOnInt32Array(w->cb, kTxCbOnEnrollmentsEnumerated, ids, cnt);
                break;
            }

            case WORK_REMOVE: {
                if (g_stapp.init()) {
                    for (int32_t i = 0; i < w->removeCount; ++i) {
                        int ret = g_stapp.removeFace(w->removeIds[i]);
                        ALOGI("removeFace(%d) -> %d", w->removeIds[i], ret);
                    }
                    int32_t ids[kMaxEnrollments] = {};
                    int32_t cnt = 0;
                    g_stapp.enumerate(ids, &cnt, &g_cachedAuthId);
                }
                cbOnInt32Array(w->cb, kTxCbOnEnrollmentsRemoved, w->removeIds, w->removeCount);
                break;
            }

            case WORK_GET_FEATURES: {
                int8_t feats[2];
                int32_t n = 0;
                if (g_featRequireAttention) feats[n++] = 0; // Feature::REQUIRE_ATTENTION
                if (g_featRequireDiversity) feats[n++] = 1; // Feature::REQUIRE_DIVERSE_POSES
                cbOnFeaturesRetrieved(w->cb, feats, n);
                break;
            }

            case WORK_SET_FEATURE:
                if (w->feature == 0) g_featRequireAttention = w->enabled;
                else if (w->feature == 1) g_featRequireDiversity = w->enabled;
                cbOnFeatureSet(w->cb, w->feature);
                break;

            case WORK_GET_AUTH_ID: {
                int32_t ids[kMaxEnrollments] = {};
                int32_t cnt = 0;
                int64_t aid = 0;
                if (g_stapp.init()) {
                    g_stapp.enumerate(ids, &cnt, &aid);
                    if (aid != 0) g_cachedAuthId = aid;
                }
                cbTransactInt64(w->cb, kTxCbOnAuthenticatorIdRetrieved, g_cachedAuthId);
                break;
            }

            case WORK_INVALIDATE_AUTH_ID:
                g_cachedAuthId = randomNonZeroInt64();
                cbTransactInt64(w->cb, kTxCbOnAuthenticatorIdInvalid, g_cachedAuthId);
                break;

            case WORK_RESET_LOCKOUT:
                cbTransactVoid(w->cb, kTxCbOnLockoutCleared);
                break;

            case WORK_CLOSE:
                g_camera.stop();
                g_stapp.freeFrameBuf();
                cbTransactVoid(w->cb, kTxCbOnSessionClosed);
                break;
        }

        freeWork(w);
    }
    return nullptr;
}

// ============================================================================
// ICancellationSignal Binder Implementation
// ============================================================================
struct CancelData {
    uint64_t opId;
};

static void *cancelOnCreate(void *args) { return args; }
static void cancelOnDestroy(void *userData) { free(userData); }

static binder_status_t cancelOnTransact(AIBinder *binder, transaction_code_t code,
                                        const AParcel * /*in*/, AParcel *out) {
    CancelData *d = (CancelData *)AIBinder_getUserData(binder);
    if (code == kTxGetInterfaceVersion) {
        writeStatusOk(out);
        AParcel_writeInt32(out, kCommonVersion);
        return STATUS_OK;
    }
    if (code == kTxGetInterfaceHash) {
        writeStatusOk(out);
        writeCStr(out, kCommonHash);
        return STATUS_OK;
    }
    if (code == kTxCancel) {
        if (d) requestCancelOp(d->opId);
        return STATUS_OK;
    }
    return STATUS_UNKNOWN_TRANSACTION;
}

static AIBinder *createCancellationBinder(uint64_t opId) {
    CancelData *d = (CancelData *)malloc(sizeof(CancelData));
    d->opId = opId;
    AIBinder *b = AIBinder_new(g_cancelClass, d);
    AIBinder_markVintfStability(b);
    return b;
}

// ============================================================================
// ISession Binder Implementation
// ============================================================================
struct SessionData {
    int32_t sensorId;
    int32_t userId;
    AIBinder *cb;
};

static void onCallbackBinderDied(void * /*cookie*/) {
    ALOGW("ISessionCallback binder died; aborting any active face operation");
    requestCancelOp(0);
}

static void *sessionOnCreate(void *args) { return args; }
static void sessionOnDestroy(void *userData) {
    SessionData *s = (SessionData *)userData;
    if (s) {
        if (s->cb) {
            if (g_cbDeathRecipient) {
                AIBinder_unlinkToDeath(s->cb, g_cbDeathRecipient, nullptr);
            }
            AIBinder_decStrong(s->cb);
        }
        free(s);
    }
}

static uint64_t beginNewActiveOp() {
    pthread_mutex_lock(&g_qMtx);
    uint64_t opId = ++g_nextOpId;
    g_activeOpId = opId;
    g_cancelledOpId = 0;
    pthread_mutex_unlock(&g_qMtx);
    g_camera.wakeAbort();
    return opId;
}

static binder_status_t sessionOnTransact(AIBinder *binder, transaction_code_t code,
                                         const AParcel *in, AParcel *out) {
    SessionData *s = (SessionData *)AIBinder_getUserData(binder);
    if (!s) return STATUS_BAD_VALUE;

    if (code == kTxGetInterfaceVersion) {
        writeStatusOk(out);
        AParcel_writeInt32(out, kFaceInterfaceVersion);
        return STATUS_OK;
    }
    if (code == kTxGetInterfaceHash) {
        writeStatusOk(out);
        writeCStr(out, kFaceInterfaceHash);
        return STATUS_OK;
    }

    switch (code) {
        case kTxSessGenerateChallenge:
            enqueueWork(allocWork(WORK_GEN_CHALLENGE, s->cb, 0));
            return writeStatusOk(out);

        case kTxSessRevokeChallenge: {
            int64_t ch = 0;
            AParcel_readInt64(in, &ch);
            WorkItem *w = allocWork(WORK_REVOKE_CHALLENGE, s->cb, 0);
            w->arg64 = ch;
            enqueueWork(w);
            return writeStatusOk(out);
        }

        case kTxSessGetEnrollmentConfig: {
            int8_t enrollType = 0;
            AParcel_readByte(in, &enrollType);
            writeStatusOk(out);
            AParcel_writeInt32(out, 0); // empty EnrollmentStageConfig[]
            return STATUS_OK;
        }

        case kTxSessEnroll:
        case kTxSessEnrollWithContext: {
            if (!skipTypedParcelable(in)) return STATUS_BAD_VALUE; // HardwareAuthToken
            int8_t enrollmentType = 0;
            if (AParcel_readByte(in, &enrollmentType) != STATUS_OK) return STATUS_BAD_VALUE;
            ByteVec features = {nullptr, 0};
            if (AParcel_readByteArray(in, &features, allocByteVec) != STATUS_OK) {
                free(features.data);
                return STATUS_BAD_VALUE;
            }
            free(features.data);

            native_handle_t *previewNh = nullptr;
            if (!readTypedNativeHandle(in, &previewNh)) {
                return STATUS_BAD_VALUE;
            }
            if (code == kTxSessEnrollWithContext) {
                skipTypedParcelable(in); // OperationContext
            }

            uint64_t opId = beginNewActiveOp();
            WorkItem *w = allocWork(WORK_ENROLL, s->cb, opId);
            w->previewHandle = previewNh;
            enqueueWork(w);

            AIBinder *cancel = createCancellationBinder(opId);
            writeStatusOk(out);
            AParcel_writeStrongBinder(out, cancel);
            AIBinder_decStrong(cancel);
            return STATUS_OK;
        }

        case kTxSessAuthenticate:
        case kTxSessAuthenticateWithContext: {
            int64_t operationId = 0;
            if (AParcel_readInt64(in, &operationId) != STATUS_OK) return STATUS_BAD_VALUE;
            if (code == kTxSessAuthenticateWithContext) {
                skipTypedParcelable(in); // OperationContext
            }

            uint64_t opId = beginNewActiveOp();
            WorkItem *w = allocWork(WORK_AUTHENTICATE, s->cb, opId);
            w->arg64 = operationId;
            enqueueWork(w);

            AIBinder *cancel = createCancellationBinder(opId);
            writeStatusOk(out);
            AParcel_writeStrongBinder(out, cancel);
            AIBinder_decStrong(cancel);
            return STATUS_OK;
        }

        case kTxSessDetectInteraction:
        case kTxSessDetectInteractionWithContext: {
            if (code == kTxSessDetectInteractionWithContext) {
                skipTypedParcelable(in);
            }
            uint64_t opId = beginNewActiveOp();
            enqueueWork(allocWork(WORK_DETECT, s->cb, opId));
            AIBinder *cancel = createCancellationBinder(opId);
            writeStatusOk(out);
            AParcel_writeStrongBinder(out, cancel);
            AIBinder_decStrong(cancel);
            return STATUS_OK;
        }

        case kTxSessEnumerateEnrollments:
            enqueueWork(allocWork(WORK_ENUMERATE, s->cb, 0));
            return writeStatusOk(out);

        case kTxSessRemoveEnrollments: {
            Int32Vec ids = {nullptr, 0};
            if (AParcel_readInt32Array(in, &ids, allocInt32Vec) != STATUS_OK) {
                free(ids.data);
                return STATUS_BAD_VALUE;
            }
            WorkItem *w = allocWork(WORK_REMOVE, s->cb, 0);
            int32_t n = (ids.len > 8) ? 8 : (ids.len > 0 ? ids.len : 0);
            for (int32_t i = 0; i < n; ++i) w->removeIds[i] = ids.data[i];
            w->removeCount = n;
            free(ids.data);
            enqueueWork(w);
            return writeStatusOk(out);
        }

        case kTxSessGetFeatures:
            enqueueWork(allocWork(WORK_GET_FEATURES, s->cb, 0));
            return writeStatusOk(out);

        case kTxSessSetFeature: {
            if (!skipTypedParcelable(in)) return STATUS_BAD_VALUE; // HardwareAuthToken
            int8_t feat = 0;
            bool en = false;
            AParcel_readByte(in, &feat);
            AParcel_readBool(in, &en);
            WorkItem *w = allocWork(WORK_SET_FEATURE, s->cb, 0);
            w->feature = feat;
            w->enabled = en;
            enqueueWork(w);
            return writeStatusOk(out);
        }

        case kTxSessGetAuthenticatorId:
            enqueueWork(allocWork(WORK_GET_AUTH_ID, s->cb, 0));
            return writeStatusOk(out);

        case kTxSessInvalidateAuthenticatorId:
            enqueueWork(allocWork(WORK_INVALIDATE_AUTH_ID, s->cb, 0));
            return writeStatusOk(out);

        case kTxSessResetLockout:
            skipTypedParcelable(in); // HardwareAuthToken
            enqueueWork(allocWork(WORK_RESET_LOCKOUT, s->cb, 0));
            return writeStatusOk(out);

        case kTxSessClose:
            requestCancelOp(0);
            enqueueWork(allocWork(WORK_CLOSE, s->cb, 0));
            return writeStatusOk(out);

        case kTxSessOnContextChanged:
            skipTypedParcelable(in); // OperationContext
            return writeStatusOk(out);

        default:
            return STATUS_UNKNOWN_TRANSACTION;
    }
}

// ============================================================================
// IFace Binder Implementation
// ============================================================================
static void writeComponentInfo(AParcel *p, const char *compId, const char *hwVer,
                               const char *fwVer, const char *serial, const char *swVer) {
    AParcel_writeInt32(p, 1); // non-null element
    int32_t start = beginParcelable(p);
    writeCStr(p, compId);
    writeCStr(p, hwVer);
    writeCStr(p, fwVer);
    writeCStr(p, serial);
    writeCStr(p, swVer);
    endParcelable(p, start);
}

static void writeSensorProps(AParcel *p) {
    AParcel_writeInt32(p, 1); // array length = 1
    AParcel_writeInt32(p, 1); // non-null SensorProps[0]
    int32_t spStart = beginParcelable(p);

    // CommonProps (non-null)
    AParcel_writeInt32(p, 1);
    int32_t cpStart = beginParcelable(p);
    AParcel_writeInt32(p, kSensorId);
    AParcel_writeByte(p, kStrengthConvenience);
    AParcel_writeInt32(p, kMaxEnrollments);
    // ComponentInfo[2]
    AParcel_writeInt32(p, 2);
    writeComponentInfo(p, "faceSensor", "meizu-front", "1.0.0", "00000001", "");
    writeComponentInfo(p, "faceAlgo", "", "", "", "stapp64-1.0");
    endParcelable(p, cpStart);

    AParcel_writeByte(p, kFaceSensorTypeRgb);
    AParcel_writeBool(p, true);    // halControlsPreview
    AParcel_writeInt32(p, 0);      // previewDisplayId
    AParcel_writeInt32(p, 480);    // enrollPreviewWidth
    AParcel_writeInt32(p, 640);    // enrollPreviewHeight
    AParcel_writeFloat(p, 100.0f); // enrollTranslationX
    AParcel_writeFloat(p, 50.0f);  // enrollTranslationY
    AParcel_writeFloat(p, 1.0f);   // enrollPreviewScale
    AParcel_writeBool(p, false);   // supportsDetectInteraction
    endParcelable(p, spStart);
}

static void *faceOnCreate(void *args) { return args; }
static void faceOnDestroy(void *) {}

static binder_status_t faceOnTransact(AIBinder * /*binder*/, transaction_code_t code,
                                      const AParcel *in, AParcel *out) {
    if (code == kTxGetInterfaceVersion) {
        writeStatusOk(out);
        AParcel_writeInt32(out, kFaceInterfaceVersion);
        return STATUS_OK;
    }
    if (code == kTxGetInterfaceHash) {
        writeStatusOk(out);
        writeCStr(out, kFaceInterfaceHash);
        return STATUS_OK;
    }
    if (code == kTxFaceGetSensorProps) {
        writeStatusOk(out);
        writeSensorProps(out);
        return STATUS_OK;
    }
    if (code == kTxFaceCreateSession) {
        int32_t sensorId = 0, userId = 0;
        AIBinder *cb = nullptr;
        if (AParcel_readInt32(in, &sensorId) != STATUS_OK ||
            AParcel_readInt32(in, &userId) != STATUS_OK ||
            AParcel_readStrongBinder(in, &cb) != STATUS_OK || !cb) {
            if (cb) AIBinder_decStrong(cb);
            return STATUS_BAD_VALUE;
        }
        if (!AIBinder_associateClass(cb, g_cbClass)) {
            ALOGE("createSession: callback binder class mismatch");
            AIBinder_decStrong(cb);
            return STATUS_BAD_VALUE;
        }
        ALOGI("createSession(sensorId=%d, userId=%d)", sensorId, userId);

        requestCancelOp(0);

        SessionData *sd = (SessionData *)calloc(1, sizeof(SessionData));
        sd->sensorId = sensorId;
        sd->userId = userId;
        sd->cb = cb; // takes ownership of ref from readStrongBinder
        if (g_cbDeathRecipient) {
            AIBinder_linkToDeath(cb, g_cbDeathRecipient, nullptr);
        }

        AIBinder *sessBinder = AIBinder_new(g_sessionClass, sd);
        AIBinder_markVintfStability(sessBinder);

        enqueueWork(allocWork(WORK_SET_USER, cb, 0));

        writeStatusOk(out);
        AParcel_writeStrongBinder(out, sessBinder);
        AIBinder_decStrong(sessBinder);
        return STATUS_OK;
    }
    return STATUS_UNKNOWN_TRANSACTION;
}

static void *cbDummyCreate(void *args) { return args; }
static void cbDummyDestroy(void *) {}
static binder_status_t cbDummyTransact(AIBinder *, transaction_code_t, const AParcel *, AParcel *) {
    return STATUS_UNKNOWN_TRANSACTION;
}

// ============================================================================
// Main Entrypoint
// ============================================================================
int main() {
    ALOGI("Starting Meizu 20 INFINITY AIDL Face HAL Bridge (V3, stapp64)");

    // Pre-initialize stapp64 so first unlock/enroll has zero cold-start delay
    g_stapp.init();

    pthread_t worker;
    pthread_create(&worker, nullptr, workerThreadMain, nullptr);
    pthread_detach(worker);

    g_faceClass = AIBinder_Class_define(kFaceDescriptor, faceOnCreate, faceOnDestroy, faceOnTransact);
    g_sessionClass = AIBinder_Class_define(kSessionDescriptor, sessionOnCreate, sessionOnDestroy, sessionOnTransact);
    g_cancelClass = AIBinder_Class_define(kCancelDescriptor, cancelOnCreate, cancelOnDestroy, cancelOnTransact);
    g_cbClass = AIBinder_Class_define(kCallbackDescriptor, cbDummyCreate, cbDummyDestroy, cbDummyTransact);
    g_cbDeathRecipient = AIBinder_DeathRecipient_new(onCallbackBinderDied);

    ABinderProcess_setThreadPoolMaxThreadCount(4);
    ABinderProcess_startThreadPool();

    AIBinder *faceBinder = AIBinder_new(g_faceClass, nullptr);
    AIBinder_markVintfStability(faceBinder);

    binder_status_t st = AServiceManager_addService(faceBinder, kFaceInstance);
    if (st != STATUS_OK) {
        ALOGE("AServiceManager_addService(%s) failed: %d", kFaceInstance, st);
        AIBinder_decStrong(faceBinder);
        return 1;
    }

    ALOGI("Registered %s successfully", kFaceInstance);
    ABinderProcess_joinThreadPool();
    AIBinder_decStrong(faceBinder);
    return 0;
}
