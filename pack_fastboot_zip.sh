#!/usr/bin/env bash
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS="$(cd "$HERE/../.." && pwd)"

OUT="${OUT:-$HERE/out}"
KDIST="${KDIST:-$WS/work/build_k618/dist}"
FLASHTOOLS_ZIP="$WS/work/ref/build_local_hyperos/tools/flashscript/flashtools.zip"

STAGE="${STAGE:-$HERE/work_build/fastboot_stage}"
ZIP_NAME="${ZIP_NAME:-HyperOS4-m2392-k618-OS4.0.4.0-Fastboot.zip}"
BUILD_LABEL="${BUILD_LABEL:-Linux 6.18.33 (lhf1a) + HyperOS 4 (OS4.0.4.0)}"
README_SRC="${README_SRC:-$HERE/FLASHING_README.md}"
INCLUDE_RECOVERY="${INCLUDE_RECOVERY:-1}"
RECOVERY_IMG="${RECOVERY_IMG:-$WS/work/skyward_recovery/dist/skyward-m2392-recovery.img}"
OUT_ZIP="$OUT/$ZIP_NAME"

REQUIRED=(
  "$KDIST/boot.img"
  "$KDIST/dtbo.img"
  "$KDIST/vendor_boot.img"
  "$OUT/init_boot.img"
  "$OUT/vbmeta.img"
  "$OUT/vbmeta_system.img"
  "$OUT/super.img"
  "$FLASHTOOLS_ZIP"
)
if [ "$INCLUDE_RECOVERY" = "1" ]; then
  REQUIRED+=("$RECOVERY_IMG")
fi
for f in "${REQUIRED[@]}"; do
  [ -f "$f" ] || { echo "ERROR: missing required file: $f" >&2; exit 1; }
done

rm -rf "$STAGE" "$OUT_ZIP"
mkdir -p "$STAGE/bin/Windows" "$STAGE/images"

echo "=== [1/5] Staging Windows fastboot/zstd tools and partition images ==="
WIN_TOOLS=(
  bin/Windows/adb.exe
  bin/Windows/AdbWinApi.dll
  bin/Windows/AdbWinUsbApi.dll
  bin/Windows/fastboot.exe
  bin/Windows/libwinpthread-1.dll
  bin/Windows/make_f2fs.exe
  bin/Windows/make_f2fs_casefold.exe
  bin/Windows/mke2fs.conf
  bin/Windows/mke2fs.exe
  bin/Windows/NOTICE.txt
  bin/Windows/source.properties
  bin/Windows/zstd.exe
)
unzip -o -j "$FLASHTOOLS_ZIP" "${WIN_TOOLS[@]}" -d "$STAGE/bin/Windows" >/dev/null

cp -f "$KDIST/boot.img" "$STAGE/images/boot.img"
cp -f "$KDIST/dtbo.img" "$STAGE/images/dtbo.img"
cp -f "$KDIST/vendor_boot.img" "$STAGE/images/vendor_boot.img"
cp -f "$OUT/init_boot.img" "$STAGE/images/init_boot.img"
cp -f "$OUT/vbmeta.img" "$STAGE/images/vbmeta.img"
cp -f "$OUT/vbmeta_system.img" "$STAGE/images/vbmeta_system.img"
if [ "$INCLUDE_RECOVERY" = "1" ]; then
  cp -f "$RECOVERY_IMG" "$STAGE/images/recovery.img"
fi

echo "=== [2/5] Compressing super.img with zstd ==="
SUPER_SHA256=$(sha256sum "$OUT/super.img" | awk '{print $1}')
SUPER_SZ=$(stat -c%s "$OUT/super.img")
echo "Source super.img: $SUPER_SZ bytes, sha256=$SUPER_SHA256"
zstd -3 -T0 -c "$OUT/super.img" > "$STAGE/images/super.img.zst"
ls -lh "$STAGE/images/super.img.zst"

echo "=== [3/5] Writing flash_windows.bat, flash_linux.sh, 刷机教程.md, and sha256sums.txt ==="
if [ -f "$README_SRC" ]; then
  cp -f "$README_SRC" "$STAGE/刷机教程.md"
fi

REC_WIN_CHECK=""
REC_WIN_LINE=""
REC_WIN_BANNER=""
REC_LIN_CHECK=""
REC_LIN_LINE=""
if [ "$INCLUDE_RECOVERY" = "1" ]; then
  REC_WIN_CHECK='if not exist "images\recovery.img" goto :err_missing_img'
  REC_WIN_LINE='call :run_fb "刷写 recovery_a" flash recovery_a "images\recovery.img" || goto :fail'
  REC_WIN_BANNER="（含 Skyward Recovery）"
  REC_LIN_CHECK='[ -f "images/recovery.img" ] || fail_exit "Missing images/recovery.img"'
  REC_LIN_LINE='fastboot "${FB_ARGS[@]}" flash recovery_a images/recovery.img'
fi

cat > "$STAGE/flash_windows.bat" <<BATEOF
@echo off
chcp 65001 >nul 2>&1
setlocal EnableExtensions
cd /d "%~dp0" || goto :err_cd
title Meizu 20 INFINITY (m2392) - ${BUILD_LABEL}

