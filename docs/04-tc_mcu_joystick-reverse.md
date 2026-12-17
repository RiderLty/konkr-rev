# 04 · `tc_mcu_joystick.ko` 逆向笔记

- 文件：`firmware/stock/vendor_dlkm/tc_mcu_joystick.ko`（ELF64 AArch64 relocatable，102304 字节，未 strip，BuildID `159e76b1…`，sha256 `f18cf542…`）
- 完整反汇编（带重定位）：`firmware/stock/vendor_dlkm/tc_mcu_joystick.disasm.txt`（`llvm-objdump -d -r`）
- 协议参考：`third_party/rocknix-0058-input-joystick-add-ayaneo-mcu-joystick.patch`（同源但不完全一致，以反汇编为准）
- **地址换算**：文中地址都是 `.text` 段内偏移；`.text` 在文件中的偏移 **kof = 0x45f4**，所以文件偏移 = kof + 地址。`build_patch.py` 会自动从 ELF 节头读取 kof。
- 编译特征：PAC（`paciasp`/`autiasp`）、栈保护（`SP_EL0`+0x620 读 canary，失败时调 `__stack_chk_fail`）。直接 `b` 跳转不受 BTI/kCFI 影响。

## 函数表（`.text`）

```
0x0004 init_module / cleanup_module / mcu_joystick_write
0x00a0 mcu_joystick_w16r16_seq        流水线读多个寄存器（read_seq 调它）
0x028c mcu_joystick_read              0x0330 mcu_joystick_read_seq
0x03bc mcu_joystick_irq_rate          0x048c enable_irq / 0x0564 disable_irq_sync
0x0610 input_init / 0x06ac input_deinit
0x0724 mcu_joystick_probe             0x0d20 remove        0x0d90 pinctrl_init
0x0e64 mcu_joystick_poll_work_handler ★ 轮询主循环
0x1020 power_work_handler             0x12a4 irq_handler   0x13c4 power_register
0x1428 mcu_joystick_read_data         ★ 读帧 + 校验（补丁所在）
0x161c suspend   0x16e8 power   0x1878 drm_notifier_callback（息屏/亮屏）
0x1920 sys_init / 0x194c sys_deinit   0x1978–0x2550 各 sysfs show/store
0x2550 dpad_irq_handler ★ dpad 模式上报   0x281c dpad_init  0x2b5c dpad_deinit
0x2bd0 xpad_irq_handler  0x320c xpad_init 0x377c xpad_deinit 0x3814.. xpad_open/close/set_up_abs
0x38b4 kbm_irq_handler  ⚠ 有 10 条重定位；poll_work 在 0xf00 直接调用它（kbm 模式）
0x3d08 kbm_init 0x3fcc kbm_deinit
0x4040 ff_init 0x41e8 ff_report_work 0x4258 ff_deinit 0x42d0 ff_play
```

## `mcu_joystick_read_data`（0x1428–0x1618）逐段

