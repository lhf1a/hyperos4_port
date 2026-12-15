"""Apply the tested quiet r1 policy only to a freshly unpacked production tree."""

import json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

if sys.argv[1:3] != ["--profile", "prod"] or len(sys.argv) != 4:
    sys.exit("quiet.py --profile prod FRESH_STAGING_TREE")
hp = Path(__file__).resolve().parents[1]
ws = hp.parents[1]
device = hp / "devices/meizu20Inf"
donor = ws / "work/pudding_os4/fs"
root = Path(sys.argv[3]).resolve(strict=True)
if (
    root.parent.parent != ws / "work"
    or not root.parent.name.startswith("build_k618_pudding_")
    or root.name != "fs"
):
    sys.exit("Refusing a non-staging directory")
props = (root / "product/etc/build.prop").read_text().splitlines()
if not {
    "ro.mi.os.version.incremental=OS4.0.8.0.XPCCNXM",
    "ro.debuggable=0",
    "persist.service.adb.enable=0",
    "log.tag=S",
} <= set(props):
    sys.exit("Expected a pudding production tree")
if (
    root in (donor, ws / "work/flyme12.5.1/fs")
    or not (root / "vendor").is_dir()
    or any((root / p).is_symlink() for p in ("vendor", "system", "system_ext", "product"))
):
    raise SystemExit("Expected writable staging tree")
sysdir = "system/system/"
ext = "system_ext/"
v = "vendor/"
vh = "vendor/etc/init/hw/"
changed = []


def edit(rel, *rules):
    path = root / rel
    if path.is_symlink() or not path.resolve().is_relative_to(root):
        raise RuntimeError(rel)
    src = out = path.read_bytes().decode()
    for pat, repl, count in rules:
        out, n = re.subn(pat, repl, out, flags=re.M)
        if n != count:
            raise RuntimeError(f"{rel}: expected {count} hits for {pat!r}, got {n}")
    if out != src:
        path.write_bytes(out.encode())
        changed.append(rel)


def option(key, value, n=1):
    return (r"^([ \t]*" + key + r"[ \t]*=[ \t]*)[^ \t\r\n#]+", r"\g<1>" + value, n)


def remove(line, n=1):
    return (r"^[ \t]*(?:" + line + r")[ \t]*\r?(?:\n|\Z)", "", n)


def disable(name):
    return (r"^(service " + re.escape(name) + r" [^\n]+\n)(?![ \t]+disabled\b)", r"\1    disabled\n", 1)


# A class start runs oneshot services too. 'disabled' alone does not stop explicit starts.
edit(vh + "init.target.rc", disable("vendor.cnss_diag"))
edit(v + "etc/init/vendor.mpower_manager.rc", disable("mpower_manager"))
edit(
    v + "etc/init/init.minidump.rc",
    remove("on property:sys.boot_completed=1"),
    remove("start md_parser"),
)
for rel in (ext + "etc/init.offline.log.rc", ext + "etc/init/init.offline.log.rc"):
    edit(
        rel,
        remove(r"mkdir /dev/rescue/poweroff_charger_log .*"),
        remove(r"setprop persist\.sys\.offlinelog\.poweroff_charger_log true"),
        remove(r"write /proc/sys/kernel/printk 8"),
        remove(r"start (?:bootlog|logcatkernel|logcatlog|poweroff_charger_log)", 5),
        remove(r"on property:persist\.sys\.offlinelog\.[^=]+=(?:true|clean)", 5),
    )
