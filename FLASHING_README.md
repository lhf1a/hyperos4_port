# HyperOS 4 (`OS4.0.4.0.XOBCNXM`) for Meizu 20 INFINITY (`m2392`) — Root Prod Release

**Build / 版本**: `HyperOS4-m2392-k618-OS4.0.4.0-root-prod`  
**Kernel / 内核**: Linux `6.18.33` (Built-in **BakaSU** + **SUSFS v2.4.0** inline hook)  
**Profile / 配置**: `prod` (Early unauthenticated ADB / `adb root` disabled; BakaSU Manager APK pre-installed)  
**Slot / 槽位**: Slot A (`_a`)

---

## ⚠️ Important Warnings / 重要警告

1. **NEVER enter userspace `fastbootd` (`fastboot reboot fastboot` / `adb reboot fastboot`)!**  
   **严禁进入 userspace `fastbootd`！** 在魅族 20 INFINITY (`m2392`) 上进入 `fastbootd` 会导致**不可逆硬件损坏**。请始终仅在 **Bootloader Fastboot 模式**（音量下 + 电源键，或 `adb reboot bootloader`）或 **OrangeFox Recovery**（音量上 + 电源键，或 `adb reboot recovery`）下刷机。
2. **Prerequisites / 刷机前置要求**:
   - Unlocked Bootloader / 已解锁 Bootloader。
   - Recommended stock base firmware: **Flyme 12.5.1.0A** on Slot A (`_a`) (ROM packages only flash `vbmeta_a`, `vbmeta_system_a`, `boot_a`, `dtbo_a`, `vendor_boot_a`, `init_boot_a`, and `super`; they do **not** overwrite `xbl`/`abl`/`tz`/`modem`/`dsp`/`recovery` or Slot B).
   - **Data Wipe / 清除数据**: Switching from Flyme, EvolutionX, or any other ROM **requires formatting/wiping data** (`Format Data` in OrangeFox, or `y` when prompted by the Fastboot script). Upgrading from an earlier build of this HyperOS 4 port can dirty-flash without wiping data.
3. **Verify SHA-256 / 校验文件完整性**: Always check the `.sha256` file before flashing.

---

## Method 1: OrangeFox Recovery Flash / 方法一：OrangeFox Recovery 卡刷

**Package / 刷机包**: `HyperOS4-m2392-k618-OS4.0.4.0-root-prod-OrangeFox.zip`

### 中文步骤
1. 下载卡刷包及对应的 `.sha256` 文件并核对校验值。
2. 手机进入 **OrangeFox Recovery**（关机状态下按住 **音量上 + 电源键**，或执行 `adb reboot recovery`）。
3. 将卡刷包拷贝到手机内置存储或 U 盘（也可用 ADB Sideload）。
4. 在 OrangeFox 中选择该 `.zip` 滑动刷入（脚本会自动刷写 `_a` 槽位内核/启动镜像与 `super`，激活 Slot A，并保留 OrangeFox）。
5. **首次刷入或跨系统刷入**（从 Flyme / EvolutionX 等切换）：刷完后点击 **清除 (Wipe) -> 格式化 Data 分区 (Format Data)**，输入 `yes` 确认。同源升级可直接跳过。
6. 点击 **重启 -> 系统**，首次开机约需 1–3 分钟。

### English Steps
1. Download the OrangeFox ZIP and verify its checksum against `.sha256`.
2. Boot into **OrangeFox Recovery** (hold **Vol+ + Power** while powered off, or run `adb reboot recovery`).
3. Copy the ZIP to internal storage or USB-OTG (or use ADB Sideload).
4. Select the ZIP in OrangeFox and swipe to flash (automatically flashes Slot A boot/kernel images, streams `super`, sets Slot A active, and keeps OrangeFox intact).
5. **Clean install / switching ROMs** (from Flyme, EvolutionX, etc.): Go to **Wipe -> Format Data**, type `yes` to confirm. Dirty upgrades from an earlier build of this port can skip this step.
6. Tap **Reboot -> System**. First boot takes ~1–3 minutes.

---

## Method 2: Bootloader Fastboot Flash / 方法二：Bootloader 线刷

**Package / 刷机包**: `HyperOS4-m2392-k618-OS4.0.4.0-root-prod-Fastboot.zip`

### 中文步骤
1. 下载线刷包并校验 `.sha256`，解压到**纯英文短路径**（例如 `C:\m2392_hyperos4\`），确保目标磁盘至少有 **15 GB** 可用空间（用于自动解压 `super.img.zst`）。
2. 手机关机后按住 **音量下 + 电源键**（或执行 `adb reboot bootloader`）进入 **Bootloader Fastboot 模式**（⚠️ 切勿进入 `fastbootd`）。
3. 使用数据线连接电脑（建议使用 USB 3.0；Windows 若提示未识别设备请先安装高通 / Android Fastboot 驱动）。
4. 运行刷机脚本：
   - **Windows**：双击 `flash_windows.bat`。
   - **Linux / macOS**：在解压目录终端执行 `chmod +x flash_linux.sh && ./flash_linux.sh`（需已安装 `fastboot` 与 `zstd`）。
5. 脚本询问 `Wipe data ... [y/N]` 时：
   - **首次刷入 / 从其他系统切换**：输入 `y` 并回车（擦除 `metadata` 与 `userdata`）。
   - **保留数据升级**：直接回车（默认 `N`）。
6. 等待 `super.img` 刷写完成后手机会自动重启。

### English Steps
1. Download the Fastboot ZIP, verify `.sha256`, and extract it to a **short ASCII path** (e.g., `C:\m2392_hyperos4\`). Ensure at least **15 GB** of free disk space (for decompressing `super.img.zst`).
2. Power off your phone, then hold **Vol- + Power** (or run `adb reboot bootloader`) to enter **Bootloader Fastboot mode** (⚠️ NEVER enter `fastbootd`).
3. Connect the phone via USB (USB 3.0 recommended; install Android/Qualcomm Fastboot drivers on Windows if needed).
4. Run the flash script:
   - **Windows**: Double-click `flash_windows.bat`.
   - **Linux / macOS**: Run `chmod +x flash_linux.sh && ./flash_linux.sh` (requires `fastboot` and `zstd` in `PATH`).
5. When prompted `Wipe data ... [y/N]`:
   - **Clean install / switching ROMs**: Type `y` and press Enter (erases `metadata` and `userdata`).
   - **Dirty upgrade**: Press Enter (`N`).
6. Wait for `super.img` flashing to finish; the device will reboot automatically.

---

## Post-Flash Notes / 刷机后说明

- **Root & SUSFS**: BakaSU Manager is pre-installed. Open it after setup to verify Root / SUSFS v2.4.0 status and grant permissions.
- **USB Debugging (`prod` build)**: Unauthenticated early ADB is disabled in `prod` builds. Enable Developer Options (`Settings -> My device -> Detailed info and specs -> tap OS version` / `设置 -> 我的设备 -> 全部参数与信息 -> 连续点击 OS 版本`) to toggle USB debugging when needed.
