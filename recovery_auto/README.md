# m2392 · HyperOS 4 pudding OS4.0.8.0.XPCCNXM · Auto

只有一个系统 ZIP。Skyward-V6-m2392-ManualZIP.img 是配套的独立 Recovery，不是第二个系统包，ZIP 不会安装或覆盖它。仅用于已解锁的魅族 20 INFINITY（mars / m2392），物理 A 槽、本工作区的 256 GB 原始分区几何。不要切换 B、使用 fastbootd 或重新上锁。没有真机试刷本次构建。

## 全新安装前

- 先在设备外保存需要的数据和可用的恢复方案，核对两个文件旁的 SHA-256。此为开发包，无 OEM OTA 签名，开启未认证早期 ADB、adb root 和内核 Root，仅连接可信主机。确保电量充足。
- **安装器只更新系统，不清数据，不会自动创建双系统。** 全新安装指由用户另行准备空白的目标数据卷。普通单系统跨 ROM 时请按单系统流程自行准备；双系统不要用「格式化 Data」、恢复出厂或物理 userdata 擦除。它们会同时毁掉启动布局、两个系统和两份用户数据。若要双系统全新安装，只可用能单独重建 HyperOS 私有数据卷和对应加密元数据的工具。此 Recovery 未实现该清除功能；没有这种工具时先不要清空。
- 原始 Skyward V6 会拦截 ZIP。可使用配套 ManualZIP 版的「安装」→「U 盘」或「通过电脑安装」，后者在主机确认设备后用 adb -s <目标序列号> sideload <本包路径>。U 盘要求支持 4 GiB 以上文件。退出双系统只读映射，先卸载相关卷。仅手动确认可信包，等待 Recovery 显示回读成功；传输过程中不要拔线或重启。
- 通用入口支持第三方 update-binary ZIP，不绑定本包哈希。签名检查仍可用。它并非第三方脚本的沙箱，**其他 ZIP 不会自动转到私有卷**。旧版 HyperOS 包会改写物理 boot_a，不能用来更新 BM 双系统。通用入口不是 payload OTA、任意裸镜像写入或切槽功能。

## 本包的写入范围

| 已核对的布局 | 写入 |
| --- | --- |
| Single：常规 Android v4 引导、物理 super 的 A 槽动态分区有效、无 BM 痕迹 | 物理 super，以及 dtbo_a、vendor_boot_a、init_boot_a、vbmeta_system_a、vbmeta_a、boot_a。保留物理 userdata 和 metadata。 |
| Dual：原始 userdata 的 BM-v1 标记、两个有效的 8 GiB LP 卷、匹配工作区 V5 或 V6 引导摘要 | 仅更新容器内 HyperOS super（相对偏移 4 MiB、长度 8 GiB）。不写 Boot Manager、物理 super、PixelOS、两套 metadata 和 data。 |

不支持旧 Skyward secondary/共用数据方案、不明容量、重映射的 Android 视图或损坏布局。包会先校验全部数据，再分块写入并读回验证。校验失败不代表能自动回滚；断电或介质中断可能留下未完成的系统，勿强行启动。仅用于上述物理布局。没有对旧版外置模块做卸载或迁移；非全新安装应事先停用旧版 m2392_display_os4、m2392_mishare_os4，避免覆盖包内修复。

## 集成和验证边界

- 基于 pudding，包含普通屏及 PVT 亮度曲线、OPR 资源、运营商网络类型配置路径与游戏助手横屏旋转修复。维持 Auto 的开发配置、V5/V6 内核 ABI 和单／双系统边界，不混用经典 production 内核。

- 小米互传嵌套 Intent 数组处理、FOD 回调与光斑时序同步、1368×3192 / 912×2128 分辨率与色彩护眼、YV12 分配、VBAT 和 IBAT 上报、配套 thermal-users 与 `df_gpu_vfs.ko`（内置于 `vendor_dlkm` 自动加载，单双系统均生效）、原生 `device_faker_gfx` vendor sphal 代理库、Google 跨设备服务（`AmbientStreaming` + 特权/默认权限/功耗白名单）、`userdebug_plat_sepolicy.cil` 移除 `shell -> su` 转换（保留 `adbd -> su` / `init -> su`）、`ro.vendor.build.security_patch=2026-11-01` 对齐以及 BakaSU 管理器路径。沿用与双系统 V5/V6 内核 ABI 一致的 `6.18.33-android17-6-lhf1a-ga87bd5d230b8` Millet 基线。
- 默认首启 KSU 模块与配置种子（`/product/etc/m2392_ksu` + `m2392-ksu-seed.sh`）：自动安装 Zygisk Next 1.5.3、CustomMyKeymint 1.4.6(291)、HMA-OSS（含 Duck Detector 黑名单与 `com.termux` 隐藏）、FuseHide 1.222、Device Faker GFX v1.7.0 及 OverlayFS MetaModule 1.3.1；预置 BakaSU（`selinux_hide=1`、`shell_su_adb_only=1`、`adb_root=1`）、SUSFS、OMK 作用域/离线 PIF（`mustang_beta`）/SOTER Forge/仅在本地输入存在时打包的 `keybox.xml` 与 `boot_hash` 同步；dev 模式下同时预置 Zygote 前 `ro.debuggable` 一致性脚本并保留早期 ADB 与 `adb root`。
- 发布前必须通过主机端 ZIP64、分块 SHA、镜像解包、单/双系统模拟写入回读及 Skyward 手动安装确认测试。验证中断时严禁发布。主机端验证不代替真机启动和实测。

## 本地复建

在 work/hyperos4_port 以原 WSL 构建账户运行 bash pack_recovery_auto.sh。需要work/pudding_os4 供体、20261212 的 build_k618_root（含 out 和 staging）、当前设备模块源码、m2392-bootmanager 的 V5/V6、两个旧 raw 卷以及 skyward-v6/build/skyward 源码树、原 SDK/NDK 和离线 Cargo 缓存。请预留约 70 GiB 临时空间。每次构建使用新的 out_recovery_* 目录；只取其中 release/。修改均作用于临时副本。pack_orangefox_zip.sh 仍专供经典单系统。--images 不接受旧版本供体。

清理过内核编译目录时可使用冻结输入：work/build_k618_auto_v56/vendor_dlkm.img 必须来自 20261214 Auto 的匹配版本（或显式 AUTO_VENDOR_DLKM）；不从新包自取测试样本。缺少原始双系统测试卷时，使用同目录中的 hyperos.header 与 pixelos.header（原卷各自的首 1 MiB，主机测试有固定摘要）。此目录不纳入 Git。仅在健康的构建盘上，可用 python3 recovery_auto/cache_v56.py <20261214旧Auto包> <20261212旧HyperOS卡刷包> <20261212旧PixelOS单系统包> 重新提取这三份输入。