set "REQ_SERIAL="
set "WIPE_ARG="
set "FAIL_STEP="
set "FAIL_CMD="
set "FAIL_CODE="
set "FAIL_MSG="

:parse_args
if "%~1"=="" goto :args_done
if /i "%~1"=="-s" goto :arg_serial
if /i "%~1"=="--wipe" goto :arg_wipe
if /i "%~1"=="--no-wipe" goto :arg_nowipe
if /i "%~1"=="-h" goto :usage
if /i "%~1"=="--help" goto :usage
set "FAIL_STEP=参数解析"
set "FAIL_CMD=%~1"
set "FAIL_CODE=2"
set "FAIL_MSG=未知参数: %~1（支持: -s ^<序列号^> --wipe --no-wipe）"
goto :fail

:arg_serial
if "%~2"=="" goto :err_serial_arg
set "REQ_SERIAL=%~2"
shift
shift
goto :parse_args

:err_serial_arg
set "FAIL_STEP=参数解析"
set "FAIL_CMD=-s"
set "FAIL_CODE=2"
set "FAIL_MSG=参数 -s 后面缺少设备序列号。"
goto :fail

:arg_wipe
set "WIPE_ARG=y"
shift
goto :parse_args

:arg_nowipe
set "WIPE_ARG=n"
shift
goto :parse_args

:usage
echo 用法: %~nx0 [-s 序列号] [--wipe ^| --no-wipe]
echo   直接双击运行即可交互刷机，支持 Bootloader 模式与 ADB 模式自动重启到 Bootloader。
echo.
echo 请按任意键退出...
pause >nul
exit /b 0

:args_done
echo ============================================================
echo   魅族 20 INFINITY (m2392) Bootloader 线刷脚本
echo   Meizu 20 INFINITY (m2392) Bootloader Fastboot Flasher
echo   ${BUILD_LABEL}
echo ------------------------------------------------------------
echo   制作人 / 作者: 令和为一@酷安
echo   GitHub: https://github.com/lhf1a
echo   QQ 交流群: 1063292345
echo   [免费声明] 获取本刷机包完全免费！如果您向他人支付了费用，
echo              与作者无关，且您大概率被骗了！
echo ------------------------------------------------------------
echo   Author: lhf1a (CoolApk: 令和为一@酷安)
echo   GitHub: https://github.com/lhf1a
echo   Telegram Group: https://t.me/meizu20inf_hyper
echo   [FREE NOTICE] This ROM package is completely FREE. If you paid
echo                 anyone for it, it has nothing to do with the author
echo                 and you have most likely been scammed!
echo ============================================================
echo.
echo [安全提示 / Safety] 支持两种连接方式:
echo   1. Bootloader Fastboot 模式 (关机按 音量下 + 电源键 / Vol- + Power)
echo   2. 已开启 USB 调试的 ADB 模式 (自动执行 adb reboot bootloader)
echo [红线警告 / WARNING] 严禁在 m2392 上进入 userspace fastbootd!
echo                      NEVER enter userspace fastbootd on m2392!
echo.

if not exist "bin\Windows\fastboot.exe" goto :err_no_fastboot
if not exist "bin\Windows\zstd.exe" goto :err_no_zstd

bin\Windows\fastboot.exe --version >nul 2>&1
if errorlevel 1 goto :err_bad_fastboot
bin\Windows\zstd.exe --version >nul 2>&1
if errorlevel 1 goto :err_bad_zstd

if not exist "images\vbmeta.img" goto :err_missing_img
if not exist "images\vbmeta_system.img" goto :err_missing_img
if not exist "images\boot.img" goto :err_missing_img
if not exist "images\dtbo.img" goto :err_missing_img
if not exist "images\vendor_boot.img" goto :err_missing_img
if not exist "images\init_boot.img" goto :err_missing_img
${REC_WIN_CHECK}

if exist "images\super.img" goto :super_ready
if not exist "images\super.img.zst" goto :err_missing_super

echo [1/3] 正在解压 images\super.img.zst ...
bin\Windows\zstd.exe -d -f "images\super.img.zst" -o "images\super.img.tmp"
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" goto :err_zstd_fail
move /y "images\super.img.tmp" "images\super.img" >nul
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" goto :err_move_super
del /q "images\super.img.zst" 2>nul
goto :super_done

:super_ready
echo [1/3] 已检测到 images\super.img，跳过解压。

:super_done
set "WIPE=%WIPE_ARG%"
if not defined WIPE set "WIPE=y"
if /i "%WIPE%"=="n" goto :wipe_plan_skip
echo [提示] 刷机结束时将自动执行双清（擦除 metadata 与 userdata）；保留数据请传 --no-wipe。
echo [INFO] Auto double-wipe is enabled at the end (erase metadata + userdata; pass --no-wipe to keep data).
goto :wipe_plan_done
:wipe_plan_skip
echo [提示] 已指定 --no-wipe，刷机结束时将跳过清除用户数据。
echo [INFO] --no-wipe specified; data wipe will be skipped at the end.
:wipe_plan_done

echo.
echo 正在检测设备（支持 Bootloader Fastboot 或已开启 USB 调试的 ADB 设备）...
set "DETECT_TRIES=0"
set "LAST_ADB_HINT="

