#!/usr/bin/env bash
# shellcheck disable=SC2016  # check 的断言故意用单引号，延迟到 eval 时才展开
# 设备端 konkr.sh 的逻辑测试：在模拟环境里跑真实脚本，覆盖 docs/08 §9 真机验证过的全部场景（以及更多）。
#
# 用法: tests/test_konkr_sh.sh [被测 shell，默认 sh]      # CI 里分别用 mksh（Android 的 sh）和 dash 各跑一遍
#
# 模拟环境（全部在临时目录里，不需要 root，不碰真实系统）:
#   KONKR_T_MODULES  假 /proc/modules           KONKR_T_SYSMOD  假 /sys/module（含 build-id note，二进制格式与真机相同）
#   KONKR_T_BOOTID   假 boot_id                 KONKR_T_SPI     假手柄 sysfs（mcu_input_mode 等）
#   KONKR_T_ROOT=1   跳过 xsu 提权
#   PATH 前置的桩命令：insmod（按 .ko 的 sha256 查表得到 build-id，查不到就 Exec format error，跟内核一样拒绝）、
#   rmmod（可模拟"模块被占用"）、getevent（输入模式为 1 时列出 AYANEO Controller，可模拟"设备没注册"）、
#   input / dmesg / sleep（sleep 为空操作，测试不用等）。每次 insmod/rmmod 都记进 calls 文件，用来断言"有没有动模块"。
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SH=${1:-sh}
command -v "$SH" >/dev/null || { echo "找不到 shell: $SH"; exit 2; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
B=$T/konkr; M=tc_mcu_joystick
PASS=0; FAIL=0

PBID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1   # 补丁版 build-id
SBID=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb2   # 原厂 build-id
sha() { sha256sum "$1" | cut -d' ' -f1; }

# ---------- 搭模拟设备 ----------
mkdir -p "$T/bin" "$T/sys" "$T/spi" "$T/vendor" "$B/kmods/$M" "$B/features"
printf 'PATCHED-KO\n' > "$B/kmods/$M/$M.ko"
printf 'STOCK-KO\n'   > "$T/vendor/$M.ko"
cp "$ROOT/tools/deploy/konkr.sh" "$B/"
cp "$ROOT/kmods/$M/hooks.sh" "$B/kmods/$M/hooks.sh"
cp -R "$ROOT/features/example-noop" "$B/features/"
mkdir -p "$B/features/bad"
for s in revert status; do printf '#!/system/bin/sh\necho ok; exit 0\n' > "$B/features/bad/$s.sh"; done
printf '#!/system/bin/sh\necho "故意失败"; exit 3\n' > "$B/features/bad/apply.sh"
echo "$(sha "$B/kmods/$M/$M.ko") $PBID" >  "$T/kmap"
echo "$(sha "$T/vendor/$M.ko") $SBID"   >> "$T/kmap"
: > "$T/modules"; : > "$T/calls"; printf '[     1.000000] Booting Linux\n' > "$T/kmsg"
echo boot-1 > "$T/boot_id"
echo 4001:0428 > "$T/spi/mcu_input_id"; echo "debug=0" > "$T/spi/mcu_debug"

cat > "$B/manifest.good" <<EOF
PROFILE='test'
BUNDLE_GIT='t'
BUNDLE_TIME='t'
KMODS='$M'
FEATURES='example-noop'
KMOD_${M}_FILE='kmods/$M/$M.ko'
KMOD_${M}_SHA256=$(sha "$B/kmods/$M/$M.ko")
KMOD_${M}_BUILDID=$PBID
KMOD_${M}_STOCK='$T/vendor/$M.ko'
KMOD_${M}_STOCK_SHA256=$(sha "$T/vendor/$M.ko")
KMOD_${M}_STOCK_BUILDID=$SBID
KMOD_${M}_PATCHES='ghostfix=vT'
KMOD_${M}_HOOKS='kmods/$M/hooks.sh'
EOF

cat > "$T/bin/insmod" <<EOF
#!/usr/bin/env python3
import hashlib, os, sys
T = '$T'; ko = sys.argv[1]
open(T + '/calls', 'a').write('insmod ' + os.path.basename(ko) + '\n')
h = hashlib.sha256(open(ko, 'rb').read()).hexdigest()
m = dict(l.split() for l in open(T + '/kmap') if l.strip())
if h not in m:
    sys.stderr.write('insmod: failed to load %s: Exec format error\n' % ko); sys.exit(1)
if any(l.startswith('$M ') for l in open(T + '/modules')):
    sys.stderr.write('insmod: failed to load %s: File exists\n' % ko); sys.exit(1)
open(T + '/modules', 'a').write('$M 102400 0 - Live 0x0000000000000000 (O)\n')
d = T + '/sys/$M/notes'; os.makedirs(d, exist_ok=True)
open(d + '/.note.gnu.build-id', 'wb').write(b'\x04\x00\x00\x00\x14\x00\x00\x00\x03\x00\x00\x00GNU\x00' + bytes.fromhex(m[h]))
open(T + '/spi/mcu_input_mode', 'w').write('input_mode=xpad(0)\n')   # 真机：新加载的驱动默认 xpad
n = sum(1 for _ in open(T + '/kmsg')) + 1                             # 内核日志：时间戳递增
open(T + '/kmsg', 'a').write('[%6d.000000] mcu_joystick spi0.0: mcu_joystick_probe ok\n' % (100 + n))
EOF
cat > "$T/bin/rmmod" <<EOF
#!/bin/sh
echo "rmmod \$1" >> "$T/calls"
[ -f "$T/rmmod_busy" ] && { echo "rmmod: failed to unload \$1: Try again" >&2; exit 1; }
grep -q "^\$1 " "$T/modules" || { echo "rmmod: \$1 not loaded" >&2; exit 1; }
grep -v "^\$1 " "$T/modules" > "$T/modules.n"; mv "$T/modules.n" "$T/modules"; rm -rf "$T/sys/\$1"
EOF
cat > "$T/bin/getevent" <<EOF
#!/bin/sh
[ -f "$T/no_controller" ] && exit 0
grep -q '(1)' "$T/spi/mcu_input_mode" && echo '  name:     "AYANEO Controller"'
grep -q '(0)' "$T/spi/mcu_input_mode" && echo '  name:     "Microsoft X-Box 360 pad"'
exit 0
EOF
printf '#!/bin/sh\necho "input $*" >> "%s/calls"\n' "$T" > "$T/bin/input"
printf '#!/bin/sh\ncat "%s/kmsg"\n' "$T" > "$T/bin/dmesg"
# sleep 是空操作；顺带模拟真实 sysfs 的读回格式：hooks 往 mcu_input_mode 写裸数字后（紧接着就是 sleep），
# 内核读回来是 "input_mode=<名字>(N)"。2026-12-17 曾因为模拟环境里读回裸数字，漏掉了一个只在真机上出现的 bug。
cat > "$T/bin/sleep" <<EOF
#!/bin/sh
f="$T/spi/mcu_input_mode"
case "\$(cat "\$f")" in
  0) echo 'input_mode=xpad(0)' > "\$f";; 1) echo 'input_mode=dpad(1)' > "\$f";; 2) echo 'input_mode=kbm(2)' > "\$f";;
