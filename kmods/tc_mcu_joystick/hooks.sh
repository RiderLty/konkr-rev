# tc_mcu_joystick 设备端钩子。由 konkr.sh 在 root 下 source，不要单独执行。
# 约定的函数：kmod_pre_unload / kmod_post_load / kmod_verify / kmod_describe
S=${KONKR_T_SPI:-/sys/bus/spi/devices/spi0.0}   # KONKR_T_SPI 只在 CI 模拟测试中设置

kmod_pre_unload() {
  # 记住当前输入模式（0=xpad 1=dpad 2=kbm），换完模块后恢复；读不到就按原厂默认 dpad(1)
  KMOD_SAVED_MODE=$(sed -n 's/.*(\([0-9]\)).*/\1/p' "$S/mcu_input_mode" 2>/dev/null)
  [ -n "$KMOD_SAVED_MODE" ] || KMOD_SAVED_MODE=1
}

kmod_post_load() {
  # 2026-12-17 实测：新加载的驱动默认 xpad(0)，且要等一次「亮屏」事件才初始化输入设备。
  # 224=WAKEUP（已亮屏时无副作用），随后灭屏→亮屏，触发驱动初始化；最后恢复输入模式。
  sleep 0.5
  input keyevent 224; sleep 1.0
  input keyevent 26;  sleep 1.2
  input keyevent 26;  sleep 2.0
  echo "${KMOD_SAVED_MODE:-1}" > "$S/mcu_input_mode"
  sleep 1
}

kmod_verify() {
  # sysfs 读回来是 "input_mode=dpad(1)"。只认这一种格式（tests/ 的模拟环境也按这个格式返回）。
  # 2026-12-17 教训：曾为迁就模拟环境加了第二条匹配规则，真机上同一个数字被打印两次（"1\n1"），导致校验永远不通过。
  cur=$(sed -n 's/.*(\([0-9]\)).*/\1/p' "$S/mcu_input_mode" 2>/dev/null | head -n 1)
  [ "$cur" = "${KMOD_SAVED_MODE:-1}" ] || { echo "输入模式未恢复: $(cat "$S/mcu_input_mode" 2>/dev/null)"; return 1; }
  case "${KMOD_SAVED_MODE:-1}" in
    1) N='"AYANEO Controller"' ;;
    0) N='"Microsoft X-Box 360 pad"' ;;
    *) return 0 ;;   # kbm 模式的设备名未记录，跳过
  esac
  getevent -lp 2>/dev/null | grep -q "$N" || { echo "手柄输入设备 $N 未注册"; return 1; }
}

kmod_describe() {
  echo "$(cat "$S/mcu_input_mode" 2>/dev/null) id=$(cat "$S/mcu_input_id" 2>/dev/null) $(cat "$S/mcu_debug" 2>/dev/null)"
}