```
1428 paciasp; sub sp,#0x50; 保存 x29/x30/x19; x19 = x0 (mcu 设备结构体)
     canary 存在 [x29-8]
     栈上构造地址表 sp+0x14: u16[9] = 0x8083 0x8084 0x8085 0x8086 0x8087 0x8088 0x8080 0x8081 0x8082
     sp+0x00: u16 buf[9] 清零（接收缓冲）
1490 bl read_seq(x0, addrs=sp+0x14, buf=sp, n=9)
1494 cbnz w0 → 15a8  读失败: dev_err("Failed to read …") → 1580 返回
1498 ldrh w2,[sp,#0xc]; w3,[sp,#0xe]; w4,[sp,#0x10]       h0 h1 h2
149c..14c4 依次比较 0x4159/0x414e/0x454f，不等 → 15c4: dev_err("Head check failed: %#06x %#06x %#06x") → 1580
---------------- 原厂去重检查 0x14c8–0x1544（32 条指令）← v3/v3.1 补丁整段替换这里 ----------------
14c8 x10=sp; x9=0; w8=0(最大重复数); x11=sp+2; x12=9; x13=7
     外层 i=0..8: w14=buf[i]; 为 0 则跳过; i<=7 时内层统计 buf[i+1..8] 中等于 w14 的个数 → w15
     w8 = max(w8, w15)
1540 cmp w8,#2 ; 1544 b.ge 15d8     ← v1 只把 #2 改成 #1
--------------------------------------------------------------------------------------------------------
1548 接受: ldrh w2..w7 = buf[0..5]; w8 = ldrb [x19,#0xdd] (debug 标志)
     strh 到结构体: key→[x19,#0x68] x→#0x60 y→#0x62 z→#0x64 rz→#0x66 trig→#0x6a
157c debug!=0 → 1600: dev_info("key=%#06x x=… trigger=…") → 1580
1580 canary 校验 → ldp x29,x30 / ldr x19 / add sp,#0x50 / autiasp / ret
15d8 拒绝: x0=[x19,#8] (dev); w2..w7 = buf[0..5]; x1="data invalid: …" → 160c bl _dev_err → 1580
1614 brk #1（原循环里的越界保护，补丁后不可达）
```

**寄存器活跃性（写补丁必须知道）**：在 0x14c8 进入时，活跃的只有 `x19`（结构体）、`x29`（帧指针，canary 用）、`sp`（buf）、`x30` 已经入栈。两个出口 0x1548 和 0x15d8 都会从栈上重新加载 w2–w7，0x1560 会重新加载 w8，0x1580 用的是 x8/x9 的新值，所以 **x0–x17 在补丁区内可以随便用**。补丁内不能写内存，也不能动 sp/x19/x29。

**为什么这段可以原地重写**：区间 [0x14c8, 0x1548) 内**没有任何重定位**，没有其它 section 引用它，区间外也没有跳转跳进内部（`build_patch.py` 检查 3/4/5）。补丁只需要在区间末尾顺序落入 0x1548（接受），或者 `b.eq` 跳到 0x15d8（拒绝）。

## `mcu_joystick_poll_work_handler`（0xe64）要点

```
0ea0 bl read_data
0eec/0f00/0f5c 根据 input_mode 调用 xpad_irq_handler / kbm_irq_handler / dpad_irq_handler 上报
0f40..0f54 空闲（全零）分支: 计数器 .bss+0x8 递增，上限 100 → w0 = 计数+1（ms）
0f68..0f70 有数据分支: w0 = 1 (0xf6c: 52800020 mov w0,#1)，计数器清零
0f88 cbz w0 → x3=0（不延迟）; 否则 bl __msecs_to_jiffies(w0) → x3
0f9c..0fa8 queue_delayed_work_on(WORK_CPU_UNBOUND=0x20, wq=[x19-8], dwork=x19, delay=x3)
```
→ 活跃时 `msecs_to_jiffies(1)` = 1 jiffy = 4ms（HZ=250），也就是 250Hz 的来源。把 0xf6c 改成 `mov w0,#0`（`0x52800000`）就会立即重新排队（docs/06，**未实施**；0xf6c 本身没有重定位，相邻的 0xf68、0xf70 有）。

## `kbm_irq_handler`（0x38b4）上的重定位 —— v2 死机现场

```
38d4 R_AARCH64_ADR_PREL_PG_HI21 .bss+0x20     38d8 R_AARCH64_LDST64_ABS_LO12_NC .bss+0x20
3964 ADR_PREL_PG_HI21 .rodata+0x4250           3968 ADD_ABS_LO12_NC .rodata+0x4250
3970 ADR_PREL_PG_HI21 .rodata+0x4220           3974 ADD_ABS_LO12_NC .rodata+0x4220
3988 CALL26 input_event                        398c LDST64_ABS_LO12_NC .bss+0x20
39a0 CALL26 input_event                        39c0 LDST64_ABS_LO12_NC .bss+0x20
另: .init.eh_frame 有一条 PREL32 指向 .text+0x38b4
```
insmod 时内核的 `apply_relocate_add` 会对这些位置做"读-改-写立即数字段"。如果把别的指令放在这里，它们会被改成乱码。