edit(
    ext + "etc/init/init.qseelogd.rc",
    remove(r"on property:persist\.sys\.qseelogd=true"),
    remove("start qseelogd"),
)
edit(
    v + "etc/init/sc_log_serv.rc",
    remove(r"on property:(?:persist\.vendor\.sc\.log\.enable|vendor\.sc\.log\.restart)=true", 2),
    remove(r"(?:re)?start scLogServ", 2),
)
edit(
    vh + "init.qcom.rc",
    remove(r'write /dev/kmsg "Boot completed "'),
    remove(r"on property:persist\.sys\.qlogd=1"),
    remove("start qlogd"),
    remove("start vendor.ss_ramdump"),
    (
        r"^( +write /sys/module/(?:subsystem_restart/parameters/enable_ramdumps|qcom_ramdump/parameters/enable_dump_collection)) 1$",
        r"\1 0",
        2,
    ),
)
edit(
    vh + "init.qti.kernel.rc",
    remove(r'write /dev/kmsg "Boot completed "'),
    (r"^( +write /sys/module/subsystem_restart/parameters/enable_ramdumps) 1$", r"\1 0", 1),
)
edit(
    v + "bin/init.qcom.sh",
    (
        r'echo "(?:4 4 1 4|6 6 1 7)" > /proc/sys/kernel/printk',
        'echo "0 4 1 4" > /proc/sys/kernel/printk',
        2,
    ),
)
edit(v + "bin/init.star.boot.sh", (r"(?s)^notice\(\)\n\{.*?^\}", "notice() { :; }", 1))
for rel in ("init.kernel.post_boot-kalama.sh", "init.qcom.post_boot.sh"):
    edit(v + "bin/" + rel, (r'^[ \t]*echo "Enable console config to \$console_config"', "        :", 2))

# Remove whole donor actions, not the surrounding system boot triggers.
edit(
    sysdir + "etc/init/hw/init.rc",
    (
        r"(?s)^[ \t]*# MIUI MOD: BT_LogEnhance\n[ \t]*# Create hsuart instance.*?^[ \t]*# END BT_LogEnhance\n",
        "",
        1,
    ),
)
edit(
    sysdir + "etc/init/atrace.rc",
    (
        r"(?s)^# MIUI ADD:Performance_LogEnhance\non property:sys\.boot_completed=1\n.*?^# END Performance_LogEnhance\n",
        "",
        1,
    ),
    remove(r"on property:persist\.debug\.atrace\.boottrace=1"),
    remove("start boottrace"),
)


# Omit diagnostic actions as units; an orphan wait_for_prop would stall init.
def without_start(rel, names, count):
    action = r"^on [^\n]+\n(?:(?!^(?:on |service |import )).)*?"
    start = r"^[ \t]*start (?:" + names + r")[ \t]*$"
    end = r"(?:(?!^(?:on |service |import )).)*(?=^(?:on |service |import )|\Z)"
    edit(rel, ("(?s)" + action + start + end, "", count))


without_start(sysdir + "etc/init/perfetto.rc", r"traced\w*|perfetto_\w+", 7)
edit(
    sysdir + "etc/init/perfetto.rc",
    (r"^( +setprop persist\.traced\.enable) 1$", r"\1 0", 1),
    (r"^( +setprop debug\.atrace\.tags\.enableflags) 802922$", r"\1 0", 1),
)
without_start(sysdir + "etc/init/traced_perf.rc", "traced_perf", 2)
without_start(ext + "etc/init/com.xiaomi.perfobserve.rc", "perfobserve", 5)
without_start(ext + "etc/init/init.miui.ext.rc", "dump_lightweight_trace", 1)
without_start(ext + "etc/init/init.miui.dumpaudiobinderInfo.rc", "captureAudioBinderInfo", 1)
without_start(vh + "init.xingji.rc", "sniffer", 1)
edit(v + "bin/init.qti.kernel.debug-kalama.sh", remove("enable_debug"))
edit(
    ext + "etc/perfobserve/default.config",
    option("enable_trace", "false"),
    option("enable_log", "false"),
    option("log_level", "error"),
)
edit(sysdir + "build.prop", remove(r"persist\.debug\.coresight\.config=stm-events"))
edit(
    "product/etc/build.prop",
    option(r"persist\.sys\.stability\.kernel_track_enable", "false"),
    option(r"persist\.sys\.debug\.enable_scout_memory_(?:monitor|resume)", "false", 2),
)
edit(
    "product/etc/device_features/meizu20Inf.xml",
    (r'(<bool name="btdebug_enabled">)true(</bool>)', r"\1false\2", 1),
)
edit(v + "etc/qguard.json", (r'("debug":\s*)true', r"\1false", 1))
guard = json.loads((root / v / "etc/qguard.json").read_bytes())["Config"]["switches"]
if not guard["main"] or guard["debug"]:
    raise RuntimeError("qguard must stay active")
