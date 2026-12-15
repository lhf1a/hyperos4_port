/*
 * Minimal zero-overhead AOSP AudioEffect v3.0 passthrough stub for
 * android.media.audiofx.MiSound (UUID 5b8e36a5-144a-4c38-b1d7-0002a5d5c51b).
 *
 * HyperOS 4 MiSound.apk unconditionally casts its effect controller to
 * MiSoundUtils (d0.d) in several UI paths even when Dolby Atmos DAP is active.
 * Providing an EFFECT_FLAG_NO_PROCESS stub allows MiSoundUtils to initialize
 * cleanly with zero CPU load while Dolby Atmos (libswdap.so) handles all audio
 * processing.
 */
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define AUDIO_EFFECT_LIBRARY_TAG 0x41454C54U /* "AELT" */
#define EFFECT_LIBRARY_API_VERSION_3_0 0x00030000U
#define EFFECT_CONTROL_API_VERSION_2_0 0x00020000U
#define EFFECT_STRING_LEN_MAX 64

#define EFFECT_FLAG_TYPE_INSERT   (0x0U << 0)
#define EFFECT_FLAG_INSERT_LAST   (0x2U << 3)
#define EFFECT_FLAG_NO_PROCESS    (0x1U << 17)

enum {
    EFFECT_CMD_INIT = 0,
    EFFECT_CMD_SET_CONFIG = 1,
    EFFECT_CMD_RESET = 2,
    EFFECT_CMD_ENABLE = 3,
    EFFECT_CMD_DISABLE = 4,
    EFFECT_CMD_SET_PARAM = 5,
    EFFECT_CMD_SET_PARAM_DEFERRED = 6,
    EFFECT_CMD_SET_PARAM_COMMIT = 7,
    EFFECT_CMD_GET_PARAM = 8,
    EFFECT_CMD_SET_DEVICE = 9,
    EFFECT_CMD_SET_VOLUME = 10,
    EFFECT_CMD_SET_AUDIO_MODE = 11,
    EFFECT_CMD_SET_CONFIG_REVERSE = 12,
    EFFECT_CMD_SET_INPUT_DEVICE = 13,
    EFFECT_CMD_GET_CONFIG = 14,
    EFFECT_CMD_GET_CONFIG_REVERSE = 15,
    EFFECT_CMD_GET_FEATURE_SUPPORTED_CONFIGS = 16,
    EFFECT_CMD_GET_FEATURE_CONFIG = 17,
    EFFECT_CMD_SET_FEATURE_CONFIG = 18,
    EFFECT_CMD_SET_AUDIO_SOURCE = 19,
    EFFECT_CMD_OFFLOAD = 20,
    EFFECT_CMD_FIRST_PROPRIETARY = 0x10000,
};

typedef struct {
    uint32_t timeLow;
    uint16_t timeMid;
    uint16_t timeHiAndVersion;
    uint16_t clockSeq;
    uint8_t  node[6];
} effect_uuid_t;

typedef struct {
    effect_uuid_t type;
    effect_uuid_t uuid;
    uint32_t apiVersion;
    uint32_t flags;
    uint16_t cpuLoad;
    uint16_t memoryUsage;
    char name[EFFECT_STRING_LEN_MAX];
    char implementor[EFFECT_STRING_LEN_MAX];
} effect_descriptor_t;

typedef struct {
    int32_t  status;
    uint32_t psize;
    uint32_t vsize;
    char     data[];
} effect_param_t;

typedef struct audio_buffer_s {
    size_t frameCount;
    union {
        void    *raw;
        float   *f32;
        int32_t *s32;
        int16_t *s16;
        uint8_t *u8;
    };
} audio_buffer_t;

struct effect_interface_s;
typedef struct effect_interface_s **effect_handle_t;

struct effect_interface_s {
    int32_t (*process)(effect_handle_t self,
                       audio_buffer_t *inBuffer,
                       audio_buffer_t *outBuffer);
    int32_t (*command)(effect_handle_t self,
                       uint32_t cmdCode,
                       uint32_t cmdSize,
                       void *pCmdData,
                       uint32_t *replySize,
                       void *pReplyData);
    int32_t (*get_descriptor)(effect_handle_t self,
                              effect_descriptor_t *pDescriptor);
    int32_t (*process_reverse)(effect_handle_t self,
                               audio_buffer_t *inBuffer,
                               audio_buffer_t *outBuffer);
};