## 相关字符串（`.rodata`）

`Head check failed: …`、`data invalid: …`、`key=%#06x x=… trigger=…`、`Event trigger mode: poll`、`Using AYANEO Controller (vid:pid=%04x:%04x)`、`Input mode changed from:%d to: %d`、`Set irq rate to %d for input mode %d`、`Screen is off/on`、`suspend/resume with input mode %d`、`dpad(1)`/`xpad(0)`/`kbm(2)`。

## 息屏/亮屏：整个手柄 MCU 断电再上电（2026-12-17 补充）

息屏时驱动不只是注销输入设备，而是**切断手柄 MCU 的电源**。证据在 `tc_mcu_joystick.disasm.txt`：

- **息屏** `mcu_joystick_suspend`（0x161c）：设 suspended 标志（`[x0,#0xf8]=1`）→ `disable_irq_sync` → `cancel_delayed_work_sync`（停掉 250Hz 轮询）→ `msleep(10)` → `ff_deinit` → 按当前模式调用 `xpad/dpad/kbm_deinit` → 0x16b8–0x16bc **`mcu_joystick_power(dev, 0)`**。
- **`mcu_joystick_power`（0x16e8）关电分支**（0x178c 起）：`pinctrl_select_state(suspend)` → 控制 GPIO（`[x19,#0x20]`）输出 0 → en-gpio（`#0x30`）置 0 → 等 2–3ms → power-gpio（`#0x2c`）置 0 → 两路 `regulator_disable`（`#0x18`、`#0x10`）。
- **上电分支**：两路 `regulator_enable` → power-gpio=1 → 等 2–3ms → en-gpio=1 → 等 50ms → `pinctrl_select_state(active)` → 控制 GPIO 设为输入 → **`msleep(600)` 等 MCU 启动**（0x1780）。
- **亮屏** `mcu_joystick_power_work_handler`（0x1020）：`power(dev, 1)`（0x10f0）→ `input_init` → 经 SPI 写入配置寄存器 0x8080/0x8082（MCU 断电后丢失了状态，必须重新配置）→ `ff_init` → `irq_rate` → `enable_irq` → `queue_delayed_work_on`（恢复轮询）。
- 实测佐证：从 `Screen is on` 到 `input: AYANEO Controller` 恒为约 0.66s（2026-12-17 8523.93→8524.59、8526.20→8526.86），等于上电各步延时之和（约 0.65s）加上初始化耗时。

推断的设计考量（推测，未经厂商确认）：省电（250Hz SPI 轮询会让 SoC 无法深度休眠，断电后手柄零功耗）；防止放在包里时误触唤醒或输入（另有 `Screen is off, ignore irq` 保护）；挂在 DRM panel 事件上，是因为 Android 息屏后不会立刻进入系统休眠，面板事件是最早、最可靠的信号（和高通平台触摸屏驱动的做法一致，模块依赖 `panel_event_notifier`）；MCU 断电会丢失状态，所以亮屏时直接重走完整的初始化流程。

由此解释了两个现象：
1. **新加载的驱动要等一次亮屏才会初始化**：probe 只注册面板通知，上电和初始化只在 `power_work_handler` 里做，而它由亮屏事件触发。这就是 `kmods/tc_mcu_joystick/hooks.sh` 每次换模块后要灭屏再亮屏的原因。
2. **息屏时 `getevent` 看不到 `AYANEO Controller` 是正常的**。

待查（与幽灵键相关）：docs/03 记录的第一次幽灵帧，出现在亮屏重新注册后 0.6s，也就是 MCU 刚上电启动完成后的头几次 SPI 读。值得用现有日志统计 `Head check failed` / `data invalid` 在亮屏后头几秒的密度：如果明显偏高，说明错位与 MCU 启动时序有关，而不仅仅是随机的 SPI 噪声。
