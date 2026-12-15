"""Reopen final LP payload, both ramdisks and actual EROFS files. No phone access."""
import hashlib, os, subprocess as sp, struct, zipfile
from pathlib import Path as P
d=P(os.environ['D'])
folder=d/'recheck'
folder.mkdir(exist_ok=True)
images=d/'images'
extract='../ref/hyperos_oneplus/bin/Linux/x86_64/extract.erofs'
def sha(x):return hashlib.sha256(x).hexdigest()
def img(part):
    return (d/'kdist' if part.endswith('_dlkm') else images/'partitions')/(part+'.img')
def get(part,name):
    sp.run([extract,'-i',img(part),'-o',folder,'-T1','-s','-f','-X',name],stdout=sp.DEVNULL,check=True)
    data=(folder/part/name).read_bytes()
    print(sha(data),part+'/'+name)
    return data
def check_props(b):
    lines=b.decode().splitlines()
    for key,val in [('ro.debuggable','1'),('ro.force.debuggable','1'),('ro.adb.secure','0'),('ro.secure','0')]:
        assert [l for l in lines if l.startswith(key+'=')]==[key+'='+val]
def ram(b):return sp.check_output(['lz4','-dc'],input=b)
def read(r,name):
    return sp.check_output(['cpio','--quiet','-i','--to-stdout',name],input=r)
def le(b,o):return struct.unpack_from('<I',b,o)[0]
assert __debug__
assert len(list((d/'release').glob('*.zip')))==1
with zipfile.ZipFile((d/'zip.path').read_text()) as z:
    init=z.read('images/init_boot.img')
    assert init[:8]==b'ANDROID!'
    rd=ram(init[4096:4096+le(init,12)])
    assert b'force_debuggable' in sp.check_output(['cpio','--quiet','-t'],input=rd).splitlines()
    debug=read(rd,'adb_debug.prop')
    check_props(debug)
    assert b'persist.service.adb.enable=1' in debug
    for name in ['dtbo','vendor_boot','boot']:
        b=z.read('images/'+name+'.img')
        src=(d/'kdist'/(name+'.img')).read_bytes()
        assert b==src+bytes(-len(src)%4096)
    print("Single: dev init_boot, dtbo (zero-padded), boot, vendor_boot verified")
for file,n in [('out/m2392-android.img',7),('skyward-v6/out/m2392-boot-v6.img',8)]:
    b=(P('../m2392-bootmanager')/file).read_bytes()[4096:]
    off,s,_=struct.unpack_from('<III',b,0x301000+16+6*12)
    dbg=read(ram(b[off:off+s]),'adb_debug.prop')
    assert b'ro.debuggable=1' in dbg and b'ro.adb.secure=0' in dbg and b'persist.service.adb.enable=1' in dbg
    print('Dual: debug overlay present in',file)
with (d/'chunks/super.raw').open('rb') as f:
    f.seek(12288); b=f.read(65536)
    assert le(b,0)==0x414c5030
    h=le(b,8);pg,count,psz,eg,ec,esz=struct.unpack_from('<IIIIII',b,80)
    assert count==14 and ec==7
    for i in range(count):
        name,attr,x,n,group=struct.unpack_from('<36s4I',b,h+pg+i*psz)
        name=name.rstrip(b'\0').decode()
        if name.endswith('_b'):
            assert n==0
            continue
        assert name.endswith('_a') and n==1
        ns,kind,start,src=struct.unpack_from('<QIQI',b,h+eg+x*esz)
        assert kind==src==0
        file=img(name[:-2]); assert file.stat().st_size==ns*512
        f.seek(start*512)
        with file.open('rb') as part:
            while chunk:=part.read(4<<20):assert f.read(len(chunk))==chunk
        print('LP byte match:',name,ns*512)
check_props(get('system','system/build.prop'))
v=get('vendor','build.prop')
check_props(v)
for line in ['persist.service.adb.enable=1','persist.service.debuggable=1','persist.sys.miui_default_resolution=1368x3192']:
    assert line in v.decode().splitlines()
assert sha(get('vendor','lib64/libgrallocutils.so'))=='78380a12d4333b7fd0cd2bd65d6745639d2d4742c158c56336cafd4fb3fbd204'
assert sha(get('vendor','bin/hw/android.hardware.thermal@2.0-service.qti-v2'))=='9aabb087244510b35ec5de95458bca0febeb2bbabc12559824cac0fcb58dbcfa'
assert get('vendor','bin/hw/vendor.meizu.fod_bridge')==P('devices/meizu20Inf/fod_bridge/vendor.meizu.fod_bridge').read_bytes()
# Check the actual EROFS output. DEX writer ordering varies across builds;
# pin all other entries, plus the disassembled class touched in classes4.
get('system','system/framework/framework.jar')
with zipfile.ZipFile(folder/'system/system/framework/framework.jar') as jar:
    assert jar.testzip() is None and len(jar.namelist()) == 100
    assert sha(b''.join(jar.read(n) for n in sorted(jar.namelist()) if n!='classes4.dex'))=='69e52ce81a9206fdd64f465dcfec85bde72b7f96d436bb132134651bafc05d65'
    dex=jar.read('classes4.dex')
    assert b'com.miui.securitycenter:ui' in dex
    import tempfile
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        work=P(tmp)
        (work/'classes4.dex').write_bytes(dex)
        sp.run(['baksmali','d','--classes','Landroid/view/Display;','-o',work/'smali',work/'classes4.dex'],check=True)
        assert sha((work/'smali/android/view/Display.smali').read_bytes())=='f6442d003c056eda1518bcd9108d073cc82ae7539a0074d47b5aad8c6d639286'
