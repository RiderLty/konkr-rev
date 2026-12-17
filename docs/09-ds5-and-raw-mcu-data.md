# 09 · 虚拟 DS5 手柄 / 直接获取 MCU 数据（调研，暂缓实施）

> 2026-12-17 调研。目标：让系统**不创建** `AYANEO Controller`，由我们自己的守护进程拿到 MCU 原始数据，再合上机身六轴传感器，用 UHID 模拟一个 **DualSense（DS5）**，主要给 **Moonlight 串流到 PC** 用陀螺仪。
> 结论：三条路都可行，选定的方案工作量较大，**暂缓**。先做的是「息屏不注销手柄」（keepdev，见 `kmods/tc_mcu_joystick/keepdev/`）。
> 本文所有结论都来自真机只读检查和反汇编，证据位置写在各条后面。

## 1. 六轴传感器的数据链路

- 芯片：TDK **ICM-4x6xx**（`dumpsys sensorservice`：`icm4x6xx Accelerometer/Gyroscope`），加速度计和陀螺仪都是 **1–400Hz**，硬件 FIFO 10000 条，**支持 direct channel（共享内存）**。
- **传感器不在 Linux 内核里**：两个 IIO 设备都是 PMIC 的 ADC（`pmk8550 vadc`、`glink-adc`），`getevent` 里也没有传感器设备。传感器挂在高通的传感器子系统（SSC）上，由 ADSP 直接驱动：

```
ICM-4x6xx → ADSP 上的 SSC → glink / FastRPC（sscrpcd）
          → android.hardware.sensors-service.multihal、sensors.qti（传感器 HAL）
          → system_server 的 SensorService → App 用 SensorManager 拿数据
```

- 结论：最省事的拿法是在用户空间用 NDK `ASensorManager` 写原生守护进程（root 运行），按 400Hz、`maxReportLatency=0` 请求，最好用 direct channel，延迟最低，并且带硬件时间戳。
- 必须做的换算：坐标轴（Android 按设备自然方向定义 ↔ DS5 自己的轴向，实测转几下定正负号）；单位（rad/s、m/s² ↔ DS5 的 int16，系数由我们在 0x05 校准报告里自己定）。

## 2. 内核对虚拟 DS5 的支持（`/proc/config.gz`）

- `CONFIG_UHID=y`、`CONFIG_INPUT_UINPUT=y`、`CONFIG_HIDRAW=y`
- **`CONFIG_HID_PLAYSTATION=y`、`CONFIG_PLAYSTATION_FF=y`**（DS5 驱动编进了内核）、`CONFIG_HID_SONY=y`
- `/dev/uhid`、`/dev/uinput` 存在（属主 `uhid`，root 可用）
- 用 UHID 声明 `054c:0ce6` 后，`hid-playstation` 会接管，生成手柄、Motion Sensors、触摸板三个设备；振动通过 `UHID_OUTPUT` 发回给我们。
- 坑：驱动初始化时会 GET_REPORT 三份 feature report：**0x05（IMU 校准）、0x09（配对信息/MAC）、0x20（固件版本）**。守护进程必须正确回应，否则初始化失败，或者算出错误的单位。

## 3. 怎么拿到 MCU 数据、让系统看不到原手柄：三条路

### 路线 A：用户空间独占（不改驱动）

守护进程对 `AYANEO Controller` 做 `EVIOCGRAB`，再以 root 调用 InputManager 的 `disableInputDevice` 把它藏起来（root 能否通过权限检查未验证）。缺点：设备仍然存在；每次亮屏设备都会重建（见 docs/04「息屏/亮屏」），要用 inotify 重新独占；DroidDeck 同样会独占它（用户会手动停掉）。

### 路线 B：不创建手柄 + 从 sysfs 读数据（热补丁，改 4 条指令）★ 最省事

反汇编证据（`firmware/stock/vendor_dlkm/tc_mcu_joystick.disasm.txt`）：

- `read_data` 每读到一帧**合法**数据，就把它写进驱动私有结构：0x1564–0x1578 `strh` 到 `+0x68 key`、`+0x60 x`、`+0x62 y`、`+0x64 z`、`+0x66 rz`、`+0x6a trigger`。被幽灵键规则丢掉的坏帧不会写进来。
- `mcu_key_val_show`（0x1978）、`mcu_stick_val_show`（0x1aa8）、`mcu_trigger_val_show` 读的正是这几个字段。`dpad_irq_handler`（0x2550）上报给 evdev 用的也是它们，所以 **sysfs 读到的和系统收到的是同一份数据**。
  - 注意：这几个节点也能**写**（`*_store`，厂商的注入/调试接口），守护进程只能读。
  - 2026-12-17 在真机上采样时没人动摇杆，读数全为 0，「实时」这一点只有静态证据，还需要推摇杆再采样确认。
