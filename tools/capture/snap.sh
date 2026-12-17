#!/usr/bin/env bash
# 故障发生时立即抓快照（截图 + dumpsys input/window/activity + logcat 尾 + 电源状态 + 驱动日志尾）。
# 用法: tools/capture/snap.sh <会话名> <标签>      例: tools/capture/snap.sh 2027-01-02-r2-test bug1
source "$(dirname "$0")/../lib.sh"
DIR="$KONKR_ROOT/logs/${1:?会话名}/snapshots/${2:-trigger}"; mkdir -p "$DIR"
{ echo "host=$(date '+%Y-%m-%d %H:%M:%S %z')"; echo "device_epoch_uptime=$(adbx shell 'date +%s; cut -d" " -f1 /proc/uptime' | tr '\r\n' '  ')"; } | tee "$DIR/time.txt"
adbx exec-out screencap -p > "$DIR/screen.png" 2>"$DIR/screencap.err"
adbx shell dumpsys input > "$DIR/input.txt" 2>&1
adbx shell dumpsys window windows > "$DIR/windows.txt" 2>&1
adbx shell dumpsys activity activities > "$DIR/activities.txt" 2>&1
adbx shell "logcat -d -t 400 -v threadtime" > "$DIR/logcat_tail.txt" 2>&1
adbx shell "dumpsys power | grep -E 'mWakefulness|mScreenOn|Display Power'" > "$DIR/power.txt" 2>&1
xsu 'dmesg | grep -E "mcu_joystick|AYANEO" | tail -60' > "$DIR/dmesg_tail.txt" 2>&1
ls -la "$DIR"
