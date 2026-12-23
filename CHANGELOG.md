# 魅族 20 INFINITY（m2392）HyperOS 4 更新日志

## 2026-12-23　SU 管理器首启「未安装」自愈与线刷擦除交互

- **全新安装 / 双清后 SU 管理器「未安装」自愈**（新增 `fixes/m2392-su-manager-selfheal.sh` / `.rc`，随 `INCLUDE_SU_MANAGER=1` 的全部构建打包，含标准 production）：
  - 根因：SukiSU 内核只在进程孵化时（zygote `setresuid` 钩子）且 throne_tracker 已加冕 `com.sukisu.nova` 之后，才向管理器进程注入 `[ksu_driver]` supercall fd；wipedata 首启时加冕滞后于 HyperOS PreinstallApp 将 `/product/data-app` 管理器拷入 `/data/app` 并触发 packages.list 重写（内核 `pkg_observer` 随即加冕）。窗口期内打开的管理器进程没有 fd，主页持续显示「未安装」，且 fd 不会补注进已运行的进程——只能重启进程恢复。BakaSU/ReSukiSU 时代机制相同，故上版本同样存在。
  - 修复：`sys.boot_completed=1` 触发的一次性哨兵脚本（`/data/adb/.m2392_su_manager_selfheal_v1`），约 15 分钟窗口内检测「管理器进程存活但 `/proc/<pid>/fd` 无 ksu_driver」并 `am force-stop`（30 秒冷却防抖），用户下次打开即恢复「已安装」；对同源升级（保留 data）首启同样生效，之后各次开机零开销。
- **内核 throne_tracker 加冕缓存修复**（`KernelSU/kernel/manager/throne_tracker.c`）：此前扫描到疑似管理器目录即写入 `cached_manager_apk_path`（早于签名校验），首启时若校验瞬时失败（如 PreinstallApp 拷贝中 `base.apk` inode 被锁），之后每次 `packages.list` 变化都会因「manager apk path unchanged, skip search」跳过搜索，直到重启都不加冕。现改为签名校验通过后才写入缓存。
- **刷机提示**：卡刷 / 线刷（Windows、Linux）结束提示与刷机教程中说明本版内置 SukiSU Nova 管理器（`com.sukisu.nova`），保留数据升级时推荐卸载原有 SU 管理器（如 BakaSU / ReSukiSU）。
- **线刷包擦除交互**（`pack_fastboot_zip.sh` / `FLASHING_README.md`）：恢复「是否清除用户数据 [y/N]」询问——首次刷入或从 Flyme/其他系统切换输入 `y`，同源 HyperOS 4 升级直接回车保留数据；Recovery 卡刷保持不自动双清，并提示跨 ROM 切换需手动 wipe userdata。

## 2026-12-22　pudding OS4.0.8.0 基线、BTF/`sched_ext` 晋升与超级小爱硬件语音唤醒

- **受保护构建路线晋升（BTF + `sched_ext` 默认启用）**：
  - 将 `m2392_btf.config`（`CONFIG_LTO_NONE=y` + `CONFIG_DEBUG_INFO_BTF=y` + `CONFIG_SCHED_CLASS_EXT=y`，保留 `CONFIG_RUST=y`/`CONFIG_ASHMEM=y` 且关闭 split module BTF 以控制 `vendor_dlkm` 体积）正式合入 `build_m2392_k618.sh`、`pack_m2392_k618.sh`、`build_m2392_su_pipeline.sh` 与 `build_pudding_prod.sh`（默认 `ENABLE_BTF=1` / `--btf`，`PAHOLE` 自动解析 `work/tools/bin/pahole` v1.30；`--no-btf` / `ENABLE_BTF=0` 保留旧 ThinLTO 兼容）。
  - `pack_m2392_k618.sh` 在 `dist/variant.txt` 输出 `BTF` 与 `SCHED_EXT` 标记，并补充 `STOCK_RAMDISK` 自动回退查找。
- **默认供体迁移至 pudding OS4.0.8.0.XPCCNXM**：
  - 集成普通屏/PVT 亮度曲线、SDR OPR 阈值、运营商配置路径（`/product/etc/cust_features`）与游戏助手横屏旋转修复；保留生产静默配置、CPU 统计及功耗配置校准。
- **Root 与内核驱动更新**：
  - Root 方案切换为内置 **SukiSU Nova** + SUSFS v2.4.0 Inline Hook + `df_gpu_vfs`（零常驻每 UID GPU VFS 代理）；
  - 修复蓝牙 UART 唤醒 IRQ 与 runtime suspend 期间 RFR 保持、修复 `dwc3-gadget-active` 唤醒锁泄漏、新增无线反向充电支持；
  - 显示/AOD 集成全屏 Normal-Mode AOD 10 nit 蒙版过暗修复、固定亮度硬件 Idle-Mode AOD（`0x02a0` / `m2392_aod_low_dbv`）、左侧音量键/相机快捷与 AOD 定时策略守护。
