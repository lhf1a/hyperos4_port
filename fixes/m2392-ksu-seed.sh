#!/system/bin/sh
# One-shot first-boot seeder for Meizu 20 INFINITY (m2392) HyperOS 4 root builds.
# Installs default KSU modules, configures SukiSU Nova/SUSFS/OMK/HMA defaults, and sets up
# Cross-Device Services & dev-profile ro.debuggable coherence.

SENTINEL="/data/adb/.m2392_ksu_seeded_v1"
SRC="/product/etc/m2392_ksu"
LOG="/data/adb/m2392_ksu_seed.log"

[ -f "$SENTINEL" ] && exit 0
[ -d "$SRC" ] || exit 0

ENABLE_EARLY_ADB=0
OS_PATCH_DATE="2026-10-01"
if [ -f "$SRC/build_profile" ]; then
    # shellcheck disable=SC1091
    . "$SRC/build_profile"
fi

mkdir -p /data/adb
chmod 0700 /data/adb

log() {
    printf '%s | %s\n' "$(date '+%F %T' 2>/dev/null || echo boot)" "$*" >> "$LOG"
}

log "=== m2392 HyperOS 4 KSU first-boot seed start (early_adb=${ENABLE_EARLY_ADB}) ==="

# Wait for PackageManager service & user 0 CE storage to be ready
i=0
while [ "$i" -lt 90 ]; do
    if [ "$(getprop sys.user.0.ce_available 2>/dev/null)" = "true" ] && \
       pm path android >/dev/null 2>&1; then
        break
    fi
    sleep 2
    i=$((i + 2))
done

install_apk_retry() {
    apk="$1"
    pkg="$2"
    [ -f "$apk" ] || return 1
    pm path "$pkg" >/dev/null 2>&1 && return 0
    for _try in 1 2 3 4 5; do
        if pm install -r --user 0 "$apk" >>"$LOG" 2>&1; then
            return 0
        fi
        sleep 3
    done
    return 1
}

OK=1

# 1. Verify SukiSU Nova Manager APK (preinstalled via /product/data-app by HyperOS PreinstallApp)
if ! pm path com.sukisu.nova >/dev/null 2>&1; then
    for cand in /product/data-app/com.sukisu.nova-*/com.sukisu.nova-*.apk "$SRC"/SukiSU_Nova_*-arm64-v8a-release.apk; do
        [ -f "$cand" ] || continue
        if install_apk_retry "$cand" com.sukisu.nova; then
            log "SukiSU Nova manager APK installed from $cand"
            break
        fi
    done
fi
if pm path com.sukisu.nova >/dev/null 2>&1; then
    log "SukiSU Nova manager APK ready"
else
    log "WARN: SukiSU Nova manager APK not yet visible via pm"
fi

# 2. Bootstrap /data/adb/ksud + /data/adb/ksu/bin/{busybox,resetprop}
if [ ! -x /data/adb/ksud ]; then
    "$SRC/ksud" install >>"$LOG" 2>&1 || true
fi
if [ ! -x /data/adb/ksud ]; then
    cp -f "$SRC/ksud" /data/adb/ksud
    chmod 0755 /data/adb/ksud
    /data/adb/ksud install >>"$LOG" 2>&1 || true
fi
log "ksud ready: $(/data/adb/ksud --version 2>&1 || echo unknown)"

# 3. Install default KSU modules in single-pass order:
#    Install normal modules (01..06) FIRST and meta-overlayfs (00) LAST so ksud never
#    hits "Metamodule installation blocked (Reboot to apply changes first)".
#    (device_faker_gfx's 3 vendor sphal proxy .so libs and AmbientStreaming are already
#     baked natively into the ROM partitions, so 01..06 do not need overlay mounts.)
install_ksu_mod() {
    z="$1"
    mod_id="$2"
    [ -f "$SRC/$z" ] || return 0
    if [ -d "/data/adb/modules/$mod_id" ] || [ -d "/data/adb/modules_update/$mod_id" ]; then
        log "SKIP (already installed): $z ($mod_id)"
        return 0
    fi
    if [ "$mod_id" = "hide_list_loader" ] && [ -f /data/adb/hide_list_loader/state/fp ]; then
        log "SKIP (already deployed): $z"
        return 0
    fi
    log "Installing $z ..."
    if /data/adb/ksud module install "$SRC/$z" >>"$LOG" 2>&1; then
        log "OK: $z"
        return 0
    else
        log "FAIL: $z"
        OK=0
        return 1
    fi
}

