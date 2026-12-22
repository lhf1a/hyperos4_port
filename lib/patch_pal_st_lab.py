#!/usr/bin/env python3
"""Patch Flyme libar-pal.so SVAInterface::GenerateCallbackEvent LAB offset.

Xiaomi VoiceTrigger (com.miui.voicetrigger LegacyWakeupSession) starts
SoundTrigger recognition with standard AOSP RecognitionConfig:
  captureRequested=true, data=null (no Qualcomm proprietary opaque TLV).

In Flyme's Qualcomm PAL (libar-pal.so), SVAInterface::ParseRecognitionConfig()
leaves sm_info->is_hist_buffer_enabled = false whenever opaque data is absent
(or vendor_uuid != 68ab2d40-e860-11e3-95ef-0002a5d5c51b). Consequently,
SVAInterface::GenerateCallbackEvent() sets VoiceUIInterface::read_offset_ =
end_index_ (the end of the FTRT keyword buffer), causing StreamSoundTrigger::read()
to call PalRingBufferReader::advanceReadOffset(end_index_) and discard the
entire pre-roll + keyword audio before AudioRecord receives it. As a result,
VoiceTrigger's second-stage FlexKwsImpl only sees post-keyword silence and
fails verification.

Patching the single store `str w10, [x20, #0x54]` to `nop` keeps
read_offset_ = 0 so PAL delivers the full FTRT buffer (pre-roll + keyword +
post-keyword) to AudioRecord without needing a SoundTrigger HAL shim.
"""

import pathlib
import struct
import sys

# AArch64: SVAInterface::GenerateCallbackEvent() @ 0x3e280c..0x3e282c
#   3e280c: f94016ca  ldr   x10, [x22, #0x28]   ; sm_info->rec_config
#   3e2810: b40000ea  cbz   x10, +0x1c
#   3e2814: 3940214a  ldrb  w10, [x10, #0x8]    ; rec_config->capture_requested
#   3e2818: 340000aa  cbz   w10, +0x14
#   3e281c: 394202ca  ldrb  w10, [x22, #0x80]   ; sm_info->is_hist_buffer_enabled
#   3e2820: 3500006a  cbnz  w10, +0xc
#   3e2824: b9404e8a  ldr   w10, [x20, #0x4c]   ; this->end_index_
#   3e2828: b900568a  str   w10, [x20, #0x54]   ; this->read_offset_ = end_index_  --> nop
ORIG_AARCH64 = bytes.fromhex(
    "ca1640f9"  # ldr  x10, [x22, #0x28]
    "ea0000b4"  # cbz  x10, +0x1c
    "4a214039"  # ldrb w10, [x10, #0x8]
    "aa000034"  # cbz  w10, +0x14
    "ca024239"  # ldrb w10, [x22, #0x80]
    "6a000035"  # cbnz w10, +0xc
    "8a4e40b9"  # ldr  w10, [x20, #0x4c]
    "8a5600b9"  # str  w10, [x20, #0x54]
)
PATCH_AARCH64 = bytes.fromhex(
    "ca1640f9"  # ldr  x10, [x22, #0x28]
    "ea0000b4"  # cbz  x10, +0x1c
    "4a214039"  # ldrb w10, [x10, #0x8]
    "aa000034"  # cbz  w10, +0x14
    "ca024239"  # ldrb w10, [x22, #0x80]
    "6a000035"  # cbnz w10, +0xc
    "8a4e40b9"  # ldr  w10, [x20, #0x4c]
    "1f2003d5"  # nop
)


def patch_so(path: pathlib.Path) -> None:
    data = path.read_bytes()
    if len(data) < 20 or data[:4] != b"\x7fELF":
        raise SystemExit(f"ERROR: {path} is not an ELF file")

    e_machine = struct.unpack_from("<H", data, 18)[0]
    if e_machine != 183:  # EM_AARCH64
        raise SystemExit(f"ERROR: {path} unsupported ELF machine {e_machine} (expected AArch64)")

    assert len(ORIG_AARCH64) == len(PATCH_AARCH64)

    if data.count(PATCH_AARCH64) == 1 and data.count(ORIG_AARCH64) == 0:
        print(f"Already patched (aarch64): {path}")
        return

    count = data.count(ORIG_AARCH64)
    if count != 1:
        raise SystemExit(
            f"ERROR: expected 1 SVAInterface::GenerateCallbackEvent pattern match in {path}, found {count}"
        )

    offset = data.index(ORIG_AARCH64)
    new_data = data[:offset] + PATCH_AARCH64 + data[offset + len(ORIG_AARCH64):]
    path.write_bytes(new_data)
    print(f"Patched SVAInterface LAB read_offset_ at file offset 0x{offset:x}: {path}")


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(f"Usage: {argv[0]} <libar-pal.so> [...]", file=sys.stderr)
        return 2
    for arg in argv[1:]:
        patch_so(pathlib.Path(arg))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
