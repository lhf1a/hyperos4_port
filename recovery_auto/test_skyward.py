# Extend only private, host-test sources. Leave recovery/boot images and upstream untouched.
from pathlib import Path as P
p=P('crates/skyward-ui/src/app/install.rs')
s=p.read_text()
i=s.index('    fn a_zip_runs_')
j=s.index('    #[test]',i)
new=s[i:j].replace('app.data_waiting(None);','app.set_usb_drive(Some(UsbDrive::Shown));').replace('Place::Storage','Place::UsbDrive')
p.write_text(s[:i]+new+s[j:])
p=P('crates/skyward-install/src/package.rs')
with p.open('a') as f:
    f.write('''
#[test]
fn m2392_auto_real_zip64() {
    let file=std::fs::File::open(std::env::var("REAL_PACKAGE").unwrap()).unwrap();
    assert!(file.metadata().unwrap().len()>u32::MAX as u64);
    assert!(matches!(identify(std::io::BufReader::new(file)).unwrap(),Package::Script));
}
''')