typedef struct {
    uint32_t tag;
    uint32_t version;
    const char *name;
    const char *implementor;
    int32_t (*create_effect)(const effect_uuid_t *uuid,
                             int32_t sessionId,
                             int32_t ioId,
                             effect_handle_t *pHandle);
    int32_t (*release_effect)(effect_handle_t handle);
    int32_t (*get_descriptor)(const effect_uuid_t *uuid,
                              effect_descriptor_t *pDescriptor);
    void *reserved;
} audio_effect_library_t;

/* EFFECT_TYPE_NULL: ec7178ec-e5e1-4432-a3f4-4657e6795210 */
/* MISOUND UUID:     5b8e36a5-144a-4c38-b1d7-0002a5d5c51b */
static const effect_descriptor_t g_misound_desc = {
    .type = { 0xec7178ec, 0xe5e1, 0x4432, 0xa3f4, { 0x46, 0x57, 0xe6, 0x79, 0x52, 0x10 } },
    .uuid = { 0x5b8e36a5, 0x144a, 0x4c38, 0xb1d7, { 0x00, 0x02, 0xa5, 0xd5, 0xc5, 0x1b } },
    .apiVersion = EFFECT_CONTROL_API_VERSION_2_0,
    .flags = EFFECT_FLAG_TYPE_INSERT | EFFECT_FLAG_INSERT_LAST | EFFECT_FLAG_NO_PROCESS,
    .cpuLoad = 0,
    .memoryUsage = 0,
    .name = "MiSound Stub",
    .implementor = "Meizu m2392 Port",
};

typedef struct {
    const struct effect_interface_s *itfe;
    int enabled;
} stub_ctx_t;

/* Process-lifetime parameter store (indexed by 32-bit param ID < 64) so
 * MiSound.getEnabled() (param 0x19) and getMusic() (param 0x04) reflect the
 * last value set by MiSoundUtils across Activity restarts. */
static int32_t g_params[64];

static int32_t stub_process(effect_handle_t self,
                            audio_buffer_t *inBuffer,
                            audio_buffer_t *outBuffer) {
    (void)self;
    if (!inBuffer || !outBuffer) return -EINVAL;
    if (inBuffer->raw && outBuffer->raw && inBuffer->raw != outBuffer->raw) {
        memcpy(outBuffer->raw, inBuffer->raw, inBuffer->frameCount * sizeof(int16_t) * 2);
    }
    return 0;
}

