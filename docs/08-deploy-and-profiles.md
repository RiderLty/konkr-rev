# 08 · 部署体系：kmods / features / profiles / bundle

> 目的：以后会给这台掌机加很多改动（多个内核补丁、多个运行期脚本），要能 **一条命令应用整套、重复执行无副作用、随时一键恢复原厂、出事有日志**，并且 **不装 KernelSU/Magisk 或任何 root 管理器**（root 来自厂商 `xsu` 后门，见 docs/01）。
>
> 2026-12-17 建立，同日在真机上完成全部验证（见文末「验证记录」）。

## 1. 核心概念：两个组合点

改动分两类，**组合的时机不同**：

| 类别 | 例子 | 在哪组合 | 为什么 |
|---|---|---|---|
| **内核模块补丁**（kmod patch） | ghostfix（幽灵键）、将来的 report-rate（1000Hz） | **构建期**：同一模块的多个补丁叠成**一个** `.ko` | 一个模块在内核里只能有一个实例，不能 insmod 两次。两个补丁都改 `tc_mcu_joystick` 就必须写进同一个文件 |
| **运行期功能**（feature） | 将来的风扇曲线、sysfs 调参、属性设置 | **应用期**：按 profile 顺序逐个 apply，逆序 revert | 彼此独立，各自有 apply/revert/status 脚本 |

**profile** = 「一组 kmod 补丁 + 一组 feature」的命名组合，比如 `daily`（日常稳定那套）、`selftest`（管线自检）。

**bundle** = 把一个 profile 构建出来的、可以原样推到设备上的目录：补丁 `.ko`（已叠加、已盖章）+ 钩子 + 功能脚本 + 设备端 `konkr.sh` + `manifest` + `SHA256SUMS`。

## 2. 仓库布局

```
kmods/<模块>/
  module.conf                 模块声明：原厂路径、仓库内原厂基线（sha256 + build-id）、钩子
  hooks.sh                    设备端钩子：kmod_pre_unload / kmod_post_load / kmod_verify / kmod_describe
  README.md
  <关注点>/                    一个关注点 = 一个独立问题（如 ghostfix）
    README.md                 该关注点的演进、各版本对比
    <版本>/                    v1、v3.1、v2-CRASHED …（失败版本保留并在目录名标注）
      patch.conf              STATUS / START / END / STUB / STANDALONE_SHA256 / TEST_RULE / TEST_LOGS …
      stub.s                  汇编桩（本地标签，跳回写成 s + (目标 - 起点)）
      README.md
features/<功能>/
  feature.conf  apply.sh  revert.sh  status.sh  README.md
profiles/<名字>.conf          kmod <模块> <关注点>=<版本> …  /  feature <功能>
tools/module/kmod_build.py    构建期组合（一个模块 + 若干补丁 → 一个 .ko）
tools/deploy/build_bundle.py  profile → bundle（确定性）
tools/deploy/deploy.sh        上位机：构建/解包 → 推送 → 校验 → 执行
tools/deploy/konkr.sh         设备端：status / check / apply / revert / log
.github/workflows/build.yml   CI：构建 + 复现校验 + 仿真回测 + 可复现性 + 发布
build/                        本地构建产物（gitignore，不入库）
```

### patch.conf 字段

| 字段 | 含义 |
|---|---|
| `STATUS` | `ok` / `superseded`（允许但警告）/ `crashed`（**拒绝构建**） |
| `START` `END` | 改动的 `.text` 区间 `[START, END)`。同一 `.ko` 里各补丁区间不得重叠（kmod_build 检查） |
| `STUB` | 汇编源文件名（默认 `stub.s`） |
| `STANDALONE_SHA256` | 该补丁「单独」打在原厂基线上、不盖章时的产物 sha256。每次构建都重新算一遍比对 → 保证源码没被悄悄改坏 |
| `TEST_RULE` | `emulate_readdata.py --rule` 的规则名；`none` 表示不跑仿真 |
| `TEST_LOGS` | 回测用的真实日志（必须是已入库的公开日志，CI 要用） |
| `TEST_MAX_DEBUG_REJECT` | `mcu_debug` 真实帧里允许拒绝的最大帧数（v3.1 = 2，正好是那 2 个幽灵帧） |

## 3. 构建期：kmod_build.py

```bash
python3 -I tools/module/kmod_build.py --module kmods/tc_mcu_joystick --patch ghostfix=v3.1 \
    [--patch report-rate=v1] --out /tmp/x.ko [--json r.json] [--no-stamp] [--skip-tests]
```