install_ksu_mod 01_zygisk_next.zip zygisksu
install_ksu_mod 02_keymint.zip oh_my_keymint
install_ksu_mod 03_hma_oss.zip hma_oss_zygisk
install_ksu_mod 04_fusehide.zip zygisk_fusehide
install_ksu_mod 05_hide_list_loader.zip hide_list_loader
install_ksu_mod 06_device_faker_gfx.zip device_faker
install_ksu_mod 00_meta_overlayfs.zip meta-overlayfs

# 4. Ensure HMA-OSS & FuseHide manager APKs are installed
for hma_apk in /data/adb/modules_update/hma_oss_zygisk/manager.apk /data/adb/modules/hma_oss_zygisk/manager.apk; do
    if [ -f "$hma_apk" ]; then
        if install_apk_retry "$hma_apk" org.frknkrc44.hma_oss; then
            log "HMA-OSS manager APK ready"
        else
            log "FAIL: pm install HMA-OSS manager failed"
            OK=0
        fi
        break
    fi
done
if [ -f "$SRC/04_fusehide.zip" ]; then
    if install_apk_retry "$SRC/04_fusehide.zip" io.github.xiaotong6666.fusehide; then
        log "FuseHide manager APK ready"
    else
        log "WARN: pm install FuseHide manager failed (module still active)"
    fi
fi

# 5. Configure SukiSU Nova kernel features & SUSFS hiding rules
/data/adb/ksud feature set selinux_hide 1 >>"$LOG" 2>&1 || true
/data/adb/ksud feature set shell_su_adb_only 1 >>"$LOG" 2>&1 || true
if [ "$ENABLE_EARLY_ADB" = "1" ]; then
    /data/adb/ksud feature set adb_root 1 >>"$LOG" 2>&1 || true
fi
/data/adb/ksud feature save >>"$LOG" 2>&1 || true

/data/adb/ksud susfs config hide_sus_mnts_for_non_su_procs add >>"$LOG" 2>&1 || true
/data/adb/ksud susfs config avc_log_spoofing add >>"$LOG" 2>&1 || true
/data/adb/ksud susfs config sus_path add /data/adb >>"$LOG" 2>&1 || true
/data/adb/ksud susfs config sus_map add /dev/__properties__/u:object_r:qemu_sf_lcd_density_prop:s0 >>"$LOG" 2>&1 || true
/data/adb/ksud susfs config sus_map add /dev/__properties__/u:object_r:qemu_hw_prop:s0 >>"$LOG" 2>&1 || true
/data/adb/ksud susfs config priority_uid_filter add com.sukisu.nova,io.github.xiaotong6666.fusehide,org.frknkrc44.hma_oss,com.termux >>"$LOG" 2>&1 || true

# 6. Pre-seed CustomMyKeymint (OMK): Keybox, injector scope, SOTER Forge, offline PIF profile
OMK_DIR=/data/misc/keystore/omk
mkdir -p "$OMK_DIR/data" "$OMK_DIR/logs" /data/adb/omk
chown 1017:1017 "$OMK_DIR" "$OMK_DIR/data" "$OMK_DIR/logs"
chmod 0770 "$OMK_DIR" "$OMK_DIR/data" "$OMK_DIR/logs"
chcon -R u:object_r:keystore_data_file:s0 "$OMK_DIR" 2>/dev/null || true

if [ -f "$SRC/keybox.xml" ]; then
    cp -f "$SRC/keybox.xml" "$OMK_DIR/keybox.xml"
    chown 1017:1017 "$OMK_DIR/keybox.xml"
    chmod 0600 "$OMK_DIR/keybox.xml"
    chcon u:object_r:keystore_data_file:s0 "$OMK_DIR/keybox.xml" 2>/dev/null || true
    for mod_dir in /data/adb/modules_update/oh_my_keymint /data/adb/modules/oh_my_keymint; do
        [ -d "$mod_dir" ] || continue
        cp -f "$SRC/keybox.xml" "$mod_dir/keybox.xml"
        chmod 0600 "$mod_dir/keybox.xml"
    done
    log "OMK keybox.xml seeded"
