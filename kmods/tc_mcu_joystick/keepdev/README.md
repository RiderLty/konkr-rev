# keepdev — 息屏时不注销手柄（tc_mcu_joystick 关注点）

原厂驱动息屏时会给手柄 MCU 断电，**同时注销手柄输入设备**；亮屏后重新上电并**重新注册**。于是每次亮屏，系统都会看到"手柄拔出、又插入一个新手柄"：`/dev/input/eventN`、`inputNN`、Android 设备 ID 都会变，游戏、Steam、DroidDeck、Moonlight 可能把它当成断开重连。原理见 docs/04「息屏/亮屏」。

| 版本 | STATUS | 区间 | 单独构建 sha256 | 说明 |
|---|---|---|---|---|
| [`v1/`](v1/) | **ok** ✅（2026-12-17 合进 daily） | `[0x167c,0x1680)` | `224392af…` | 1 条指令：`mcu_joystick_suspend` 里跳过按模式注销输入设备 |

## v1 改了什么

`mcu_joystick_suspend`（0x161c）原来的流程：停中断/轮询 → `ff_deinit`（注销震动设备）→ **0x167c 起按模式调用 `xpad/kbm/dpad_deinit`** → 0x16b4 调用 `mcu_joystick_power(dev, 0)` 断电。
v1 把 0x167c 改成 `b 0x16b4`，只跳过注销输入设备这一步。

为什么安全（反汇编证据）：

- 0x167c 没有重定位，也没有任何地方跳进 `[0x167c,0x1680)`；和 ghostfix `[0x14c8,0x1548)` 不重叠，可以叠进同一个 .ko
- 亮屏时 `power_work_handler`（0x1020）→ `power(dev,1)` → `input_init`（0x10fc）。`xpad_init`（0x3230）、`kbm_init`（0x3d2c）、`dpad_init`（0x2844）开头都会检查设备是否已存在，存在就打印 `<mode> already initialized` 并返回 -EEXIST；`power_work_handler` 不检查这个返回值（0x1100 接着往下走），之后给 MCU 写配置（0x1130）、`ff_init`、恢复中断和轮询照常执行
- 切换输入模式（`mcu_input_mode_store`）、`rmmod`（`remove` → `input_deinit`）走的是别的路径，不受影响

## 预期表现

- 息屏再亮屏，`AYANEO Controller` 的设备节点、`inputNN`、Android 设备 ID 都不变；上层收不到"设备移除/新增"
- 不变的：亮屏后约 0.66s 手柄没有输入（MCU 真的断过电，要重新启动，硬件决定）；息屏期间 MCU 断电、零功耗
- `aya_haptic`（震动设备）仍然每次重建（它的 `ff_init` 没有"已存在"判断，不能跳过）
- 每次亮屏 dmesg 多一行 `dpad already initialized`（错误级别，只是日志）
- 息屏那一刻按住的键，在系统里会保持"按下"，直到亮屏后第一帧（每帧都会重报全部按键和轴）

验证记录见 docs/journal/2026-12-17-keepdev.md。
