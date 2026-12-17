# CLAUDE.md — konkr-rev 工作约定（Agent 必读）

本仓库用于逆向/魔改用户的 **AYANEO KONKR Pocket FIT Elite** 安卓掌机（高通 SM8750 "sun"，Android 16，内核 6.6 GKI）。
用户中文交流；文档、提交说明、日志注释一律用中文（代码标识符/命令保持英文）。

## 0. 开工前

1. 读 `README.md` 的"当前状态"表，确认要做的事在哪个课题下。
2. 读对应 `docs/0x-*.md`。改内核模块之前 **必须** 完整读 `docs/05-kernel-module-hotpatch.md`。
3. 连接设备：`tools/adb-connect.sh <端口>`（端口每次重启都变，问用户要；也可先试 mDNS）。之后所有脚本从 `.device` 读地址。
4. 先 `tools/deploy/deploy.sh status` 看当前运行的模块是哪个版本（按 build-id 判断，见 docs/08）；`tools/status.sh` 看驱动细节。重启后一定是原厂。
5. 部署/应用改动一律走 `tools/deploy/deploy.sh <profile>@latest`（docs/08），不要再手工 rmmod/insmod。

## 1. 安全红线（违反过就出过事）

- **改 .ko 代码区前必须确认该区间没有重定位**（`llvm-objdump -r`）。v2 就是把桩写到了 `kbm_irq_handler`（有 10 条重定位），insmod 时被内核改成垃圾指令，结果整机死机重启。`tools/module/build_patch.py` 已经自动检查这一项，**不要绕过它手工拼字节**。
- **离线反汇编看着对不等于加载后对**：一定要用 `tools/module/emulate_readdata.py` 跑真实字节，并用日志里的真实帧回测，`mismatches=0` 才能上机。
- **上机前**：push → `sync` → 设备端 sha256 校验（`deploy.sh` 已内置：逐文件校验后才替换）。v2 死机后，设备上没落盘的 .ko 有一半变成了 0。
- **上机时**：先开 root dmesg 采集（`deploy.sh` 会自动开一路过滤后的；长时间观察用 `tools/capture/start-capture.sh`），出事才有证据。设备没有 pstore/ramoops，死机后内核 panic 信息拿不到。
- **任何会让手柄断开、设备重启、或改变系统状态的操作（insmod/rmmod、写 sysfs、改分区、装 App），执行前都要告诉用户并得到同意**。只读排查不需要问。
- **永远不要写 `/vendor_dlkm`、`/vendor`、`/system` 等分区，也不要刷机/改 boot 镜像**，除非用户明确要求并且已经讨论过回滚方案。目前所有补丁都只在内存中生效，重启就能恢复原厂，这是安全底线。
- `xsu` 是 root 后门：不要用它做与当前课题无关的事；不要用它关 SELinux、改 `/data/system` 等全局状态。
- 不要把用户的设备序列号、IP、账号信息发到任何外部服务。
- **本仓库是公开仓库**。提交前自查：不得入库 logcat 全量日志、dumpsys 快照/截图、`state.log`、未过滤的 dmesg、原始对话导出、内网 IP/序列号。新采集完成后先跑 `tools/capture/redact-logs.sh <会话名>` 生成 `*.mcu.log*` 再提交；规则见 `.gitignore` 与 `logs/README.md`。

## 2. 目录约定

| 放什么 | 放哪里 | 规则 |
|---|---|---|
| 从设备拉下的原厂文件 | `firmware/stock/<分区名>/` | 保持原名；更新 `firmware/SHA256SUMS` |
| 内核模块补丁 | `kmods/<模块>/<关注点>/<版本>/` | `patch.conf` + `stub.s` + `README.md`；`STANDALONE_SHA256` 必填。失败版本也保留，目录名加 `CRASHED`/`ABANDONED`、`STATUS=crashed`。**已发布版本的 stub 不许改，改就开新版本** |
| 模块声明/钩子 | `kmods/<模块>/module.conf`、`hooks.sh` | 原厂基线 sha256 + build-id；换模块前后的动作和验证 |
| 运行期功能 | `features/<功能>/` | apply/revert/status 必须幂等，契约见 `features/README.md` |
| 组合 | `profiles/<名字>.conf` | `daily` 只放确认稳定的；实验另建 profile |
| 构建产物 | `build/`（gitignore） | 由 `build_bundle.py` 确定性生成，不入库；发布版在 GitHub Release。`firmware/built/` 只存手工阶段的历史产物 |
| 采集日志 | `logs/<YYYY-MM-DD>-<课题>/` | 大文件（>5MB）gzip；`sync.txt` 记录时钟对齐 |
| 热替换记录 | `logs/module-swaps.log` | `deploy.sh`/`rollback.sh` 自动追加，别手改；设备端另有 `/data/local/tmp/konkr/konkr.log` |
| 结论文档 | `docs/NN-主题.md` | 新课题开新编号；结论写"证据在哪个文件/哪一行" |
| 工作日志 | `docs/journal/YYYY-MM-DD-课题.md` | 按时间线记录做了什么、为什么、结果；会话结束前补上 |
| 工具 | `tools/<类别>/` | 脚本开头写用法与前置条件；设备地址统一走 `tools/lib.sh` |
| 外部资料 | `third_party/` + `docs/references.md` | 记录来源 URL 与 commit |