任何一步失败都不写输出：

1. 仓库里原厂基线 sha256 == `module.conf` 的 `BASE_SHA256`
2. 读每个 `patch.conf`：`crashed` 拒绝；同一关注点只能选一个版本；区间不重叠
3. **复现校验**：每个补丁单独打在基线上，sha256 必须 == `STANDALONE_SHA256`
4. 链式叠加，每一步都走 `build_patch.py` 的 5 项静态检查（含「区间内无重定位」——v2 死机的教训）
5. **盖章**：把 `.note.gnu.build-id` 改成 `sha1(本文件且 build-id 清零)[:20]`
6. 在**最终叠加产物**上跑 Unicorn 仿真回测（`mismatches=0`、不写内存、误杀数不超限）

### 为什么要盖章（build-id）

设备上 `/sys/module/<模块>/notes/.note.gnu.build-id` 对所有用户可读（36 字节：16 字节头 + 20 字节 id），**这是唯一能确认「内核里现在跑的是哪个 .ko」的途径**：

- `kptr_restrict=2`，读不到模块代码地址，没法直接比对内存里的指令
- 所有模块的 `taint` 都是 `O`，原厂也没有签名，taint 无法区分原厂和补丁版
- 内核不校验 build-id note，该段也没有重定位，改它不影响加载

原厂 build-id 是 `159e76b1…`。**2026-12-17 之前手工加载的 v1/v3/v3.1 没盖章，build-id 和原厂一样**——这是已知盲区，`konkr.sh revert --force` 可以强制重载原厂。从这套体系开始，所有构建都会盖章：ghostfix=v3.1 单独构建 → sha256 `b9aad68b…`，build-id `5b419631c8706a45bd0695536335afc97bb1ec17`。

## 4. 设备端：/data/local/tmp/konkr/

为什么放这里：`shell` 用户可写（adb push 不需要 root）、重启不丢、不属于任何 App（卸载 App 不受影响）、不碰任何系统分区。

```
/data/local/tmp/konkr/
  konkr.sh  manifest  SHA256SUMS  BUILDINFO.json      ← 部署时整体替换
  kmods/<模块>/<模块>.ko  kmods/<模块>/hooks.sh        ← 部署时整体替换
  features/<功能>/…                                    ← 部署时整体替换
  konkr.log  konkr.log.1                              ← 操作日志（256 KiB 轮转），部署不动
  state                                               ← 上次操作/结果/时间/boot_id，部署不动
  state.d/                                            ← 功能自己的状态，部署不动
  .lock/                                              ← 运行中才存在（boot_id + pid）
```

- **回滚用的「黄金副本」就是只读分区里的原厂模块** `/vendor_dlkm/lib/modules/tc_mcu_joystick.ko`。不需要在设备上另存备份，它不可能被我们写坏。
- 设备上**只放部署产物**，源码、历史版本、日志都留在仓库。
- `/data/local/tmp` 下其他东西（`dalvik-cache`、`droiddeck-reservations`、`dsh_audio_mute`、`touch_forwarder_arm64` 等）**不是我们的**，不要动。2026-12-17 之前手工测试留下的 `tc_mcu_joystick_*.ko`、`dm.sh`、`dmesg_last` 是我们的，可以删。

### konkr.sh 命令

```
sh /data/local/tmp/konkr/konkr.sh status            只读：运行中模块是谁（按 build-id）、功能状态、上次操作
sh /data/local/tmp/konkr/konkr.sh check             只读：apply 的全部前置检查
sh /data/local/tmp/konkr/konkr.sh apply             应用（可重入）
sh /data/local/tmp/konkr/konkr.sh revert [--force]  恢复原厂
sh /data/local/tmp/konkr/konkr.sh log [N]           最近 N 行日志
```

- 以 `shell` 身份执行即可，脚本发现自己不是 root 会 `exec /product/bin/xsu` 提权重跑自己。
- **以最后一行 `KONKR_RESULT=OK|FAIL` 为准**。经 xsu 提权后退出码不会传回来（xsu 总是返回 0，实测）。

### apply 的每一步