else
    log "INFO: no staged keybox.xml in $SRC (import via OMK WebUI if needed)"
fi

if [ -f "$SRC/injector.toml" ]; then
    cp -f "$SRC/injector.toml" "$OMK_DIR/injector.toml"
    chown 1017:1017 "$OMK_DIR/injector.toml"
    chmod 0600 "$OMK_DIR/injector.toml"
    chcon u:object_r:keystore_data_file:s0 "$OMK_DIR/injector.toml" 2>/dev/null || true
    for mod_dir in /data/adb/modules_update/oh_my_keymint /data/adb/modules/oh_my_keymint; do
        [ -d "$mod_dir" ] || continue
        cp -f "$SRC/injector.toml" "$mod_dir/injector.toml"
        chmod 0644 "$mod_dir/injector.toml"
    done
    log "OMK injector.toml seeded"
fi

# Enable OMK built-in Zygisk SOTER Forge (exact 1-byte file containing '1')
printf '1' > /data/adb/omk/soter_forge.conf
chmod 0600 /data/adb/omk/soter_forge.conf
log "OMK Zygisk SOTER Forge enabled"

# Seed offline OMK built-in Zygisk PIF profile (mustang_beta; spoof_build=true, spoof_props=true, spoof_vending_build=false)
if [ -f "$SRC/pif_fingerprint.json" ] && [ ! -f "$OMK_DIR/data/pif_fingerprint.json" ]; then
    cp -f "$SRC/pif_fingerprint.json" "$OMK_DIR/data/pif_fingerprint.json"
    chown 1017:1017 "$OMK_DIR/data/pif_fingerprint.json"
    chmod 0600 "$OMK_DIR/data/pif_fingerprint.json"
    chcon u:object_r:keystore_data_file:s0 "$OMK_DIR/data/pif_fingerprint.json" 2>/dev/null || true
    log "OMK offline PIF profile seeded"
fi
# Yield ROM built-in MeizuPifHooks to OMK Zygisk PIF + Hardware Keybox Attestation
setprop persist.sys.pihooks.disable true >/dev/null 2>&1 || true

# 7. Install one-shot Boot-2 OMK finalizer:
#    - Re-asserts selinux_hide (in case Boot-1 returned EAGAIN before reboot)
#    - Syncs /data/adb/boot_hash from OMK-generated config.toml vb_hash
#    - Keeps OMK config.toml log_level at "info"
#    - Self-deletes once finished
mkdir -p /data/adb/boot-completed.d
cat <<'OMK_INIT_EOF' > /data/adb/boot-completed.d/m2392_omk_init.sh
#!/system/bin/sh
(
    # Ensure selinux_hide is enabled & persisted on active KSU boot
    if [ -x /data/adb/ksud ]; then
        /data/adb/ksud feature set selinux_hide 1 >/dev/null 2>&1 || true
        /data/adb/ksud feature save >/dev/null 2>&1 || true
    fi

    OMK_CFG=/data/misc/keystore/omk/config.toml
    i=0
    while [ "$i" -lt 60 ]; do
        [ -f "$OMK_CFG" ] && [ -S /data/misc/keystore/omk/rpc.sock ] && break
        sleep 2
        i=$((i + 2))
    done

    if [ -f "$OMK_CFG" ]; then
        if grep -q 'log_level = "debug"' "$OMK_CFG" 2>/dev/null; then
            sed -i 's/log_level = "debug"/log_level = "info"/g' "$OMK_CFG" 2>/dev/null || true
            chown 1017:1017 "$OMK_CFG" 2>/dev/null || true
            chmod 0660 "$OMK_CFG" 2>/dev/null || true
            : > /data/adb/omk/restart.keymint
        fi

        vb_hash=$(sed -n 's/^[[:space:]]*vb_hash[[:space:]]*=[[:space:]]*"\([0-9a-fA-F]\{64,128\}\)".*/\1/p' "$OMK_CFG" | head -n 1)
        if [ -n "$vb_hash" ]; then
            printf '%s\n' "$vb_hash" > /data/adb/boot_hash
            chmod 0600 /data/adb/boot_hash
            if [ -x /data/adb/ksu/bin/resetprop ]; then
                /data/adb/ksu/bin/resetprop -n ro.boot.vbmeta.digest "$vb_hash" >/dev/null 2>&1 || true
            fi
            rm -f /data/adb/boot-completed.d/m2392_omk_init.sh
        fi
    fi
) &
OMK_INIT_EOF
chmod 0755 /data/adb/boot-completed.d/m2392_omk_init.sh

