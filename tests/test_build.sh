#!/usr/bin/env bash
# shellcheck disable=SC2015  # 「A && ok || bad」：ok 恒返回 0，不会误走 bad
# 构建期测试：历史产物可复现、各种危险输入必须被拒绝、盖章确定性、仿真能抓到错误规则、profile 语法检查。
# 用法: tests/test_build.sh            （需要 clang / llvm-objdump / Unicorn：KONKR_UC_PY，见 docs/08）
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"; rm -f "$ROOT/profiles/_t_"*.conf' EXIT
KB="python3 -I $ROOT/tools/module/kmod_build.py"
MOD=$ROOT/kmods/tc_mcu_joystick
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ✓ %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  ✗ %s\n' "$1"; sed 's/^/      | /' "$T/out" | tail -15; }
sha() { sha256sum "$1" | cut -d' ' -f1; }
# expect <说明> <ok|fail:原因正则> <kmod_build 参数...>
#   fail 时要求：退出码非 0、不产生输出文件、并且输出里有指定原因（防止"因为别的原因失败"而误判通过）
expect() {
  local desc=$1 want=$2; shift 2; rm -f "$T/x.ko"
  $KB "$@" --out "$T/x.ko" > "$T/out" 2>&1; local rc=$?
  if [ "$want" = ok ]; then
    if [ $rc = 0 ] && [ -f "$T/x.ko" ]; then ok "$desc"; else bad "${desc}（应成功）"; fi
  elif [ $rc != 0 ] && [ ! -f "$T/x.ko" ] && grep -qE "${want#fail:}" "$T/out"; then ok "$desc"
  else bad "${desc}（应因「${want#fail:}」被拒绝且不写文件）"; fi
}
mkpatch() {   # mkpatch <模块目录> <关注点/版本> <START> <END> <一条汇编> [STANDALONE_SHA256]
  mkdir -p "$1/$2"
  printf '.text\ns:\n    %s\n' "$5" > "$1/$2/stub.s"
  printf 'STATUS=ok\nSTART=%s\nEND=%s\nSTUB=stub.s\nSTANDALONE_SHA256=%s\nTEST_RULE=none\n' "$3" "$4" "${6:-x}" > "$1/$2/patch.conf"
}

echo "构建期测试"
printf '\n[复现历史产物（--no-stamp）]\n'
for v in v1 v3 v3.1; do
  expect "ghostfix=$v 复现 STANDALONE_SHA256" ok --module "$MOD" --patch ghostfix=$v --no-stamp
  want=$(sed -n 's/^STANDALONE_SHA256=//p' "$MOD/ghostfix/$v/patch.conf")
  [ -f "$T/x.ko" ] && [ "$(sha "$T/x.ko")" = "$want" ] && ok "  └ sha256 == ${want:0:12}…" || bad "  └ sha256 应为 $want"