```
加锁（mkdir .lock；记录 boot_id+pid；上个开机周期的或进程已死的残留锁自动清理）
忽略 SIGHUP / SIGPIPE        ← adb 断线也要把流程跑完，绝不停在「已 rmmod、未 insmod」
对每个 kmod：
  precheck：补丁 .ko sha256 == manifest；原厂 .ko sha256 == manifest 基线（OTA 改过 → 拒绝）
  运行中 build-id == 目标？→ 跳过（不 rmmod、不灭屏、不断手柄）  ← 可重入的关键
  kmod_pre_unload（记住当前输入模式）→ rmmod → insmod
  kmod_post_load（WAKEUP → 灭屏 → 亮屏 → 恢复输入模式）
  核对 build-id == 目标；kmod_verify（输入模式已恢复、手柄输入设备已注册）
  任何一步失败 → 自动换回原厂（只读分区副本）并核对原厂 build-id
kmod 全部成功才按顺序 apply 各 feature（每个 feature 自身必须幂等）
写 state；结束行 KONKR_RESULT=OK|FAIL
```

`revert` 顺序相反：先逆序撤销 feature，再把模块换回原厂（原厂 build-id 已在跑则跳过；`--force` 强制重载）。

### 日志长什么样（konkr.log，真实片段）

```
2026-12-17 10:16:37 [apply] === apply  profile=selftest  bundle git=9c10c307a0df-dirty 构建于 2026-12-17 09:32:33
2026-12-17 10:16:37 [apply]   pid=30302 boot_id=… uptime=31013.68s kernel=6.6.82-android15-8-maybe-dirty-4k
2026-12-17 10:16:37 [apply]   tc_mcu_joystick: 补丁 .ko sha256 b9aad68b8cad ✓
2026-12-17 10:16:37 [apply]   tc_mcu_joystick: 原厂 /vendor_dlkm/lib/modules/tc_mcu_joystick.ko sha256 f18cf542f06a ✓
2026-12-17 10:16:37 [apply] · tc_mcu_joystick: 当前 原厂 build-id 159e76b11508 → 目标 [ghostfix=v3.1]（…）
2026-12-17 10:16:38 [apply]   rmmod tc_mcu_joystick ✓
2026-12-17 10:16:38 [apply]   insmod /data/local/tmp/konkr/kmods/tc_mcu_joystick/tc_mcu_joystick.ko ✓
2026-12-17 10:16:44 [apply]   post_load 完成：input_mode=dpad(1) id=4001:0428 debug=0
2026-12-17 10:16:44 [apply]   dmesg| [ 5686.013022] input: AYANEO Controller as /devices/virtual/input/input69
2026-12-17 10:16:44 [apply]   build-id 5b419631c870 ✓  kmod_verify ✓
2026-12-17 10:16:44 [apply] ✓ tc_mcu_joystick 已加载补丁版：input_mode=dpad(1) id=4001:0428 debug=0
2026-12-17 10:16:44 [apply] === 结束：OK，用时 7s
```

每次换模块后，从换之前的内核时间戳起的驱动相关 dmesg 行（`dmesg|` 前缀）都会写进日志。注意不能按「行数」截取：环形缓冲区满了以后行数不再增长，第一版就因此一行都没记下来。

## 5. 上位机：deploy.sh

```bash
tools/adb-connect.sh <端口>                         # 或 export KONKR_ADB=<IP>:<端口>
tools/deploy/deploy.sh daily@latest                 # ★正式用法：部署最新 Release（CI 测试 + 构建的产物）
tools/deploy/deploy.sh daily@v20261217-103000       # 部署指定 Release
tools/deploy/deploy.sh daily@latest check           # 只读预检：新 bundle 推到 stage 里检查，现役 bundle 不动
tools/deploy/deploy.sh daily                        # 开发调试：本机从源码构建后部署（依赖本地工具链）
tools/deploy/deploy.sh konkr-daily.tar.gz           # 部署一个本地 bundle 包
tools/deploy/deploy.sh status | log 80 | revert [--force]
```

**设备上正式使用的永远是 Release 产物**（用户 2026-12-17 定的规矩）：本地环境可能有未提交的改动、工具链不一样，CI 是唯一可信的构建源。本地构建只用来在发布前调试。Release 下载后缓存在 `build/releases/<标签>/`，并且会和 Release 的 `SHA256SUMS` 核对。

流程：取得 bundle（下载 Release 并核对 sha256 / 解包 tar 并按 SHA256SUMS 校验 / 本机构建）→ 设备忙则中止 → push 到 `/data/local/tmp/konkr.stage` → `sync` → **设备端逐文件 sha256 与本地比对**（v2 死机后发现没落盘的文件会半截变 0）→ 新 bundle 不再包含的旧模块/功能先用**旧** bundle 的 `konkr.sh forget <名字>` 撤销 → 替换程序文件（保留日志和状态）→ 后台开 root dmesg 采集（`logs/deploy/<时间>-<命令>.dmesg.log`，只留驱动和内核异常行，gitignore）→ 执行 → 输出追加到 `logs/module-swaps.log`。

