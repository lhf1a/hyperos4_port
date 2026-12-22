// SPDX-License-Identifier: Apache-2.0
//
// Meizu 20 INFINITY (m2392, Linux 6.18 qcom_battmgr) <->
// Xiaomi HyperOS 4 (vendor.xiaomi.hardware.micharge.IMiCharge/default V2) Bridge HAL
//
// Pure C-ABI libbinder_ndk service implementing all 56 IMiCharge V2 transactions
// backed by /sys/class/power_supply/{battery,usb,wireless}/* and /sys/class/udc/*.

#include <android/binder_ibinder.h>
#include <android/binder_parcel.h>
#include <android/binder_status.h>
#include <android/log.h>

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define LOG_TAG "MeizuMiChargeBridge"
#define ALOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define ALOGW(...) __android_log_print(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__)
#define ALOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

extern "C" {
binder_status_t AServiceManager_addService(AIBinder *binder, const char *instance);
void ABinderProcess_setThreadPoolMaxThreadCount(uint32_t numThreads);
void ABinderProcess_startThreadPool(void);
void ABinderProcess_joinThreadPool(void);
void AIBinder_markVintfStability(AIBinder *binder);
}

static const char *kMiChargeDescriptor = "vendor.xiaomi.hardware.micharge.IMiCharge";
static const char *kMiChargeInstance = "vendor.xiaomi.hardware.micharge.IMiCharge/default";
static const int32_t kMiChargeVersion = 2;
static const char *kMiChargeHash = "f8886a701012d522ea9977256f52b3c47596963d";

enum MiChargeTx : transaction_code_t {
    TX_GET_BATTERY_AUTHENTIC = 0x01,
    TX_GET_BATTERY_CAPACITY = 0x02,
    TX_GET_BATTERY_CHARGE_FULL = 0x03,
    TX_GET_BATTERY_CHARGE_TYPE = 0x04,
    TX_GET_BATTERY_CYCLE_COUNT = 0x05,
    TX_GET_BATTERY_IBAT = 0x06,
    TX_GET_BATTERY_RESISTANCE = 0x07,
    TX_GET_BATTERY_SOH = 0x08,
    TX_GET_BATTERY_TBAT = 0x09,
    TX_GET_BATTERY_THERMAL_LEVEL = 0x0a,
    TX_GET_BATTERY_VBAT = 0x0b,
    TX_GET_BT_TRANSFER_START_STATE = 0x0c,
    TX_GET_CAR_CHARGING_TYPE = 0x0d,
    TX_GET_CHARGING_POWER_MAX = 0x0e,
    TX_GET_COOL_MODE_STATE = 0x0f,
    TX_GET_FAST_CHARGE_MODE_STATUS = 0x10,
    TX_GET_INPUT_SUSPEND_STATE = 0x11,
    TX_GET_MI_CHARGE_PATH = 0x12,
    TX_GET_NIGHT_CHARGING_STATE = 0x13,
    TX_GET_PS_VALUE = 0x14,
    TX_GET_PD_APDO_MAX = 0x15,
    TX_GET_PD_AUTHENTICATION = 0x16,
    TX_GET_QUICK_CHARGE_TYPE = 0x17,
    TX_GET_SB_STATE = 0x18,
    TX_GET_SOC_DECIMAL = 0x19,
    TX_GET_SOC_DECIMAL_RATE = 0x1a,
    TX_GET_TX_ADAPT = 0x1b,
    TX_GET_USB_CURRENT = 0x1c,
    TX_GET_USB_VOLTAGE = 0x1d,
    TX_GET_WIRELESS_CHARGING_STATUS = 0x1e,
    TX_GET_WIRELESS_FW_STATUS = 0x1f,
    TX_GET_WIRELESS_REVERSE_STATUS = 0x20,
    TX_IS_BATTERY_LIFE_FUNC_SUPPORTED = 0x21,
    TX_IS_DP_CONNECTED = 0x22,
    TX_IS_FUNCTION_SUPPORTED = 0x23,
    TX_IS_USB32 = 0x24,
    TX_IS_WIRELESS_CHARGING_SUPPORTED = 0x25,
    TX_IS_WIRELESS_FW_UPDATE_SUPPORTED = 0x26,
    TX_SET_BT_STATE = 0x27,
    TX_SET_BT_TRANSFER_START_STATE = 0x28,
    TX_SET_COOL_MODE_STATE = 0x29,
    TX_SET_INPUT_SUSPEND_STATE = 0x2a,
    TX_SET_MI_CHARGE_PATH = 0x2b,
    TX_SET_NIGHT_CHARGING_STATE = 0x2c,
    TX_SET_RX_CR = 0x2d,
    TX_SET_SB_STATE = 0x2e,
    TX_SET_SM_COUNT_RESET = 0x2f,
    TX_SET_UPDATE_WIRELESS_FW = 0x30,
    TX_SET_WIRELESS_CHARGING_ENABLED = 0x31,
    TX_SET_WLS_TX_SPEED = 0x32,
    TX_GET_TYPEC_COMMON_INFO = 0x33,
    TX_SET_TYPEC_COMMON_INFO = 0x34,
    TX_GET_CHARGE_COMMON_INFO = 0x35,
    TX_SET_CHARGE_COMMON_INFO = 0x36,
    TX_GET_BATTERY_COMMON_INFO = 0x37,
    TX_SET_BATTERY_COMMON_INFO = 0x38,
    TX_GET_INTERFACE_HASH = 0x00fffffe,
    TX_GET_INTERFACE_VERSION = 0x00ffffff,
};

