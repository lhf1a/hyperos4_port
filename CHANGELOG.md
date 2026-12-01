# 魅族 20 INFINITY（m2392）HyperOS 4 更新日志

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
