# HyperOS 4 Cross-Brand Port Workspace (`m2392` / Meizu 20 INFINITY)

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
