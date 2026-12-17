# tc_mcu_joystick — 内置手柄 MCU 的 SPI 驱动

- 原厂：`/vendor_dlkm/lib/modules/tc_mcu_joystick.ko`，sha256 `f18cf542…`，build-id `159e76b1…`（仓库副本 `firmware/stock/vendor_dlkm/`）
- 逆向笔记：[docs/04](../../docs/04-tc_mcu_joystick-reverse.md)；热补丁方法与安全清单：[docs/05](../../docs/05-kernel-module-hotpatch.md)
- **系统 OTA 后**如果原厂 sha256 变了，所有补丁地址都要作废。`konkr.sh` 会自动拒绝加载，此时要重新逆向

## 关注点

| 关注点 | 改动区间 | 版本 | 说明 |
|---|---|---|---|
| [`ghostfix/`](ghostfix/) | `.text [0x14c8,0x1548)` | v1 / v2-CRASHED / v3 / **v3.1** | 幽灵按键：拦截 key 槽读到包头魔数、左右摇杆错位等坏帧 |
| [`keepdev/`](keepdev/) | `.text [0x167c,0x1680)` | v1（实验） | 息屏时不注销手柄输入设备，亮屏后设备不变 |
| （候选）report-rate | `0xf6c` 一条指令 | — | 250Hz → 1000Hz，见 docs/06。和 ghostfix 区间不重叠，可以叠在同一个 .ko 里 |

## hooks.sh（设备端，由 konkr.sh 在 root 下 source）

- `kmod_pre_unload`：记住当前输入模式（0=xpad 1=dpad 2=kbm）
- `kmod_post_load`：WAKEUP → 灭屏 → 亮屏（新加载的驱动要等一次亮屏事件才会初始化输入设备，默认 xpad 模式）→ 恢复输入模式
- `kmod_verify`：模式已恢复，并且对应的输入设备（`AYANEO Controller` / `Microsoft X-Box 360 pad`）已经注册
- `kmod_describe`：一行状态（模式、id、debug）