struct ParcelStrBuf {
    char *buf = nullptr;
    int32_t len = 0;
};

static bool parcelStrAllocator(void *stringData, int32_t length, char **buffer) {
    ParcelStrBuf *s = static_cast<ParcelStrBuf *>(stringData);
    if (length < 0) {
        s->buf = nullptr;
        s->len = 0;
        *buffer = nullptr;
        return true;
    }
    char *p = static_cast<char *>(calloc(1, static_cast<size_t>(length) + 1));
    if (!p) {
        return false;
    }
    s->buf = p;
    s->len = length;
    *buffer = p;
    return true;
}

static bool readParcelString(const AParcel *in, char *out, size_t cap) {
    if (cap == 0) {
        return false;
    }
    out[0] = '\0';
    ParcelStrBuf s;
    if (AParcel_readString(in, &s, parcelStrAllocator) != STATUS_OK) {
        free(s.buf);
        return false;
    }
    if (s.buf) {
        snprintf(out, cap, "%s", s.buf);
        free(s.buf);
    }
    return true;
}

static binder_status_t writeStatusOk(AParcel *out) {
    AStatus *st = AStatus_newOk();
    binder_status_t rc = AParcel_writeStatusHeader(out, st);
    AStatus_delete(st);
    return rc;
}

static binder_status_t replyString(AParcel *out, const char *val) {
    if (!val) {
        val = "";
    }
    binder_status_t rc = writeStatusOk(out);
    if (rc != STATUS_OK) {
        return rc;
    }
    return AParcel_writeString(out, val, static_cast<int32_t>(strlen(val)));
}

static binder_status_t replyInt32(AParcel *out, int32_t val) {
    binder_status_t rc = writeStatusOk(out);
    if (rc != STATUS_OK) {
        return rc;
    }
    return AParcel_writeInt32(out, val);
}

static binder_status_t replyBool(AParcel *out, bool val) {
    binder_status_t rc = writeStatusOk(out);
    if (rc != STATUS_OK) {
        return rc;
    }
    return AParcel_writeBool(out, val);
}

static bool readSysfsTrimmed(const char *path, char *out, size_t cap) {
    if (!path || !out || cap == 0) {
        return false;
    }
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        return false;
    }
    ssize_t n = read(fd, out, cap - 1);
    close(fd);
    if (n <= 0) {
        out[0] = '\0';
        return false;
    }
    out[n] = '\0';
    while (n > 0 && (out[n - 1] == '\n' || out[n - 1] == '\r' ||
                     out[n - 1] == ' ' || out[n - 1] == '\t')) {
        out[--n] = '\0';
    }
    return n > 0;
}

static void readSysfsOrDefault(const char *path, const char *fallback, char *out, size_t cap) {
    if (!readSysfsTrimmed(path, out, cap)) {
        snprintf(out, cap, "%s", fallback);
    }
}

static int writeSysfsStr(const char *path, const char *val) {
    if (!path || !val) {
        return -EINVAL;
    }
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        ALOGE("open(%s) for write failed: %s", path, strerror(errno));
        return -errno;
    }
    size_t len = strlen(val);
    ssize_t n = write(fd, val, len);
    int err = (n < 0) ? -errno : (static_cast<size_t>(n) == len ? 0 : -EIO);
    close(fd);
    if (err != 0) {
        ALOGE("write(%s, %s) failed: %d", path, val, err);
    }
    return err;
}