static int32_t stub_command(effect_handle_t self,
                            uint32_t cmdCode,
                            uint32_t cmdSize,
                            void *pCmdData,
                            uint32_t *replySize,
                            void *pReplyData) {
    stub_ctx_t *ctx = (stub_ctx_t *)self;
    if (!ctx) return -EINVAL;

    switch (cmdCode) {
        case EFFECT_CMD_INIT:
        case EFFECT_CMD_SET_CONFIG:
        case EFFECT_CMD_RESET:
        case EFFECT_CMD_SET_DEVICE:
        case EFFECT_CMD_SET_VOLUME:
        case EFFECT_CMD_SET_AUDIO_MODE:
        case EFFECT_CMD_SET_CONFIG_REVERSE:
        case EFFECT_CMD_SET_INPUT_DEVICE:
        case EFFECT_CMD_SET_AUDIO_SOURCE:
        case EFFECT_CMD_OFFLOAD:
            if (replySize && *replySize >= sizeof(int32_t) && pReplyData) {
                *(int32_t *)pReplyData = 0;
            }
            return 0;

        case EFFECT_CMD_SET_PARAM:
        case EFFECT_CMD_SET_PARAM_DEFERRED:
        case EFFECT_CMD_SET_PARAM_COMMIT:
            if (pCmdData && cmdSize >= sizeof(effect_param_t) + sizeof(int32_t)) {
                effect_param_t *cmd = (effect_param_t *)pCmdData;
                uint32_t psize_aligned = (cmd->psize + 3U) & ~3U;
                if (cmd->psize >= sizeof(int32_t) && cmd->vsize >= sizeof(int32_t) &&
                    cmdSize >= sizeof(effect_param_t) + psize_aligned + sizeof(int32_t)) {
                    uint32_t pid = 0;
                    int32_t val = 0;
                    memcpy(&pid, cmd->data, sizeof(pid));
                    memcpy(&val, cmd->data + psize_aligned, sizeof(val));
                    if (pid < 64U) {
                        g_params[pid] = val;
                    }
                }
            }
            if (replySize && *replySize >= sizeof(int32_t) && pReplyData) {
                *(int32_t *)pReplyData = 0;
            }
            return 0;

        case EFFECT_CMD_ENABLE:
            ctx->enabled = 1;
            if (replySize && *replySize >= sizeof(int32_t) && pReplyData) {
                *(int32_t *)pReplyData = 0;
            }
            return 0;

        case EFFECT_CMD_DISABLE:
            ctx->enabled = 0;
            if (replySize && *replySize >= sizeof(int32_t) && pReplyData) {
                *(int32_t *)pReplyData = 0;
            }
            return 0;

        case EFFECT_CMD_GET_PARAM: {
            if (!pCmdData || cmdSize < sizeof(effect_param_t) ||
                !pReplyData || !replySize || *replySize < sizeof(effect_param_t)) {
                return -EINVAL;
            }
            effect_param_t *cmd = (effect_param_t *)pCmdData;
            effect_param_t *rep = (effect_param_t *)pReplyData;
            uint32_t psize_aligned = (cmd->psize + 3U) & ~3U;
            uint32_t header_and_p = (uint32_t)sizeof(effect_param_t) + psize_aligned;
            if (*replySize < header_and_p) return -EINVAL;
            memcpy(rep, cmd, sizeof(effect_param_t) + cmd->psize);
            rep->status = 0;
            uint32_t avail = *replySize - header_and_p;
            uint32_t vlen = rep->vsize <= avail ? rep->vsize : avail;
            if (vlen > 0) {
                memset(rep->data + psize_aligned, 0, vlen);
                if (cmd->psize >= sizeof(int32_t) && vlen >= sizeof(int32_t)) {
                    uint32_t pid = 0;
                    memcpy(&pid, cmd->data, sizeof(pid));
                    if (pid < 64U) {
                        int32_t val = g_params[pid];
                        memcpy(rep->data + psize_aligned, &val, sizeof(val));
                    }
                }
            }
            rep->vsize = vlen;
            *replySize = header_and_p + vlen;
            return 0;
        }

        default:
            if (replySize && *replySize >= sizeof(int32_t) && pReplyData) {
                *(int32_t *)pReplyData = 0;
            }
            return 0;
    }
}

static int32_t stub_get_descriptor(effect_handle_t self,
                                   effect_descriptor_t *pDescriptor) {
    (void)self;
    if (!pDescriptor) return -EINVAL;
    *pDescriptor = g_misound_desc;
    return 0;
}

static const struct effect_interface_s g_stub_itfe = {
    .process = stub_process,
    .command = stub_command,
    .get_descriptor = stub_get_descriptor,
    .process_reverse = NULL,
};

static int32_t lib_create(const effect_uuid_t *uuid,
                          int32_t sessionId,
                          int32_t ioId,
                          effect_handle_t *pHandle) {
    (void)sessionId;
    (void)ioId;
    if (!uuid || !pHandle) return -EINVAL;
    if (memcmp(uuid, &g_misound_desc.uuid, sizeof(effect_uuid_t)) != 0) return -ENOENT;
    stub_ctx_t *ctx = (stub_ctx_t *)calloc(1, sizeof(stub_ctx_t));
    if (!ctx) return -ENOMEM;
    ctx->itfe = &g_stub_itfe;
    *pHandle = (effect_handle_t)ctx;
    return 0;
}

static int32_t lib_release(effect_handle_t handle) {
    if (!handle) return -EINVAL;
    free(handle);
    return 0;
}

static int32_t lib_get_descriptor(const effect_uuid_t *uuid,
                                  effect_descriptor_t *pDescriptor) {
    if (!uuid || !pDescriptor) return -EINVAL;
    if (memcmp(uuid, &g_misound_desc.uuid, sizeof(effect_uuid_t)) != 0) return -ENOENT;
    *pDescriptor = g_misound_desc;
    return 0;
}

__attribute__((visibility("default")))
audio_effect_library_t AELI = {
    .tag = AUDIO_EFFECT_LIBRARY_TAG,
    .version = EFFECT_LIBRARY_API_VERSION_3_0,
    .name = "MiSound Stub Library",
    .implementor = "Meizu m2392 Port",
    .create_effect = lib_create,
    .release_effect = lib_release,
    .get_descriptor = lib_get_descriptor,
    .reserved = NULL,
};
