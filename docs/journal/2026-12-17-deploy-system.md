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
旧的手工测试文件（`/data/local/tmp/tc_mcu_joystick_*.ko`、`dm.sh`、`dmesg_last`）还留在设备上，没删（等用户确认）。