static bool isSafeNodeName(const char *name) {
    if (!name || !name[0]) {
        return false;
    }
    for (const char *p = name; *p; ++p) {
        unsigned char c = static_cast<unsigned char>(*p);
        if (!(isalnum(c) || c == '_' || c == '-')) {
            return false;
        }
    }
    return true;
}

static void resolveCommonNode(const char *key, const char *primaryDir, char *out, size_t cap) {
    if (!key || !key[0]) {
        snprintf(out, cap, "0");
        return;
    }

    // Explicit aliases used across Xiaomi PowerKeeper / SecurityCenter / MiuiBatteryServiceImpl
    if (strcmp(key, "quick_charge_type") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/usb/quick_charge_type", "0", out, cap);
        return;
    }
    if (strcmp(key, "power_max") == 0 || strcmp(key, "apdo_max") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/usb/power_max", "0", out, cap);
        return;
    }
    if (strcmp(key, "pd_verifed") == 0 || strcmp(key, "pd_verified") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/usb/pd_verified", "0", out, cap);
        return;
    }
    if (strcmp(key, "soc_decimal") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/usb/soc_decimal", "0", out, cap);
        return;
    }
    if (strcmp(key, "soc_decimal_rate") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/usb/soc_decimal_rate", "0", out, cap);
        return;
    }
    if (strcmp(key, "real_type") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/usb/real_type", "Unknown", out, cap);
        return;
    }
    if (strcmp(key, "tx_adapter") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/wireless/tx_adapter", "0", out, cap);
        return;
    }
    if (strcmp(key, "signal_strength") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/wireless/signal_strength", "0", out, cap);
        return;
    }
    if (strcmp(key, "reverse_chg_mode") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/wireless/reverse_chg_enable", "0", out, cap);
        return;
    }
    if (strcmp(key, "reverse_chg_state") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/wireless/reverse_chg_stat", "0", out, cap);
        return;
    }
    if (strcmp(key, "soh") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/battery/state_of_health", "100", out, cap);
        return;
    }
    if (strcmp(key, "resistance") == 0 || strcmp(key, "resistance_id") == 0) {
        readSysfsOrDefault("/sys/class/power_supply/battery/internal_resistance", "0", out, cap);
        return;
    }
    if (strcmp(key, "authentic") == 0) {
        snprintf(out, cap, "1");
        return;
    }
    if (strcmp(key, "typec_mode") == 0) {
        char online[16] = {0};
        readSysfsOrDefault("/sys/class/power_supply/usb/online", "0", online, sizeof(online));
        snprintf(out, cap, "%s", strcmp(online, "1") == 0 ? "Sink" : "Nothing attached");
        return;
    }

    if (isSafeNodeName(key)) {
        const char *dirs[4] = {
            primaryDir,
            "/sys/class/power_supply/usb",
            "/sys/class/power_supply/battery",
            "/sys/class/power_supply/wireless",
        };
        for (int i = 0; i < 4; ++i) {
            if (!dirs[i]) {
                continue;
            }
            char path[256];
            snprintf(path, sizeof(path), "%s/%s", dirs[i], key);
            if (readSysfsTrimmed(path, out, cap)) {
                return;
            }
        }
    }

    snprintf(out, cap, "0");
}

static bool detectUsb32(void) {
    DIR *dir = opendir("/sys/class/udc");
    if (!dir) {
        return false;
    }
    bool isSuperSpeed = false;
    struct dirent *ent;
    while ((ent = readdir(dir)) != nullptr) {
        if (ent->d_name[0] == '.') {
            continue;
        }
        char path[256];
        char speed[64] = {0};
        snprintf(path, sizeof(path), "/sys/class/udc/%s/current_speed", ent->d_name);
        if (readSysfsTrimmed(path, speed, sizeof(speed)) &&
            strncmp(speed, "super-speed", 11) == 0) {
            isSuperSpeed = true;
            break;
        }
    }
    closedir(dir);
    return isSuperSpeed;
}

static void *onCreate(void *args) {
    return args;
}

static void onDestroy(void * /*userData*/) {}

