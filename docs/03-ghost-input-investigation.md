# 03 · 幽灵按键排查（2026-12-16 ~ 12-17）

## 现象（用户描述）

用手柄玩游戏时，偶尔会"突然没反应 / 好像自己按了一些键"，Steam 大屏会突然弹出菜单或跳到别的页面，导致没法正常操作。

## 排查方法

1. 4 路带时间戳的采集（`tools/capture/start-capture.sh`）：`getevent -lt`（原始 evdev）、`logcat -b all`、过滤后的 dmesg、每秒记录的焦点/状态。
2. 用户喊"出现了"，就立即执行 `snap.sh`（截图 + dumpsys）。
3. 在原始 evdev 里找"同一 SYN 帧内 ≥3 个键同时 DOWN"（`tools/analysis/find_ghost_frames.py`）。

## 证据链

### ① evdev 层固定指纹

`raw_input.log` 里从补丁加载前到 v1 加载（内核时间 1443 → 5291s）一共 **29 次**，每次都是：

```
BTN_GAMEPAD BTN_EAST BTN_NORTH BTN_WEST BTN_TL BTN_THUMBL BTN_MODE + ABS_HAT0X=-1   同一帧 DOWN
约 4~8ms 后全部 UP
```
如果某个键当时本来就按着，evdev 不会重复上报，就只看到 6 个键。第一次是在 00:01:54（亮屏重新注册后 0.6s），快照里 Steam 弹出了"排序方式"菜单（快照 `logs/…/snapshots/snap_bug1/screen.png`，仅本地保留未入库）。
PadBridge 的统计也对得上（`pad 14 buttons, 1 axis events` = 7 DOWN + 7 UP + HAT）。

### ② 与上层无关

第 6 次发生时焦点在 Android 桌面 `com.ayaneo.home`，没有运行 DroidDeck 或 Steam。说明是内核/驱动层的问题。

### ③ 内核日志伴随 `Head check failed`

`mcu_joystick spi0.0: Head check failed: 0x4159 0x4159 0x414e` / `0x4159 0x414e 0x414e` / `0x0000 0x414e 0x454f` / `0xd200 0x414e 0x454f` …
这些都是包头的"字重复/丢字/错位"形态。高频输入时每秒可能出现好几次。

### ④ 用公开驱动源码破解位图

ROCKNIX 的同源驱动（`third_party/rocknix-0058-…patch`）给出了位图定义。按它解释，幽灵键组合 = **`0x454F` = 包头第三个魔数**。所以这不是随机位翻转，而是包头字被读进了 key 寄存器。

### ⑤ 原始寄存器实锤（实验 1：`mcu_debug=1`）

```
帧 N-1 : key=0x0001 x=0x0000 y=0 z=0 rz=0 trig=0
幽灵帧  : key=0x454f x=0x0001 y=0 z=0 rz=0 trig=0     ← dmesg 4981.279729（evdev 4981.281319）
帧 N+1 : key=0x0001 x=0x0000 …
```
```
幽灵帧  : key=0x454f x=0x0000 …                         ← 5001.547647（evdev 5001.549236）
```
数据区整体向右错了一格：`[key,x,y,z,rz,trig] → [0x454f, key, x, y, z, rz]`，**但 3 个包头仍然读对了**，所以包头校验通过。这是局部错位或重复，不是整段流水线平移（那种情况会被包头校验拦住）。
日志：`logs/2026-12-17-ghost-input/dmesg_stream.mcu.log.gz`（含 5420 行 `key=…` 原始帧）。

### ⑥ 驱动校验漏洞（反汇编，见 docs/04）

原厂去重检查：对 9 个字中的每个非零值统计它出现的次数，**只有出现 ≥3 次才丢帧**（`0x1540: cmp w8,#2; b.ge`）。
幽灵帧里，`0x454f` 在 key 槽和 h2 槽各出现一次，共 2 次，于是被放行。

### ⑦ 更新手柄固件无效

用户在 00:20 左右完成了手柄固件更新（AYASetting 流程），之后又出现了 12 次幽灵帧，`Head check failed` 也没有减少。说明问题在**内核驱动的读取/校验设计（以及 SPI 时序）**，不在 MCU 固件。

### ⑧ 与操作相关性

大部分发生在高频连点 L2/R2 时，但空闲状态和桌面上也出现过。可以理解为"SPI 随机出错，负载高时概率更高"，和具体按了哪个键无关。

## 其它排除项

- SPI 控制器统计 `errors=0 timedout=0`：传输层没有报错，出错的是内容层（MCU 响应时序或固件）。
- 触摸屏误触：只在快照时间点附近看到边缘短触，和幽灵帧对不上。
- 无障碍服务 AYAWindow / `com.gtm.vpointer`：桌面上同样出现，可以排除。

## 解决方案演进

| 方案 | 结论 |
|---|---|
| 调大 `mcu_delay`（实验 2） | 放弃：会降低回报率（100µs → 约 208Hz），而且不保证有效 |
| 降低 SPI 时钟 | DT 的启动参数，运行时改不了 |
| DroidDeck PadBridge 过滤 / 用户态 EVIOCGRAB 过滤转发 | 备选方案，零内核风险，但只能保护对应链路 |
| **内核模块热补丁** | ✅ 采用，演进过程见 docs/05：v1 粗规则 → v2 死机 → v3 误杀斜推 → **v3.1 在用** |

## 效果（v3.1）

- 实测：v1 加载后幽灵帧归零（24 分钟，几十万事件）。v3/v3.1 下魔数类坏帧全部被拦截，evdev 层不再出现幽灵键。
- Unicorn 回测：`mcu_debug` 记录的 **5420 个真实帧里只拒绝 2 个，正好是那两个幽灵帧**；日志中的 447+77 个坏帧分类结果与参考规则一致。

## 可以反馈给厂商的证据包

`logs/2026-12-17-ghost-input/raw_input.log.gz`（29 次幽灵帧）+ `dmesg_stream.mcu.log.gz`（Head check failed、实验 1 原始帧）+ 本文第 ⑤⑥ 节。一句话：「key 位图 0x454F 等于包头魔数；`read_data` 的去重阈值是 ≥3，应改为数据区不得出现魔数」。
