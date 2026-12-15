use super::*;
use std::path::PathBuf;

fn root() -> PathBuf {
    PathBuf::from(std::env::var("D").unwrap())
}
fn manager() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../m2392-bootmanager")
}
fn old(part: &str) -> File {
    // Only the first MiB of each original LP is needed. On cleaned hosts use
    // the archived metadata, never the new super being tested.
    let raw = manager().join(format!("build/disk/{part}.raw"));
    if raw.exists() {
        return File::open(raw).unwrap();
    }
    let header = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join(format!("../../build_k618_auto_v56/{part}.header"));
    let file = File::open(header).expect("missing original V5/V6 LP fixture");
    let expected = match part {
        "hyperos" => "531b619889f0b645dcba94792d438f77a65ec469812460f7092d1b87b669b938",
        "pixelos" => "99ba39b47b1481777e005298039ba3d3ad5edc049f24d15ee746eea7e40a72f2",
        _ => panic!("unexpected fixture"),
    };
    let data = bytes(&file, 0, 1 << 20).unwrap();
    assert_eq!(format!("{:x}", Sha256::digest(data)), expected);
    file
}
fn sparse(len: u64) -> File {
    use std::sync::atomic::{AtomicUsize, Ordering};
    static NEXT: AtomicUsize = AtomicUsize::new(0);
    let p = root().join(format!(
        "test-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    let f = OpenOptions::new()
        .read(true)
        .write(true)
        .create_new(true)
        .open(&p)
        .unwrap();
    fs::remove_file(p).unwrap();
    f.set_len(len).unwrap();
    f
}
fn disk() -> Result<(File, File, File)> {
    let ud = sparse(SIZE);
    let physical = sparse(SUPER);
    physical.write_all_at(&bytes(&old("hyperos"), 0, 1 << 20)?, 0)?;
    let boot = File::open(root().join("kdist/boot.img"))?;
    Ok((ud, boot, physical))
}
fn dual(ud: &File) -> Result<(File, File)> {
    ud.write_all_at(STAMP, 0)?;
    ud.write_all_at(&bytes(&old("hyperos"), 0, 1 << 20)?, START)?;
    ud.write_all_at(&bytes(&old("pixelos"), 0, 1 << 20)?, PIXEL)?;
    Ok((
        File::open(manager().join("out/m2392-android.img"))?,
        File::open(manager().join("skyward-v6/out/m2392-boot-v6.img"))?,
    ))
}
fn session() -> Result<Session> {
    let file = File::open(fs::read_to_string(root().join("zip.path"))?.trim())?;
    let items = payload()?;
    let mut z = ZipArchive::new(file)?;
    let mut actual = Vec::new();
    z.by_name("META-INF/com/google/android/update-binary")?
        .read_to_end(&mut actual)?;
    assert!(actual.starts_with(b"\x7fELF") && actual[18] == 183);
    assert_eq!(
        actual,
        fs::read(root().join("cargo/aarch64-linux-android/release/update-binary"))?
    );
    Ok(Session {
        ui: File::create("/dev/null")?,
        z,
        items,
    })
}
#[test]
fn guards() -> Result<()> {
    slot_a("androidboot.slot_suffix = \"_a\"", "")?;
    slot_a("", "x=0 androidboot.slot_suffix=_a")?;
    assert!(slot_a("", "").is_err());
    assert!(slot_a("androidboot.slot_suffix = \"_b\"", "").is_err());
    assert!(
        slot_a(
            "androidboot.slot_suffix = \"_a\"",
            "androidboot.slot_suffix=_b"
        )
        .is_err()
    );
    let (ud, boot, phys) = disk()?;
    let (v5, v6) = dual(&ud)?;
    assert_eq!(detect(&ud, &v5, &phys)?, Mode::DualV5);
    assert_eq!(detect(&ud, &v6, &phys)?, Mode::DualV6);
    assert!(detect(&ud, &boot, &phys).is_err());
    ud.write_all_at(&[0; 4096], 0)?;
    assert!(detect(&ud, &v5, &phys).is_err());
    assert!(detect(&ud, &boot, &phys).is_err());
    ud.write_all_at(b"M2392-BM-v9", 0)?;
    assert!(detect(&ud, &boot, &phys).is_err());
    ud.write_all_at(STAMP, 0)?;
    ud.write_all_at(&[1], PIXEL + 4096 + 12)?;
    assert!(detect(&ud, &v6, &phys).is_err());
    ud.write_all_at(&bytes(&old("pixelos"), 0, 1 << 20)?, PIXEL)?;
    ud.write_all_at(&[0; 32], START + 12288)?;
    assert!(detect(&ud, &v5, &phys).is_err());
    assert!(detect(&sparse(SIZE), &boot, &sparse(SUPER)).is_err());
    let fresh = root().join(format!("probe-{}", std::process::id()));
    fs::create_dir(&fresh)?;
    no_pending(&fresh)?;
    for flag in ["ota/state", "skyward/systems.toml"] {
        let p = fresh.join(flag);
        fs::create_dir(p.parent().unwrap())?;
        fs::write(&p, "merging")?;
        assert!(no_pending(&fresh).is_err());
        fs::remove_file(&p)?;
        fs::remove_dir(p.parent().unwrap())?;
    }
    fs::remove_dir(fresh)?;
    println!(
        "PASS: slot A only; V5/V6 accepted; bad slot, conflicting markers, lost tags, invalid LP, old Skyward and pending OTA rejected."
    );
    Ok(())
}
#[test]
fn corrupt_frame() -> Result<()> {
    let mut s = session()?;
    s.items[1].sum = "0000000000000000000000000000000000000000000000000000000000000000";
    let failure = s.check().unwrap_err();
    assert!(format!("{failure:#}").contains("bad length/SHA256"));
    println!("PASS: failed pre-write digest check: {failure:#}");
    Ok(())
}
#[test]
fn end_to_end() -> Result<()> {
    let mut s = session()?;
    s.check()?;
    println!(
        "PASS: full ZIP payload pre-write SHA, {} entries",
        s.z.len()
    );
    let (ud, boot, phys) = disk()?;
    ud.write_all_at(b"single data", 0)?;
    let mode = detect(&ud, &boot, &phys)?;
    assert_eq!(mode, Mode::Single);
    let mut targets = vec![phys];
    for row in &s.items[N..] {
        targets.push(sparse(row.len as u64));
    }
    s.apply(mode, &targets)?;
    assert_eq!(bytes(&ud, 0, 11)?, b"single data");
    assert_eq!(detect(&ud, &targets[6], &targets[0])?, mode);
    println!(
        "PASS Single: 8589934592 B physical super + six A images read back; userdata sentinel unchanged."
    );
    let phys = targets.remove(0);
    drop(targets);
    phys.write_all_at(b"physical unchanged", 0)?;
    let (v5, v6) = dual(&ud)?;
    for p in [
        START - 32,
        PIXEL + SUPER - 32,
        PIXEL + SUPER,
        PIXEL + SUPER + (64 << 20),
        PIXEL + SUPER + (128 << 20),
        SIZE - 32,
    ] {
        ud.write_all_at(&[0x5a; 32], p)?;
    }
    let prefix = hash_at(&ud, 0, START)?;
    let pixel = hash_at(&ud, PIXEL, SUPER)?;
    let mode = detect(&ud, &v5, &phys)?;
    assert_eq!(mode, Mode::DualV5);
    s.apply(mode, std::slice::from_ref(&ud))?;
    assert_eq!(bytes(&phys, 0, 18)?, b"physical unchanged");
    assert_eq!(prefix, hash_at(&ud, 0, START)?);
    assert_eq!(pixel, hash_at(&ud, PIXEL, SUPER)?);
    for p in [
        START - 32,
        PIXEL + SUPER - 32,
        PIXEL + SUPER,
        PIXEL + SUPER + (64 << 20),
        PIXEL + SUPER + (128 << 20),
        SIZE - 32,
    ] {
        assert_eq!(bytes(&ud, p, 32)?, [0x5a; 32]);
    }
    assert_eq!(detect(&ud, &v6, &phys)?, Mode::DualV6);
    println!(
        "PASS Dual: 8589934592 B at [4194304,8594128896); V5/V6; BM header, full PixelOS fixture hash, metadata/data guards and physical super sentinel unchanged."
    );
    println!("Shared raw SHA256: {}", TABLE.lines().next().unwrap());
    Ok(())
}