static binder_status_t onTransact(AIBinder * /*binder*/, transaction_code_t code,
                                  const AParcel *in, AParcel *out) {
    char buf[128] = {0};
    char key[128] = {0};
    char arg2[128] = {0};

    switch (code) {
    case TX_GET_BATTERY_AUTHENTIC:
        return replyString(out, "1");
    case TX_GET_BATTERY_CAPACITY:
        readSysfsOrDefault("/sys/class/power_supply/battery/capacity", "50", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_BATTERY_CHARGE_FULL:
        readSysfsOrDefault("/sys/class/power_supply/battery/charge_full", "4800000", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_BATTERY_CHARGE_TYPE: {
        char online[16] = {0};
        readSysfsOrDefault("/sys/class/power_supply/usb/online", "0", online, sizeof(online));
        if (strcmp(online, "1") == 0 &&
            readSysfsTrimmed("/sys/class/power_supply/usb/real_type", buf, sizeof(buf)) &&
            strcmp(buf, "Unknown") != 0) {
            return replyString(out, buf);
        }
        readSysfsOrDefault("/sys/class/power_supply/battery/charge_type", "Unknown", buf, sizeof(buf));
        return replyString(out, buf);
    }
    case TX_GET_BATTERY_CYCLE_COUNT:
        readSysfsOrDefault("/sys/class/power_supply/battery/cycle_count", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_BATTERY_IBAT:
        readSysfsOrDefault("/sys/class/power_supply/battery/current_now", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_BATTERY_RESISTANCE:
        readSysfsOrDefault("/sys/class/power_supply/battery/internal_resistance", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_BATTERY_SOH:
        readSysfsOrDefault("/sys/class/power_supply/battery/state_of_health", "100", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_BATTERY_TBAT:
        readSysfsOrDefault("/sys/class/power_supply/battery/temp", "250", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_BATTERY_THERMAL_LEVEL:
        return replyString(out, "0");
    case TX_GET_BATTERY_VBAT:
        readSysfsOrDefault("/sys/class/power_supply/battery/voltage_now", "4000000", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_BT_TRANSFER_START_STATE:
    case TX_GET_CAR_CHARGING_TYPE:
    case TX_GET_COOL_MODE_STATE:
    case TX_GET_INPUT_SUSPEND_STATE:
    case TX_GET_NIGHT_CHARGING_STATE:
    case TX_GET_PS_VALUE:
    case TX_GET_SB_STATE:
    case TX_GET_WIRELESS_FW_STATUS:
        return replyString(out, "0");
    case TX_GET_WIRELESS_REVERSE_STATUS:
        readSysfsOrDefault("/sys/class/power_supply/wireless/reverse_chg_stat", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_FAST_CHARGE_MODE_STATUS:
        return replyString(out, "1");
    case TX_GET_CHARGING_POWER_MAX:
    case TX_GET_PD_APDO_MAX:
        readSysfsOrDefault("/sys/class/power_supply/usb/power_max", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_PD_AUTHENTICATION:
        readSysfsOrDefault("/sys/class/power_supply/usb/pd_verified", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_QUICK_CHARGE_TYPE:
        readSysfsOrDefault("/sys/class/power_supply/usb/quick_charge_type", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_SOC_DECIMAL:
        readSysfsOrDefault("/sys/class/power_supply/usb/soc_decimal", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_SOC_DECIMAL_RATE:
        readSysfsOrDefault("/sys/class/power_supply/usb/soc_decimal_rate", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_TX_ADAPT:
        readSysfsOrDefault("/sys/class/power_supply/wireless/tx_adapter", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_USB_CURRENT:
        readSysfsOrDefault("/sys/class/power_supply/usb/current_now", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_USB_VOLTAGE:
        readSysfsOrDefault("/sys/class/power_supply/usb/voltage_now", "0", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_WIRELESS_CHARGING_STATUS:
        // IMiCharge.getWirelessChargingStatus() maps "1" -> 0 (enabled), "0" -> 1 (disabled)
        readSysfsOrDefault("/sys/class/power_supply/wireless/reverse_chg_enable", "0", buf, sizeof(buf));
        return replyString(out, buf);

    case TX_GET_MI_CHARGE_PATH:
        readParcelString(in, key, sizeof(key));
        resolveCommonNode(key, "/sys/class/power_supply/usb", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_TYPEC_COMMON_INFO:
        readParcelString(in, key, sizeof(key));
        resolveCommonNode(key, "/sys/class/power_supply/usb", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_CHARGE_COMMON_INFO:
        readParcelString(in, key, sizeof(key));
        resolveCommonNode(key, "/sys/class/power_supply/usb", buf, sizeof(buf));
        return replyString(out, buf);
    case TX_GET_BATTERY_COMMON_INFO:
        readParcelString(in, key, sizeof(key));
        resolveCommonNode(key, "/sys/class/power_supply/battery", buf, sizeof(buf));
        return replyString(out, buf);

    case TX_IS_BATTERY_LIFE_FUNC_SUPPORTED:
    case TX_IS_DP_CONNECTED:
    case TX_IS_WIRELESS_FW_UPDATE_SUPPORTED:
        return replyInt32(out, 0);
    case TX_IS_USB32:
        return replyInt32(out, detectUsb32() ? 1 : 0);
    case TX_IS_WIRELESS_CHARGING_SUPPORTED:
        return replyInt32(out, 1);
    case TX_IS_FUNCTION_SUPPORTED: {
        readParcelString(in, key, sizeof(key));
        bool supported = (strcmp(key, "soc_decimal") == 0 ||
                          strcmp(key, "quick_charge") == 0 ||
                          strcmp(key, "wireless_charge") == 0);
        return replyBool(out, supported);
    }

    case TX_SET_BT_STATE:
    case TX_SET_BT_TRANSFER_START_STATE:
    case TX_SET_COOL_MODE_STATE:
    case TX_SET_INPUT_SUSPEND_STATE:
    case TX_SET_NIGHT_CHARGING_STATE:
    case TX_SET_RX_CR:
    case TX_SET_SB_STATE:
    case TX_SET_SM_COUNT_RESET:
    case TX_SET_UPDATE_WIRELESS_FW:
    case TX_SET_WLS_TX_SPEED:
        readParcelString(in, key, sizeof(key));
        return replyInt32(out, 0);

    case TX_SET_WIRELESS_CHARGING_ENABLED: {
        bool en = false;
        if (AParcel_readBool(in, &en) != STATUS_OK) {
            return replyInt32(out, -EINVAL);
        }
        int rc = writeSysfsStr("/sys/class/power_supply/wireless/reverse_chg_enable",
                               en ? "1" : "0");
        return replyInt32(out, rc);
    }

    case TX_SET_MI_CHARGE_PATH:
    case TX_SET_TYPEC_COMMON_INFO:
    case TX_SET_CHARGE_COMMON_INFO:
    case TX_SET_BATTERY_COMMON_INFO:
        readParcelString(in, key, sizeof(key));
        readParcelString(in, arg2, sizeof(arg2));
        if (strcmp(key, "reverse_chg_mode") == 0) {
            bool en = (strcmp(arg2, "1") == 0);
            int rc = writeSysfsStr("/sys/class/power_supply/wireless/reverse_chg_enable",
                                   en ? "1" : "0");
            return replyInt32(out, rc);
        }
        return replyInt32(out, 0);

    case TX_GET_INTERFACE_HASH:
        return replyString(out, kMiChargeHash);
    case TX_GET_INTERFACE_VERSION:
        return replyInt32(out, kMiChargeVersion);

    default:
        ALOGW("Unhandled IMiCharge transaction: 0x%x", code);
        return STATUS_UNKNOWN_TRANSACTION;
    }
}

int main(void) {
    ABinderProcess_setThreadPoolMaxThreadCount(4);
    ABinderProcess_startThreadPool();

    AIBinder_Class *clazz = AIBinder_Class_define(kMiChargeDescriptor, onCreate, onDestroy, onTransact);
    if (!clazz) {
        ALOGE("AIBinder_Class_define failed");
        return 1;
    }

    AIBinder *binder = AIBinder_new(clazz, nullptr);
    if (!binder) {
        ALOGE("AIBinder_new failed");
        return 1;
    }

    AIBinder_markVintfStability(binder);

    binder_status_t st = AServiceManager_addService(binder, kMiChargeInstance);
    if (st != STATUS_OK) {
        ALOGE("AServiceManager_addService(%s) failed: %d", kMiChargeInstance, st);
        AIBinder_decStrong(binder);
        return 1;
    }

    ALOGI("Registered %s (V%d)", kMiChargeInstance, kMiChargeVersion);
    ABinderProcess_joinThreadPool();
    AIBinder_decStrong(binder);
    return 0;
}
