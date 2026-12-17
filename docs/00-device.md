# 00 · 设备档案：AYANEO KONKR Pocket FIT Elite

> 来源：2026-12-16/17 通过 adb/xsu 实测（原始输出见 `docs/journal/2026-12-17-session1-dialogue.md` 及 `logs/2026-12-17-ghost-input/baseline_*.txt`）。
> 标注"未验证"的条目是推断出来的。

## 基本信息

| 项 | 值 |
|---|---|
| 品牌/型号 | AYANEO（KONKR 子品牌）Pocket FIT Elite |
| `ro.product.name` / model / device | `AYANEO_Pocket_FIT_Elite` / `Pocket_FIT_Elite` / `PocketFITElite` |
| SoC | Qualcomm **SM8750**（代号 `sun`；DT machine model：`Qualcomm Technologies, Inc. Sun QRD SKU2 V8 Power Grid EVT`；ROCKNIX 把它归在 `devices/SM8750`） |
| 系统 | Android 16（API 36），`ro.build.display.id = 01.00_20260320_private_user` |
| fingerprint | `AYANEO/AYANEO_Pocket_FIT_Elite/PocketFITElite:16/BQ2A.250705.001-BP2A.250605.031.A3/eng.scm:user/release-keys` |
| 内核 | `Linux 6.6.82-android15-8-maybe-dirty-4k`（GKI，kleaf 构建，clang 18），`CONFIG_HZ=250`，`CONFIG_PREEMPT=y` |
| SELinux | **Permissive** |
| 模块策略 | `CONFIG_MODULE_UNLOAD=y`，**未开** `CONFIG_MODULE_SIG_FORCE`，`/proc/sys/kernel/modules_disabled=0` → 可以 rmmod/insmod 未签名的模块（会给内核打 taint） |
| pstore/ramoops | **没有**（`/sys/fs/pstore` 为空），死机后拿不到 panic 日志 |
| 屏幕 | 触摸 `chipone-tddi`，坐标 1080×1920（竖屏原生，系统横屏显示） |
| 风扇 | `/sys/devices/platform/soc/soc:pwm-fan/hwmon/hwmon0/pwm1`（系统会通过 xsu 写它，logcat 里能看到） |
| USB | `a600000.dwc3` |
| 网络 | 局域网内 IP 由路由器固定分配（具体地址见本地 `.device`，不入库）；mDNS 名 `Android.local` / `pocket-fit-elite.lan` |

## 输入设备（`getevent -lp`）

| 节点 | 名称 | 说明 |
|---|---|---|
| event0 | `gpio-keys` | 机身系统热键：AYA_SPACE / AYA_HOME / 性能 / RGB / 左右控制等（`gpio-keys.kl` 映射为 `KEY_EQUAL KEY_A KEY_RIGHTSHIFT KEY_LEFT KEY_RIGHT KEY_VOLUMEUP KEY_RED KEY_YELLOW KEY_BLUE`），**不走 MCU** |
| event1 | `pmic_pwrkey` | 电源键 |
| event2 | `pmic_resin` | 音量减 |
| event3 | `qcom-hv-haptics` | 机身线性马达 |
| event4 | `chipone-tddi` | 触摸屏（DroidDeck 会把触摸也转给 gamescope） |
| event5/6 | `sun-qrd-sku2-snd-card Headset/Button Jack` | 耳机 |
| event7 | `ff_key` | KEY_ENTER（用途未知） |
| **event8** | **`AYANEO Controller`** | **内置手柄**，虚拟输入设备，VID:PID `4001:0428`（注意 sysfs 显示 `4001:0428`，keylayout 文件名是 `Vendor_0428_Product_4001.kl`）。每次息屏/亮屏都会重新注册，input 号会变 |
| event9 | `aya_haptic` | 手柄震动（FF_RUMBLE/PERIODIC…），由同一驱动提供 |

`AYANEO Controller` 能力：`BTN_GAMEPAD(SOUTH) EAST NORTH WEST TL TR TL2 TR2 SELECT START MODE THUMBL THUMBR`；`ABS_X/Y/Z/RZ` 范围 −32768..32767（fuzz 16 flat 128），`ABS_GAS/BRAKE` 0..255，`ABS_HAT0X/Y` −1..1。

## 分区与关键文件

| 路径 | 说明 |
|---|---|
| `/vendor_dlkm/lib/modules/tc_mcu_joystick.ko` | 手柄驱动（只读分区，102304 字节，未 strip，sha256 `f18cf542…`，备份见 `firmware/stock/vendor_dlkm/`） |
| `/product/bin/xsu`、`/product/bin/xsud`、`/product/etc/init/xsud.rc` | 厂商 root 后门（见 docs/01） |
| `/system/usr/keylayout/Vendor_0428_Product_4001.kl` | 手柄 keylayout（内容其实是 Gravis GamePad Pro 的模板，只映射了部分键；Android 对其余键使用 Generic 映射） |
| `/data/local/tmp/` | 我们放补丁 .ko 的位置（重启后保留） |

## 预装/相关应用

| 包名 | 版本（2026-12-17） | 作用 |
|---|---|---|
| `com.ayaneo.settings`（AYASetting） | 1.1.118 | 设置、手柄固件更新、校准 |
| `com.ayaneo.home`（AYAHome） | 1.0.45 | 默认桌面 |
| `com.ayaneo.gamewindow`（AYAWindow） | 1.5.110 | 游戏悬浮窗，**已启用的无障碍服务**（监听所有事件） |
| `com.ayaneo.gamelauncher`、`com.ayaneo.pocketmuseum`、`com.ayaneo.ayakeytester` | — | 游戏库 / 主题 / 按键测试 |
| `com.adups.fota` | — | 系统 OTA |
| `com.droiddeck.launcher` | — | **DroidDeck**：在安卓上运行 Steam 大屏 / gamescope（Wayland 合成器），手柄经其中的 `PadBridge` 转发 |
| `com.gtm.vpointer` | — | 第三方按键/指针映射 |
| init 服务 `vendor.xbox_controller_simulator` | stopped | 厂商的 Xbox 手柄模拟服务（未研究） |

## 社区/第三方系统

- ROCKNIX 已支持 SM8750 / KONKR Pocket FIT，并带有同源的 MCU 手柄驱动（`third_party/rocknix-0058-…patch`），可以当作协议参考。
- SteamOS-ARM-Port 文档里提到了 `konkrctl monitor`、`gamepad_mode` 等工具，见 `docs/references.md`。
