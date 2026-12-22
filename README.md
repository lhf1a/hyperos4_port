# HyperOS 4 Cross-Brand Port Workspace (`m2392` / Meizu 20 INFINITY)

## Protected default: pudding OS4.0.8.0.XPCCNXM + Linux 6.18.33 (BTF + `sched_ext` + SukiSU Nova)

Run from `work/hyperos4_port`. None of these commands flashes a phone.

- `../k618_src/build_m2392_su_pipeline.sh --root --millet --profile prod --full` builds the promoted **BTF + `sched_ext`** kernel (`ENABLE_BTF=1` / `--btf` default via `m2392_btf.config` and `work/tools/bin/pahole`, Built-in SukiSU Nova + SUSFS v2.4.0 Inline Hook + `df_gpu_vfs` + Millet) and packs the classic Recovery ZIP with a relocatable `.sha256`. `--rom-only` reuses a matching `KDIST` (validating `VARIANT`, `MILLET`, `SERIAL_CONSOLE`, `BTF=1`, `SCHED_EXT=1` in `variant.txt`). Pass `--no-btf` / `ENABLE_BTF=0` only when explicitly falling back to legacy ThinLTO builds. The default pipeline profile remains **dev**; pass `--profile prod` for production builds. Use `BUILD_ROOT` for an explicit kernel output directory.
- `./build_pudding_prod.sh --check` validates the pudding donor, `KDIST/variant.txt` (`ENABLE_BTF=1` checks `BTF=1` and `SCHED_EXT=1`; pass `ENABLE_BTF=0` for legacy pre-BTF `KDIST`), display overlays, and SoundTrigger assets. `--recovery`, `--fastboot` or `--both` build inside a fresh isolated tree and generate basename SHA-256 files. The standalone classic packers (`pack_orangefox_zip.sh`, `pack_fastboot_zip.sh`) are unchanged; pass `KDIST`, `OUT`, `STAGE`, `ZIP_NAME` and `BUILD_LABEL` (also `README_SRC`, `INCLUDE_RECOVERY`, `RECOVERY_IMG` for Fastboot) when calling them directly.
- `./port_m2392.sh --profile prod` defaults to pudding (`OS4.0.8.0.XPCCNXM`). The existing `--donor`, `--idle-aod` / `--no-idle-aod`, and explicit `DONOR_FS` / `DONOR_IMG` overrides remain supported. Use disposable `OUT` / `WORK_BUILD` / `STAGE` paths; they are recreated during the build.
- Built into the port without temporary modules: normal/PVT backlight curves, OPR overlay, carrier lookup path, scoped Game Dock rotation fix, pure-SW Dolby Atmos DAP + DMS@2.0, Super XiaoAI hardware LPI SoundTrigger wakeup (`libar-pal.so` LAB patch + Xiaomi PDK6 `QC_VOICE_UI` + `/odm/etc/XiaoAiTongXueMi.udm` + `enable_debug_dumps="false"`), Full-Screen AOD 10-nit mask fix, fixed Idle-Mode AOD (`0x02a0`), wireless reverse charge, and BT/USB power fixes. Classic packages are for single-system devices only.
- The separate [Recovery Auto](recovery_auto/README.md) uses the same pudding donor with its original development profile and frozen V5/V6 ABI; it is not a production ZIP.

## Protected Environment Variable Chain
- **Kernel & Pipeline (`build_m2392_k618.sh`, `pack_m2392_k618.sh`, `build_m2392_su_pipeline.sh`)**: `BUILD_ROOT`, `KERNEL_VARIANT`, `ENABLE_BTF` (default `1`), `PAHOLE` (auto: `work/tools/bin/pahole` -> `PATH`), `ENABLE_MILLET`, `M2392_IDLE_AOD` (default `0`), `ENABLE_SERIAL_CONSOLE`, `DONOR` (default `pudding`), `STOCK_RAMDISK`, `SU_MANAGER_APK`, `SU_MANAGER_URL`.
- **ROM Port (`port_m2392.sh`)**: `KDIST`, `OUT`, `WORK_BUILD`, `DONOR`, `DONOR_FS`, `DONOR_IMG`, `ENABLE_EARLY_ADB`, `ENABLE_MILLET`, `M2392_IDLE_AOD`, `INCLUDE_SU_MANAGER`, `SU_MANAGER_APK`, `ENABLE_BUILTIN_PIF`, `INCLUDE_KSU_MODULES`, `INCLUDE_AMBIENT_STREAMING`, `KEYBOX_XML`.
- **Packers (`build_pudding_prod.sh`, `pack_orangefox_zip.sh`, `pack_fastboot_zip.sh`)**: `KDIST`, `OUT`, `STAGE`, `ZIP_NAME`, `BUILD_LABEL`, `README_SRC`, `INCLUDE_RECOVERY`, `RECOVERY_IMG`, `ENABLE_BTF` (`build_pudding_prod.sh`, default `1`).

## Architecture
- **Userspace (`system`, `system_ext`, `product`, folded `mi_ext` / `mi_product`, patched `init_boot`)**: Binary-ported from Qualcomm official HyperOS 4 (`OS4.0.8.0.XPCCNXM` / pudding, Android 17) CN Recovery ROM.
- **Vendor / ODM (`vendor`, `odm`)**: Reused from unpacked `Flyme_12.5.1.0A_m2392_mars_update.zip` (`work/flyme12.5.1/fs/`), patched with Xiaomi attestation, optical FOD geometry, `exported_default_prop` property contexts, VNDK 33 (`com.android.vndk.v33.apex` + `system_ext/etc/vintf/manifest.xml`), pure-SW Dolby Atmos DAP + DMS@2.0, and Super XiaoAI PDK6 SoundTrigger LPI support.
- **Kernel (Linux 6.18.33)**: Standalone build from `work/k618_src/kernel` + `work/k618_src/m2391-modules` + `work/k618_src/cmillet` + `work/k618_src/device_faker_gfx`, with promoted `m2392_btf.config` (`LTO_NONE` + `/sys/kernel/btf/vmlinux` + `CONFIG_SCHED_CLASS_EXT=y` + `CONFIG_RUST=y` + `CONFIG_ASHMEM=y`) and Built-in SukiSU Nova + SUSFS v2.4.0 Inline Hook.

## Directory Layout
- `devices/meizu20Inf/device.conf` — Target geometry (`1368x3192`, `560 dpi`), Goodix GW9628 optical FOD coordinates, and stock `8 GiB` (`8589934592` B) `super` layout constants.
- `devices/meizu20Inf/displayconfig/` & `display_overlay/` — Normal & PVT `NT37290_BOE` (`1368x3192`, `120/60/30 Hz`, `1..4095` backlight curve) configs, OPR thresholds, and display/cutout RROs.
- `devices/meizu20Inf/soundtrigger/` — Kalama (SM8550, EAI2 v2.12) PDK6 Stage-1 wakeup model (`XiaoAiTongXueMi.udm`) for Super XiaoAI hardware LPI wakeup.
- `fixes/` — Idempotent property and SELinux property-context overlays applied during assembly (`odm/etc/build.prop`, `vendor/build.prop`, `product/etc/build.prop`, `system/system/build.prop`, `system_ext/etc/build.prop`, `vendor_property_contexts`).
- `lib/erofs_config.py` & `lib/patch_pal_st_lab.py` — EROFS `fs_config` / `file_contexts` synthesizer and idempotent `libar-pal.so` SoundTrigger LAB patcher.
