# konkr-rev — KONKR / AYANEO Pocket FIT Elite 掌机逆向与魔改

这是我折腾 **AYANEO（KONKR 子品牌）Pocket FIT Elite** 安卓掌机的总仓库：设备资料、调试/提权方法、逆向结论、补丁、工具、原始日志，全部放这里。

> **给 Agent 的话**：开工前先读 [`CLAUDE.md`](CLAUDE.md)（约定与安全红线），再按需读 `docs/`。
> 所有结论都有日志/反汇编依据，路径在文中给出。**不要凭记忆改内核模块**——走 `docs/05` 的流程。

---

## 当前状态（2026-12-17）

| 课题 | 状态 | 文档 |
|---|---|---|
| 手柄"幽灵按键"（自己乱按 7 个键、Steam 菜单被呼出） | ✅ **根因已定位**：SPI 读帧错位，key 槽读到包头魔数 `0x454F`；原厂驱动去重检查有漏洞 | [docs/03](docs/03-ghost-input-investigation.md) |
| 驱动热补丁 | ✅ **v3.1 在用（仅内存，重启即恢复原厂）**；实测幽灵键归零、斜推摇杆不误杀。设备上当前是 profile `daily`（ghostfix=v3.1 + keepdev=v1，build-id `72d85bcf…`，Release `v20261217-124533`） | [docs/05](docs/05-kernel-module-hotpatch.md) |
| 部署体系（kmods/features/profiles → bundle，一键 apply/revert，可重入，CI 可复现构建） | ✅ 2026-12-17 建成并完成真机验证（含失败自动回滚、adb 断线、并发） | [docs/08](docs/08-deploy-and-profiles.md) |
| 免 root 执行 root 命令 | ✅ 厂商后门 `/product/bin/xsu '<cmd>'`（uid=0） | [docs/01](docs/01-access-adb-root.md) |
| 手柄全链路（MCU→SPI→驱动→evdev→Android→DroidDeck/Steam） | ✅ 已梳理 | [docs/02](docs/02-controller-pipeline.md) |
| `tc_mcu_joystick.ko` 逆向 | ✅ 关键函数/地址/缓冲布局已标注 | [docs/04](docs/04-tc_mcu_joystick-reverse.md) |
| 息屏不注销手柄（亮屏后设备 ID 不变，上层不再看到断开重连） | ✅ keepdev v1，1 条指令，已合进 daily | [keepdev](kmods/tc_mcu_joystick/keepdev/README.md) |
| 虚拟 DS5 手柄 + 机身六轴（Moonlight 陀螺仪） | 📝 调研完成、暂缓：IMU 链路、UHID/hid-playstation、不创建原手柄的三条路线 | [docs/09](docs/09-ds5-and-raw-mcu-data.md) |
| 手柄回报率 250Hz → 1000Hz | 📝 已分析未实施（改 1 条指令即可试） | [docs/06](docs/06-report-rate.md) |
| 开机自动加载补丁驱动 | ⏳ 未做（重启后手动 `deploy.sh daily@latest`，或在设备上 `sh /data/local/tmp/konkr/konkr.sh apply`） | [docs/07](docs/07-ideas-and-todo.md) |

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
│   ├── 08-deploy-and-profiles.md       部署体系：两个组合点、bundle、konkr.sh、CI/Release、验证记录
│   ├── 09-ds5-and-raw-mcu-data.md      虚拟 DS5 / 直接取 MCU 数据调研（暂缓）
│   ├── references.md                   外部资料链接
│   └── journal/                        按日期的工作日志与原始对话整理
├── tools/
│   ├── lib.sh                公共函数（设备地址、adbx、xsu）
│   ├── adb-connect.sh        连接设备并写入 .device
│   ├── xsu.sh                以 root 执行命令
│   ├── status.sh             一键看驱动/手柄状态
│   ├── capture/              4 路带时间戳采集、快照
│   ├── analysis/             找幽灵帧、坏帧分类统计
│   ├── module/               补丁构建(带安全检查)、多补丁叠加 kmod_build、Unicorn 仿真、应急回滚
│   └── deploy/               build_bundle.py（profile→bundle）、release.sh（打标签发布）、deploy.sh（上位机）、konkr.sh（设备端）
├── tests/                    设备端脚本逻辑测试（模拟环境，mksh/dash）+ 构建期测试；CI 每次都跑
├── kmods/<模块>/<关注点>/<版本>/  内核模块补丁源码（patch.conf + stub.s + README，含 v2 死机版反面教材）
├── features/<功能>/          运行期功能（apply/revert/status 脚本，幂等）
├── profiles/*.conf           命名组合：daily（日常）、selftest（管线自检）
├── .github/workflows/        CI：可复现构建 + 仿真回测，打 v* 标签发布 Release
├── firmware/
│   ├── stock/                从设备拉下来的原厂文件（.ko、xsu/xsud、反汇编）
│   ├── built/                手工阶段的历史补丁 .ko（未盖章，留作证据；新产物在 build/，不入库）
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

# 重启后补丁会丢失，重新应用日常 profile（构建 → 推送 → 校验 → 加载，可重复执行，已生效就跳过）：
tools/deploy/deploy.sh daily@latest   # 用最新 GitHub Release（CI 测试+构建）的产物
tools/deploy/deploy.sh status       # 运行中模块到底是哪个版本（按 build-id 判断）
tools/deploy/deploy.sh log 40       # 设备端操作日志
# 发布新版本（改动提交并 push 后；Agent 可自行执行）：
tools/deploy/release.sh --deploy daily
# 回滚：
tools/deploy/deploy.sh revert       # 或直接重启；不依赖 bundle 的应急回滚：tools/module/rollback.sh

# 也可以不用电脑，在设备上（adb shell 或终端 App）：
#   sh /data/local/tmp/konkr/konkr.sh apply|status|revert
```

## 一句话结论（幽灵按键）

手柄 MCU 通过 SPI 被内核模块 `tc_mcu_joystick.ko` 轮询读取 9 个 16 位寄存器（6 个数据 + 3 个包头魔数 `0x4159 0x414e 0x454f`="AYANEO"）。SPI 偶发"字重复/错位"，有时会把包头第三个字 `0x454F` 读进 key 寄存器。`0x454F` 按位解释恰好是 A/B/X/Y + 十字左 + LB + L3 + MODE，所以会出现 7 个键同时按下、4ms 后弹起，Steam 菜单也会因此被呼出。原厂驱动对 9 个字做了去重检查，但只在同一非零值出现 ≥3 次时才丢帧，正好放过了"key 与包头各一次、共 2 次"的情况。手柄固件更新无效，问题在内核驱动。v3.1 补丁原地重写了去重检查：数据区出现魔数，或左右摇杆之间出现异常相等时，就丢弃该帧。
