# Pudding: game assistant and carrier configuration

From the HyperOS port directory run `./build_pudding_prod.sh --check` to stage
the port and rebuild the display overlays. Use `--recovery` to build the
production Recovery ZIP and its basename SHA-256 file. Neither mode flashes
a device. Set `KDIST` for a different root + Millet production kernel.
Each run creates a fresh `work/build_k618_pudding_prod.*` directory. The
classic packers stay unchanged. The carrier and rotation fixes live in the
pudding branch of the shared port; do not apply the historical patches again.

The pudding port exposes only `/mi_ext/product/etc/cust_features` as a
symlink to the folded product tree. Without this path the telephony service
returns an empty preference list rather than falling back to the SIM defaults.

The Game Dock guard runs after Xiaomi's freeform and embedding handling in
`Display.getRotation()`. It uses the current display rotation only on display
0, for package `com.miui.securitycenter` in process
`com.miui.securitycenter:ui`, if local resources still say portrait while
the display is landscape. The change does not force density, pin coordinates
or target SystemUI. It runs before the port synchronizes the boot profiles.
The input DEX is pinned to OS4.0.8.0.XPCCNXM; revalidate before changing donors.

On m2392, start from the portrait launcher and open a landscape game without
restarting the assistant process. At 3192×1368 and 560 dpi the validated
sidebar starts at Y=0; the expanded panel fits inside the display.
