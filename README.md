# HyperOS 4 Cross-Brand Port Workspace (`m2392` / Meizu 20 INFINITY)

## Protected default: pudding OS4.0.8.0.XPCCNXM

Run from `work/hyperos4_port`. None of these commands flashes a phone.

- `../k618_src/build_m2392_su_pipeline.sh --root --millet --profile prod --full` builds the kernel and classic Recovery ZIP. `--rom-only` reuses a matching `KDIST`. The default pipeline profile remains **dev**. Use `BUILD_ROOT` for an explicit kernel build directory.
- `./build_pudding_prod.sh --check` validates the donor and overlays. `--recovery`, `--fastboot` or `--both` use a fresh production tree and generate basename SHA-256 files. The standalone classic packers are unchanged; pass `KDIST`, `OUT`, `STAGE`, `ZIP_NAME` and `BUILD_LABEL` (also `README_SRC` for Fastboot) when calling them directly.
- `./port_m2392.sh --profile prod` defaults to pudding. The existing `--donor` switch and explicit image paths are still supported. Use disposable `OUT`/`WORK_BUILD`/`STAGE` paths; they are recreated during the build.
- The normal/PVT backlight maps, OPR overlay, carrier path and scoped Game Dock fix are included without any temporary module. Classic packages are for single-system devices only.
- The separate [Recovery Auto](recovery_auto/README.md) uses the same pudding donor with its original development profile and frozen V5/V6 ABI; it is not a production ZIP.

## Architecture
- **Userspace (`system`, `system_ext`, `product`, folded `mi_ext` / `mi_product`, patched `init_boot`)**: Binary-ported from a Qualcomm official HyperOS 4 (`OS4.0.*`, Android 17) CN Recovery ROM.
- **Vendor / ODM (`vendor`, `odm`)**: Reused from unpacked `Flyme_12.5.1.0A_m2392_mars_update.zip` (`work/flyme12.5.1/fs/`), patched with Xiaomi attestation, optical FOD geometry, `exported_default_prop` property contexts, and VNDK 33 (`com.android.vndk.v33.apex` + `system_ext/etc/vintf/manifest.xml`).
- **Kernel (Linux 6.18.33)**: Standalone build from `work/m2392_kernel_prep/` + `baizhi958216` (`oss/lineage-24.0-6.18`) + `JiaqiLi404/android_kernel_618_for_sm8550` (`stmvl53l5`, `k618_mi_disp` HBM/FOD bridge, API-33 UAPI shims).

## Directory Layout
- `devices/meizu20Inf/device.conf` — Target geometry (`1368x3192`, `560 dpi`), Goodix GW9628 optical FOD coordinates, and stock `8 GiB` (`8589934592` B) `super` layout constants.
- `fixes/` — Idempotent property and SELinux property-context overlays applied during assembly (`odm/etc/build.prop`, `vendor/build.prop`, `product/etc/build.prop`, `system/system/build.prop`, `system_ext/etc/build.prop`, `vendor_property_contexts`).
- `lib/erofs_config.py` — EROFS `fs_config` / `file_contexts` synthesizer (from `palazik/HyperOS_OnePlus`).

## Planned H2 Additions
1. `port_m2392.sh`: Automated extractor, VNDK 33 injector, `mi_ext` / `mi_product` handler, `erofs_config.py` sync, `mkfs.erofs`, and `lpmake` `super.img` builder.
2. `devices/meizu20Inf/device_features.xml`: `meizu20Inf.xml` generated from the chosen HyperOS 4 donor adjusted for `NT37290_BOE`, Goodix optical FOD, dual `tfa98xx`, NXP NFC/SR100 UWB, and no IR blaster.
3. `devices/meizu20Inf/displayconfig/`: Display ID config matching `NT37290_BOE` (`1368x3192`, `120/60/30 Hz`, `1..4095` backlight curve).