done
for pair in "v1:firmware/built/tc_mcu_joystick_v1.ko" "v3:firmware/built/tc_mcu_joystick_v3.ko" "v3.1:firmware/built/tc_mcu_joystick_v3.1.ko"; do
  v=${pair%%:*}; f=$ROOT/${pair#*:}; : > "$T/out"
  [ "$(sed -n 's/^STANDALONE_SHA256=//p' "$MOD/ghostfix/$v/patch.conf")" = "$(sha "$f")" ] \
    && ok "patch.conf($v) 与入库的历史产物 ${pair#*:} 一致" || bad "patch.conf($v) 与 ${pair#*:} 不一致"
done

printf '\n[多补丁叠加]\n'
expect "ghostfix=v3.1 + keepdev=v1 叠成一个 .ko" ok --module "$MOD" --patch ghostfix=v3.1 --patch keepdev=v1 --no-stamp
: > "$T/out"
[ "$(cmp -l "$ROOT/firmware/stock/vendor_dlkm/tc_mcu_joystick.ko" "$T/x.ko" | wc -l | tr -d ' ')" -gt 4 ] \
  && cmp -s <(dd if="$T/x.ko" bs=1 skip=$((0x45f4+0x167c)) count=4 2>/dev/null | xxd -p) <(echo 0e000014) \
  && ok "  └ 0x167c 是 b 0x16b4（0e000014）" || bad "  └ 0x167c 应为 b 0x16b4"

printf '\n[盖章]\n'
expect "ghostfix=v3.1 盖章构建" ok --module "$MOD" --patch ghostfix=v3.1 --json "$T/a.json"
cp "$T/x.ko" "$T/a.ko"
expect "再构建一次" ok --module "$MOD" --patch ghostfix=v3.1 --json "$T/b.json"
: > "$T/out"
cmp -s "$T/a.ko" "$T/x.ko" && ok "两次盖章构建逐字节相同" || bad "两次盖章构建不同"
python3 -I - "$T/a.json" "$(sed -n 's/^BASE_BUILDID=//p' "$MOD/module.conf")" > "$T/out" 2>&1 <<'EOF' && ok "build-id 已盖章且不等于原厂" || bad "build-id 检查"
import json, sys
r = json.load(open(sys.argv[1])); assert r['stamped'] and len(r['buildid']) == 40 and r['buildid'] != sys.argv[2], r
EOF

printf '\n[必须拒绝]\n'
expect "STATUS=crashed（v2-CRASHED）"                    "fail:STATUS=crashed" --module "$MOD" --patch ghostfix=v2-CRASHED
expect "同一关注点选两个版本"                           "fail:不止一个版本" --module "$MOD" --patch ghostfix=v3.1 --patch ghostfix=v3
expect "不存在的版本"                                   "fail:找不到" --module "$MOD" --patch ghostfix=v99
expect "补丁写法错误"                                   "fail:格式应为" --module "$MOD" --patch ghostfix

cp -R "$MOD" "$T/mod"
mkpatch "$T/mod" overlap/v1 0x1540 0x1544 "nop"
expect "区间与 ghostfix 重叠"                           "fail:区间重叠" --module "$T/mod" --patch ghostfix=v3.1 --patch overlap=v1
mkpatch "$T/mod" reloc/v1 0x38d4 0x38d8 "nop"
expect "补丁落在有重定位的区间（v2 死机的原因）"       "fail:检查3.*R_AARCH64" --module "$T/mod" --patch reloc=v1
mkpatch "$T/mod" badsha/v1 0x1540 0x1544 "cmp w8, #1" "0000000000000000000000000000000000000000000000000000000000000000"
expect "STANDALONE_SHA256 对不上（源码被改过）"        "fail:不可复现" --module "$T/mod" --patch badsha=v1
mkdir -p "$T/mod/ghostfix/v1-wrongrule"; cp "$MOD/ghostfix/v1/stub.s" "$T/mod/ghostfix/v1-wrongrule/"
sed -e 's/^TEST_RULE=.*/TEST_RULE=v3.1/' -e 's/^TEST_MAX_DEBUG_REJECT=.*//' "$MOD/ghostfix/v1/patch.conf" > "$T/mod/ghostfix/v1-wrongrule/patch.conf"
grep -q '^TEST_LOGS=' "$T/mod/ghostfix/v1-wrongrule/patch.conf" || sed -n 's/^TEST_LOGS=/TEST_LOGS=/p' "$MOD/ghostfix/v3.1/patch.conf" >> "$T/mod/ghostfix/v1-wrongrule/patch.conf"
expect "机器码与声明的规则不符 → Unicorn 仿真抓出 mismatch" "fail:MISMATCH" --module "$T/mod" --patch ghostfix=v1-wrongrule
sed -i.b 's/^BASE_SHA256=./BASE_SHA256=0/' "$T/mod/module.conf"
expect "仓库原厂基线 sha 与 module.conf 不符"            "fail:原厂基线 sha256 不符" --module "$T/mod" --patch ghostfix=v3.1

printf '\n[profile 语法]\n'
for case in "未知指令:frobnicate x" "kmod 缺补丁:kmod tc_mcu_joystick" "重复功能:feature example-noop
feature example-noop" "空 profile:# 只有注释"; do
  printf '%s\n' "${case#*:}" > "$ROOT/profiles/_t_bad.conf"
  python3 -I "$ROOT/tools/deploy/build_bundle.py" _t_bad --out-dir "$T/b" --tar-dir "$T" --skip-tests > "$T/out" 2>&1 \
    && bad "profile ${case%%:*} 应被拒绝" || ok "profile ${case%%:*} 被拒绝"
done

printf '\n结果: %d 通过, %d 失败\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
