#!/system/bin/sh
# One-shot first-boot self-heal for the preinstalled SukiSU Nova Manager.
#
# Why this exists:
#   The SukiSU kernel injects the [ksu_driver] supercall fd into manager app
#   processes only when zygote spawns them (setresuid hook) AND throne_tracker
#   has already crowned com.sukisu.nova. The manager home card shows
#   "未安装 / Not installed" whenever that probe fails (HomeViewModel:
#   ksuVersion = if (isManager) Natives.version else null).
#
#   After a wiped /data (fresh install or factory reset), the crown waits for
#   HyperOS PreinstallApp to copy /product/data-app/com.sukisu.nova-1 into
#   /data/app and PackageManager to rewrite packages.list; the kernel's
#   pkg_observer (packages.list rename hook) then crowns within seconds. A
#   manager launched inside that window runs without the driver fd, and the
#   fd is never added to an already-running process -- so it keeps showing
#   "未安装" until its process is restarted.
#
#   This hook force-stops such a stuck process once, so the next launch is
#   healthy. Sentinel-gated: runs only on the first boot after wipe/flash
#   (also covers same-lineage upgrades, where the sentinel is new).

SENTINEL="/data/adb/.m2392_su_manager_selfheal_v1"
PKG="com.sukisu.nova"
LOG="/data/adb/m2392_su_manager_selfheal.log"

[ -f "$SENTINEL" ] && exit 0
[ -d /data/adb ] || mkdir -p /data/adb 2>/dev/null
chmod 0700 /data/adb 2>/dev/null

log() {
    printf '%s | %s\n' "$(date '+%F %T' 2>/dev/null || echo boot)" "$*" >> "$LOG"
}

log "=== m2392 SU manager self-heal start ==="

# Wait for PackageManager & user 0 CE storage (same guard as m2392-ksu-seed.sh)
i=0
while [ "$i" -lt 90 ]; do
    if [ "$(getprop sys.user.0.ce_available 2>/dev/null)" = "true" ] && \
       pm path android >/dev/null 2>&1; then
        break
    fi
    sleep 2
    i=$((i + 2))
done

# Bounded monitor (~15 min): force-stop a manager process that is alive
# without the kernel driver fd. Such a process can never recover on its
# own; a 30 s cooldown separates consecutive force-stops.
i=0
COOLDOWN=0
STOPS=0
while [ "$i" -lt 180 ]; do
    if [ "$COOLDOWN" -gt 0 ]; then
        COOLDOWN=$((COOLDOWN - 1))
        sleep 5
        i=$((i + 1))
        continue
    fi

    STUCK=0
    for pid in $(pidof "$PKG" 2>/dev/null); do
        if ! ls -l "/proc/$pid/fd" 2>/dev/null | grep -q ksu_driver; then
            STUCK=1
            break
        fi
    done

    if [ "$STUCK" = "1" ]; then
        # Give a possibly-still-completing crown a moment, then re-check.
        sleep 10
        STUCK=0
        for pid in $(pidof "$PKG" 2>/dev/null); do
            if ! ls -l "/proc/$pid/fd" 2>/dev/null | grep -q ksu_driver; then
                STUCK=1
                break
            fi
        done
        if [ "$STUCK" = "1" ]; then
            log "manager running without ksu_driver fd; force-stopping $PKG"
            am force-stop "$PKG" >>"$LOG" 2>&1 || log "WARN: am force-stop failed"
            STOPS=$((STOPS + 1))
            COOLDOWN=6
            continue
        fi
    fi

    sleep 5
    i=$((i + 1))
done

: > "$SENTINEL"
chmod 0600 "$SENTINEL"
log "=== m2392 SU manager self-heal complete (force-stops: $STOPS) ==="
exit 0