- 不创建手柄：dpad 模式下，手柄设备只在 `input_init` 的一个分支里创建（0x67c `bl mcu_joystick_dpad_init`，整个模块只有这一个调用点）。把 `[0x670,0x67c)` 改成 `movk w8,#0x4001,lsl#16; str w8,[x19,#0xe4]; mov w0,#0; b 0x680`：保留写 VID/PID，返回 0，跳过创建。区间内**没有重定位**，和 ghostfix `[0x14c8,0x1548)` 不重叠。
  - `dpad_irq_handler` 开头会判空（0x2570 `cbz` 检查 `.bss+0x10`），设备不存在时直接返回；`dpad_deinit` 也判空（0x2b74）。断电、上电、写 MCU 配置都在别的函数里，不受影响。
  - `aya_haptic`（震动设备，`ff_init`）仍然会创建，可以给 DS5 转发振动用。
  - 只对 dpad 模式（1）生效；xpad（0）仍会生成 Xbox 手柄。
- 限制：**只能轮询，没有事件通知**（热补丁加不了新的内核函数调用，没法调用 `sysfs_notify`）。守护进程要按约 1kHz 读三个文件并按值去重，最多多出约 1ms 延迟；三个文件分开读，偶尔会拼帧。
- 用户空间直连 SPI **不可行**：内核没编 `CONFIG_SPI_SPIDEV`，`/dev/spidev*` 不存在；`spi0.0` 的 `driver_override` 为空，可用的 SPI 驱动只有 `mcu_joystick` 和 `qcom_eeprom`。GPIO 字符设备（`/dev/gpiochip*`）倒是存在。

### 路线 C：用自己的内核模块替换原厂驱动（最干净，工作量最大）

- `rmmod tc_mcu_joystick` 后，我们的 `konkr_mcu.ko` 用同一个设备树 compatible（`mcu,joystick`）绑定 `spi0.0`，自己负责供电（时序见 docs/04）、SPI 读帧、校验（可以用向量长度消掉 v3.1 剩下的误杀）、息屏断电，回报率自己定。**不创建任何输入设备**，只提供 `/dev/konkr_mcu`：阻塞 `read()` 一次返回整帧 `{时间戳ns, 序号, key, x, y, z, rz, lt, rt, 标志}`，支持 `poll/epoll`；`write()`/`ioctl` 用于振动和配置。
- 编译条件（2026-12-17 查证）：
  - 签名不强制（补丁版就是不签名加载的），也没有 `sig_enforce` 参数。
  - 原厂模块的 vermagic 是 `6.6.82-4k-gba603d8e8efd SMP preempt mod_unload modversions aarch64`，和运行中的内核版本串（`6.6.82-android15-8-maybe-dirty-4k`）不一样，照样能加载：开了 modversions 时，内核只比较第一个空格之后的部分。
  - **modversions CRC 是关键**：原厂模块的 `__versions` 段有 0x11c0 字节，约 71 个符号的 CRC（SPI、regulator、GPIO、pinctrl、`panel_event_notifier`、工作队列……），可以直接复用；缺的从其他 vendor 模块或谷歌 CI 公开的同版本 GKI `Module.symvers` 里取。
  - 编译器：内核是 Android clang 18.0.0（r510928，`/proc/version`）；头文件用 Android Common Kernel android15-6.6 对应的 tag。
  - 驱动代码底子：`third_party/rocknix-0058-…patch` 是同一颗 MCU 的完整 GPL 驱动（`mcu_joystick.c`，补丁共 715 行）。
- 风险：我们的 C 代码跑在内核里，出 bug 会死机，但重启就会恢复原厂（不落盘）；内核 KMI 一变就要重新取 CRC、重新编译。
- 建议的第一步（以后如果做）：先编一个只注册 `/dev/konkr_mcu`、不碰硬件的空模块，在真机上 insmod/rmmod 一次，确认工具链和 CRC 这条路走得通。

| | 路线 B（sysfs） | 路线 C（替换驱动） |
|---|---|---|
| 工作量 | 小 | 大（几天） |
| 数据 | 轮询，可能拼帧，没有时间戳 | 阻塞读，整帧，带时间戳 |
| 回报率 | 原厂 250Hz | 自己定 |
| 误杀改进 | 受 32 条指令限制 | 不受限制 |
| 系统更新后 | 重新逆向地址 | 重新编译 |

## 4. 守护进程（B、C 共用）

`epoll` 同时等 MCU 数据和 IMU → 拼 DS5 输入报告写进 `/dev/uhid` → 把 DS5 的振动输出转发给 MCU（B：经 `aya_haptic` 的 EV_FF；C：写 `/dev/konkr_mcu`）。放在 `features/` 里，apply 启动、revert 停止。触摸板第一版保持静止。

## 5. 现状

- 用户 2026-12-17 决定：工作量偏大，**暂不实施**；先做 keepdev（息屏不注销手柄）。
- 以后如果要做，建议顺序：路线 B 验证（推摇杆采样 sysfs、`nohid` 补丁）→ UHID DS5 骨架（假数据，确认 `hid-playstation` 能绑定）→ 接上 IMU → 视效果再决定要不要走路线 C。