adb 中途断开（换模块时会灭屏再亮屏，WiFi 偶尔会掉）：deploy.sh 发现没收到 `KONKR_RESULT` 时，会自动重连，等设备端锁释放后读 `state` 和 `konkr.log`，拿到真实结果。

**重启之后**：内核补丁全部失效（设备回到原厂），bundle 文件还在。执行 `tools/deploy/deploy.sh daily@latest`，或者在设备上执行 `sh /data/local/tmp/konkr/konkr.sh apply`，就会重新加载。`status` 会提示「上次操作发生在上一个开机周期」。

## 6. 构建可复现性与 CI/Release

**不用 CMake**：这里没有要编译的 C 代码，「构建」就是汇编几条指令、按字节写进原厂 `.ko`，再做检查和仿真。稳定性靠的是下面三件事：

1. **内容寻址**：每个补丁的 `STANDALONE_SHA256` 写在仓库里，每次构建都重新比对
2. **确定性**：`BUNDLE_TIME` 取 HEAD 的提交时间；tar 内文件排序，mtime、属主、权限固定；gzip 头不含文件名和时间。同一 commit 在任何机器上构建，tar.gz 都逐字节相同（本机两次构建已验证，CI 每次也会验证）
3. **CI**（`.github/workflows/build.yml`，Ubuntu + 上游 LLVM，和本机 Apple clang 是两套独立工具链）：shellcheck → **测试**（`tests/`：设备端 konkr.sh 逻辑 44 项，分别用 mksh 和 dash 跑；构建期 26 项）→ 构建全部 profile（复现校验 + 仿真回测）→ 再构建一次逐字节比对 → 上传 artifact。推 `v*` 标签时，以上全部通过后才发布到 GitHub Release
4. **测试**：见 `tests/README.md`。konkr.sh 的测试在模拟环境里跑真实脚本（假 sysfs、桩 insmod/rmmod），覆盖了 §9 真机验证的每一个场景。故意注入 bug 能被抓到（已验证）

### 发布流程（Agent 可以随时自行发布，不用问）

```bash
tools/deploy/release.sh                  # 检查（main、干净、已推送）→ 打 v<YYYYMMDD>-<HHMMSS> 标签 → 推送
                                         # → 等 CI（测试→构建→发布）→ 下载并核对 → build/releases/<标签>/
tools/deploy/release.sh --deploy daily   # 发布完直接部署（= deploy.sh daily@<新标签>）
```

CI 失败时不会生成 Release，标签保留作记录；修好以后重新发布一个新标签即可。

本地构建的 `BUNDLE_GIT` 在工作区有未提交改动时带 `-dirty`。`status` 能看到设备上跑的是哪个 commit。

## 7. 常见操作

### 给已有模块加一个新补丁（新关注点）

1. `kmods/<模块>/<关注点>/v1/`：写 `stub.s`、`patch.conf`（先不填 `STANDALONE_SHA256`）、`README.md`
2. 必要时在 `emulate_readdata.py` 加规则，或者为新位置写专用仿真器
3. `python3 -I tools/module/kmod_build.py --module kmods/<模块> --patch <关注点>=v1 --out /tmp/x.ko --no-stamp`，把输出的 sha256 填进 `STANDALONE_SHA256`，再构建一遍确认一致
4. 新建 `profiles/<实验名>.conf`（不要直接改 `daily`），`tests/run_all.sh` → 提交并 push → `deploy.sh <实验名> check`（本机预检）→ 告知用户风险 → `release.sh --deploy <实验名>`
5. 用户实际用过、确认稳定后，再把它加进 `daily`

### 改已有补丁

**不要改已发布版本目录里的 stub**（`STANDALONE_SHA256` 会对不上，构建直接失败——这是故意的）。新建 `v<N+1>/`，旧版本 `STATUS=superseded`。

### 新加一个运行期功能

复制 `features/example-noop/`，契约见 `features/README.md`：root 执行、cwd=功能目录、`$KONKR_DIR` 指向 `/data/local/tmp/konkr`；apply/revert **必须幂等**；status 只读、打印一行、生效返回 0。

### 新加一个模块

