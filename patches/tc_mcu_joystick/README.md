# tc_mcu_joystick.ko 补丁集

| 目录 | 状态 | 构建产物 | sha256 |
|---|---|---|---|
| `v1-threshold/` | 历史版本：有效但误杀多 | `firmware/built/tc_mcu_joystick_v1.ko` | `fdeeac5a…` |
| `v2-CRASHED-reloc/` | ❌ **会死机，禁止加载**（反面教材） | `firmware/built/tc_mcu_joystick_v2_CRASHES.ko` | `e61331ee…` |
| `v3-inplace/` | 历史版本：斜推摇杆会冻结手柄 | `firmware/built/tc_mcu_joystick_v3.ko` | `7a3a61bb…` |
| `v3.1-crossstick/` | ✅ **当前在用** | `firmware/built/tc_mcu_joystick_v3.1.ko` | `a93d4d60…` |

底包都是原厂 `firmware/stock/vendor_dlkm/tc_mcu_joystick.ko`（sha256 `f18cf542…`）。如果系统 OTA 更新后原厂 .ko 的 hash 变了，**这里所有的地址都要作废并重新逆向**。
方法论和流程见 `docs/05-kernel-module-hotpatch.md`。
