"""Use one truthful debug state from init through Zygote, also on an empty /data."""
from pathlib import Path
import sys
props={'ro.debuggable':'1','ro.force.debuggable':'1','ro.secure':'0','ro.adb.secure':'0'}
for arg in sys.argv[1:]:
    file = Path(arg)
    if file.is_symlink() or not file.is_file() or file.stat().st_nlink!=1:
        raise SystemExit('private staged files only')
    lines=file.read_text().splitlines()
    remain=[line for line in lines if line.partition('=')[0].strip() not in props]
    file.write_text('\n'.join(remain+[key+'='+val for key,val in props.items()])+'\n')
    print('Unified dev properties:',file)