- 本机临时目录 `~/projects/tmp/aya-diag/` 是第一次排查时的原始现场，内容已经全部归档到这里，**新工作不要再往那里写**。
- `.device` 文件（当前 ADB 地址）不要提交。
- **Release**：用户已授权 Agent 随时发布，不用再问。用 `tools/deploy/release.sh`（标签 `v<YYYYMMDD>-<HHMMSS>`）。**设备上正式使用的必须是 Release 产物**（`deploy.sh <profile>@latest`），不要依赖本地构建；本地构建（`deploy.sh <profile>`）只用于发布前调试。CI 里必须有测试：改了 konkr.sh/hooks/构建脚本/补丁要同步补 `tests/`，本机先跑 `tests/run_all.sh`。改了 konkr.sh/hooks.sh 的 Release 必须在真机上做一次真正的换模块往返（revert → apply），「跳过」不算验证；模拟环境要按真机格式返回数据，不要为了迁就模拟环境改生产代码（见 tests/README.md 教训）。

## 3. 标准工作流

### 排查类（只读）
`adb-connect` → `start-capture.sh <会话>` → 让用户复现 → `snap.sh` 抓快照 → `analysis/*.py` 分析 → 写 `docs/` + journal。

### 改内核模块类
1. 在 `docs/04` 和反汇编（`firmware/stock/vendor_dlkm/tc_mcu_joystick.disasm.txt`）里找到要改的位置，确认寄存器活跃性（哪些寄存器在出口处仍被使用）。
2. 在 `kmods/<模块>/<关注点>/<新版本>/` 写汇编桩和 `patch.conf`：使用本地标签（不要 `.global`），跳回模块地址写成 `s + (目标 - 起点)` 常量。
3. `kmod_build.py --no-stamp` 构建（内部走 `build_patch.py` 的 5 项检查），把 sha256 填进 `STANDALONE_SHA256`。
4. `emulate_readdata.py`（或针对新位置写的仿真器）跑日志真实帧、随机帧，`mismatches=0`、不写内存、callee-saved 寄存器不变。
5. 新建实验 profile，`deploy.sh <profile> check`；向用户说明改了什么、风险、回滚方法，**拿到同意后**再 `deploy.sh <profile>`。
6. 让用户实际使用，然后用 `classify_invalid.py` 看是否存在连续 run（即误杀）。
7. 稳定后加进 `profiles/daily.conf`，`tests/run_all.sh` 通过后提交，`tools/deploy/release.sh --deploy daily`；更新补丁 README、`docs/05`、README 状态表、journal。

## 4. 设备操作速查

```bash
tools/xsu.sh 'cmd'                          # root 执行（uid=0, context u:r:xsud:s0, SELinux permissive）
S=/sys/bus/spi/devices/spi0.0               # 手柄驱动 sysfs
tools/xsu.sh "cat $S/mcu_input_mode"        # 应为 input_mode=dpad(1)
tools/xsu.sh "echo 1 > $S/mcu_debug"        # 每帧打印 key/x/y/z/rz/trigger（活跃时 250 行/秒！用完立刻写 0）
tools/xsu.sh 'dmesg | grep mcu_joystick | tail'
```

- **时钟陷阱**：`dmesg`/`getevent` 用的是 CLOCK_MONOTONIC，不含休眠时间；`/proc/uptime` 含休眠时间。设备睡过一次后两者就不一致了，按时间过滤日志时要用 dmesg 自身的时间。
- 设备息屏一段时间后 WiFi 会休眠、ADB 会掉线，后台采集随之退出。这不是死机。判断标准：dmesg 最后几行是正常的 `Screen is off` → `suspend`；重连后 uptime 是连续的。
- 新加载的手柄驱动默认 `xpad(0)` 模式，并且要等一次亮屏事件才会初始化输入设备，所以需要执行 `input keyevent 26` 两次，再写 `mcu_input_mode=1`。`kmods/tc_mcu_joystick/hooks.sh` 已经处理了这一步。
- **息屏时驱动会注销手柄输入设备**（dmesg：`suspend with input mode 1` → `dpad deinitialized`；亮屏后重新注册，`input` 编号会 +2）。所以息屏时 `getevent` 看不到 `AYANEO Controller` 是正常的，判断手柄是否正常之前，先看 `dumpsys power | grep mWakefulness` 是否为 Awake。
- 经 xsu 执行时退出码传不回来（总是 0），脚本结果以输出为准（konkr.sh 的 `KONKR_RESULT=` 行）。
- 脚本里中文全角标点紧跟变量时要写 `${VAR}（`，否则 bash 会把多字节字符当成变量名的一部分。

## 5. 工具链（macOS 本机）

- `clang --target=aarch64-none-elf`（Xcode CLT）做 AArch64 汇编；`/Library/Developer/CommandLineTools/usr/bin/llvm-objdump`、`llvm-nm`。
- **AArch64 立即数坑**：`sub/add` 的立即数只能是 12 位，且移位只能是 `lsl #0` 或 `lsl #12`；逻辑指令（`tst/and/eor`）只接受 bitmask 立即数。汇编失败时先查这个。
- Unicorn：`python3 -m venv /tmp/uc-venv && /tmp/uc-venv/bin/pip install unicorn`。
- Python 读日志/下载数据时用 `python3 -I`。

## 6. 结束会话前

- 更新 `README.md` 状态表、相关 `docs/`、`docs/journal/`。
- 如果设备上留着补丁驱动，要在 README 状态里写明"当前设备上是 profile X（重启即恢复）"。
- 有新的长期事实（端口规律、新后门、新坑）时，同步更新 Claude 记忆 `~/.claude/projects/-Users-lty-projects/memory/ayaneo-joystick-ko-patch.md`（它指向本仓库）。
