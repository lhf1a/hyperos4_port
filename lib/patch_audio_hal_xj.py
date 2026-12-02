#!/usr/bin/env python3
"""Patch Flyme audio.primary.kalama.so XjAudioDevice constructor compatibility.

Flyme's XjAudioDevice::XjAudioDevice() checks property_get("ro.build.user", ...)
against "flyme". When ro.build.user is not "flyme" (e.g. HyperOS "builder"), it
sets is_cts=1 and is_flyme=0, which forces PAL custom config key "cts_on"
(DevicePP=MMITest) on every output stream, breaking USB-C audio playback
(ACDB Error[19] on DeviceRX_USB_Headset) and downgrading speaker tuning.

This patch makes XjAudioDevice::XjAudioDevice() treat the build as normal
non-CTS Flyme audio without altering ro.build.user globally. Explicit runtime
CTS overrides via SetParameters("cts_aac_off=1") remain intact.
"""

import pathlib
import struct
import sys

# 64-bit AArch64: _ZN13XjAudioDeviceC2Ev around 0x878f4..0x87910
#   878f4: bl strcmp@plt
#   878f8: cmp w0, #0
#   878fc: adrp x1, ...
#   87900: adrp x2, ...
#   87904: adrp x3, ...
#   87908: cset w8, eq   (is_flyme -> [x19, #0x59])  -->  mov w8, #1
#   8790c: cset w9, ne   (is_cts   -> [x19, #0x5])   -->  mov w9, #0
ORIG_AARCH64 = bytes.fromhex(
    "17170094"  # bl strcmp@plt
    "1f000071"  # cmp w0, #0
    "41fcfff0"  # adrp x1, 0x12000
    "62fcfff0"  # adrp x2, 0x16000
    "43fcfff0"  # adrp x3, 0x12000
    "e8179f1a"  # cset w8, eq
    "e9079f1a"  # cset w9, ne
)
PATCH_AARCH64 = bytes.fromhex(
    "17170094"  # bl strcmp@plt
    "1f000071"  # cmp w0, #0
    "41fcfff0"  # adrp x1, 0x12000
    "62fcfff0"  # adrp x2, 0x16000
    "43fcfff0"  # adrp x3, 0x12000
    "28008052"  # mov w8, #1 (is_flyme = 1)
    "09008052"  # mov w9, #0 (is_cts = 0)
)

# 32-bit ARM Thumb-2: _ZN13XjAudioDeviceC2Ev around vaddr 0x570a2..0x570b8
#   570a2: blx strcmp@plt
#   570a6: cmp r0, #0             -->  movs r0, #0
#   570a8: clz r1, r0             (unchanged: clz(0) == 32)
#   570ac: it ne                  -->  nop
#   570ae: movne r0, #1           -->  nop
#   570b0: strb r0, [r4, #5]      (stores is_cts = 0)
#   570b2: lsrs r0, r1, #5        (32 >> 5 == 1)
#   570b4: strb.w r0, [r4, #0x31] (stores is_flyme = 1)
ORIG_ARM32 = bytes.fromhex(
    "04f066e8"  # blx strcmp@plt
    "0028"      # cmp r0, #0
    "b0fa80f1"  # clz r1, r0
    "18bf"      # it ne
    "0120"      # movne r0, #1
    "6071"      # strb r0, [r4, #5]
    "4809"      # lsrs r0, r1, #5
    "84f83100"  # strb.w r0, [r4, #0x31]
)
PATCH_ARM32 = bytes.fromhex(
    "04f066e8"  # blx strcmp@plt
    "0020"      # movs r0, #0
    "b0fa80f1"  # clz r1, r0
    "00bf"      # nop
    "00bf"      # nop
    "6071"      # strb r0, [r4, #5]
    "4809"      # lsrs r0, r1, #5
    "84f83100"  # strb.w r0, [r4, #0x31]
)


def patch_so(path: pathlib.Path) -> None:
    data = path.read_bytes()
    if len(data) < 20 or data[:4] != b"\x7fELF":
        raise SystemExit(f"ERROR: {path} is not an ELF file")

    e_machine = struct.unpack_from("<H", data, 18)[0]
    if e_machine == 183:  # EM_AARCH64
        orig, patched, arch = ORIG_AARCH64, PATCH_AARCH64, "aarch64"
    elif e_machine == 40:  # EM_ARM
        orig, patched, arch = ORIG_ARM32, PATCH_ARM32, "arm32"
    else:
        raise SystemExit(f"ERROR: {path} unsupported ELF machine {e_machine}")

    assert len(orig) == len(patched)

    if data.count(patched) == 1 and data.count(orig) == 0:
        print(f"Already patched ({arch}): {path}")
        return

    count = data.count(orig)
    if count != 1:
        raise SystemExit(
            f"ERROR: expected 1 XjAudioDevice pattern match in {path} ({arch}), found {count}"
        )

    offset = data.index(orig)
    new_data = data[:offset] + patched + data[offset + len(orig):]
    path.write_bytes(new_data)
    print(f"Patched XjAudioDevice ({arch}) at file offset 0x{offset:x}: {path}")


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(f"Usage: {argv[0]} <audio.primary.kalama.so> [...]", file=sys.stderr)
        return 2
    for arg in argv[1:]:
        patch_so(pathlib.Path(arg))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
