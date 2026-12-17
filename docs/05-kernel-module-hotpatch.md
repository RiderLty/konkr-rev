# 05 · 内核模块热补丁：方法、版本演进、死机复盘

## 原理

- `/vendor_dlkm` 是只读分区，我们**不修改它**。改好的 `.ko` 放在 `/data/local/tmp/`，用 xsu 执行 `rmmod tc_mcu_joystick && insmod <补丁.ko>` 替换内存中的模块。
- 能这样做的前提：`CONFIG_MODULE_UNLOAD=y`，没有强制签名，`modules_disabled=0`，xsud 有 `CAP_SYS_MODULE`，模块 `refcnt=0`。
- **重启后自动加载回原厂模块**，这是最终的回滚手段。`tools/module/rollback.sh` 可以不重启直接恢复。
- 加载未签名模块会给内核打上 taint（O 标记），不影响使用。

## 版本演进

| 版本 | 改动 | 规则（判定为坏帧 → `data invalid` 丢弃） | 结果 |
|---|---|---|---|
| 原厂 | — | 9 个字中任一非零值出现 ≥3 次 | 漏掉 key=0x454f（只出现 2 次）→ 幽灵键 |
| **v1** | 0x1540 `cmp w8,#2` → `#1`（文件偏移 0x5b34，`7100091f`→`7100051f`） | 任一非零值出现 ≥2 次 | ✅ 幽灵键归零（24 分钟实测）。❌ 误杀：两根摇杆同时推满 `0x7fff/0x8000`（441 次中有 230 次），key 恰好等于轴值（40 次）；曾经连续丢 54 帧（0.2s） |
| **v2** | 312 字节的桩写到 `kbm_irq_handler`@0x38b4，在 0x14c8 处 `b` 跳过去 | 数据区出现魔数，或 x/y/z/rz 两两相等（排除 0/0x7fff/0x8000） | 💥 **insmod 后几秒内整机死机重启**（根因见下） |
| **v3** | 31 条指令**原地**替换 0x14c8–0x1547 的原循环 | 同 v2（实现上把 0xffff 也当成可忽略值） | ✅ 稳定，幽灵键被拦。❌ 误杀：**右摇杆 45° 推满时 z=rz=0x5a81 是合法的**，被连续丢帧，整个手柄冻结（日志 620.38s 丢 12 帧、624.5s 丢约 20 帧） |
| **v3.1** ✅ 在用 | 32 条指令原地替换，拒绝时直接 `b.eq 0x15d8` | ① 6 个数据字中任一个等于 `0x4159/0x414e/0x454f`；② 左摇杆 x/y 与右摇杆 z/rz **跨摇杆**相等，且该值的 \|v\| ∉ {0, 0x7fff}，并且 \|v\| 不在 0x5a00–0x5aff（斜推满） | ✅ 实测：拦下 5 次魔数帧、4 次跨摇杆错位帧（其中 1 帧是两根摇杆同向推满导致的误杀，只丢 1 帧，4ms）；没有出现连续丢帧 |

各版本的源码、地址、sha256 见 `kmods/tc_mcu_joystick/ghostfix/*/`（`patch.conf` + `README.md`）。多补丁叠加、部署、回滚体系见 [docs/08](08-deploy-and-profiles.md)。

## v2 死机复盘（重要）

- **现象**：01:38:56 执行 swap，几秒后 ADB 断开，设备重启（`bootreason=reboot`，没有 pstore，所以没有 panic 日志）。
- **根因**：桩代码覆盖的 `kbm_irq_handler` 区间有 **10 条重定位**（ADRP/LDST/ADD/CALL26，见 docs/04）。`insmod` 时内核按重定位表把这些位置的立即数字段改写了，桩里的 `cmp/b.eq/ldrh` 等指令变成了乱码。CPU 在内核上下文执行到乱码时出错，导致死机。
- **为什么没发现**：验证时只用 `llvm-objdump` 反汇编**文件**，那时还没有施加重定位，所以看起来完全正确。
- **雪上加霜**：死机前刚 push 的 `.ko` 还没落盘，重启后有一半字节变成了 0。
- 另外：`poll_work` 在 kbm 模式下会直接调用 `kbm_irq_handler`（0xf00），所以就算重定位没问题，借用这个函数的空间本身也有隐患。
- **教训 → 规则**（已经写进 CLAUDE.md 和工具）：
  1. 只在**没有重定位**的区间打补丁（`build_patch.py` 检查 3/4/5）；最好就地替换要修改的那段逻辑，不要借用别的函数的空间。
  2. 桩自身不能产生重定位（检查 1）：标签不要 `.global`，跳转目标写成相对本地标签的常量。
  3. 用 Unicorn 执行**真实字节**，并用日志中的真实帧回测（`emulate_readdata.py`）。
  4. push 后 `sync` + sha256 校验；上机前开启 root dmesg 采集。

