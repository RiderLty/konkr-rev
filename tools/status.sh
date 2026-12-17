#!/usr/bin/env bash
# 一键查看手柄驱动当前状态（只读）。
source "$(dirname "$0")/lib.sh"
xsu '
echo "uptime(含休眠)=$(cut -d" " -f1 /proc/uptime)  build=$(getprop ro.build.display.id)"
echo "--- module"; grep tc_mcu /proc/modules
echo "--- 运行中模块 build-id（原厂 159e76b1…；daily/ghostfix=v3.1 盖章版 5b419631…；详见 deploy.sh status）"
od -An -tx1 -v /sys/module/tc_mcu_joystick/notes/.note.gnu.build-id 2>/dev/null | tr -d " \n" | cut -c33-72
S=/sys/bus/spi/devices/spi0.0
echo "--- sysfs"; for f in mcu_input_mode mcu_input_id mcu_debug mcu_delay mcu_irq_rate; do echo "$f: $(cat $S/$f)"; done
echo "--- spi stats"; for f in messages errors timedout; do echo "$f: $(cat $S/statistics/$f)"; done
echo "--- input"; getevent -lp 2>/dev/null | grep -B1 -E "AYANEO Controller|aya_haptic" | grep -E "add device|name"
echo "--- 最近驱动日志"; dmesg | grep -E "mcu_joystick|AYANEO Controller" | tail -12
'