import xml.etree.ElementTree as ET
props=get('product','etc/build.prop').decode().splitlines()
assert 'ro.mi.os.version.incremental='+os.environ['AUTO_INCREMENTAL'] in props
assert 'ro.build.version.security_patch=2026-11-01' in props
assert sha(get('product','overlay/MiuiDefaultConfigOverlay.apk'))=='5b2b699447df8f42e5200e572f7d2b1e3285906aed6c726c374a341b3828dde6'
for rel in ('etc/cust_features','ai/taiyi'):
    link='mi_ext/product/'+rel
    sp.run([extract,'-i',img('system'),'-o',folder,'-s','-T1','-f','-X',link],stdout=sp.DEVNULL,check=True)
    assert os.readlink(folder/'system'/link)=='/product/'+rel
sim=ET.fromstring(get('product','etc/cust_features/cust_sim_features.xml'))
carrier=sim.find("./cust_feature[@mcc='460'][@mnc='15']")
assert carrier.findtext("bool[@name='support_lte_and_nr_only']")=='true'
print('pudding: OS, overlay, carrier path, 46015 and game dock verified')
get('system','system/framework/services.jar')
get('system_ext','framework/miui-services.jar')
with zipfile.ZipFile(folder/'system_ext/framework/miui-services.jar') as jar:
    dex=jar.read('classes3.dex')
    for s in [b'MeizuFodSpotlight;',b'MeizuColor;',b'onHidlAuthenticated',b'setScale',b'addTransactionCommittedListener']:
        assert s in dex,s
    assert b'MeizuColor;' in jar.read('classes.dex')+jar.read('classes2.dex')
with zipfile.ZipFile(folder/'system/system/framework/services.jar') as jar:
    dex=jar.read('classes.dex')
    for key in [b'onHidlAcquired',b'onHidlAuthenticated',b'onHidlEnrollResult',b'onHidlError']:assert key in dex,key
load=get('vendor_dlkm','lib/modules/modules.load').decode().splitlines()
for m in ['m2392_thermal_ibat.ko','m2392_thermal_users.ko','df_gpu_vfs.ko']:
    assert load.count(m)==1
    assert get('vendor_dlkm','lib/modules/'+m).startswith(b'\x7fELF')
assert b'6.18.33-android17-6-lhf1a-ga87bd5d230b8' in get('vendor_dlkm','lib/modules/df_gpu_vfs.ko')
cil=get('system_ext','etc/selinux/userdebug_plat_sepolicy.cil').decode()
assert '(allow shell su (process (transition)))' not in cil
assert '(allow adbd su (process (dyntransition)))' in cil
assert '(allow init su (process (transition)))' in cil
assert 'ro.vendor.build.security_patch=2026-11-01' in v.decode().splitlines()
for proxy in ('lib64/hw/vulkan.df_proxy.so','lib64/egl/libEGL_df_proxy.so','lib64/egl/libGLESv2_df_proxy.so'):
    assert get('vendor',proxy).startswith(b'\x7fELF')
assert b'912' in get('product','etc/device_features/meizu20Inf.xml')
for suffix in ('','_pvt'):
    b=get('product','etc/displayconfig/display_id_4630946425541686403'+suffix+'.xml')
    assert b'<value>0.000366256</value>' in b
    assert b == get('vendor','etc/displayconfig/display_port_131'+suffix+'.xml')
    for s in (b'<width>912',b'<width>1368',b'<height>2128',b'<height>3192'):assert s in b
assert sha(get('product','data-app/com.resukisu.resukisu-1/com.resukisu.resukisu-1.apk'))=='9766b743dc674cb6f9b5224d1eaaa80561e292ba3a2920c55e0dd088101f1daa'
get('product','priv-app/AmbientStreaming/base.apk')
get('product','etc/permissions/privapp-permissions-ambient-streaming.xml')
get('product','etc/sysconfig/google_cross_device.xml')
get('product','etc/default-permissions/default-permissions-ambient-streaming.xml')
assert b'com.google.ambient.streaming' in get('system_ext','etc/sysconfig/power-save-conf.xml')
assert get('product','etc/m2392_ksu/ksud').startswith(b'\x7fELF')
for zname in ('00_meta_overlayfs.zip','01_zygisk_next.zip','02_keymint.zip','03_hma_oss.zip','04_fusehide.zip','05_hide_list_loader.zip','06_device_faker_gfx.zip'):
    get('product','etc/m2392_ksu/'+zname)
import json
with zipfile.ZipFile(folder/'product/etc/m2392_ksu/05_hide_list_loader.zip') as hz:
    hma=json.loads(hz.read('cfg/hma.json').decode())
    assert 'com.termux' in hma['templates']['黑']['appList']
    assert hma['scope']['com.eltavine.duckdetector']['applyTemplates']==['黑']
assert b'com.google.ambient.streaming' in get('product','etc/m2392_ksu/injector.toml')
assert b'mustang_beta' in get('product','etc/m2392_ksu/pif_fingerprint.json')
assert b'ENABLE_EARLY_ADB=1' in get('product','etc/m2392_ksu/build_profile')
if P('../keybox/keybox.nocmt.xml').is_file():
    assert get('product','etc/m2392_ksu/keybox.xml')==P('../keybox/keybox.nocmt.xml').read_bytes()
assert b'm2392 HyperOS 4 KSU first-boot seed' in get('system','system/bin/m2392-ksu-seed.sh')
assert b'service m2392_ksu_seed' in get('system','system/etc/init/m2392-ksu-seed.rc')
print('PASS: paired display + fingerprint hooks, Mi Share, graphics, thermal + df_gpu_vfs modules, SELinux shell->su strip, vendor patch alignment, native df_proxy + Cross-Device, BakaSU manager & full KSU module/OMK/HMA/SUSFS seed.')