- **音频与超级小爱硬件 LPI 语音唤醒**：
  - 集成纯软件 Dolby Atmos DAP + DMS@2.0 并修复 MiSound 音效切换；
  - 集成 `lib/patch_pal_st_lab.py`（修复 `libar-pal.so` `SVAInterface::GenerateCallbackEvent` 在标准 `RecognitionConfig(data=null)` 下跳过 FTRT 关键词缓存的问题）、小米 PDK6 `QC_VOICE_UI` 配置、Kalama（SM8550 / EAI2 v2.12）一阶段模型 `/odm/etc/XiaoAiTongXueMi.udm`，并关闭原厂 Flyme XML 遗留的 `enable_debug_dumps="true"` 避免触发写盘；实测息屏/锁屏真 LPI（`ADC_LOW_PWR`）零误触发唤醒且不阻碍 `s2idle` 深睡。

## 2026-12-02　屏幕系统 R 角与 DisplayShape 校准

- 对齐官方 Flyme 12.5.1（`FrameworksResTarget_Vendor.apk` 与 `FlymeLauncher` `TaskCornerRadius.getWindowCornerRadius()` 针对 `mars` 的 `20dp` 定义）及 `m2392` 1368×3192 @ 560dpi（511 ppi）屏幕实参：
  - `Meizu20InfDisplayFrameworkOverlay` 将 `rounded_corner_radius` / `_top` / `_bottom` 从 `126px`（`84px` @ 912×2128）修正为 `70px`（约 3.48 mm，`47px` @ 912×2128）；
  - 新增 1368×3192 R=70px 的 `config_mainDisplayShape` 轮廓，替换遗留的 haotian 1080×2400 占位路径；
  - `Meizu20InfDisplaySystemUIOverlay` 将 `rounded_corner_content_padding` 从 haotian 遗留的 `89px`（`67px` @ 912×2128）调整为 `56px`（`37px` @ 912×2128），配合内置 4px 状态栏边距与 Flyme 原厂 20dp（70px）左右安全距一致。

## 2026-12-01　AirPods Pro 蓝牙媒体音频

- 经典蓝牙音乐默认使用 A2DP 软件编码。AirPods Pro 使用 AAC 复测，12 秒测试音正常播放。通话和低功耗蓝牙继续使用原有音频路由。

## 2026-12-01　Skyward 双系统与 HyperOS 用户 0 实测

- Skyward 在 A 槽切回 HyperOS 4 后，HyperOS 挂载了物理 userdata。原先共用的用户 0 仍为 `RUNNING_LOCKED`，KeyMint 在升级解锁密钥时返回 `-38`，输入 PIN 后 System UI 重启。
- 整机恢复出厂设置后，HyperOS 用户 0 为 `RUNNING_UNLOCKED`，计算器成功启动，2 + 3 显示 5。该操作同时删除了 PixelOS 系统、位于物理 userdata 上的 48 GiB PixelOS 数据卷以及 KernelSU 模块。
- HyperOS 4 的内核测试版本已验证 Apple USB-C EarPods 音乐播放和拔出后继续运行。对应内核提交为 `47681345c`，本次测试使用单独安装的 boot 镜像。

## 2026-11-29（对比 2026-11-28 首版发布）

- **内核版本**：`6.18.33-android17-6-lhf1a-g8736a06ec5b5`（内置 BakaSU + SUSFS v2.4.0 Inline Hook）
- **配套 Recovery**：`Skyward Recovery 0.5.1`（构建署名：`© 2026 Kirk Lin · 令和为一 lhf1a@github`）

### 新增与修复
1. **屏幕挖孔、状态栏与澎湃灵动岛（HyperIsland）居中 RRO 适配**（`3a1bf92`）：
   - 新增 3 个静态 `/product/overlay` RRO（`Meizu20InfDisplayFrameworkOverlay`、`Meizu20InfDisplaySystemUIOverlay`、`Meizu20InfDisplayPluginOverlay`），精确对齐原厂 `y=65px` 圆孔、`126px` 状态栏与圆角，并让 `34dp` 灵动岛精准居中包裹摄像头挖孔。
2. **新增专属适配 Skyward Recovery 0.5.1**：
   - 全链路禁用并剔除 `fastbootd`，避免 `m2392` 硬件风险；
   - 双内核通用兼容官方 Flyme 12（Linux 5.15，`qrtr-ns` 按版本启停 + `remoteproc` 启动 ADSP）与 Linux 6.18.33；
   - 修复多指触控滚指丢键与键盘按键误判滚动；
   - 支持 KeyMint + Gatekeeper 用户 0 锁屏解密、MTP/ADB、Wi-Fi、高压线性马达、ADSP 电量与健康读取，以及原生 `flash-logical` 动态分区扩容刷写；
   - 开源仓库：https://github.com/lhf1a/skyward-m2392 。
3. **屏下光学指纹（FOD）调光与防闪屏优化**（`5d52aa9`）：
   - 引入基于 NT37290 BOE 21 点亮度曲线的 0-buffer `SOLID_COLOR` 全屏压暗层，消除原 HyperOS 异常蒙版与约 35 MiB 显存占用；
   - 同步 HBM 开关与压暗层扫描时序（24 ms / 20 ms），消除按压与松手闪白。
4. **FlymePay 与 NFC 闪付修复**（`1211e8a`）：
   - 修复 eSE / IMEI / NFC 路由（`0xC0`）与双击电源键快捷唤起闪付。
5. **内核版本号与打包升级**：
   - 内核版本加入 `lhf1a` 标识并补充 GPL-2.0 协议；
   - 提供带 Skyward Recovery 的一体线刷包、Skyward Recovery 独立包（含 `.img` 与线刷包）、Skyward/OrangeFox 通用卡刷包及纯中文《刷机教程.md》。
