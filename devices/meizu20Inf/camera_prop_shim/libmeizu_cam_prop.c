/*
 * Meizu 20 INFINITY (m2392) Camera HAL Property Identity Shim
 *
 * Stock Flyme 12.5.1 vendor camera algorithm libraries (ArcSoft 3SAT optical
 * zoom, Super Night, HDR v5, Portrait Bokeh/Distortion, BeautyShot) verify an
 * HMAC license over "<ro.product.model>,<ro.product.manufacturer>,ArcSoft"
 * ("MEIZU 20 Inf,meizu,ArcSoft"). On HyperOS 4, global ro.product.manufacturer
 * and ro.product.brand must remain "Xiaomi" for framework compatibility, so we
 * scope stock Flyme Meizu product identity strictly inside the vendor camera
 * provider process via DF_1_GLOBAL symbol interposition.
 */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <string.h>
#include <sys/system_properties.h>

typedef int (*sys_prop_get_fn)(const char *, char *);
typedef const prop_info *(*sys_prop_find_fn)(const char *);

static sys_prop_get_fn g_real_prop_get;
static sys_prop_find_fn g_real_prop_find;

static void resolve_real_funcs(void) {
    if (g_real_prop_get && g_real_prop_find)
        return;
    void *libc_h = dlopen("libc.so", RTLD_NOW | RTLD_NOLOAD);
    if (!libc_h)
        libc_h = dlopen("libc.so", RTLD_NOW);
    if (libc_h) {
        if (!g_real_prop_get)
            g_real_prop_get = (sys_prop_get_fn)dlsym(libc_h, "__system_property_get");
        if (!g_real_prop_find)
            g_real_prop_find = (sys_prop_find_fn)dlsym(libc_h, "__system_property_find");
    }
    if (!g_real_prop_get)
        g_real_prop_get = (sys_prop_get_fn)dlsym(RTLD_NEXT, "__system_property_get");
    if (!g_real_prop_find)
        g_real_prop_find = (sys_prop_find_fn)dlsym(RTLD_NEXT, "__system_property_find");
}

__attribute__((constructor))
static void init_meizu_cam_prop(void) {
    resolve_real_funcs();
}

static const char *lookup_meizu_override(const char *name) {
    if (!name)
        return NULL;
    if (!strcmp(name, "ro.product.manufacturer") ||
        !strcmp(name, "ro.product.system.manufacturer") ||
        !strcmp(name, "ro.product.product.manufacturer") ||
        !strcmp(name, "ro.product.system_ext.manufacturer") ||
        !strcmp(name, "ro.product.odm.manufacturer") ||
        !strcmp(name, "ro.product.brand") ||
        !strcmp(name, "ro.product.system.brand") ||
        !strcmp(name, "ro.product.product.brand") ||
        !strcmp(name, "ro.product.system_ext.brand") ||
        !strcmp(name, "ro.product.odm.brand")) {
        return "meizu";
    }
    if (!strcmp(name, "ro.product.model") ||
        !strcmp(name, "ro.product.system.model") ||
        !strcmp(name, "ro.product.product.model") ||
        !strcmp(name, "ro.product.system_ext.model") ||
        !strcmp(name, "ro.product.odm.model")) {
        return "MEIZU 20 Inf";
    }
    if (!strcmp(name, "ro.product.device") ||
        !strcmp(name, "ro.product.system.device") ||
        !strcmp(name, "ro.product.product.device") ||
        !strcmp(name, "ro.product.system_ext.device") ||
        !strcmp(name, "ro.product.odm.device")) {
        return "meizu20Inf";
    }
    if (!strcmp(name, "ro.product.name") ||
        !strcmp(name, "ro.product.system.name") ||
        !strcmp(name, "ro.product.product.name") ||
        !strcmp(name, "ro.product.system_ext.name") ||
        !strcmp(name, "ro.product.odm.name")) {
        return "meizu_20Inf_CN";
    }
    return NULL;
}

static const char *redirect_to_vendor_prop(const char *name) {
    if (!name)
        return NULL;
    if (!strcmp(name, "ro.product.manufacturer") ||
        !strcmp(name, "ro.product.system.manufacturer") ||
        !strcmp(name, "ro.product.product.manufacturer") ||
        !strcmp(name, "ro.product.system_ext.manufacturer") ||
        !strcmp(name, "ro.product.odm.manufacturer")) {
        return "ro.product.vendor.manufacturer";
    }
    if (!strcmp(name, "ro.product.brand") ||
        !strcmp(name, "ro.product.system.brand") ||
        !strcmp(name, "ro.product.product.brand") ||
        !strcmp(name, "ro.product.system_ext.brand") ||
        !strcmp(name, "ro.product.odm.brand")) {
        return "ro.product.vendor.brand";
    }
    if (!strcmp(name, "ro.product.model") ||
        !strcmp(name, "ro.product.system.model") ||
        !strcmp(name, "ro.product.product.model") ||
        !strcmp(name, "ro.product.system_ext.model") ||
        !strcmp(name, "ro.product.odm.model")) {
        return "ro.product.vendor.model";
    }
    if (!strcmp(name, "ro.product.device") ||
        !strcmp(name, "ro.product.system.device") ||
        !strcmp(name, "ro.product.product.device") ||
        !strcmp(name, "ro.product.system_ext.device") ||
        !strcmp(name, "ro.product.odm.device")) {
        return "ro.product.vendor.device";
    }
    if (!strcmp(name, "ro.product.name") ||
        !strcmp(name, "ro.product.system.name") ||
        !strcmp(name, "ro.product.product.name") ||
        !strcmp(name, "ro.product.system_ext.name") ||
        !strcmp(name, "ro.product.odm.name")) {
        return "ro.product.vendor.name";
    }
    return name;
}

__attribute__((visibility("default")))
int __system_property_get(const char *name, char *value) {
    if (!value)
        return 0;
    const char *ov = lookup_meizu_override(name);
    if (ov) {
        size_t len = strlen(ov);
        if (len >= PROP_VALUE_MAX)
            len = PROP_VALUE_MAX - 1;
        memcpy(value, ov, len);
        value[len] = '\0';
        return (int)len;
    }
    resolve_real_funcs();
    if (g_real_prop_get)
        return g_real_prop_get(name, value);
    value[0] = '\0';
    return 0;
}

__attribute__((visibility("default")))
const prop_info *__system_property_find(const char *name) {
    resolve_real_funcs();
    if (!g_real_prop_find)
        return NULL;
    return g_real_prop_find(redirect_to_vendor_prop(name));
}

__attribute__((visibility("default")))
int property_get(const char *key, char *value, const char *default_value) {
    if (!value)
        return 0;
    int len = __system_property_get(key, value);
    if (len > 0)
        return len;
    if (default_value) {
        size_t dlen = strlen(default_value);
        if (dlen >= PROP_VALUE_MAX)
            dlen = PROP_VALUE_MAX - 1;
        memcpy(value, default_value, dlen);
        value[dlen] = '\0';
        return (int)dlen;
    }
    value[0] = '\0';
    return 0;
}
