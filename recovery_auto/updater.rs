// SPDX-License-Identifier: GPL-3.0-or-later
//! Recovery API v3. One payload, two mutually exclusive, fixed write sets.
//! The ZIP supplies no device names, offsets, sizes, digests or mode overrides.
use anyhow::{Context, Result, bail, ensure};
use sha2::{Digest, Sha256};
use skyward_lp::{self as lp, Extent};
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::fs::{FileExt, FileTypeExt, MetadataExt, OpenOptionsExt},
    },
    path::Path,
};
use zip::ZipArchive;

const TABLE: &str = include_str!(env!("ROM_TABLE"));
const SUPER: u64 = 8 << 30;
const STEP: usize = 32 << 20;
const N: usize = 256;
const START: u64 = 4 << 20;
const PIXEL: u64 = START + SUPER;
const SIZE: u64 = 473317016 * 512;
const STAMP: &[u8] = b"M2392-BM-v1:2x8G-2x64M-136G-PXL\0";
const IMAGES: [&str; 6] = [
    "dtbo",
    "vendor_boot",
    "init_boot",
    "vbmeta_system",
    "vbmeta",
    "boot",
];
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Mode {
    Single,
    DualV5,
    DualV6,
}
fn sha(b: &[u8]) -> String {
    format!("{:x}", Sha256::digest(b))
}
fn bytes(f: &File, at: u64, len: usize) -> Result<Vec<u8>> {
    let mut buf = vec![0; len];
    f.read_exact_at(&mut buf, at)?;
    Ok(buf)
}
fn hash_at(f: &File, start: u64, len: u64) -> Result<String> {
    let mut h = Sha256::new();
    let mut buf = vec![0; 4 << 20];
    let mut pos = 0;
    while pos < len {
        let n = (len - pos).min(buf.len() as u64) as usize;
        f.read_exact_at(&mut buf[..n], start + pos)?;
        h.update(&buf[..n]);
        pos += n as u64;
    }
    Ok(format!("{:x}", h.finalize()))
}
fn slot_a(config: &str, cmdline: &str) -> Result<()> {
    let mut found = false;
    for token in config.lines().chain(cmdline.split_whitespace()) {
        if let Some((k, v)) = token.split_once('=') {
            if k.trim() == "androidboot.slot_suffix" {
                ensure!(
                    v.trim().trim_matches('"') == "_a",
                    "wrong/conflicting physical slot"
                );
                found = true;
            }
        }
    }
    ensure!(found, "no slot suffix");
    Ok(())
}
// Parse the primary LP geometry, header and table checksums. No backup fallback
// and no disk-selected bounds, even for a badly damaged container.
fn inspect_lp(f: &File, at: u64, bm: bool) -> Result<()> {
    let m = lp::read_with(
        |off, n| {
            ensure!(
                off <= 1 << 20 && n <= 1 << 20 && off + n as u64 <= 1 << 20,
                "LP bounds"
            );
            bytes(f, at + off, n)
        },
        0,
    )?;
    ensure!(
        m.block_devices.len() == 1
            && m.block_devices[0].size == SUPER
            && m.block_devices[0].partition_name == "super"
            && m.geometry.logical_block_size == 4096,
        "wrong LP device"
    );
    ensure!(
        m.header_flags & lp::HEADER_FLAG_OVERLAYS_ACTIVE == 0,
        "LP overlay active"
    );
    let mut ranges = Vec::new();
    for p in &m.partitions {
        ensure!(
            p.attributes & lp::ATTR_UPDATED == 0 && !p.name.contains("-cow"),
            "snapshot / OTA in progress"
        );
        ensure!(
            !p.name.ends_with("_b") || p.extents.is_empty(),
            "B is populated"
        );
        for e in &p.extents {
            match *e {
                Extent::Linear {
                    device: 0,
                    sector,
                    sectors,
                } if sector >= 2048
                    && sector >= m.block_devices[0].first_logical_sector
                    && sector < SUPER / 512
                    && sectors > 0
                    && sectors <= SUPER / 512 - sector =>
                {
                    ranges.push((sector, sector + sectors))
                }
                _ => bail!("unsupported LP extent"),
            }
        }
    }
    ranges.sort_unstable();
    ensure!(
        ranges.windows(2).all(|r| r[0].1 <= r[1].0),
        "overlapping LP extents"
    );
    for key in [
        "system_a",
        "vendor_a",
        "product_a",
        "system_ext_a",
        "odm_a",
        "vendor_dlkm_a",
        "system_dlkm_a",
    ]
    .iter()
    .take(if bm { 7 } else { 3 })
    {
        ensure!(
            m.partitions
                .iter()
                .filter(|p| p.name == *key && !p.extents.is_empty())
                .count()
                == 1,
            "missing {key}"
        );
    }
    Ok(())
}
fn detect(ud: &File, boot: &File, physical: &File) -> Result<Mode> {
    let marker = bytes(ud, 0, 4096)?;
    let header = bytes(boot, 0, 4096)?;
    ensure!(
        header.starts_with(b"ANDROID!") && header[40..44] == 4u32.to_le_bytes(),
        "not Android boot v4"
    );
    let magic = bytes(boot, 0x302000, 8)?;
    if marker.starts_with(STAMP) {
        ensure!(
            marker[STAMP.len()..].iter().all(|&b| b == 0),
            "bad BM header"
        );
        let (mode, n, digest) = match magic.as_slice() {
            b"M2392DB1" => (
                Mode::DualV5,
                95039488,
                "176022fb8e762412b7c230a7b012e4740d0edff165d6ea016abcd78ae8f0ec8b",
            ),
            b"M2392DB2" => (
                Mode::DualV6,
                95342592,
                "82f3738784ef46bd325bd0fd4fa0caed7a6dd01129ea828584c04b54950b2cb8",
            ),
            _ => bail!("unknown dual boot manager; refusing fallback"),
        };
        ensure!(
            hash_at(boot, 0, n)? == digest,
            "unrecognized BM kernel/ramdisk"
        );
        inspect_lp(ud, START, true).context("HyperOS LP")?;
        inspect_lp(ud, PIXEL, true).context("PixelOS LP")?;
        return Ok(mode);
    }
    // A missing marker alone can NEVER select Single.
    ensure!(
        !magic.starts_with(b"M2392")
            && !marker.starts_with(b"M2392")
            && !marker.windows(6).any(|w| w == b"-BM-v1"),
        "partial BM signature"
    );
    for at in [START, PIXEL] {
        for (off, tag) in [
            (4096, 0x616c4467u32),
            (8192, 0x616c4467),
            (12288, 0x414c5030),
        ] {
            ensure!(
                bytes(ud, at + off, 4)? != tag.to_le_bytes(),
                "BM volume without signature"
            );
        }
    }
    let sz = u32::from_le_bytes(header[8..12].try_into()?) as u64;
    ensure!(
        (4 << 20..=96 * 1024 * 1024 - 4096).contains(&sz),
        "unknown boot image size"
    );
    let kernel = bytes(boot, 4096, 64)?;
    ensure!(
        &kernel[56..60] == b"ARMd"
            || kernel.starts_with(&[0x1f, 0x8b])
            || kernel.starts_with(&[2, 33, 76, 24]),
        "unknown boot payload"
    );
    inspect_lp(physical, 0, false).context("physical LP")?;
    Ok(Mode::Single)
}

