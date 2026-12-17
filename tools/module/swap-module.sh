#!/usr/bin/env bash
# 把手柄驱动热替换为指定 .ko（只在内存里生效，/vendor_dlkm 不动，重启即恢复原厂）。
# 用法: tools/module/swap-module.sh firmware/built/tc_mcu_joystick_v3.1.ko
#
# 流程（2026-12-17 v1/v3/v3.1 三次实测成功的流程，别随意改顺序）:
#   1. push 到 /data/local/tmp/<文件名> → sync → 设备端 sha256 必须等于本地（v2 死机后发现未落盘的文件会半截变 0）
#   2. rmmod tc_mcu_joystick → insmod 新模块；insmod 失败则立刻 insmod 原厂模块回滚
#   3. 新加载的驱动默认 input_mode=xpad(0)，且要等一次"亮屏"事件才初始化输入设备 →
#      input keyevent 26 两次（灭屏/亮屏）→ 写 mcu_input_mode=1（原厂 dpad 模式）
#   4. 打印状态：lsmod / mode / id / AYANEO Controller 节点
# 前置条件（务必先做）:
#   - build_patch.py 全部检查通过 + emulate_readdata.py mismatches=0
#   - 另开 root dmesg 采集（tools/capture/start-capture.sh），出事能留证据
#   - 告知用户：期间手柄断开几秒、屏幕会闪一次；万一死机会自动重启并恢复原厂
source "$(dirname "$0")/../lib.sh"
KO="${1:?需要 .ko 路径}"; NAME="$(basename "$KO")"; REMOTE="/data/local/tmp/$NAME"
L=$(shasum -a 256 "$KO" | cut -d' ' -f1)
adbx push "$KO" "$REMOTE" >/dev/null
R=$(adbx shell "sync; sha256sum $REMOTE" | cut -d' ' -f1)
echo "local =$L"; echo "remote=$R"
[ "$L" = "$R" ] || { echo "[-] sha256 不一致，中止"; exit 1; }
echo "=== swap $NAME start $(date '+%F %T')" | tee -a "$KONKR_ROOT/logs/module-swaps.log"
xsu "
rmmod tc_mcu_joystick; r=\$?; echo rmmod=\$r
if [ \$r -eq 0 ]; then
  insmod $REMOTE; i=\$?; echo insmod=\$i
  if [ \$i -ne 0 ]; then insmod /vendor_dlkm/lib/modules/tc_mcu_joystick.ko; echo fallback_stock=\$?; fi
fi
sleep 0.5
input keyevent 26; sleep 1.2; input keyevent 26; sleep 2.0
echo 1 > /sys/bus/spi/devices/spi0.0/mcu_input_mode
sleep 1
echo ---STATUS
lsmod | grep ^tc_mcu
cat /sys/bus/spi/devices/spi0.0/mcu_input_mode /sys/bus/spi/devices/spi0.0/mcu_input_id /sys/bus/spi/devices/spi0.0/mcu_debug
getevent -lp 2>/dev/null | grep -B1 \"AYANEO Controller\"
echo dmesg_now=\$(dmesg | tail -1 | cut -c1-16)
" 2>&1 | tee -a "$KONKR_ROOT/logs/module-swaps.log"
echo "[i] 回滚: tools/module/rollback.sh  或直接重启设备"
