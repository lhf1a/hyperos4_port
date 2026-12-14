"""Build an opt-in, manually confirmed general script ZIP entry on a *private* V6 tree."""
from pathlib import Path as P
import os, shutil, re
d=P(os.environ['D'])
base=P('../m2392-bootmanager/skyward-v6/build/skyward')
out=d/'skyward'
shutil.copytree(base,out,ignore=shutil.ignore_patterns('target','.git'))
def change(name, old, new):
    p=out/'crates'/name
    text=p.read_text()
    if text.count(old)!=1:raise ValueError((p,old))
    p.write_text(text.replace(old,new))
ui='skyward/src/ui.rs'
change(ui, 'Effect::Filesystem{..}|Effect::Install|Effect::InstallFile(..)|Effect::InstallPath(_)|',
       'Effect::Filesystem{..}|Effect::InstallFile(Place::Storage,_)|Effect::InstallPath(_)|')
change(ui, 'Effect::Sideload|Effect::Merge|Effect::UpdateSkyward(_)|','Effect::Merge|Effect::UpdateSkyward(_)|')
run='skyward-install/src/run.rs'
change(run, '    let _ = kmsg(&format!("install: {}", describe(&package)));', '''    // m2392 V6: only manually selected script ZIPs. Do not accept OTA, raw images
    // or unattended requests. run_script still requires the on-screen confirmation.
    if !matches!(ctx.origin, Origin::File | Origin::Computer) || !matches!(&package, Package::Script) {
        return Ok(Done::Decided(Outcome::Refused(Refusal::Unknown)));
    }
    ensure!(skyward_vab::current_slot()? == Some(Slot::A), "m2392: physical slot A required");
    let _ = kmsg(&format!("install: {}", describe(&package)));''')
# Do not map physical super or preserve/reflash other partitions on behalf of scripts.
s=(out/'crates'/run).read_text()
x=s.index('    let slot = skyward_vab::current_slot()',s.index('fn run_script('))
y=s.index('    let mounted =',x)
change(run,s[x:y],'''    ensure!(skyward_vab::current_slot()? == Some(Slot::A), "wrong slot");
    extract_script()?;
    shell_at_sbin()?;
    detach_once(ctx)?;
    let mapped = SlotMaps::default();
''')
x=s.index('    // What the script wrote over')
y=s.index('    let (code, wipe_cache) = ran?',x)
change(run,s[x:y],'''    let _ = fs::remove_file(BINARY);
''')
change(run,'    skyward_vab::unmap_slot(mapped)?;\n    remount_metadata()','    skyward_vab::unmap_slot(mapped)')
page='skyward-ui/src/pages.rs'
s=(out/'crates'/page).read_text()
x=s.index('    // Internal storage opens with the data partition')
y=s.index("    // The drive's page",x)
change(page,s[x:y],'')
x=s.index('    rows.push(Row::new(install_title(l, Source::File(Place::Storage)))')
change(page,s[x:s.index('\n',x)+1],'')
change(page,'[methods.rows.len() - 3..], &[from_storage, from_usb, Action::Sideload]', '[methods.rows.len() - 2..], &[from_usb, Action::Sideload]')
x=s.index('    let mut y = widgets::footnote(&mut c, t, f, signature.bottom')
y=s.index('    Frame::new(',x)
change(page,s[x:y],s[x:s.index('\n',x)+1].replace('let mut y','let y'))
change(page,'facts.push((l.pick(texts::slot::CURRENT), texts::install::slot_detail(l, s.letter(), s.other().letter())));','facts.push((l.pick(texts::slot::CURRENT), s.letter().to_string()));')
for lang,what,warn in (
 ('zh-Hans','通用 ZIP · 仅手动确认安装带 update-binary 的卡刷包。使用 U 盘或电脑，不自动切槽、刷回 Recovery 或清除数据。','安装脚本能写入任意分区。双系统仅用适配 BM-v1 的包，普通包可破坏启动器与两个系统。'),
 ('en','Manual update-binary ZIPs via USB drive or sideload. No automatic slot switch, recovery reflash or wipe.','Scripts can overwrite any partition. With dual boot use BM-v1 aware ZIPs only; other ZIPs can destroy both systems.')):
    path='skyward-ui/locales/'+lang+'.toml'
    text=(out/'crates'/path).read_text()
    for key,value in [('what',what),('script_warning',warn)]:
        old=re.search('^'+key+' = .*',text[text.index('[install]'):],re.M)[0]
        change(path,old,key+' = "'+value+'"')
# Keep the factory reference, also recognize the integrated HyperOS volume.
new=(d/'chunks/table.txt').read_text().splitlines()[0]
assert re.fullmatch('[0-9a-f]{64}',new)
change('skyward/src/m2392_layout.rs','format!("{:x}", hash.finalize()) == p.sha,','''{
            let got = format!("{:x}", hash.finalize());
            got == p.sha || (p.map == HYPER.map && got == "'''+new+'''")
        },''')