#[derive(Debug)]
struct Item {
    name: &'static str,
    len: usize,
    sum: &'static str,
}
fn payload() -> Result<Vec<Item>> {
    let mut rows = vec![];
    for line in TABLE.lines().skip(1) {
        let f: Vec<_> = line.split_whitespace().collect();
        ensure!(f.len() == 3 && f[2].len() == 64);
        rows.push(Item {
            name: f[0],
            len: f[1].parse()?,
            sum: f[2],
        });
    }
    ensure!(rows.len() == N + IMAGES.len() && N as u64 * STEP as u64 == SUPER);
    for (i, row) in rows.iter().enumerate() {
        if i < N {
            ensure!(row.name == format!("super/super.zst.{i:03}") && row.len == STEP)
        } else {
            ensure!(
                row.name == format!("images/{}.img", IMAGES[i - N])
                    && row.len > 0
                    && row.len <= 96 << 20
                    && row.len % 4096 == 0
            )
        }
    }
    Ok(rows)
}
fn take(z: &mut ZipArchive<File>, it: &Item) -> Result<Vec<u8>> {
    let mut part = z.by_name(it.name)?;
    ensure!(
        part.compression() == zip::CompressionMethod::Stored
            && part.size() <= it.len as u64 + (1 << 20),
        "bad entry"
    );
    let mut v = Vec::with_capacity(part.size() as usize);
    part.read_to_end(&mut v)?;
    let data = if it.name.starts_with("super/") {
        zstd::bulk::decompress(&v, it.len)?
    } else {
        v
    };
    ensure!(
        data.len() == it.len && sha(&data) == it.sum,
        "bad length/SHA256: {}",
        it.name
    );
    Ok(data)
}
struct Session {
    z: ZipArchive<File>,
    items: Vec<Item>,
    ui: File,
}
impl Session {
    fn message(&mut self, s: &str) {
        let _ = writeln!(self.ui, "ui_print {s}\nui_print");
    }
    fn check(&mut self) -> Result<()> {
        ensure!(self.z.len() == self.items.len() + 3, "unexpected entries");
        self.message("Checking entire ZIP before writing...");
        let mut h = Sha256::new();
        for (i, it) in self.items.iter().enumerate() {
            let buf = take(&mut self.z, it).with_context(|| it.name)?;
            if i < N {
                h.update(&buf);
            }
            if i % 32 == 31 {
                let _ = writeln!(self.ui, "set_progress {:.4}", (i + 1) as f32 / 640.);
            }
        }
        ensure!(
            format!("{:x}", h.finalize()) == TABLE.lines().next().unwrap(),
            "bad super SHA"
        );
        Ok(())
    }
    fn apply(&mut self, mode: Mode, files: &[File]) -> Result<()> {
        let single = mode == Mode::Single;
        ensure!(files.len() == if single { 7 } else { 1 });
        let start = if single { 0 } else { START };
        let end = start + SUPER;
        self.message(if single {
            "Single: physical super + six slot A images"
        } else {
            "Dual: HyperOS system volume only; preserving Boot Manager and PixelOS"
        });
        for (i, it) in self.items[..N].iter().enumerate() {
            let data = take(&mut self.z, it)?;
            let pos = start + i as u64 * STEP as u64;
            ensure!(pos >= start && pos + data.len() as u64 <= end && (single || end == PIXEL));
            files[0].write_all_at(&data, pos)?;
            if i % 8 == 7 {
                let _ = writeln!(self.ui, "set_progress {:.4}", 0.4 + (i + 1) as f32 / 640.);
            }
        }
        files[0].sync_all()?;
        self.message("Reading back 8 GiB and verifying SHA-256...");
        ensure!(
            hash_at(&files[0], start, SUPER)? == TABLE.lines().next().unwrap(),
            "super readback failed"
        );
        inspect_lp(&files[0], start, true)?;
        if single {
            for (file, row) in files[1..].iter().zip(&self.items[N..]) {
                let data = take(&mut self.z, row)?;
                file.write_all_at(&data, 0)?;
                file.sync_all()?;
                ensure!(
                    hash_at(file, 0, row.len as u64)? == row.sum,
                    "readback failed for {}",
                    row.name
                );
            }
        }
        let _ = writeln!(self.ui, "set_progress 1.0");
        self.message("HyperOS verified. No data wipe, recovery replacement or slot change.");
        Ok(())
    }
}