esac
exit 0
EOF
chmod +x "$T/bin/"*

export KONKR_T_ROOT=1 KONKR_T_MODULES=$T/modules KONKR_T_SYSMOD=$T/sys KONKR_T_BOOTID=$T/boot_id KONKR_T_SPI=$T/spi
export PATH="$T/bin:$PATH"

# ---------- 工具 ----------
run() { "$SH" "$B/konkr.sh" "$@" > "$T/out" 2>&1; RES=$(sed -n 's/^KONKR_RESULT=//p' "$T/out" | tail -1); }
loaded_bid() { [ -f "$T/sys/$M/notes/.note.gnu.build-id" ] && od -An -tx1 -v "$T/sys/$M/notes/.note.gnu.build-id" | tr -d ' \n' | cut -c33-72 || echo none; }
nswaps() { grep -cE '^(insmod|rmmod) ' "$T/calls"; }
ok()   { PASS=$((PASS+1)); printf '  ✓ %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  ✗ %s\n' "$1"; sed 's/^/      | /' "$T/out"; }
check() { if eval "$2"; then ok "$1"; else bad "$1  [条件: $2]"; fi; }
reset() {   # 回到「原厂已加载、dpad、无功能、无锁、manifest 正常」
  rm -f "$T/rmmod_busy" "$T/no_controller"; rm -rf "$B/.lock" "$B/state.d" "$B/state"
  : > "$T/modules"; rm -rf "$T/sys/$M"; echo boot-1 > "$T/boot_id"
  cp "$B/manifest.good" "$B/manifest"
  printf 'STOCK-KO\n' > "$T/vendor/$M.ko"; printf 'PATCHED-KO\n' > "$B/kmods/$M/$M.ko"
  "$T/bin/insmod" "$T/vendor/$M.ko"; echo 'input_mode=dpad(1)' > "$T/spi/mcu_input_mode"; : > "$T/calls"
}
section() { printf '\n[%s]\n' "$1"; }

