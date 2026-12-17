# 2026-12-17 · 部署体系（kmods / features / profiles / bundle）

## 起因

幽灵键修好以后，用户计划给这台掌机继续加别的改动，于是提出三个问题：

1. 不装 KSU/Magisk 等 root 管理器，怎么管理脚本和内核修改？→ 不需要装：厂商 `xsu` 后门本身就提供 root；手动执行一次 apply 可以接受。
2. 以后功能多了，目录怎么组织、多个功能怎么一起应用、仓库怎么存？
3. 文件放在设备的哪里？

用户中途补充要求：是否该用 CMake，或者用 GitHub CI 构建、产物放 Release 来保证稳定性；脚本必须可重入（开机后执行多次没有副作用），并且有完善的日志。

## 决策

- **两个组合点**：同一内核模块的多个补丁在**构建期**叠成一个 .ko（模块在内核里只能有一个实例）；独立的运行期功能在**应用期**按顺序组合。profile 是它们的命名组合。
- 设备端只放部署产物，放在 `/data/local/tmp/konkr/`（shell 可写、重启不丢、不碰分区）。回滚用的黄金副本是只读分区里的原厂 .ko，设备上不需要另存备份。
- **不用 CMake**（没有要编译的东西）；用 **CI + 确定性构建 + 内容寻址**（每个补丁的 `STANDALONE_SHA256` 写在仓库里）保证稳定。打 `v*` 标签发布 Release。
- **build-id 盖章**：这是唯一能在设备上确认「运行中的是哪个 .ko」的途径（kptr_restrict=2；所有模块 taint 都是 `O`，没有签名可以区分）。没盖章的旧手工补丁 build-id 与原厂相同 → 已知盲区，提供 `revert --force`。

## 实施

- `patches/` → `kmods/tc_mcu_joystick/ghostfix/<版本>/`（git mv 保留历史）；每个版本补了 `patch.conf`。v1 的一次性 `patch_v1.py` 改写为 `stub.s`；v3 的 `.word 0` 占位符改写为 `b s + (0x15d8 - 0x14c8)`。两者用 `--no-stamp` 都逐字节复现了历史产物（`fdeeac5a…`、`7a3a61bb…`）。
- `tools/module/kmod_build.py`：多补丁叠加，包括复现校验、区间重叠检查、拒绝 crashed 版本、盖章、在最终产物上跑仿真回测。
- `tools/deploy/build_bundle.py`：profile → bundle，确定性（两次构建 tar.gz 逐字节相同）。
- `tools/deploy/konkr.sh`（设备端）、`tools/deploy/deploy.sh`（上位机）、`.github/workflows/build.yml`。
- 删除 `tools/module/swap-module.sh`；`rollback.sh` 保留作为不依赖 bundle 的应急手段（补上了 keyevent 224）。

## 真机验证中发现并修掉的问题

1. **bash + 中文全角括号**：`"$REMOTE（…"` 里 bash 把多字节字符当成变量名的一部分 → `REMOTE�: 未绑定的变量`。全部改成 `${VAR}（`，并写进 CLAUDE.md。
2. **dmesg 按行数截取失效**：环形缓冲区满了以后行数不增长，第一版 konkr.log 里一行内核日志都没记下来；`dmesg -w` 还会先吐整个缓冲区（第一次采集多了 276 行历史）。改为按内核时间戳截取。
3. **xsu 不传回退出码**：失败时 `sh konkr.sh apply; echo $?` 仍然是 0。约定以 `KONKR_RESULT=` 行为准（deploy.sh 本来就是这样解析的），已写进 docs/01、docs/08。
4. 锁冲突时拒绝的原因原来只打印到屏幕，没记日志 → 改走 `fail`。
5. hooks 的 `kmod_describe` 打印成了 `debug=debug=0`（sysfs 自带前缀）。

## 验证（详见 docs/08 §9）

构建期：复现、拒绝 crashed/重叠/重定位区/重复关注点、两次构建逐字节相同。
真机（10:15–10:20）：check 只读；首次 apply 7s；重复 apply ×4 全部跳过；并发 apply 被锁挡住；revert ×2；模拟 OTA 被拒绝；坏 .ko → 自动回滚；build-id 不符 → 自动回滚；杀掉 adb 后设备端照常跑完；selftest → daily 切换时用 forget 撤销旧功能；tar 被篡改在上位机就被拦下。

## 结束状态