fn node(name: &str, physical: Option<(&str, u64, u64)>, need: u64, write: bool) -> Result<File> {
    let path = Path::new("/dev/block/by-name").join(name);
    let path = if path.try_exists()? {
        path
    } else {
        Path::new("/dev/block/bootdevice/by-name").join(name)
    };
    let id = fs::metadata(&path)?.rdev();
    let dev = format!("{}:{}", libc::major(id), libc::minor(id));
    let sys = fs::canonicalize(format!("/sys/dev/block/{dev}"))?;
    let get =
        |file: &str| -> Result<String> { Ok(fs::read_to_string(sys.join(file))?.trim().into()) };
    ensure!(
        get("dev")? == dev
            && get("uevent")?
                .lines()
                .any(|v| v == format!("PARTNAME={name}")),
        "wrong device: {name}"
    );
    let size = get("size")?
        .parse::<u64>()?
        .checked_mul(512)
        .context("size overflow")?;
    ensure!(size >= need, "{name} too small");
    if let Some((block, start, sectors)) = physical {
        ensure!(
            sys.ends_with(block) && get("start")? == start.to_string() && size == sectors * 512,
            "unexpected partition geometry: {name}. Use physical-view m2392 recovery"
        );
    }
    if write {
        ensure!(
            get("ro")? == "0" && fs::read_dir(sys.join("holders"))?.next().is_none(),
            "{name} busy or read-only. Close mappings / unmount first"
        );
        ensure!(
            !fs::read_to_string("/proc/self/mountinfo")?
                .lines()
                .any(|l| l.split_whitespace().nth(2) == Some(dev.as_str())),
            "{name} mounted"
        );
    }
    let f = OpenOptions::new()
        .read(true)
        .write(write)
        .custom_flags(if write { libc::O_EXCL } else { 0 })
        .open(&path)
        .with_context(|| format!("open {name}"))?;
    let info = f.metadata()?;
    ensure!(
        info.file_type().is_block_device() && info.rdev() == id,
        "unexpected block node"
    );
    let mut capacity = 0u64;
    // BLKGETSIZE64, LP64 ABI.
    ensure!(
        unsafe { libc::ioctl(f.as_raw_fd(), 0x80081272u32 as _, &mut capacity) } == 0
            && capacity == size,
        "capacity mismatch: {name}"
    );
    Ok(f)
}
fn userdata(write: bool) -> Result<File> {
    node(
        "userdata",
        Some(("sda16", 17809728, SIZE / 512)),
        SIZE,
        write,
    )
}
fn physical(write: bool) -> Result<File> {
    node("super", Some(("sda11", 639040, SUPER / 512)), SUPER, write)
}
fn boot_a() -> Result<File> {
    node("boot_a", None, 96 << 20, false)
}
fn safety() -> Result<()> {
    ensure!(unsafe { libc::geteuid() } == 0, "recovery root required");
    ensure!(
        [
            "/system/bin/recovery",
            "/sbin/recovery",
            "/sbin/fox",
            "/system/bin/twrp"
        ]
        .iter()
        .any(|p| Path::new(p).is_file()),
        "not in recovery"
    );
    ensure!(
        fs::read_to_string("/proc/device-tree/star,model")?.trim_end_matches('\0') == "mars",
        "not m2392 / mars"
    );
    ensure!(
        !Path::new("/proc/device-tree/chosen/m2392,profile").try_exists()?,
        "not a physical-view recovery"
    );
    let config = match fs::read_to_string("/proc/bootconfig") {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
        other => other?,
    };
    slot_a(&config, &fs::read_to_string("/proc/cmdline")?)?;
    ensure!(
        fs::read_to_string("/sys/block/sda/queue/logical_block_size")?.trim() == "4096",
        "UFS geometry"
    );
    if let Ok(level) = fs::read_to_string("/sys/class/power_supply/battery/capacity") {
        ensure!(
            level.trim().parse::<i32>()? >= 30,
            "charge battery above 30% first"
        );
    }
    Ok(())
}
fn no_pending(root: &Path) -> Result<()> {
    ensure!(
        !root.join("skyward/systems.toml").try_exists()?,
        "legacy Skyward dual layout"
    );
    let state = root.join("ota/state");
    if state.try_exists()? {
        let s = fs::read(state)?;
        ensure!(
            s.is_empty() || s == b"none" || s == [8, 0],
            "unknown/pending OTA snapshot state"
        );
    }
    Ok(())
}
fn single_metadata(meta: &File) -> Result<()> {
    ensure!(
        !Path::new("/data/skyward/systems/store").try_exists()?,
        "legacy system store"
    );
    let root = Path::new("/metadata");
    if root.try_exists()? && fs::metadata(root)?.dev() == meta.metadata()?.rdev() {
        return no_pending(root);
    }
    // V6 does not mount metadata on entry. Inspect it without replaying the journal.
    let head = bytes(meta, 0, 4096)?;
    let (ty, opt) = if head[1024..1028] == [0x10, 0x20, 0xf5, 0xf2] {
        (c"f2fs", c"norecovery")
    } else if head[1080..1082] == [0x53, 0xef] {
        (c"ext4", c"noload")
    } else {
        // Allow a genuinely empty metadata partition after an intentional format.
        for i in 0..64 {
            ensure!(
                bytes(meta, i << 20, 1 << 20)?.iter().all(|&b| b == 0),
                "unrecognized metadata"
            );
        }
        return Ok(());
    };
    let source = std::ffi::CString::new(format!("/proc/self/fd/{}", meta.as_raw_fd()))?;
    let path = format!("/tmp/m2392-meta-{}", std::process::id());
    let dst = std::ffi::CString::new(path.as_str())?;
    fs::create_dir(&path)?;
    let res = (|| -> Result<()> {
        let flags = libc::MS_RDONLY | libc::MS_NOEXEC | libc::MS_NOSUID | libc::MS_NODEV;
        if unsafe {
            libc::mount(
                source.as_ptr(),
                dst.as_ptr(),
                ty.as_ptr(),
                flags as _,
                opt.as_ptr().cast(),
            )
        } != 0
        {
            return Err(std::io::Error::last_os_error()).context("cannot check metadata read-only");
        }
        let check = no_pending(Path::new(&path));
        ensure!(
            unsafe { libc::umount(dst.as_ptr()) } == 0,
            "metadata inspection busy"
        );
        check
    })();
    fs::remove_dir(path)?;
    res
}
fn probe() -> Result<Mode> {
    safety()?;
    let meta = node(
        "metadata",
        Some(("sda14", 17416512, 131072)),
        64 << 20,
        false,
    )?;
    let mode = detect(&userdata(false)?, &boot_a()?, &physical(false)?)?;
    if mode == Mode::Single {
        single_metadata(&meta)?;
    }
    Ok(mode)
}
fn run(zfile: &str, out: &File) -> Result<()> {
    let mode = probe()?;
    let mut s = Session {
        ui: out.try_clone()?,
        z: ZipArchive::new(File::open(zfile)?)?,
        items: payload()?,
    };
    s.message(&format!("m2392 / {} / slot A: {mode:?}", env!("AUTO_OS_VERSION")));
    s.check()?;
    ensure!(probe()? == mode, "layout changed while verifying");
    let mut files = vec![];
    match mode {
        Mode::Single => {
            files.push(physical(true)?);
            for (name, item) in IMAGES.iter().zip(&s.items[N..]) {
                files.push(node(&format!("{name}_a"), None, item.len as u64, true)?);
            }
            ensure!(detect(&userdata(false)?, files.last().unwrap(), &files[0])? == mode);
        }
        Mode::DualV5 | Mode::DualV6 => {
            files.push(userdata(true)?);
            ensure!(detect(&files[0], &boot_a()?, &physical(false)?)? == mode);
        }
    }
    s.apply(mode, &files)
        .context("installation interrupted; stay in recovery and retry after checking the package")
}
fn main() -> Result<()> {
    let args: Vec<_> = std::env::args().collect();
    ensure!(
        args.len() == 4 && (args[1] == "3" || args[1] == "2"),
        "recovery API only"
    );
    let fd = args[2].parse::<i32>()?;
    ensure!(
        fd >= 1 && unsafe { libc::fcntl(fd, libc::F_GETFD) } >= 0,
        "bad recovery fd"
    );
    let mut ui = unsafe { File::from_raw_fd(fd) };
    if let Err(e) = run(&args[3], &ui) {
        let _ = writeln!(ui, "ui_print ERROR: {e:#}\nui_print");
        return Err(e);
    }
    Ok(())
}
#[cfg(test)]
mod tests;