echo "konkr.sh 逻辑测试（被测 shell: ${SH}）"

section "基本流程"
reset
run status;  check "status 识别原厂"              '[ "$RES" = OK ] && grep -q "原厂 build-id" "$T/out"'
run check;   check "check 通过且不动模块"          '[ "$RES" = OK ] && [ $(nswaps) = 0 ]'
run apply;   check "apply 换成补丁版"              '[ "$RES" = OK ] && [ "$(loaded_bid)" = $PBID ]'
check "apply 恢复了 dpad 模式"                     'grep -qx "input_mode=dpad(1)" "$T/spi/mcu_input_mode"'
check "apply 执行了亮屏序列（224/26/26）"          '[ "$(grep -c "^input keyevent" "$T/calls")" = 3 ]'
check "feature 已生效"                             '[ -f "$B/state.d/example-noop" ]'
check "state 记录 OK"                              'grep -q "^LAST_RESULT=OK" "$B/state"'
check "日志有开头、校验、结束行"                   'grep -q "=== apply" "$B/konkr.log" && grep -q "sha256 .* ✓" "$B/konkr.log" && grep -q "=== 结束：OK" "$B/konkr.log"'
check "日志记下了换模块后的 dmesg"                 'grep -q "dmesg| .*mcu_joystick_probe" "$B/konkr.log"'
run status;  check "status 识别补丁版 + 功能已生效" 'grep -q "补丁版 \[ghostfix=vT\]" "$T/out" && grep -q "example-noop: 已生效" "$T/out"'

section "可重入"
: > "$T/calls"; m0=$(cat "$B/state.d/example-noop")
for i in 1 2 3; do run apply; done
check "重复 apply ×3 全部 OK"                      '[ "$RES" = OK ]'
check "重复 apply 不碰模块、不碰屏幕"              '[ ! -s "$T/calls" ]'
check "重复 apply 提示跳过"                        'grep -q "已是目标版本.*跳过" "$T/out"'
check "功能标记未被改写（真幂等）"                 '[ "$(cat "$B/state.d/example-noop")" = "$m0" ]'
run revert;  check "revert 回原厂、撤销功能"       '[ "$RES" = OK ] && [ "$(loaded_bid)" = $SBID ] && [ ! -f "$B/state.d/example-noop" ]'
: > "$T/calls"
run revert;  check "再 revert：跳过且不碰模块"     '[ "$RES" = OK ] && [ ! -s "$T/calls" ]'
run revert --force; check "revert --force 强制重载原厂" '[ "$RES" = OK ] && grep -q "insmod $M.ko" "$T/calls" && [ "$(loaded_bid)" = $SBID ]'

section "前置检查拒绝（不能动模块）"
reset; sed -i.b "s/^KMOD_${M}_STOCK_SHA256=./KMOD_${M}_STOCK_SHA256=0/" "$B/manifest"
run check;   check "原厂 sha 不符（模拟 OTA）→ check FAIL" '[ "$RES" = FAIL ] && grep -q "系统更新过" "$T/out"'
run apply;   check "原厂 sha 不符 → apply FAIL 且没动模块" '[ "$RES" = FAIL ] && [ $(nswaps) = 0 ] && [ "$(loaded_bid)" = $SBID ]'
check "原厂 sha 不符 → 跳过功能"                    '[ ! -f "$B/state.d/example-noop" ]'
reset; printf 'TRUNCATED' > "$B/kmods/$M/$M.ko"
run apply;   check "补丁 .ko 损坏 → FAIL 且没动模块"   '[ "$RES" = FAIL ] && [ $(nswaps) = 0 ] && grep -q "校验失败" "$T/out"'
reset; mv "$B/manifest" "$B/manifest.x"
run apply;   check "没有 manifest → FAIL"             '[ "$RES" = FAIL ]'
mv "$B/manifest.x" "$B/manifest"

