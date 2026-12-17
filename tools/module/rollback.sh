#!/usr/bin/env bash
# 恢复原厂手柄驱动（等价于重启，但不用重启）。用法: tools/module/rollback.sh
source "$(dirname "$0")/../lib.sh"
echo "=== rollback to stock $(date '+%F %T')" | tee -a "$KONKR_ROOT/logs/module-swaps.log"
xsu '
rmmod tc_mcu_joystick; echo rmmod=$?
insmod /vendor_dlkm/lib/modules/tc_mcu_joystick.ko; echo insmod_stock=$?
sleep 0.5; input keyevent 26; sleep 1.2; input keyevent 26; sleep 2.0
echo 1 > /sys/bus/spi/devices/spi0.0/mcu_input_mode; sleep 1
lsmod | grep ^tc_mcu; cat /sys/bus/spi/devices/spi0.0/mcu_input_mode
' 2>&1 | tee -a "$KONKR_ROOT/logs/module-swaps.log"
