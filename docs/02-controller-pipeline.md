# 02 · 内置手柄全链路

```
霍尔摇杆 / 扳机 / ABXY / 十字 / 肩键 / L3 R3 / START SELECT / MODE(Home/XBOX 键)
        │
        ▼
   手柄 MCU（有独立固件，可在 AYASetting 里更新/强制更新）
        │  SPI0：qcom GENI 控制器 spi@a84000（qupv3_1_geni_se@ac0000，controller 50MHz）
        │        子节点 mcu_joystick@0  compatible="mcu,joystick"  spi-max-frequency=5MHz(0x4c4b40)
        │        irq-gpio=msmgpio 47（申请了但计数恒为 0，实际不用）、en-gpio、power-gpio、vdd-supply、panel=…
        ▼
内核模块 tc_mcu_joystick.ko（spi driver "mcu_joystick"，/vendor_dlkm）
  poll_work 轮询 → read_data（读 9 个寄存器 + 校验）→ dpad/xpad/kbm_irq_handler（上报）
        │
        ▼
虚拟 input 设备 "AYANEO Controller" /dev/input/event8 (4001:0428)   + "aya_haptic" event9（震动）
        │
        ▼
Android InputReader（keylayout Vendor_0428_Product_4001.kl + Generic）→ InputDispatcher → 焦点窗口
        ├─ 焦点 = DroidDeck（com.droiddeck.launcher）：PadBridge 读 InputDevice 的 KEY/ABS
        │     → DroidDeckWayland 合成器 → gamescope / Steam 大屏 → 游戏
        │     （触摸 chipone-tddi 也会被转给 gamescope："[touch] … (gamescope) gets touch"）
        └─ 焦点 = 安卓桌面/普通 App：直接以 Android 手柄事件交付
另：机身热键走独立 gpio-keys(event0)，不经过 MCU；AYAWindow 是全事件监听的无障碍悬浮层。
```

## MCU 寄存器协议

- 16 位寄存器，地址 `0x8080–0x8088`。读的时候地址最高位置 1（`addr | 0x8000`，`0x808x` 本身已经带上）。
- 流水线全双工：第 N+1 次传输收到的是第 N 个寄存器的值，所以读 9 个寄存器需要 **10 次 `spi_sync`**。每次传输之间有 `usleep_range(mcu_delay+1, mcu_delay+2)`（默认 delay=20µs），由 mutex `spi_lock` 串行保护。
- 读完之后再发一条 2 次传输的命令 `reg 0x007f val 0x0001`（`Write reg=0x007f val=0x0001`，推测是 ACK 或保活）。所以一帧总共 **12 次 spi_sync**。
- `read_data` 的读取顺序（地址数组在栈 `sp+0x14`）：

| 槽位 | 地址 | 含义 | 编码 |
|---|---|---|---|
| buf[0] | 0x8083 | key 按键位图 | 见下表 |
| buf[1] | 0x8084 | X 左摇杆横 | s16，推满到 ±32767 / −32768（`0x7fff`/`0x8000`），45° 斜推满时约 ±23170（`0x5a81`/`0xa57f`），是圆形限位 |
| buf[2] | 0x8085 | Y 左摇杆纵 | s16 |
| buf[3] | 0x8086 | Z 右摇杆横 | s16 |
| buf[4] | 0x8087 | RZ 右摇杆纵 | s16 |
| buf[5] | 0x8088 | trigger 两个扳机打包 | 各 8 位 → `ABS_BRAKE`(L2)/`ABS_GAS`(R2) 0..255；到 0xff 时同时置 `BTN_TL2/TR2` |
| buf[6..8] | 0x8080/81/82 | 包头魔数 | 必须等于 `0x4159 0x414e 0x454f`（ASCII "AY" "AN" "EO"） |

### key 位图（buf[0]）

| bit | 键 | evdev |
|---|---|---|
| 0 | A（下） | `BTN_SOUTH`（getevent 显示为 `BTN_GAMEPAD`） |
| 1 | B（右） | `BTN_EAST` |
| 2 | X（上，Nintendo 布局下在上方） | `BTN_NORTH` |
| 3 | Y（左） | `BTN_WEST` |
| 4–7 | 十字 上/下/左/右 | `ABS_HAT0Y/HAT0X = ±1` |
| 8 / 9 | LB / RB | `BTN_TL` / `BTN_TR` |
| 10 / 11 | L3 / R3 | `BTN_THUMBL` / `BTN_THUMBR` |
| 12 / 13 | START / SELECT | `BTN_START` / `BTN_SELECT` |
| 14 | MODE（Home/XBOX 键） | `BTN_MODE` |
| 15 | 保留 | — |