`kmods/<模块>/module.conf`（原厂基线先从设备拉到 `firmware/stock/` 并更新 `firmware/SHA256SUMS`）+ `hooks.sh`（换模块前后要做的事、怎么验证）。

## 8. 应急

- **最可靠的回滚**：重启。补丁只在内存里，重启必定加载原厂。
- `tools/deploy/deploy.sh revert`：经 bundle 恢复原厂。
- `tools/module/rollback.sh`：**不依赖 bundle** 的应急回滚（直接 rmmod + insmod 原厂）。
- 锁残留且确认没有正在进行的操作：`adb shell rm -r /data/local/tmp/konkr/.lock`（一般不用手动删，进程已死的锁会自动清理）。

## 9. 验证记录（2026-12-17，真机 192.168.x.x，uptime ≈ 31000s）

起始状态：设备上是 02:00 手工加载、没盖章的 v3.1（build-id 与原厂相同，被识别为「原厂」——即上面说的已知盲区）。

| # | 场景 | 结果 |
|---|---|---|
| 构建 | ghostfix v1 / v3 用 `--no-stamp` 构建 | 分别复现历史产物 `fdeeac5a…`、`7a3a61bb…` ✅ |
| 构建 | v2-CRASHED；两补丁区间重叠；补丁落在重定位区（0x38d4）；同一关注点选两个版本 | 全部拒绝，不写输出 ✅ |
| 构建 | `--all` 构建两次 | tar.gz 逐字节相同 ✅ |
| a | `deploy.sh selftest check`（现役 bundle 存在时） | 只在 stage 里检查；现役 bundle 不变，stage 已清理 ✅ |
| b | `deploy.sh selftest`（首次 apply） | 7s；build-id `5b419631…`、dpad(1)、AYANEO Controller 已注册、feature 标记已写 ✅ |
| c | 重新部署（konkr.sh 改了，.ko 没变）+ 设备上直接 apply ×3 | 全部「已是目标版本，跳过（未触碰模块）」；dmesg 里没有新的 probe ✅ |
| d | 两个 apply 同时执行 | 一个执行，另一个报「另一个 konkr.sh 正在执行」并 FAIL；没有残留锁 ✅ |
| e | `revert`，然后再 `revert` 一次 | 9s 恢复原厂；第二次两项都跳过 ✅ |
| f | manifest 原厂基线被篡改（模拟 OTA） | check / apply 都拒绝；模块未动；跳过 feature ✅ |
| g | `.ko` 后半截全是 0，但 manifest 的 sha 对得上 | insmod `Exec format error` → 自动回滚原厂 → 手柄正常；FAIL ✅ |
| h | `.ko` 正常但期望 build-id 错（加载后自检失败） | 检测到 build-id 不符 → 自动回滚原厂 → 手柄正常；FAIL ✅ |
| i | apply 进行到 2.5s 时杀掉上位机 adb 客户端 | 设备端照常跑完（8s），state=OK，日志完整 ✅ |
| j | 从 selftest 切到 daily（不再包含 example-noop） | 先用旧 bundle `forget example-noop` 撤销功能，再替换；模块已是目标版本 → 跳过 ✅ |
| k | `deploy.sh build/konkr-daily.tar.gz check`；篡改 tar 里的 manifest | 前者通过；后者在上位机就被 SHA256SUMS 拦下，什么都没推 ✅ |

### Release 流程真机验证（同日 10:45–11:06）

| # | 场景 | 结果 |
|---|---|---|
| l | `release.sh --deploy daily`：打标签 → CI（shellcheck、lint、konkr.sh 测试 mksh/dash 各 44 项、构建期 26 项、构建、可复现性）→ 发布 → 下载 → 与 Release 的 SHA256SUMS 核对 → 推送并逐文件校验 → apply | ✅ 全链路打通（`v20261217-110246`） |
| m | 用 `v20261217-105402` 做真机往返 | ❌→✅ **revert 和 apply 都因自检失败自动回滚到原厂**（保护按设计生效）。根因：hooks.sh 为迁就模拟环境加的 sed 规则在真机上把数字打印了两次。模拟环境改为按真机格式返回，先复现、再修复，见 journal |
| n | 用 `v20261217-110246` 做真机往返：apply（原厂→补丁）→ revert → apply → 再 apply | ✅ 每次换模块 9s；最后一次跳过 |

最终状态：设备上是 **profile `daily`（Release `v20261217-110246`，ghostfix=v3.1，build-id `5b419631…`）**，重启后需要重新 apply（`deploy.sh daily@latest`）。