section "失败自动回滚原厂"
reset; head -c 4 /dev/zero > "$B/kmods/$M/$M.ko"; sed -i.b "s/^KMOD_${M}_SHA256=.*/KMOD_${M}_SHA256=$(sha "$B/kmods/$M/$M.ko")/" "$B/manifest"
run apply;   check "坏 .ko（sha 对得上）→ insmod 失败 → 回滚原厂" '[ "$RES" = FAIL ] && [ "$(loaded_bid)" = $SBID ] && grep -q "已回滚到原厂" "$T/out"'
check "回滚后手柄模式恢复"                          'grep -qx "input_mode=dpad(1)" "$T/spi/mcu_input_mode"'
check "失败时跳过功能"                              '[ ! -f "$B/state.d/example-noop" ]'
check "state 记录 FAIL"                             'grep -q "^LAST_RESULT=FAIL" "$B/state"'
reset; sed -i.b "s/^KMOD_${M}_BUILDID=.*/KMOD_${M}_BUILDID=$(printf 'c%.0s' $(seq 40))/" "$B/manifest"
run apply;   check "加载后 build-id 不符 → 回滚原厂"   '[ "$RES" = FAIL ] && [ "$(loaded_bid)" = $SBID ] && grep -q "加载后 build-id" "$T/out"'
reset; touch "$T/no_controller"
run apply;   check "手柄设备没注册（kmod_verify 失败）→ 回滚原厂" '[ "$RES" = FAIL ] && [ "$(loaded_bid)" = $SBID ] && grep -q "模块自检失败" "$T/out"'
reset; touch "$T/rmmod_busy"
run apply;   check "rmmod 失败（模块被占用）→ FAIL，不 insmod、原厂仍在" '[ "$RES" = FAIL ] && ! grep -q "^insmod" "$T/calls" && [ "$(loaded_bid)" = $SBID ]'

section "功能"
reset; sed -i.b "s/^FEATURES=.*/FEATURES='example-noop bad'/" "$B/manifest"
run apply;   check "某个功能 apply 失败 → FAIL，带上它的输出" '[ "$RES" = FAIL ] && grep -q "feature bad 应用失败: 故意失败" "$T/out"'
check "失败功能之前的功能照常生效"                 '[ -f "$B/state.d/example-noop" ]'
reset; run apply; : > "$T/calls"
run forget example-noop; check "forget 只撤销指定功能、不碰模块" '[ "$RES" = OK ] && [ ! -f "$B/state.d/example-noop" ] && [ ! -s "$T/calls" ] && [ "$(loaded_bid)" = $PBID ]'
run forget nothing;      check "forget 不存在的名字 → 无事可做" '[ "$RES" = OK ] && grep -q "无事可做" "$T/out"'
run forget $M;           check "forget 模块 → 恢复原厂"        '[ "$RES" = OK ] && [ "$(loaded_bid)" = $SBID ]'

section "锁"
reset; mkdir "$B/.lock"; echo boot-1 > "$B/.lock/boot_id"; echo $$ > "$B/.lock/pid"
run apply;   check "活着的进程持锁 → FAIL，不动模块"   '[ "$RES" = FAIL ] && [ $(nswaps) = 0 ] && grep -q "正在执行" "$T/out"'
check "别人的锁不会被删掉"                         '[ "$(cat "$B/.lock/pid")" = $$ ]'
check "拒绝原因记进了日志"                         'tail -n 3 "$B/konkr.log" | grep -q "正在执行"'
echo boot-0 > "$B/.lock/boot_id"
run apply;   check "上个开机周期的锁 → 清理后继续"      '[ "$RES" = OK ] && grep -q "上一个开机周期残留的锁" "$T/out"'
reset; mkdir "$B/.lock"; echo boot-1 > "$B/.lock/boot_id"; echo 2147480000 > "$B/.lock/pid"
run apply;   check "本次开机内已死进程的锁 → 清理后继续" '[ "$RES" = OK ] && grep -q "已退出进程留下的锁" "$T/out"'
check "结束后不留锁"                                '[ ! -d "$B/.lock" ]'

section "重启语义与日志"
echo boot-2 > "$T/boot_id"
run status;  check "换了 boot_id → status 提示上次操作是上个开机周期" 'grep -q "上一个开机周期" "$T/out"'
head -c 300000 /dev/zero | tr '\0' x > "$B/konkr.log"
run check;   check "日志超过 256KiB 自动轮转"        '[ -f "$B/konkr.log.1" ] && [ $(wc -c < "$B/konkr.log") -lt 10000 ]'
run log 5;   check "log 命令可用"                    '[ "$RES" = OK ]'
run bogus;   check "未知命令 → FAIL + 用法"           '[ "$RES" = FAIL ] && grep -q "用法" "$T/out"'

printf '\n结果: %d 通过, %d 失败（shell=%s）\n' "$PASS" "$FAIL" "$SH"
[ "$FAIL" = 0 ]