edit(
    v + "etc/gps.conf",
    option("DEBUG_LEVEL", "0"),
    option("LOC_DIAGIFACE_ENABLED", "0"),
    option("BUFFER_DIAG_LOGGING", "0"),
)
for fn, key in [
    ("lowi", "LOWI_LOG_LEVEL"),
    ("izat", "IZAT_DEBUG_LEVEL"),
    ("xtwifi", "DEBUG_GLOBAL_LOG_LEVEL"),
]:
    edit(v + "etc/" + fn + ".conf", option(key, "0"))
edit(v + "etc/wifi/icm.conf", option("debug_module_bitmap", "0"))
edit(v + "etc/camera/camxoverridesettings.txt", option("enableSensorDebugMask", "0x00"))
edit(
    v + "etc/init/init.media.videofilter.rc",
    (
        r"(?s)^on property:debug\.media\.videofilter\.enable=1\n.*?(?=^on property:debug\.media\.videofilter\.enable=0)",
        "",
        1,
    ),
)
edit(v + "etc/libnfc-nci.conf", option("NFC_DEBUG_ENABLED", "0"))
for file in sorted((root / "vendor/etc").glob("libnfc-*SN*.conf")):
    edit(
        file.relative_to(root),
        option("NFC_DEBUG_ENABLED", "0"),
        option("NXPLOG_[A-Z0-9_]+_LOGLEVEL", "0x00", 6),
    )
for file in sorted((root / "vendor/etc").glob("libnfc-hal-st*.conf")):
    edit(
        file.relative_to(root),
        option("NFC_DEBUG_ENABLED", "0"),
        option("STNFC_HAL_LOGLEVEL", "0"),
        option("STNFC_FW_DEBUG_ENABLED", "0"),
    )
edit(v + "etc/libuwb-nxp.conf", option("NXP_LOG_[A-Z0-9_]+_LOGLEVEL", "0x00", 7))

# Build staged HALs using exactly the original ABI, headers, libraries and flags.
# Only remove verbose/debug/info macros. Preserve real error/warning paths.
bins = {
    "face": "bin/hw/vendor.meizu.face_bridge",
    "fod": "bin/hw/vendor.meizu.fod_bridge",
    "sensor": "lib64/hw/sensors.m2392_xiaomi.so",
    "vibrator": "bin/hw/vendor.qti.hardware.vibrator.service",
    "micharge": "bin/hw/vendor.xiaomi.hardware.micharge-service",
}
with tempfile.TemporaryDirectory(prefix="m2392-prod-hal-") as temp:
    for kind, rel in bins.items():
        orig = device / (kind + "_bridge")
        (src,) = orig.glob("*.cpp")
        dest = root / "vendor" / rel
        if not dest.is_file() or dest.is_symlink() or not dest.resolve().is_relative_to(root):
            raise RuntimeError(str(dest))
        build = (orig / "build.sh").read_text()
        build, n = re.subn(r"^WS=.*$", 'WS="$M2392_WS"', build, flags=re.M)
        if n != 1:
            raise RuntimeError(kind)
        cpp, n = re.subn(
            r"^#define (ALOG[VDI])\(\.\.\.\) __android_log_print\(.*$",
            r"#define \1(...) ((void)0)",
            src.read_text(),
            flags=re.M,
        )
        if n != (2 if kind == "vibrator" else 1):
            raise RuntimeError(src)
        out = Path(temp) / kind
        out.mkdir()
        (out / src.name).write_text(cpp)
        (out / "build.sh").write_text(build)
        run = subprocess.run(
            ["bash", str(out / "build.sh")],
            env={**os.environ, "M2392_WS": str(ws), "DONOR_FS": str(donor)},
            capture_output=True,
            text=True,
        )
        if run.returncode:
            raise RuntimeError(run.stderr)

        def deps(p):
            return re.findall(
                r"\((?:NEEDED|SONAME)\).*?\[([^\]]+)\]",
                subprocess.check_output(["readelf", "-d", p], text=True),
            )

        if deps(out / dest.name) != deps(dest):
            raise RuntimeError("HAL dependencies changed: " + rel)
        shutil.copyfile(out / dest.name, dest)
if len(set(changed)) != 44:
    raise RuntimeError("unexpected number of modified files")
print("pudding prod: updated", len(set(changed)), "configuration files and", len(bins), "HALs")