:detect_loop
call :scan_fastboot
if "%FB_COUNT%"=="1" goto :fb_found_ok
if not "%FB_COUNT%"=="0" goto :err_multi_fb

call :scan_adb
if "%ADB_READY_COUNT%"=="1" goto :adb_reboot_to_bl
if not "%ADB_READY_COUNT%"=="0" goto :err_multi_adb

if not "%ADB_SIDELOAD_COUNT%"=="0" goto :err_adb_sideload

if not "%ADB_UNAUTH_COUNT%"=="0" goto :hint_adb_unauth
if not "%ADB_OFFLINE_COUNT%"=="0" goto :hint_adb_offline
if "%DETECT_TRIES%"=="0" goto :hint_no_device
goto :detect_wait

:hint_adb_unauth
if "%LAST_ADB_HINT%"=="unauth" goto :detect_wait
echo [提示] 检测到未授权的 ADB 设备: %ADB_UNAUTH_SERIAL%
echo        请在手机屏幕上点击“允许 USB 调试”，脚本正在等待授权 ...
set "LAST_ADB_HINT=unauth"
goto :detect_wait

:hint_adb_offline
if "%LAST_ADB_HINT%"=="offline" goto :detect_wait
echo [提示] 检测到 ADB 设备处于 offline 状态，请重新插拔 USB 数据线 ...
set "LAST_ADB_HINT=offline"
goto :detect_wait

:hint_no_device
echo [提示] 暂未检测到 Fastboot 或 ADB 设备，请连接手机 ...
echo        - 已开机: 请开启 USB 调试并连接电脑
echo        - 或手动进入 Bootloader: 关机按 音量下 + 电源键

:detect_wait
set /a DETECT_TRIES+=1
if %DETECT_TRIES% GEQ 30 goto :err_detect_timeout
ping -n 3 127.0.0.1 >nul
goto :detect_loop

:adb_reboot_to_bl
echo [提示] 检测到 ADB 设备 %ADB_READY_SERIAL%（状态: %ADB_READY_STATE%）。
echo [提示] 正在通过 adb reboot bootloader 重启手机至 Bootloader 模式 ...
bin\Windows\adb.exe -s "%ADB_READY_SERIAL%" reboot bootloader
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" goto :err_adb_reboot
echo [提示] 已发送重启命令，正在等待手机进入 Bootloader Fastboot 模式 ...
set "WAIT_BL=0"

:wait_bl_loop
ping -n 3 127.0.0.1 >nul
call :scan_fastboot
if "%FB_COUNT%"=="1" goto :fb_found_ok
if not "%FB_COUNT%"=="0" goto :err_multi_fb
set /a WAIT_BL+=1
echo        等待 Bootloader 设备连接 ... (%WAIT_BL%/30)
if %WAIT_BL% GEQ 30 goto :err_bl_timeout
goto :wait_bl_loop

:fb_found_ok
set "FB_SERIAL=%FB_FOUND%"
echo [提示] 已连接 Fastboot 设备: %FB_SERIAL%

