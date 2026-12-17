#!/usr/bin/env bash
# 启动 4 路带时间戳的后台采集，写到 logs/<会话名>/。
# 用法: tools/capture/start-capture.sh <会话名>      例: tools/capture/start-capture.sh 2027-01-02-r2-test
# 停止: tools/capture/stop-capture.sh <会话名>
#
# 产物:
#   raw_input.log   getevent -lt 全部输入设备原始事件，时间戳=内核单调时钟(秒,不含休眠)。带自动重连(息屏时 event8 会消失)
#   logcat.log      logcat -b all，墙钟时间，过滤 audit 噪声
#   dmesg.log       root dmesg -w 过滤后的驱动日志（mcu_joystick / data invalid / Head check / Oops）
#   state.log       每秒: 墙钟、/proc/uptime、event8 是否存在、DroidDeck pid、焦点窗口
#   sync.txt        墙钟 ↔ 设备 epoch ↔ uptime 对齐基准
# 时钟陷阱: dmesg/getevent 用的是 CLOCK_MONOTONIC（不含休眠），/proc/uptime 含休眠。设备睡过之后两者不一致，
#           对齐时用 dmesg 里的时间互相比，或者用 logcat(墙钟)+sync.txt。
source "$(dirname "$0")/../lib.sh"
NAME="${1:?需要会话名}"
OUT="$KONKR_ROOT/logs/$NAME"; mkdir -p "$OUT"; cd "$OUT"
{ echo "host=$(date '+%Y-%m-%d %H:%M:%S %z')"; echo "device=$D"; echo "device_epoch_uptime=$(adbx shell 'date +%s; cut -d" " -f1 /proc/uptime' | tr '\r\n' '  ')"; echo "dmesg_now=$(adbx shell "/product/bin/xsu 'dmesg | tail -1'" | cut -c1-20)"; } > sync.txt
nohup adb -s "$D" shell 'while true; do echo "=== RAW_RESTART wall=$(date +%H:%M:%S) up=$(cut -d" " -f1 /proc/uptime)"; getevent -lt 2>&1; echo "=== RAW_EXIT rc=$? wall=$(date +%H:%M:%S)"; sleep 0.2; done' >> raw_input.log 2>&1 &
echo $! > .pids
nohup sh -c "adb -s '$D' shell logcat -v threadtime -b all | awk '!/audit\\(0\\.0:|auditd/ {print; fflush()}'" >> logcat.log 2>&1 &
echo $! >> .pids
nohup sh -c "adb -s '$D' shell \"/product/bin/xsu 'dmesg -w'\" | grep --line-buffered -v 'type=1400'" >> dmesg.log 2>&1 &
echo $! >> .pids
nohup adb -s "$D" shell 'while true; do t=$(date +%H:%M:%S); up=$(cut -d" " -f1 /proc/uptime); foc=$(dumpsys window 2>/dev/null | grep -E "mCurrentFocus|mFocusedApp" | head -2 | tr "\n" "|"); ev8=$([ -e /dev/input/event8 ] && echo Y || echo N); pid=$(pidof com.droiddeck.launcher | tr "\n" ","); echo "$t up=$up ev8=$ev8 dd=$pid $foc"; sleep 1; done' >> state.log 2>&1 &
echo $! >> .pids
sleep 2; ls -la "$OUT"
echo "[+] 采集已启动 → $OUT   (pids: $(tr '\n' ' ' < .pids))"
echo "    ADB 断线(息屏 WiFi 休眠/端口变化)后各流会退出，重连后重新运行本脚本即可(追加写入)。"
