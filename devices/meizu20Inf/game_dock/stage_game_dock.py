#!/usr/bin/env python3
"""Stage the Game Dock fix in a disposable port, before boot profile sync."""
from pathlib import Path
import sys


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: stage_game_dock.py PORT_COPY/port_m2392.sh")
    base = Path(__file__).resolve().parents[3]
    port = Path(sys.argv[1]).resolve()
    if port != base / "port_m2392.sh" or not base.name.startswith("build_k618_pudding_"):
        sys.exit("Expected an isolated build_k618_pudding_* port tree")

    original = port.read_text()
    anchor = 'python3 "$DEV_DIR/pif_hooks/patch_framework_pif.py" --sync-boot-artifacts '
    call = (
        'python3 -B "$DEV_DIR/game_dock/patch_game_rotation.py" '
        '"$SYS/framework/framework.jar" "$DEV_DIR/pif_hooks/patch_framework_pif.py"\n'
    )
    # Older isolated wrappers still call this helper on the native pudding port.
    if original.count(call) == 1 and original.count(anchor) == 1 and original.index(call) < original.index(anchor):
        return
    if original.count(anchor) != 1 or call in original:
        sys.exit("Unexpected framework synchronization site")
    port.write_text(original.replace(anchor, call + anchor))


if __name__ == "__main__":
    main()
