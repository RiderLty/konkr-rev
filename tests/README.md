# tests

| 脚本 | 测什么 | 需要 |
|---|---|---|
| `test_konkr_sh.sh [shell]` | 设备端 `konkr.sh` 的全部逻辑：apply/revert/check/status/forget、可重入（重复执行不碰模块）、前置检查拒绝（模拟 OTA、坏文件）、失败自动回滚（insmod 失败 / build-id 不符 / 手柄没注册）、rmmod 被占用、功能失败、锁（活锁、跨开机残留锁、死进程锁）、跨开机提示、日志轮转。44 项 | 任意 POSIX shell + python3 |
| `test_build.sh` | 构建期：v1/v3/v3.1 复现历史 sha256；盖章确定性；**必须拒绝**的情况（crashed 版本、重复关注点、区间重叠、重定位区、源码被改、机器码与规则不符被仿真抓出、原厂基线不符、profile 语法错）都要按**正确的原因**拒绝。26 项 | clang、llvm-objdump、Unicorn（`KONKR_UC_PY`） |
| `lint_shell.sh` | 仓库专属规则：`$VAR` 后紧跟中文/全角字符必须写成 `${VAR}`（bash 会把多字节字符并进变量名；当天踩了三次） | git |
| `run_all.sh` | 以上全部；设备端脚本用 mksh（Android 的 /system/bin/sh）和 dash 各跑一遍 | |

`test_konkr_sh.sh` 的模拟环境：用 `KONKR_T_*` 环境变量把 `/proc/modules`、`/sys/module`、`boot_id`、手柄 sysfs 指向临时目录，用桩命令替换 `insmod`/`rmmod`/`getevent`/`input`/`dmesg`/`sleep`。桩 `insmod` 按 .ko 的 sha256 查表得到 build-id，查不到就报 `Exec format error`（和内核一样），并写入与真机二进制格式相同的 build-id note。真机上这些变量都不设置，`konkr.sh` 的行为不变。

测试有没有真的在测：2026-12-17 往 konkr.sh 里故意注入两个 bug（去掉幂等跳过、去掉失败回滚），套件分别报 2 项和 4 项失败；恢复后全部通过。

改了 `konkr.sh`、`hooks.sh`、`kmod_build.py`、`build_bundle.py` 或者任何补丁，都先跑 `tests/run_all.sh`。新增场景时，先在真机上验证，再把它变成这里的一项测试。

## 教训（2026-12-17）

- **模拟环境必须按真机格式返回数据**，不要为了让模拟环境通过而改生产代码。曾经让 hooks.sh 同时兼容裸数字（模拟环境）和 `input_mode=dpad(1)`（真机），结果真机上同一个数字被打印两次，校验永远不通过。现在桩 `sleep` 会把写入的裸数字改写成真机的读回格式。
- 测试全绿 ≠ 真机没问题。konkr.sh / hooks.sh 有改动的 Release，必须在真机上做一次真正的换模块往返（`deploy.sh revert` → `deploy.sh daily@latest`）；「已是目标版本，跳过」不算验证。
