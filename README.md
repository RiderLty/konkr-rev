# konkr-rev — KONKR / AYANEO Pocket FIT Elite 掌机逆向与魔改

这是我折腾 **AYANEO（KONKR 子品牌）Pocket FIT Elite** 安卓掌机的总仓库：设备资料、调试/提权方法、逆向结论、补丁、工具、原始日志，全部放这里。

> **给 Agent 的话**：开工前先读 [`CLAUDE.md`](CLAUDE.md)（约定与安全红线），再按需读 `docs/`。
> 所有结论都有日志/反汇编依据，路径在文中给出。**不要凭记忆改内核模块**——走 `docs/05` 的流程。

---

## 当前状态（2026-12-17）

| 课题 | 状态 | 文档 |
|---|---|---|
| 手柄"幽灵按键"（自己乱按 7 个键、Steam 菜单被呼出） | ✅ **根因已定位**：SPI 读帧错位，key 槽读到包头魔数 `0x454F`；原厂驱动去重检查有漏洞 | [docs/03](docs/03-ghost-input-investigation.md) |
| 驱动热补丁 | ✅ **v3.1 在用（仅内存，重启即恢复原厂）**；实测幽灵键归零、斜推摇杆不误杀 | [docs/05](docs/05-kernel-module-hotpatch.md) |
| 免 root 执行 root 命令 | ✅ 厂商后门 `/product/bin/xsu '<cmd>'`（uid=0） | [docs/01](docs/01-access-adb-root.md) |
| 手柄全链路（MCU→SPI→驱动→evdev→Android→DroidDeck/Steam） | ✅ 已梳理 | [docs/02](docs/02-controller-pipeline.md) |
| `tc_mcu_joystick.ko` 逆向 | ✅ 关键函数/地址/缓冲布局已标注 | [docs/04](docs/04-tc_mcu_joystick-reverse.md) |
| 手柄回报率 250Hz → 1000Hz | 📝 已分析未实施（改 1 条指令即可试） | [docs/06](docs/06-report-rate.md) |
| 开机自动加载补丁驱动 | ⏳ 未做 | [docs/07](docs/07-ideas-and-todo.md) |

## 目录结构

```
konkr-rev/
├── README.md                 ← 你在这
├── CLAUDE.md / AGENTS.md     ← Agent 约定、安全红线、工作流（必读）
├── docs/
│   ├── 00-device.md                    设备软硬件档案（SoC/系统/分区/输入设备/预装应用）
│   ├── 01-access-adb-root.md           无线 ADB、端口变化、xsu root 后门、SELinux、时钟陷阱
│   ├── 02-controller-pipeline.md       手柄链路：MCU 协议、寄存器、按键位图、sysfs、设备树、上层转发
│   ├── 03-ghost-input-investigation.md 幽灵按键排查全过程与证据
│   ├── 04-tc_mcu_joystick-reverse.md   驱动模块逆向笔记（函数表、read_data 逐段、栈布局、重定位）
│   ├── 05-kernel-module-hotpatch.md    热补丁方法论、v1→v3.1 演进、v2 死机复盘、安全清单
│   ├── 06-report-rate.md               回报率分析与 1000Hz 方案
│   ├── 07-ideas-and-todo.md            待办与后续方向
│   ├── references.md                   外部资料链接
│   └── journal/                        按日期的工作日志与原始对话整理
├── tools/
│   ├── lib.sh                公共函数（设备地址、adbx、xsu）
│   ├── adb-connect.sh        连接设备并写入 .device
│   ├── xsu.sh                以 root 执行命令
│   ├── status.sh             一键看驱动/手柄状态
│   ├── capture/              4 路带时间戳采集、快照
│   ├── analysis/             找幽灵帧、坏帧分类统计
│   └── module/               补丁构建(带安全检查)、Unicorn 仿真、热替换、回滚
├── patches/tc_mcu_joystick/  各版本补丁源码与说明（含 v2 死机版，作为反面教材保留）
├── firmware/
│   ├── stock/                从设备拉下来的原厂文件（.ko、xsu/xsud、反汇编）
│   ├── built/                构建出的补丁 .ko
│   └── SHA256SUMS
├── third_party/              ROCKNIX 社区同源驱动补丁（协议参考）
└── logs/                     原始采集日志（按会话日期分目录）+ module-swaps.log
```

## 快速上手

```bash
cd ~/projects/konkr-rev
tools/adb-connect.sh 37659          # 端口看掌机「开发者选项→无线调试」；每次重启都会变
tools/status.sh                     # 看手柄驱动状态（只读）
tools/xsu.sh 'id'                   # → uid=0(root)

# 重启后补丁会丢失，重新加载 v3.1：
tools/capture/start-capture.sh $(date +%F)-session   # 先开采集留证据
tools/module/swap-module.sh firmware/built/tc_mcu_joystick_v3.1.ko
# 回滚：
tools/module/rollback.sh            # 或直接重启
```

## 一句话结论（幽灵按键）

手柄 MCU 通过 SPI 被内核模块 `tc_mcu_joystick.ko` 轮询读取 9 个 16 位寄存器（6 个数据 + 3 个包头魔数 `0x4159 0x414e 0x454f`="AYANEO"）。SPI 偶发"字重复/错位"，有时会把包头第三个字 `0x454F` 读进 key 寄存器。`0x454F` 按位解释恰好是 A/B/X/Y + 十字左 + LB + L3 + MODE，所以会出现 7 个键同时按下、4ms 后弹起，Steam 菜单也会因此被呼出。原厂驱动对 9 个字做了去重检查，但只在同一非零值出现 ≥3 次时才丢帧，正好放过了"key 与包头各一次、共 2 次"的情况。手柄固件更新无效，问题在内核驱动。v3.1 补丁原地重写了去重检查：数据区出现魔数，或左右摇杆之间出现异常相等时，就丢弃该帧。