> `0x454F` = bit 0,1,2,3,6,8,10,14 = A+B+X+Y+十字左+LB+L3+MODE。这就是幽灵帧，见 docs/03。

## 驱动行为要点（来自反汇编 + ROCKNIX 同源源码）

- **轮询，不走中断**：`Event trigger mode: poll`；GPIO47 的中断计数一直是 0。`poll_work` 每处理完一帧就 `queue_delayed_work`：
  - 本帧有非零数据：delay = `msecs_to_jiffies(1)` = 1 jiffy = **4ms**（HZ=250）→ 活跃时 **250Hz**；
  - 连续全零（空闲）：每次增加 1ms，最多到 100ms → 空闲时约每 104ms 读一帧。
  细节和地址见 docs/04 与 docs/06。
- **校验**（`read_data`）：先校验包头，失败就打印 `Head check failed: h0 h1 h2` 并丢帧；然后做去重检查（原厂：任一非零值出现 ≥3 次就打印 `data invalid: key x y z rz trig` 并丢帧）。**丢帧时保持上一帧状态，不上报任何东西**（不会发全零）。
- **输入模式** `mcu_input_mode`：0 = xpad（Xbox 360 布局，设备名 "Microsoft X-Box 360 pad"）、1 = **dpad**（原厂默认，"AYANEO Controller"）、2 = kbm（键鼠，`mcu_irq_rate` 只在这个模式下生效）。重新 insmod 后默认是 0，需要写回 1。
- **息屏/亮屏**：DRM panel notifier → `Screen is off` → `suspend with input mode 1` → 注销 Haptic 和 dpad → 停止轮询；亮屏时 `resume` → 重新注册 `input: AYANEO Controller as /devices/virtual/input/inputNN`（input 号和 Android 设备 id 都会变，PadBridge 会打印 `player 1 (id X) left` / `id Y is player 1`）。
- ROCKNIX 版本：连续 30 帧坏帧会认为 MCU 挂了，于是上报空状态，并给 MCU 断电再上电。原厂版本是否也这样**未验证**。
- 震动：游戏/DroidDeck 的 FF 请求 → `aya_haptic` → `mcu_joystick_ff_play` → `ff_report_work` → SPI 写震动寄存器（dmesg 里会打印 `left=127/255 …`）。

## sysfs：`/sys/bus/spi/devices/spi0.0/`

| 节点 | 默认 | 读/写 |
|---|---|---|
| `mcu_input_mode` | `input_mode=dpad(1)` | 写 0/1/2 切换模式 |
| `mcu_input_id` | `4001:0428` | VID:PID |
| `mcu_debug` | `debug=0` | 写 1 后**每帧**打印 `key=0x.. x=.. y=.. z=.. rz=.. trigger=..` 和 `Write reg=0x007f val=0x0001`（活跃时每秒 250 行，用完一定要写回 0） |
| `mcu_delay` | `delay=20` | 每次 SPI 字传输之间的 µs。调大会降低回报率（100µs 时约降到 208Hz） |
| `mcu_reg` | `reg=0x0000 val=0x0000` | 读/写单个 MCU 寄存器 |
| `mcu_irq_rate` | `irq_rate=0` | 发命令 `0x7000|rate`，只在 kbm 模式下生效 |
| `mcu_heads` | `heads=` | 包头相关调试 |
| `mcu_key_val` / `mcu_stick_val` / `mcu_trigger_val` | 0 | 调试用的覆写/注入（未研究） |
| `statistics/{messages,errors,timedout,…}` | — | SPI 统计。实测 errors=0、timedout=0，说明控制器层面没有出错，错误发生在协议/内容层 |

## 上层（Android / DroidDeck）

- `dumpsys input`：`AYANEO Controller` 的 Sources 是 `KEYBOARD | GAMEPAD | JOYSTICK`，IsExternal=true，ControllerNum=1。
- PadBridge 每 10 秒打印一次统计：`[input] last 10 s: pad N buttons, M axis events ("AYANEO Controller"), on-screen 0; ring open, deck pad true`，可以用来核对转发量。
- 幽灵帧在 evdev 层就已经存在，Android 桌面（`com.ayaneo.home`）下也会出现，所以和 DroidDeck、Steam、AYAWindow 都无关。