## v3 → v3.1：为什么同一根摇杆的重复不能拦

斜推满时 x≈y 或 z≈rz 是物理上正常的情况（圆形限位，0x5a81 ≈ 32767/√2）。单看一帧，没法区分"合法斜推"和"y 被复制成了 x"。原本可以利用上一帧做时间一致性判断，但被拒绝的帧不会更新结构体里保存的上一帧，这样会形成死锁（持续斜推时永远被拒）。补丁里又没有地方存原始数据的上一帧。所以 v3.1 放弃同摇杆检查，只保留**跨摇杆**检查，并排除斜推满的值。

剩余风险：两根摇杆**同时推满并保持在完全相同的方向上**，而且某个轴在 16 位精度下**每一帧都精确相等**时，会连续丢帧，手柄冻结在丢帧前的状态，直到不再相等。正上下左右和 45° 已经排除，实际游戏中几乎不会遇到。如果要彻底消除，可以再加一条"两个摇杆向量长度都 ≤ ~32767 时一律放行"（需要乘法，还要看 32 条指令的空间够不够；另一种做法是加长补丁区）。被丢的帧**不会**上报全零，只是保持上一帧状态。

## 标准流程（照做）

```bash
# 0. 连接 + 采集
tools/adb-connect.sh <端口>
tools/capture/start-capture.sh $(date +%F)-<课题>

# 1. 写 kmods/tc_mcu_joystick/<关注点>/<版本>/{stub.s,patch.conf}，构建（5 项静态检查 + 复现校验 + 仿真）
python3 -I tools/module/kmod_build.py --module kmods/tc_mcu_joystick --patch <关注点>=<版本> --no-stamp --out /tmp/<名字>.ko
#   首次构建把输出的 sha256 填进 patch.conf 的 STANDALONE_SHA256

# 2. 仿真回测（必须 mismatches=0）
/tmp/uc-venv/bin/python -I tools/module/emulate_readdata.py --ko /tmp/<名字>.ko --rule <v3|v3.1|新规则> \
  --log logs/2026-12-17-ghost-input/dmesg_stream.mcu.log.gz --log logs/2026-12-17-ghost-input/dmesg_v3.log --random 30000
#   重点看 "[mcu_debug 正常帧]" 那一行的 reject 数 = 真实帧里的误杀（v3.1 是 2，正好是 2 个幽灵帧）
#   新规则要先在 emulate_readdata.py 的 RULES 里加上 Python 参考实现

# 3. 新建 profiles/<实验名>.conf，预检；告诉用户风险和回滚方法，得到同意后部署：
tests/run_all.sh                          # 全部测试通过后提交并 push
tools/deploy/deploy.sh <实验名> check      # 本机构建，只读预检（可选）
tools/deploy/release.sh --deploy <实验名>  # 打标签 → CI 测试/构建/发布 → 部署 Release 产物（设备上只用 CI 产物）

# 4. 用户实际使用后：
python3 -I tools/analysis/classify_invalid.py logs/<会话>/dmesg.log --from <加载时的 dmesg 时间>
#   出现"连续>=3帧的run"就要警惕误杀；看 |L| |R| 判断真假（错位复制的值往往让向量长度明显超过 32767）

# 回滚
tools/deploy/deploy.sh revert   # 或重启；应急：tools/module/rollback.sh
```

## 开机自动加载（未做，见 docs/07）

现在重启后要执行一次 `tools/deploy/deploy.sh daily@latest`（或在设备上执行 `sh /data/local/tmp/konkr/konkr.sh apply`）。`konkr.sh apply` 可以重入，将来开机自启只需要调用它。

思路：利用开机后系统自己会调用 xsu，或者利用某个会自启的 App，在开机完成后执行 swap 流程。注意要等 `sys.boot_completed=1` 并且亮屏之后再操作，同时保留"insmod 失败就加载原厂模块"的回退。
