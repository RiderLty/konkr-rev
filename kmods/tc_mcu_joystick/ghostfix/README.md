# ghostfix — 幽灵按键（tc_mcu_joystick 关注点）

根因与证据见 [docs/03](../../../docs/03-ghost-input-investigation.md)，方法论与 v2 死机复盘见 [docs/05](../../../docs/05-kernel-module-hotpatch.md)。
所有版本都改原厂 `mcu_joystick_read_data` 里的去重检查（`.text 0x14c8` 起），接受落到 `0x1548`，拒绝跳到 `0x15d8`（`data invalid`）。

| 版本 | STATUS | 区间 | 单独构建 sha256（不盖章） | 历史产物 | 说明 |
|---|---|---|---|---|---|
| [`v1/`](v1/) | superseded | `[0x1540,0x1544)` | `fdeeac5a…` | `firmware/built/tc_mcu_joystick_v1.ko` | 阈值 ≥3 → ≥2，有效但误杀多 |
| [`v2-CRASHED/`](v2-CRASHED/) | **crashed** | `[0x38b4,0x39ec)` | — | `firmware/built/tc_mcu_joystick_v2_CRASHES.ko` | ❌ 改到有重定位的区间，**会死机**；kmod_build 拒绝构建 |
| [`v3/`](v3/) | superseded | `[0x14c8,0x1548)` | `7a3a61bb…` | `firmware/built/tc_mcu_joystick_v3.ko` | 斜推摇杆会冻结手柄 |
| [`v3.1/`](v3.1/) | **ok** ✅ | `[0x14c8,0x1548)` | `a93d4d60…` | `firmware/built/tc_mcu_joystick_v3.1.ko` | **当前在用**（profile `daily`） |

- 「单独构建 sha256」= 该版本单独打在原厂上、不盖 build-id 时的产物，写在 `patch.conf` 的 `STANDALONE_SHA256`，每次构建都会重新比对
- `firmware/built/` 里是 2026-12-17 手工阶段留下的历史产物（没盖章，build-id 与原厂相同），留作证据；今后的产物由 `build_bundle.py` 生成到 `build/`，不入库
- 底包都是原厂 `firmware/stock/vendor_dlkm/tc_mcu_joystick.ko`（sha256 `f18cf542…`）。OTA 后原厂 hash 变了，这里所有地址都要作废并重新逆向

复现某个历史版本：

```bash
python3 -I tools/module/kmod_build.py --module kmods/tc_mcu_joystick --patch ghostfix=v3.1 --no-stamp --out /tmp/v31.ko
# → sha256 a93d4d60074b005611f3151c0a28cbf536b27724686be17032a1db609a16cd1b（== firmware/built/tc_mcu_joystick_v3.1.ko）
```