set "IS_US="
for /f "usebackq tokens=1,2 delims=: " %%A in (\`bin\Windows\fastboot.exe -s "%FB_SERIAL%" getvar is-userspace 2^>^&1\`) do call :check_userspace "%%A" "%%B"
if /i "%IS_US%"=="yes" goto :err_userspace

echo.
echo [2/3] 正在刷写 Slot A 分区与 super${REC_WIN_BANNER} ...
call :run_fb "激活 Slot A" set_active a || goto :fail
call :run_fb "刷写 vbmeta_a" flash vbmeta_a "images\vbmeta.img" || goto :fail
call :run_fb "刷写 vbmeta_system_a" flash vbmeta_system_a "images\vbmeta_system.img" || goto :fail
call :run_fb "刷写 boot_a" flash boot_a "images\boot.img" || goto :fail
call :run_fb "刷写 dtbo_a" flash dtbo_a "images\dtbo.img" || goto :fail
call :run_fb "刷写 vendor_boot_a" flash vendor_boot_a "images\vendor_boot.img" || goto :fail
call :run_fb "刷写 init_boot_a" flash init_boot_a "images\init_boot.img" || goto :fail
${REC_WIN_LINE}
call :run_fb "刷写 super" flash super "images\super.img" || goto :fail

set "DO_WIPE="
if /i "%WIPE%"=="y" set "DO_WIPE=1"
if /i "%WIPE%"=="yes" set "DO_WIPE=1"
if defined DO_WIPE goto :do_wipe_data
echo [3/3] 已跳过清除数据（保留数据升级）。
goto :after_wipe

:do_wipe_data
echo [3/3] 正在自动执行双清（擦除 metadata 与 userdata）/ Auto double-wipe (erasing metadata + userdata) ...
call :run_fb "擦除 metadata" erase metadata || goto :fail
call :run_fb "擦除 userdata" erase userdata || goto :fail

:after_wipe
echo.
echo ============================================================
echo   刷机与自动双清已完成！正在重启手机 ...
echo   QQ 交流群: 1063292345
echo   Flash and auto double-wipe complete! Rebooting device ...
echo   Telegram Group: https://t.me/meizu20inf_hyper
echo ============================================================
call :run_fb "重启设备" reboot || goto :fail
echo.
echo 请按任意键退出...
pause >nul
exit /b 0

REM ===================== 辅助子程序 =====================

:scan_fastboot
set "FB_COUNT=0"
set "FB_FOUND="
for /f "usebackq tokens=1,2" %%A in (\`bin\Windows\fastboot.exe devices 2^>^&1\`) do call :check_fb_line "%%A" "%%B"
exit /b 0

:check_fb_line
set "_id=%~1"
set "_st=%~2"
if "%_id%"=="" exit /b 0
if "%_st%"=="" exit /b 0
if /i "%_st%"=="fastboot" goto :fb_match
if /i "%_st%"=="fastbootd" goto :fb_match
exit /b 0
:fb_match
if defined REQ_SERIAL if /i not "%_id%"=="%REQ_SERIAL%" exit /b 0
set /a FB_COUNT+=1
if "%FB_COUNT%"=="1" set "FB_FOUND=%_id%"
exit /b 0

:scan_adb
set "ADB_READY_COUNT=0"
set "ADB_READY_SERIAL="
set "ADB_READY_STATE="
set "ADB_UNAUTH_COUNT=0"
set "ADB_UNAUTH_SERIAL="
set "ADB_OFFLINE_COUNT=0"
set "ADB_SIDELOAD_COUNT=0"
if not exist "bin\Windows\adb.exe" exit /b 0
if not defined ADB_STARTED (
    bin\Windows\adb.exe start-server >nul 2>&1
    set "ADB_STARTED=1"
)
for /f "usebackq tokens=1,2" %%A in (\`bin\Windows\adb.exe devices 2^>nul\`) do call :check_adb_line "%%A" "%%B"
exit /b 0

:check_adb_line
set "_id=%~1"
set "_st=%~2"
if "%_id%"=="" exit /b 0
if "%_st%"=="" exit /b 0
if /i "%_id%"=="List" exit /b 0
if "%_id%"=="*" exit /b 0
if defined REQ_SERIAL if /i not "%_id%"=="%REQ_SERIAL%" exit /b 0
if /i "%_st%"=="device" goto :adb_ready
if /i "%_st%"=="recovery" goto :adb_ready
if /i "%_st%"=="unauthorized" goto :adb_unauth
if /i "%_st%"=="offline" goto :adb_offline
if /i "%_st%"=="sideload" goto :adb_sideload
exit /b 0
:adb_ready
set /a ADB_READY_COUNT+=1
if "%ADB_READY_COUNT%"=="1" set "ADB_READY_SERIAL=%_id%"
if "%ADB_READY_COUNT%"=="1" set "ADB_READY_STATE=%_st%"
exit /b 0
:adb_unauth
set /a ADB_UNAUTH_COUNT+=1
if "%ADB_UNAUTH_COUNT%"=="1" set "ADB_UNAUTH_SERIAL=%_id%"
exit /b 0
:adb_offline
set /a ADB_OFFLINE_COUNT+=1
exit /b 0
:adb_sideload
set /a ADB_SIDELOAD_COUNT+=1
exit /b 0

:check_userspace
set "_k=%~1"
set "_v=%~2"
if /i "%_k%"=="is-userspace" set "IS_US=%_v%"
exit /b 0

:run_fb
set "CUR_STEP=%~1"
shift
set "_fb_cmd=fastboot -s %FB_SERIAL% %~1"
if not "%~2"=="" set "_fb_cmd=%_fb_cmd% %~2"
if not "%~3"=="" set "_fb_cmd=%_fb_cmd% %~3"
if not "%~4"=="" set "_fb_cmd=%_fb_cmd% %~4"
echo   ^> %_fb_cmd%
bin\Windows\fastboot.exe -s "%FB_SERIAL%" %1 %2 %3 %4
set "RC=%ERRORLEVEL%"
if "%RC%"=="0" exit /b 0
set "FAIL_STEP=%CUR_STEP%"
set "FAIL_CMD=%_fb_cmd%"
set "FAIL_CODE=%RC%"
set "FAIL_MSG=Fastboot 命令执行失败，请查看上方输出的详细错误信息。"
exit /b %RC%

REM ===================== 错误处理分支 =====================

:err_cd
set "FAIL_STEP=初始化目录"
set "FAIL_CMD=cd /d %~dp0"
set "FAIL_CODE=1"
set "FAIL_MSG=无法切换到脚本所在目录，请将压缩包解压到本地磁盘的英文短路径后重试。"
goto :fail

:err_no_fastboot
set "FAIL_STEP=检查刷机工具"
set "FAIL_CMD=bin\Windows\fastboot.exe"
set "FAIL_CODE=1"
set "FAIL_MSG=未找到 bin\Windows\fastboot.exe，请先完整解压整个压缩包，勿在压缩软件中直接双击运行。"
goto :fail

:err_no_zstd
set "FAIL_STEP=检查刷机工具"
set "FAIL_CMD=bin\Windows\zstd.exe"
set "FAIL_CODE=1"
set "FAIL_MSG=未找到 bin\Windows\zstd.exe，请先完整解压整个压缩包，勿在压缩软件中直接双击运行。"
goto :fail

:err_bad_fastboot
set "FAIL_STEP=检查刷机工具"
set "FAIL_CMD=bin\Windows\fastboot.exe --version"
set "FAIL_CODE=1"
set "FAIL_MSG=bin\Windows\fastboot.exe 无法正常执行（可能缺少同目录 DLL 或被安全软件拦截）。"
goto :fail

:err_bad_zstd
set "FAIL_STEP=检查刷机工具"
set "FAIL_CMD=bin\Windows\zstd.exe --version"
set "FAIL_CODE=1"
set "FAIL_MSG=bin\Windows\zstd.exe 无法正常执行（可能文件损坏或被安全软件拦截）。"
goto :fail

:err_missing_img
set "FAIL_STEP=检查镜像文件"
set "FAIL_CMD=images\*.img"
set "FAIL_CODE=1"
set "FAIL_MSG=images 目录下缺少必要的分区镜像文件，请核对压缩包完整性并重新解压。"
goto :fail

:err_missing_super
set "FAIL_STEP=检查镜像文件"
set "FAIL_CMD=images\super.img / images\super.img.zst"
set "FAIL_CODE=1"
set "FAIL_MSG=缺少 images\super.img 与 images\super.img.zst，请核对压缩包完整性并重新解压。"
goto :fail

:err_zstd_fail
del /q "images\super.img.tmp" 2>nul
set "FAIL_STEP=解压 super.img"
set "FAIL_CMD=bin\Windows\zstd.exe -d -f images\super.img.zst -o images\super.img.tmp"
set "FAIL_CODE=%RC%"
set "FAIL_MSG=解压 images\super.img.zst 失败（请确保目标磁盘至少有约 10 GB 可用空间，且文件未损坏）。"
goto :fail

:err_move_super
set "FAIL_STEP=保存 super.img"
set "FAIL_CMD=move /y images\super.img.tmp images\super.img"
set "FAIL_CODE=%RC%"
set "FAIL_MSG=重命名 images\super.img.tmp 失败，请检查目录写权限或磁盘空间。"
goto :fail

:err_multi_fb
echo.
echo 当前检测到的 Fastboot 设备列表:
bin\Windows\fastboot.exe devices
set "FAIL_STEP=检测 Fastboot 设备"
set "FAIL_CMD=fastboot devices"
set "FAIL_CODE=1"
set "FAIL_MSG=检测到多台 Fastboot 设备，请仅连接一台手机，或在命令行使用 -s 序列号 指定目标设备。"
goto :fail

:err_multi_adb
echo.
echo 当前检测到的 ADB 设备列表:
bin\Windows\adb.exe devices -l
set "FAIL_STEP=检测 ADB 设备"
set "FAIL_CMD=adb devices"
set "FAIL_CODE=1"
set "FAIL_MSG=检测到多台 ADB 设备，请断开多余设备或模拟器，或在命令行使用 -s 序列号 指定目标设备。"
goto :fail

:err_adb_sideload
set "FAIL_STEP=检测 ADB 设备"
set "FAIL_CMD=adb devices"
set "FAIL_CODE=1"
set "FAIL_MSG=设备当前处于 ADB sideload 模式，无法直接执行 adb reboot bootloader。请在 Recovery 返回主界面后重启至 Bootloader。"
goto :fail

:err_adb_reboot
set "FAIL_STEP=从 ADB 重启到 Bootloader"
set "FAIL_CMD=adb -s %ADB_READY_SERIAL% reboot bootloader"
set "FAIL_CODE=%RC%"
set "FAIL_MSG=执行 adb reboot bootloader 失败，请手动关机后按 音量下 + 电源键 进入 Bootloader 模式再重试。"
goto :fail

:err_detect_timeout
set "FAIL_STEP=检测设备连接"
set "FAIL_CMD=fastboot devices / adb devices"
set "FAIL_CODE=1"
set "FAIL_MSG=60 秒内未检测到 Fastboot 或已授权的 ADB 设备。请检查 USB 数据线、驱动、USB 调试授权状态，或手动进入 Bootloader 后重试。"
goto :fail

:err_bl_timeout
set "FAIL_STEP=等待进入 Bootloader"
set "FAIL_CMD=fastboot devices"
set "FAIL_CODE=1"
set "FAIL_MSG=已通过 ADB 重启手机，但 60 秒内未检测到 Fastboot 设备。请检查设备管理器是否缺少 Fastboot 驱动，或确认手机已停留在 Bootloader 界面。"
goto :fail

:err_userspace
set "FAIL_STEP=安全检查 is-userspace"
set "FAIL_CMD=fastboot -s %FB_SERIAL% getvar is-userspace"
set "FAIL_CODE=1"
set "FAIL_MSG=检测到设备处于 userspace fastbootd! 严禁在魅族 20 INFINITY 上使用 fastbootd，请立即重启回 Bootloader 后重试。"
goto :fail

:fail
echo.
echo ============================================================
echo   [刷机失败] 窗口已保留现场，请查看上方输出与以下错误摘要
echo ============================================================
if defined FAIL_STEP echo   失败阶段: %FAIL_STEP%
if defined FAIL_CMD  echo   失败命令: %FAIL_CMD%
if defined FAIL_CODE echo   错误代码: %FAIL_CODE%
if defined FAIL_MSG  echo   错误说明: %FAIL_MSG%
echo.
echo   [常见排查]
echo   1. 请确认已完整解压压缩包到英文短路径，且磁盘剩余空间充足。
echo   2. 优先使用电脑主板后置 USB 接口与可靠的数据线。
echo   3. ADB 模式下请确保手机已点击“允许 USB 调试”。
echo   4. Bootloader 模式下请确认 Windows 设备管理器无黄色感叹号驱动异常。
echo   5. 严禁在魅族 20 INFINITY (m2392) 上进入 userspace fastbootd!
echo ============================================================
echo.
echo 请按任意键退出...
pause >nul
if not defined FAIL_CODE set "FAIL_CODE=1"
exit /b %FAIL_CODE%
BATEOF

# Convert flash_windows.bat to CRLF for Windows cmd.exe (UTF-8 without BOM)
python3 - "$STAGE/flash_windows.bat" <<'PYEOF'
import sys
p = sys.argv[1]
with open(p, "rb") as f:
    data = f.read()
assert not data.startswith(b"\xef\xbb\xbf"), "flash_windows.bat must not have UTF-8 BOM"
data = data.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
with open(p, "wb") as f:
    f.write(data)
PYEOF

cat > "$STAGE/flash_linux.sh" <<SHEOF
#!/usr/bin/env bash
set -Eeuo pipefail

cd "\$(cd "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)"

pause_if_tty() {
  if [ -t 0 ]; then
    echo ""
    read -r -n 1 -s -p "按任意键退出... (Press any key to exit...)" || true
    echo ""
  fi
}

FAIL_HANDLED=0
fail_exit() {
  local msg="\$1"
  local rc="\${2:-1}"
  FAIL_HANDLED=1
  echo "" >&2
  echo "============================================================" >&2
  echo "  [刷机失败] 错误摘要" >&2
  echo "============================================================" >&2
  echo "  错误说明: \$msg" >&2
  echo "  错误代码: \$rc" >&2
  echo "============================================================" >&2
  pause_if_tty
  exit "\$rc"
}

on_err() {
  local rc="\$1"
  local line="\$2"
  local cmd="\$3"
  [ "\$FAIL_HANDLED" = "1" ] && return
  FAIL_HANDLED=1
  echo "" >&2
  echo "============================================================" >&2
  echo "  [刷机失败] 命令执行出错" >&2
  echo "============================================================" >&2
  echo "  失败行号: \$line" >&2
  echo "  失败命令: \$cmd" >&2
  echo "  错误代码: \$rc" >&2
  echo "============================================================" >&2
  pause_if_tty
  exit "\$rc"
}
trap 'on_err \$? \$LINENO "\$BASH_COMMAND"' ERR

SERIAL=""
WIPE_OPT=""

while [ "\$#" -gt 0 ]; do
  case "\$1" in
    -s)
      [ "\$#" -ge 2 ] || fail_exit "-s requires a serial number" 2
      SERIAL="\$2"
      shift 2
      ;;
    --wipe)
      WIPE_OPT="y"
      shift
      ;;
    --no-wipe)
      WIPE_OPT="n"
      shift
      ;;
    -h|--help)
      echo "Usage: \$0 [-s <serial>] [--wipe | --no-wipe]"
      echo "Supports devices already in Bootloader Fastboot mode OR connected via ADB (auto adb reboot bootloader)."
      exit 0
      ;;
    *)
      fail_exit "Unknown option: \$1" 2
      ;;
  esac
done

command -v fastboot >/dev/null 2>&1 || fail_exit "fastboot not found in PATH" 1
command -v zstd >/dev/null 2>&1 || fail_exit "zstd not found in PATH" 1

echo "============================================================"
echo "  魅族 20 INFINITY (m2392) Bootloader 线刷脚本"
echo "  Meizu 20 INFINITY (m2392) Bootloader Fastboot Flasher"
echo "  ${BUILD_LABEL}"
echo "------------------------------------------------------------"
echo "  制作人 / 作者: 令和为一@酷安"
echo "  GitHub: https://github.com/lhf1a"
echo "  QQ 交流群: 1063292345"
echo "  [免费声明] 获取本刷机包完全免费！如果您向他人支付了费用，"
echo "             与作者无关，且您大概率被骗了！"
echo "------------------------------------------------------------"
echo "  Author: lhf1a (CoolApk: 令和为一@酷安)"
echo "  GitHub: https://github.com/lhf1a"
echo "  Telegram Group: https://t.me/meizu20inf_hyper"
echo "  [FREE NOTICE] This ROM package is completely FREE. If you paid"
echo "                anyone for it, it has nothing to do with the author"
echo "                and you have most likely been scammed!"
echo "============================================================"
echo "INFO: Supports Bootloader Fastboot mode (Vol- + Power)"
echo "      OR booted Android/Recovery with ADB enabled (auto adb reboot bootloader)."
echo "WARNING: NEVER use userspace fastbootd on m2392!"

for req_img in images/vbmeta.img images/vbmeta_system.img images/boot.img images/dtbo.img images/vendor_boot.img images/init_boot.img; do
  [ -f "\$req_img" ] || fail_exit "Missing required image: \$req_img" 1
done
${REC_LIN_CHECK}

if [ ! -f "images/super.img" ]; then
  if [ -f "images/super.img.zst" ]; then
    echo "[1/3] Decompressing images/super.img.zst ..."
    if ! zstd -d -f "images/super.img.zst" -o "images/super.img.tmp"; then
      rm -f "images/super.img.tmp"
      fail_exit "Failed to decompress images/super.img.zst (need ~10 GB free disk space)" 1
    fi
    mv -f "images/super.img.tmp" "images/super.img"
    rm -f "images/super.img.zst"
  else
    fail_exit "Missing images/super.img and images/super.img.zst" 1
  fi
else
  echo "[1/3] Found images/super.img, skipping decompression."
fi

if [ -z "\$WIPE_OPT" ]; then
  WIPE_OPT="y"
fi
case "\${WIPE_OPT}" in
  n|N|no|NO)
    echo "[提示] 已指定 --no-wipe，刷机结束时将跳过清除用户数据。"
    echo "[INFO] --no-wipe specified; data wipe will be skipped at the end."
    ;;
  *)
    echo "[提示] 刷机结束时将自动执行双清（擦除 metadata 与 userdata）；保留数据请传 --no-wipe。"
    echo "[INFO] Auto double-wipe is enabled at the end (erase metadata + userdata; pass --no-wipe to keep data)."
    ;;
esac

list_fb_devices() {
  { fastboot devices 2>/dev/null || true; } | awk 'NF >= 2 && (\$2 == "fastboot" || \$2 == "fastbootd") { print \$1 }'
}

find_fb_serial() {
  local devs
  devs="\$(list_fb_devices)"
  if [ -n "\$SERIAL" ]; then
    printf "%s\n" "\$devs" | awk -v s="\$SERIAL" '\$1 == s { print \$1; exit }'
    return 0
  fi
  local cnt
  cnt="\$(printf "%s\n" "\$devs" | awk 'NF{c++} END{print c+0}')"
  if [ "\$cnt" -gt 1 ]; then
    echo "Connected fastboot devices:" >&2
    fastboot devices >&2
    fail_exit "Multiple fastboot devices connected; specify one with -s <serial>" 1
  elif [ "\$cnt" -eq 1 ]; then
    printf "%s\n" "\$devs" | awk 'NF{print \$1; exit}'
  fi
}

echo "Detecting device (Bootloader Fastboot or ADB) ..."
FB_SERIAL=""
LAST_HINT=""
for attempt in \$(seq 1 30); do
  FB_SERIAL="\$(find_fb_serial)"
  if [ -n "\$FB_SERIAL" ]; then
    break
  fi

  if command -v adb >/dev/null 2>&1; then
    ADB_LINES="\$({ adb devices 2>/dev/null || true; } | awk 'NR > 1 && NF >= 2 && \$1 != "*" { print \$1, \$2 }')"
    if [ -n "\$SERIAL" ]; then
      ADB_LINES="\$(printf "%s\n" "\$ADB_LINES" | awk -v s="\$SERIAL" '\$1 == s { print }')"
    fi
    ADB_READY="\$(printf "%s\n" "\$ADB_LINES" | awk '\$2 == "device" || \$2 == "recovery" { print \$1 }')"
    ADB_READY_CNT="\$(printf "%s\n" "\$ADB_READY" | awk 'NF{c++} END{print c+0}')"
    if [ "\$ADB_READY_CNT" -gt 1 ]; then
      echo "Connected ADB devices:" >&2
      adb devices -l >&2
      fail_exit "Multiple ADB devices connected; disconnect extra devices or specify -s <serial>" 1
    elif [ "\$ADB_READY_CNT" -eq 1 ]; then
      ADB_SER="\$(printf "%s\n" "\$ADB_READY" | awk 'NF{print \$1; exit}')"
      echo "Detected ADB device (\$ADB_SER); rebooting to Bootloader via 'adb reboot bootloader' ..."
      adb -s "\$ADB_SER" reboot bootloader || fail_exit "adb -s \$ADB_SER reboot bootloader failed" 1
      echo "Waiting for device in Bootloader Fastboot mode ..."
      for w in \$(seq 1 30); do
        sleep 2
        FB_SERIAL="\$(find_fb_serial)"
        if [ -n "\$FB_SERIAL" ]; then
          break 2
        fi
        echo "  waiting for Bootloader ... (\$w/30)"
      done
      fail_exit "Timed out waiting for Bootloader Fastboot device after adb reboot bootloader" 1
    fi

    if printf "%s\n" "\$ADB_LINES" | awk '\$2 == "sideload" { f=1 } END { exit !f }'; then
      fail_exit "Device is in ADB sideload mode; exit sideload and reboot to Bootloader first" 1
    fi
    if printf "%s\n" "\$ADB_LINES" | awk '\$2 == "unauthorized" { f=1 } END { exit !f }'; then
      if [ "\$LAST_HINT" != "unauth" ]; then
        echo "Detected unauthorized ADB device; please accept USB debugging prompt on phone ..."
        LAST_HINT="unauth"
      fi
    elif printf "%s\n" "\$ADB_LINES" | awk '\$2 == "offline" { f=1 } END { exit !f }'; then
      if [ "\$LAST_HINT" != "offline" ]; then
        echo "Detected offline ADB device; please replug USB cable ..."
        LAST_HINT="offline"
      fi
    elif [ "\$attempt" -eq 1 ]; then
      echo "No Fastboot or ADB device detected yet; connect phone in Bootloader or ADB mode ..."
    fi
  elif [ "\$attempt" -eq 1 ]; then
    echo "No Fastboot device detected yet (adb not in PATH); connect phone in Bootloader mode ..."
  fi
  sleep 2
done

[ -n "\$FB_SERIAL" ] || fail_exit "Timed out (60s) waiting for Fastboot or authorized ADB device" 1

FB_ARGS=(-s "\$FB_SERIAL")
echo "Using Fastboot device: \$FB_SERIAL"

IS_US="\$({ fastboot "\${FB_ARGS[@]}" getvar is-userspace 2>&1 || true; } | awk -F': ' '/is-userspace/{print \$2}' | tr -d '\r\n ')"
if [ "\$IS_US" = "yes" ]; then
  fail_exit "Device is in userspace fastbootd! NEVER use fastbootd on m2392. Reboot to Bootloader (Vol- + Power) and retry." 1
fi

echo "[2/3] Flashing Slot A + super partitions ..."
fastboot "\${FB_ARGS[@]}" set_active a
fastboot "\${FB_ARGS[@]}" flash vbmeta_a images/vbmeta.img
fastboot "\${FB_ARGS[@]}" flash vbmeta_system_a images/vbmeta_system.img
fastboot "\${FB_ARGS[@]}" flash boot_a images/boot.img
fastboot "\${FB_ARGS[@]}" flash dtbo_a images/dtbo.img
fastboot "\${FB_ARGS[@]}" flash vendor_boot_a images/vendor_boot.img
fastboot "\${FB_ARGS[@]}" flash init_boot_a images/init_boot.img
${REC_LIN_LINE}
fastboot "\${FB_ARGS[@]}" flash super images/super.img

case "\${WIPE_OPT:-y}" in
  y|Y|yes|YES)
    echo "[3/3] 正在自动执行双清（擦除 metadata 与 userdata）/ Auto double-wipe (erasing metadata + userdata) ..."
    fastboot "\${FB_ARGS[@]}" erase metadata
    fastboot "\${FB_ARGS[@]}" erase userdata
    ;;
  *)
    echo "[3/3] Skipping data wipe (--no-wipe)."
    ;;
esac

echo "============================================================"
echo "  刷机与自动双清已完成！正在重启手机 ..."
echo "  QQ 交流群: 1063292345"
echo "  Flash and auto double-wipe complete! Rebooting device ..."
echo "  Telegram Group: https://t.me/meizu20inf_hyper"
echo "============================================================"
fastboot "\${FB_ARGS[@]}" reboot
pause_if_tty
SHEOF

chmod 0755 "$STAGE/flash_linux.sh"
bash -n "$STAGE/flash_linux.sh"

(
  cd "$STAGE"
  {
    IMG_LIST=(images/boot.img images/dtbo.img images/vendor_boot.img images/init_boot.img images/vbmeta.img images/vbmeta_system.img)
    [ -f images/recovery.img ] && IMG_LIST+=(images/recovery.img)
    IMG_LIST+=(images/super.img.zst)
    sha256sum "${IMG_LIST[@]}"
    echo "$SUPER_SHA256  images/super.img"
  } > sha256sums.txt
)

echo "=== [4/5] Packing uncompressed store-mode ZIP ($OUT_ZIP) ==="
(
  cd "$STAGE"
  zip -0 -r "$OUT_ZIP" bin images flash_windows.bat flash_linux.sh sha256sums.txt $([ -f 刷机教程.md ] && echo 刷机教程.md) >/dev/null
)

echo "=== [5/5] Verifying Fastboot ZIP integrity and super.img.zst stream ==="
zip -T "$OUT_ZIP"
unzip -l "$OUT_ZIP"
python3 - "$OUT_ZIP" "$SUPER_SHA256" "$SUPER_SZ" <<'PYEOF'
import hashlib, subprocess, sys
zip_path, expected_sha, expected_sz = sys.argv[1], sys.argv[2], int(sys.argv[3])
u = subprocess.Popen(["unzip", "-p", zip_path, "images/super.img.zst"], stdout=subprocess.PIPE)
z = subprocess.Popen(["zstd", "-c", "-d"], stdin=u.stdout, stdout=subprocess.PIPE)
u.stdout.close()
h = hashlib.sha256()
total = 0
while True:
    buf = z.stdout.read(4 * 1024 * 1024)
    if not buf:
        break
    total += len(buf)
    h.update(buf)
u.wait()
z.wait()
assert u.returncode == 0, f"unzip failed: {u.returncode}"
assert z.returncode == 0, f"zstd failed: {z.returncode}"
assert total == expected_sz, f"Size mismatch: {total} != {expected_sz}"
assert h.hexdigest() == expected_sha, f"SHA256 mismatch: {h.hexdigest()} != {expected_sha}"
print(f"OK fastboot super.img.zst verified: {total} B, sha256={h.hexdigest()}")
PYEOF

ls -lh "$OUT_ZIP"
sha256sum "$OUT_ZIP" > "${OUT_ZIP}.sha256"
cat "${OUT_ZIP}.sha256"
rm -rf "$STAGE"
