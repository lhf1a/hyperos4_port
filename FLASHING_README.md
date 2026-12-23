# 魅族 20 INFINITY（m2392）HyperOS 4（OS4.0.8.0.XPCCNXM）刷机教程

- **适配机型**：魅族 20 INFINITY（代号 `m2392` / `meizu20Inf`）
- **系统版本**：HyperOS 4（`OS4.0.8.0.XPCCNXM`，Android 17）
- **内核版本**：Linux `6.18.33-android17-6-lhf1a`（内置 SukiSU Nova + SUSFS v2.4.0 Inline Hook）
- **版本类型**：`root-prod`（预装 SukiSU Nova 管理器，关闭未认证早期 ADB，默认启用生产安全策略）
- **配套 Recovery**：Skyward Recovery `0.5.1`（魅族 20 INFINITY 专属适配版，兼容官方 Flyme 12 与 Linux 6.18 双内核）
- **构建署名**：`令和为一@酷安` · GitHub: https://github.com/lhf1a
- **QQ 交流群**：`1063292345` ｜ **Telegram**：https://t.me/meizu20inf_hyper
- **免费声明**：获取本刷机包完全免费，如果您为此向他人支付了费用，均与作者无关，且您大概率被骗了。
- **刷写槽位**：Slot A（`_a`）

---

## 一、重要安全红线（必读）

1. **严禁进入 userspace `fastbootd`！**
   - 严禁执行 `fastboot reboot fastboot`、`adb reboot fastboot`，也不要在任何界面或工具中进入 `fastbootd`。
   - 在魅族 20 INFINITY（`m2392`）上进入 `fastbootd` 会导致**不可逆硬件损坏**。
   - 刷机只允许在 **Bootloader Fastboot 模式**（关机按住 **音量下 + 电源键**，或执行 `adb reboot bootloader`）或 **Skyward Recovery / OrangeFox Recovery**（关机按住 **音量上 + 电源键**，或执行 `adb reboot recovery`）下进行。
   - 本次发布的 Skyward Recovery 已在底层彻底屏蔽 `fastbootd`，线刷脚本也会在刷写前自动检测并拦截 `fastbootd` 状态。
2. **严禁执行 `fastboot getvar all`**，严禁擅自擦除或刷写 `xbl`、`abl`、`tz`、`hyp`、`devcfg`、`modem`、`dsp`、基带/QCN 及 B 槽位分区。
3. **刷机前置条件**：
   - 手机已解锁 Bootloader；
   - 推荐底包为 **官方 Flyme 12.5.1.0A（Slot A）**；
   - 刷入前请务必核对 `.sha256` 校验文件，确认刷机包下载完整无损。
4. **清除数据说明**：
   - **首次刷入 / 跨系统切换**（从官方 Flyme、EvolutionX、AOSP 等切换至本包）：**必须清除/格式化数据**（线刷时输入 `y` 擦除 `metadata` 与 `userdata`；卡刷后在 Recovery 中格式化 Data）。
   - **同源升级**（从本系列早期 HyperOS 4 移植版升级）：可直接保留数据覆盖刷入，无需清数据。

---

## 二、刷机包说明

本次发布共提供三类刷机包，请按需选择：

1. **带 Skyward Recovery 的一体线刷包**（`*-Fastboot-SkywardRec.zip`）
   - 适合**首次刷机**、**电脑一键刷入**或希望一次同时装好系统与 Skyward Recovery 的用户。
   - 自动刷写：`vbmeta_a`、`vbmeta_system_a`、`boot_a`、`dtbo_a`、`vendor_boot_a`、`init_boot_a`、`recovery_a`（Skyward Recovery）及 `super`。
2. **卡刷包**（`*-Recovery.zip`）
   - 适合**已刷入 Skyward Recovery 或 OrangeFox Recovery** 的用户直接在手机端卡刷升级或重装。
   - 自动刷写 Slot A 启动/内核镜像与 `super`，激活 Slot A，并保留当前第三方 Recovery。
3. **Skyward Recovery 单独包**（`Skyward-Recovery-0.5.1-m2392-lhf1a-Fastboot.zip` 与独立镜像 `.img`）
   - 适合**单独安装或更新 Skyward Recovery** 的用户。
   - 同时兼容 **官方 Flyme 12（5.15 内核）** 与 **Linux 6.18 内核**，解锁 Bootloader 后即可刷入使用。

---

## 三、方法一：Bootloader 线刷完整包（自带 Skyward Recovery，推荐）

