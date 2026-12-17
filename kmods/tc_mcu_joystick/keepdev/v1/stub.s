// keepdev v1：息屏（mcu_joystick_suspend）时不注销手柄输入设备，只做 ff_deinit 和 MCU 断电。
// 原厂 0x167c 起：按当前模式调用 xpad/kbm/dpad_deinit，然后在 0x16b4 调用 mcu_joystick_power(dev, 0)。
// 改为：0x167c 直接跳到 0x16b4（mov x0,x19; mov w1,wzr; bl power），跳过注销。
// 亮屏时 power_work_handler → input_init → <模式>_init 发现设备已存在，返回 -EEXIST 并打印
// "<mode> already initialized"；返回值被忽略，后续 MCU 重新配置、开中断、恢复轮询照常执行。
.text
s:
    b    s + (0x16b4 - 0x167c)