# 8. Dev-profile pre-Zygote ro.debuggable coherence (keeps early ADB + SukiSU Nova adb_root intact
#    while preventing Build.IS_DEBUGGABLE vs ro.debuggable mismatch in Duck Detector)
if [ "$ENABLE_EARLY_ADB" = "1" ]; then
    mkdir -p /data/adb/post-fs-data.d
    cat <<'COH_EOF' > /data/adb/post-fs-data.d/fix_duck_coherence.sh
#!/system/bin/sh
# Reset ro.debuggable before Zygote starts so Build.IS_DEBUGGABLE matches ro.debuggable=0
# (early ADB before post-fs-data stays enabled; adb root works via SukiSU Nova adb_root=1)
RESETPROP=/data/adb/ksu/bin/resetprop
if [ -x "$RESETPROP" ]; then
    "$RESETPROP" -n ro.debuggable 0 >/dev/null 2>&1 || true
    "$RESETPROP" -n ro.force.debuggable 0 >/dev/null 2>&1 || true
fi
COH_EOF
    chmod 0755 /data/adb/post-fs-data.d/fix_duck_coherence.sh
    log "Installed dev pre-Zygote ro.debuggable coherence hook"
fi

# 9. Google Cross-Device Services / Nearby runtime listener & HyperOS PowerKeeper Doze keepalive
cat <<'CDS_EOF' > /data/adb/boot-completed.d/m2392_cross_device_keepalive.sh
#!/system/bin/sh
(
    i=0
    while [ "$i" -lt 60 ]; do
        [ "$(getprop sys.user.0.ce_available 2>/dev/null)" = "true" ] && \
            pm path com.google.ambient.streaming >/dev/null 2>&1 && break
        sleep 2
        i=$((i + 2))
    done

    if pm path com.google.ambient.streaming >/dev/null 2>&1; then
        cmd notification allow_listener \
            com.google.ambient.streaming/com.google.ambient.streaming.service.CdsNotificationListenerService \
            >/dev/null 2>&1 || true
        # Re-apply after HyperOS PowerKeeper settles
        sleep 20
        dumpsys deviceidle whitelist +com.google.ambient.streaming >/dev/null 2>&1 || true
        appops set com.google.ambient.streaming RUN_IN_BACKGROUND allow >/dev/null 2>&1 || true
        appops set com.google.ambient.streaming RUN_ANY_IN_BACKGROUND allow >/dev/null 2>&1 || true
    fi

    cur="$(settings get secure nearby_sharing_component 2>/dev/null)"
    if [ -z "$cur" ] || [ "$cur" = "null" ]; then
        settings put secure nearby_sharing_component \
            com.google.android.gms/com.google.android.gms.nearby.sharing.main.MainActivity \
            >/dev/null 2>&1 || true
    fi
) &
CDS_EOF
chmod 0755 /data/adb/boot-completed.d/m2392_cross_device_keepalive.sh
sh /data/adb/boot-completed.d/m2392_cross_device_keepalive.sh >/dev/null 2>&1 || true

# Compact resetprop areas
if [ -x /data/adb/ksu/bin/resetprop ]; then
    /data/adb/ksu/bin/resetprop -c >>"$LOG" 2>&1 || true
fi

if [ "$OK" = "1" ]; then
    : > "$SENTINEL"
    chmod 0600 "$SENTINEL"
    log "=== m2392 HyperOS 4 KSU first-boot seed complete ==="
else
    log "=== m2392 HyperOS 4 KSU first-boot seed finished with errors (will retry next boot) ==="
fi
exit 0