1. 下载带 Recovery 的线刷包（`*-Fastboot-SkywardRec.zip`）及 `.sha256` 校验文件，核对 SHA-256 一致。
2. 将压缩包完整解压到**纯英文短路径**（例如 `C:\m2392_hyperos4\`），确保所在磁盘至少有 **15 GB** 可用空间（脚本会自动解压 `super.img.zst`）。
3. 连接方式二选一（再次提醒：切勿进入 `fastbootd`）：
   - **Bootloader 模式**：手机关机后按住 **音量下 + 电源键** 进入 Bootloader Fastboot 模式；
   - **ADB 模式**：手机开机或处于 Recovery 并开启 USB 调试，直接连接电脑即可，刷机脚本会自动执行 `adb reboot bootloader` 重启到 Bootloader。
4. 使用数据线连接电脑（优先使用主板后置 USB 接口；Windows 若设备管理器显示黄色感叹号，请先安装 Android / 高通 Fastboot 驱动）。
5. 运行对应系统的刷机脚本：
   - **Windows**：双击运行 `flash_windows.bat`。
   - **Linux / macOS**：在解压目录打开终端执行：
     ```bash
     chmod +x flash_linux.sh && ./flash_linux.sh
     ```
     （需提前安装 `fastboot` 与 `zstd`）。
6. 脚本询问「是否清除用户数据 `[y/N]`」时：
   - **首次刷入 / 从 Flyme 或其他系统切换**：输入 `y` 并回车（擦除 `metadata` 与 `userdata`）；
   - **从旧版 HyperOS 4 同源升级**：直接回车（默认 `N`，保留数据）。
7. 等待 `recovery_a` 与 `super.img` 全部刷写完毕，手机会自动重启；首次开机约需 1～3 分钟，请耐心等待。

---

## 四、方法二：使用 Skyward Recovery / OrangeFox Recovery 卡刷

1. 下载卡刷包（`*-Recovery.zip`）及 `.sha256` 校验文件，核对 SHA-256 一致。
2. 手机关机后按住 **音量上 + 电源键**（或执行 `adb reboot recovery`）进入 **Skyward Recovery** 或 **OrangeFox Recovery**。
   - 在 Skyward Recovery 中：如已设置锁屏密码，可在「解密」页输入密码/PIN 解密内置存储（解密后文件位于「**高级 → 文件管理**」）；也可直接使用 U 盘或电脑 `adb sideload`。
3. 将卡刷包拷贝到手机内置存储或 U 盘（Skyward Recovery 已支持 MTP 直传）。
4. 在 Recovery 中选择卡刷包刷入：
   - **Skyward Recovery**：点击「安装」→ 选择卡刷包（确认关闭「验证签名」）→ 滑动确认刷入；
   - **OrangeFox Recovery**：选中卡刷包 → 滑动刷入。
5. **首次刷入或跨系统刷入**：刷完后务必执行格式化 Data：
   - **Skyward Recovery**：返回主页 → 点击「清除」→ 格式化数据分区；
   - **OrangeFox Recovery**：点击「清除（Wipe）」→「格式化 Data 分区（Format Data）」→ 输入 `yes` 确认。
   - **同源升级**可直接跳过此步。
6. 点击「重启 → 系统」，等待首次开机完成。

---

## 五、方法三：单独刷入 Skyward Recovery

### 方式 A：通过 Bootloader 线刷独立包
1. 下载并解压 `Skyward-Recovery-0.5.1-m2392-lhf1a-Fastboot.zip` 到纯英文短路径（例如 `C:\m2392_rec\`）。
2. 手机进入 **Bootloader Fastboot 模式**（音量下 + 电源键）并连接电脑。
3. Windows 双击 `flash_recovery_windows.bat`（Linux / macOS 运行 `./flash_recovery_linux.sh`）。
4. 脚本写入 `recovery_a` 后会询问是否直接重启进入 Recovery，建议输入 `Y` 直接进入一次 Skyward Recovery 验证（尤其在官方 Flyme 12 系统下，先直接进一次 Rec 可避免被官方系统自动还原）。

### 方式 B：在已有第三方 Recovery 中直接刷入 `.img`
- 将 `Skyward-Recovery-0.5.1-m2392-lhf1a.img` 拷入手机，在 Recovery 中选择安装镜像并写入 **Recovery（`recovery_a`）** 分区，刷完后重启到 Recovery 即可。

---

## 六、刷机后使用说明

- **Root 与 SUSFS**：系统已内置 SukiSU Nova + SUSFS v2.4.0 Inline Hook 并预装 SukiSU Nova 管理器（`com.sukisu.nova`），开机后打开管理器即可查看状态与授权。
- **从旧版（内置 BakaSU 等）保留数据升级**：新版仅认 SukiSU Nova 管理器，原有 SU 管理器（如 BakaSU / ReSukiSU）会显示「未安装」，推荐在系统设置中将其卸载；原有的 Root 授权列表会保留。
- **Skyward Recovery 常用入口**：
  - 解密后浏览本机文件：**主页 → 高级 → 文件管理**（或在主页搜索框输入「文件」）；
  - 查看本机与内核信息：**主页顶部设备卡片（关于本机）→ 全部参数与信息**。
- **USB 调试（生产版 `prod`）**：默认关闭未认证早期 ADB。如需使用 ADB，请进入「设置 → 我的设备 → 全部参数与信息」，连续点击 **OS 版本** 开启开发者选项后再打开 USB 调试。
- **FlymePay / 屏下指纹 / 挖孔与灵动岛**：本版已集成原厂挖孔/状态栏/澎湃灵动岛居中 RRO 适配、屏下光学指纹亮度补偿压暗层与 HBM 时序同步优化，以及 FlymePay NFC 闪付（含双击电源键快捷唤起）。