设备上是 profile **daily**（ghostfix=v3.1 盖章版，build-id `5b419631…`），bundle 在 `/data/local/tmp/konkr/`。重启后执行 `tools/deploy/deploy.sh daily` 或 `sh /data/local/tmp/konkr/konkr.sh apply`。
旧的手工测试文件（`/data/local/tmp/tc_mcu_joystick_*.ko`、`dm.sh`、`dmesg_last`）11:10 经用户同意已删除；`/data/local/tmp` 下只剩 `konkr/` 和不属于我们的文件。

## 追加：Release 约定与自动化测试（同日 10:30 后）

用户定下的规矩：

1. Release 由 Agent 随时自行发布，标签用时间戳 → `v<YYYYMMDD>-<HHMMSS>`（CI 只认 `v*`）。
2. **设备上用的必须是 CI 构建并测试过的 Release 产物**，不要依赖本地环境：打标签 → 推送 → CI 构建 → 下载 → 部署。
3. CI 里一定要有测试。

实施：

- `tools/deploy/release.sh [--deploy <profile>]`：先检查（必须在 main、工作区干净、已推送），再打标签、推送，等 CI 跑完，下载产物并核对 SHA256SUMS，然后部署。
- `deploy.sh <profile>@latest|@<标签>`：下载 Release 资产，缓存到 `build/releases/<标签>/`，与 Release 的 SHA256SUMS 核对后部署。`deploy.sh <profile>`（本机构建）降级为调试用途。
- `tests/test_konkr_sh.sh`：在模拟环境（假 sysfs，桩 insmod/rmmod/getevent）里跑真实的 konkr.sh，共 44 项，覆盖上午真机验证的所有场景以及更多（rmmod 被占用、kmod_verify 失败、功能失败、死进程锁、跨开机提示、日志轮转）。CI 里分别用 mksh（Android 的 sh）和 dash 各跑一遍。为了能在模拟环境里跑，konkr.sh 加了 `KONKR_T_*` 注入点；hooks.sh 的模式比对改成同时兼容 `input_mode=dpad(1)` 和裸数字。真机上这些变量不设置，行为不变。
- `tests/test_build.sh`：构建期 26 项，每个「必须拒绝」的用例都要断言拒绝原因，防止因为别的原因失败而被误判为通过。
- 变异测试：往 konkr.sh 注入「去掉幂等跳过」，报 2 项失败；注入「去掉失败回滚」，报 4 项失败。证明测试确实在测东西。
- 写测试时又踩了一次「中文全角括号紧跟变量」的坑，以及模拟 dmesg 时间戳不递增的问题（导致「换模块后的内核日志」用例失败，是模拟环境的问题，不是 konkr.sh 的问题）。

## 追加：真机抓到模拟环境漏掉的 bug（10:57）

用第一个正式 Release（`v20261217-105402`）在真机上做 revert → apply 往返，**两次都因为自检失败而自动回滚到原厂**。日志显示 `模块自检失败：输入模式未恢复: input_mode=dpad(1)`，可模式明明已经是 1。

- 根因：为了让模拟环境（sysfs 读回裸数字 `1`）能通过测试，我在 hooks.sh 的 `kmod_verify` 里给 sed 加了第二条规则 `s/^\([0-9]\)$/\1/p`。真机读回的是 `input_mode=dpad(1)`：第一条规则把它改成 `1` 并打印，第二条规则又匹配这个 `1` 再打印一次，结果 `cur="1\n1"`。
- 失败保护按设计工作：两次都自动回滚到原厂，手柄始终可用，日志说明了原因。
- 修复：hooks.sh 只认真实格式（`sed … | head -n 1`）。**模拟环境改成按真机格式返回**：桩 `sleep` 紧跟在写模式之后执行，它把裸数字改写成 `input_mode=<名字>(N)`。先确认改好的模拟环境能复现这个 bug（apply 失败），再修 hooks.sh。
- 教训（已写进 tests/README.md）：**不要为了让模拟环境通过而改生产代码，要让模拟环境更像真机**；任何改动 konkr.sh/hooks.sh 的 Release，都要在真机上至少做一次真正的换模块往返，跳过不算。

## 结束状态（11:06）

用 Release `v20261217-110246` 完成真机往返（apply → revert → apply → 再 apply 跳过），全部 OK。设备上是 profile daily（ghostfix=v3.1，build-id `5b419631…`）。

额外观察：往返结束后，我又单独跑了一次 `getevent` 检查，计数为 0，查明是屏幕在 8512s 熄灭，驱动在 suspend 时注销了输入设备；亮屏后恢复为 1。这次灭屏发生在只跳过、没有执行任何 `input` 命令的那次 apply 之后，不是脚本触发的。这个现象已写进 CLAUDE.md 的速查。
