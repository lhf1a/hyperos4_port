# m2392 · pudding 20261215 · quiet r1 + TIS + PP1

独立复现已验证的正式包及 CPU 统计热更新，不改变经典构建脚本和 Recovery Auto。
这是对 **冻结版** OS4.0.8.0.XPCCNXM 的增量处理，不会合入其他分支或后续移植改动。
必须在原 WSL 工作区使用，输出写入全新的 work/build_k618_pudding_* 目录；不会刷机、重启或安装模块。

## 使用

在 work/hyperos4_port 目录运行：

    python3 -B pudding_prod/verify.py
    ./pudding_prod/build.sh --profile prod --hotfix

热更新只包含 TIS + PP1。复用 work/pudding_os4/fs、work/build_k618_root_20261214/dist、
现有显示 RRO 源码、Android Build Tools 35.0.1 及本地已有的 overlay 签名配置。
签名材料和原始固件不入库。默认不连接手机。可在已授权的调试环境指定序列号复核：

    python3 -B pudding_prod/verify.py -s SERIAL

模块只在已核验的 m2392 内核、A 槽、ROM 及原文件哈希匹配时覆盖，内置新版则跳过。
需要撤销时禁用模块并重启。模块 ZIP 不是 Recovery 整包。

## 复现正式包

使用已验证的 quiet r1 的 kbuild/dist 作为 KDIST，必须通过 quiet.sha256 的全部校验。
另需 out_pudding_root_prod_20261215 下未修改的经典 Recovery ZIP 和之前的 EROFS 工具。
此流程不是从源码编译新内核。quiet r1 相对于冻结的内核配置仅关闭额外的
CONFIG_KSU_SUSFS_ENABLE_LOG；vendor_boot 中的 DTB 将 loglevel 改为 0 并去掉
ftrace_dump_on_oops。相同配置不保证得到相同内核，严禁以同版本号替代哈希校验。

    KDIST=/absolute/path/to/kbuild/dist ./pudding_prod/build.sh --profile prod --partitions
    KDIST=/absolute/path/to/kbuild/dist ./pudding_prod/build.sh --profile prod --recovery

--partitions 核对分区后停止；--recovery 已包含这一步，随后调用原 pack_orangefox_zip.sh。
使用原 EROFS 时间、UUID、文件权限和 SELinux 标签。pp1.sha256 对应最终测试包中的五个非 DLKM 分区；
ZIP 时间戳可能不同。quiet.py 只处理临时生产树，关闭额外日志、调试抓取和跟踪，
重新编译五个 HAL 桥接组件，保留错误及警告路径，不修改开发版预编译件。

## CPU 统计依据及限制

- 原 timeInState.bpf 的唯一 CO-RE 项位于 sched_process_free。经原内核 DWARF 和
  quiet r1 Kbuild 静态断言交叉核对，task_struct 的大小为 4288，pid 偏移 1432、宽度 4。
  resolve_tis.py 仅接受两份验证过的 boot.img 和指定的供体文件，输出与实机测试文件逐字节一致。
  更换内核须重新确认结构布局及加载、进程退出回收和计时增长，不能仅凭版本号复用。
- power_profile.xml 保留原厂表的既有索引，按本机同簇相邻档 Energy Model 比值估算末档。
  中核 2803200 kHz：190 × 726840 / 673588 ≈ 205 mA；
  超大核 3187200 kHz：274 × 1770483 / 1483971 ≈ 327 mA。
  这是模型估计，不是电流仪读数。仅在已有 product 框架 RRO 的副本中附加此资源。
- 实机验证时需区分即时采样与放电累计：检查六组数组、57 档映射以及
  dumpsys batterystats --sample 的每 UID 时间，不清空电池历史。
