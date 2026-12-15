#!/usr/bin/env python3
"""Single shared payload. No updater decisions, block paths or offsets come from the ZIP."""
import concurrent.futures as cf
import hashlib, os, subprocess, sys, zipfile
from pathlib import Path as P

D = P(os.environ['D'])
out = D/'release'
chunks = D/'chunks'
raw = chunks/'super.raw'
table = chunks/'table.txt'
installer = D/'cargo/aarch64-linux-android/release/update-binary'
block = 32 << 20
target = 'HyperOS4-'+os.environ['AUTO_OS_VERSION']+'-m2392-k618-Auto-'+D.name.split('_')[2].split('.')[0]+'.zip'
images = ['dtbo','vendor_boot','init_boot','vbmeta_system','vbmeta','boot']

def sha(buf):
    return hashlib.sha256(buf).hexdigest()

def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f,'sha256').hexdigest()

def compress(i):
    name = f'super/super.zst.{i:03d}'
    with raw.open('rb') as src:
        src.seek(i*block)
        data = src.read(block)
    assert len(data)==block
    with (chunks/name).open('xb') as f:
        subprocess.run(['zstd','-q','-3','-T1','-c'],input=data,stdout=f,check=True)
    return f'{name} {block} {sha(data)}'

def prepare():
    assert raw.stat().st_size==8<<30
    (chunks/'super').mkdir()
    (chunks/'images').mkdir()
    with cf.ThreadPoolExecutor(8) as t:
        rows = list(t.map(compress,range(256)))
    for part in images:
        name = 'images/'+part+'.img'
        data=(D/('kdist' if part in ('boot','vendor_boot','dtbo') else 'images')/(part+'.img')).read_bytes()
        if part=='dtbo':
            assert data[:4]==bytes.fromhex('d7b7ab1e') and int.from_bytes(data[4:8],'big')==len(data)
            data += bytes(-len(data)%4096)  # UFS logical block padding, outside DT table
        assert data and len(data)%4096==0
        (chunks/name).write_bytes(data)
        rows.append(f'{name} {len(data)} {sha(data)}')
    root = digest(raw)
    table.write_text(root+'\n'+'\n'.join(rows)+'\n')
    print('8 GiB super SHA256:',root, 'entries:',len(rows))

def package():
    out.mkdir(exist_ok=True)
    fn = out/target
    tmp = out/(target+'.partial')
    assert not fn.exists() and not list(out.glob('*.zip'))
    meta = 'META-INF/com/google/android/'
    with zipfile.ZipFile(tmp,'x',allowZip64=True) as z:
        z.write(installer,meta+'update-binary')
        z.writestr(meta+'updater-script','# m2392 auto: native ARM64 recovery installer\n')
        z.write(table,'META-INF/m2392.sha256')
        for row in table.read_text().splitlines()[1:]:
            name = row.split()[0]
            z.write(chunks/name,name)
    with zipfile.ZipFile(tmp) as z:
        assert z.testzip() is None and len(z.infolist())==265
        assert z.read(meta+'update-binary')==installer.read_bytes()
    tmp.rename(fn)
    line=digest(fn)+'  '+fn.name+'\n'
    (out/(target+'.sha256')).write_text(line)
    (D/'zip.path').write_text(str(fn))
    print(fn,fn.stat().st_size,line)
if not __debug__: raise SystemExit('Python assertions required')
{'prepare':prepare,'package':package}[sys.argv[1]]()
