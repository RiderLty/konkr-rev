#!/usr/bin/env bash
# 一键查看手柄驱动当前状态（只读）。
source "$(dirname "$0")/lib.sh"
xsu '
echo "uptime(含休眠)=$(cut -d" " -f1 /proc/uptime)  build=$(getprop ro.build.display.id)"
echo "--- module"; grep tc_mcu /proc/modules
echo "--- loaded .ko 来源(无法直接得知, 看 /data/local/tmp 与 dmesg 中最近的 insmod 时间)"; ls -l /data/local/tmp/tc_mcu_joystick*.ko 2>/dev/null
S=/sys/bus/spi/devices/spi0.0
echo "--- sysfs"; for f in mcu_input_mode mcu_input_id mcu_debug mcu_delay mcu_irq_rate; do echo "$f: $(cat $S/$f)"; done
echo "--- spi stats"; for f in messages errors timedout; do echo "$f: $(cat $S/statistics/$f)"; done
echo "--- input"; getevent -lp 2>/dev/null | grep -B1 -E "AYANEO Controller|aya_haptic" | grep -E "add device|name"
echo "--- 最近驱动日志"; dmesg | grep -E "mcu_joystick|AYANEO Controller" | tail -12
'
