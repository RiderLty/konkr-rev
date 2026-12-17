#!/usr/bin/env bash
# deploy.sh —— 上位机一键部署：构建/解包 bundle → 推送 → 逐文件校验 → 在设备上执行 konkr.sh。
#
# 用法:
#   tools/deploy/deploy.sh <profile>@latest [apply|check]   # ★正式用法：部署最新 GitHub Release 里 CI 测试并构建的产物
#   tools/deploy/deploy.sh <profile>@<标签> [apply|check]   # 部署指定 Release（如 daily@v20261217-103000）
#   tools/deploy/deploy.sh <konkr-xxx.tar.gz> [apply|check] # 部署一个本地 bundle 包
#   tools/deploy/deploy.sh <profile> [apply|check]          # 开发调试：本机从源码构建后部署（依赖本地工具链）
#   tools/deploy/deploy.sh status                           # 设备上当前 bundle 的状态（只读）
#   tools/deploy/deploy.sh log [N]                          # 设备端操作日志最近 N 行
#   tools/deploy/deploy.sh revert [--force]                 # 恢复原厂
#
# 设备地址：$KONKR_ADB > 仓库根 .device（tools/adb-connect.sh 写入）。
#
# 流程（apply/check 时）:
#   1. 得到 bundle 目录：profile@标签 → 下载 Release 资产（缓存在 build/releases/<标签>/）并按 Release 的 SHA256SUMS 校验；
#      tar.gz → 解包并按包内 SHA256SUMS 校验；profile → 本机 build_bundle.py
#   2. 若设备上有正在进行的 konkr.sh 操作 → 中止
#   3. push 到 /data/local/tmp/konkr.stage → sync → 设备端逐文件 sha256 与本地比对（不一致 → 中止，设备不受影响）
#   4. 新 bundle 不再包含的旧模块/功能 → 先用旧 bundle 的 `konkr.sh forget <名字>` 撤销
#   5. 用 stage 替换 /data/local/tmp/konkr 的程序文件（保留 konkr.log / state / state.d），再次 sync
#   6. 后台开 root dmesg 采集（只留手柄驱动/内核异常行）→ logs/deploy/<时间>-<命令>.dmesg.log
#   7. adb shell sh konkr.sh <命令>（设备端自动经 xsu 提权）；输出同时追加到 logs/module-swaps.log
#   8. 若 adb 中途断开（换模块时灭屏→亮屏可能让 WiFi 掉线）：自动重连，读设备端 state/log 得到真实结果
# 退出码：0=KONKR_RESULT=OK，1=失败或无法确定
set -uo pipefail
source "$(dirname "$0")/../lib.sh"
REMOTE=/data/local/tmp/konkr
STAGE=/data/local/tmp/konkr.stage
SWAPLOG="$KONKR_ROOT/logs/module-swaps.log"
GH_REPO=${KONKR_GH_REPO:-RiderLty/konkr-rev}   # Release 所在仓库

usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
[ $# -ge 1 ] || usage
TARGET=$1; CMD=${2:-apply}

say() { printf '\033[1m[deploy]\033[0m %s\n' "$*"; }
die() { printf '\033[31m[deploy] ✗ %s\033[0m\n' "$*" >&2; exit 1; }
sha_local() { shasum -a 256 "$1" | cut -d' ' -f1; }
rsh() { adb -s "$D" shell "$@"; }   # 以 shell 用户执行

# ---------- 远端执行 konkr.sh，处理掉线 ----------
DMESG_PID=""
start_dmesg() {
  mkdir -p "$KONKR_ROOT/logs/deploy"
  DLOG="$KONKR_ROOT/logs/deploy/$(date +%Y%m%d-%H%M%S)-$1.dmesg.log"
  # 只要从现在起的新行：dmesg -w 会先吐整个环形缓冲区，按内核时间戳截掉
  local mark; mark=$(rsh "/product/bin/xsu 'dmesg | tail -n 1'" | tr -d '\r' | sed 's/^\[ *\([0-9.]*\)\].*/\1/')
  ( adb -s "$D" shell "/product/bin/xsu 'dmesg -w'" 2>/dev/null \
      | awk -v t="${mark:-0}" '{ s=$0; sub(/^\[ */,"",s); sub(/\].*/,"",s); if (s+0 > t+0) { print; fflush() } }' \
      | grep --line-buffered -iE 'mcu_joystick|tc_mcu|AYANEO|Oops|BUG:|Unable to handle|Internal error|Kernel panic' \
      > "$DLOG" ) &
  DMESG_PID=$!
  sleep 1
}
stop_dmesg() {
  [ -n "$DMESG_PID" ] || return 0
  sleep 1; pkill -P "$DMESG_PID" 2>/dev/null; kill "$DMESG_PID" 2>/dev/null; wait "$DMESG_PID" 2>/dev/null
  DMESG_PID=""
  say "内核日志（已过滤）: ${DLOG#"$KONKR_ROOT"/}（$(wc -l < "$DLOG" | tr -d ' ') 行）"
}
trap 'stop_dmesg' EXIT

run_remote() {   # $1=命令 [$2=参数]；返回 0/1
  local cmd=$1 arg=${2:-} out rc res
  local t0; t0=$(rsh "date +%s" | tr -d '\r')
  { echo; echo "=== $(date '+%F %T') deploy.sh $cmd $arg  device=adb  target=${TARGET}"; } >> "$SWAPLOG"
  out=$(rsh "sh $REMOTE/konkr.sh $cmd $arg" 2>&1 | tr -d '\r' | tee /dev/stderr); rc=$?
  printf '%s\n' "$out" >> "$SWAPLOG"
  res=$(printf '%s\n' "$out" | sed -n 's/^KONKR_RESULT=//p' | tail -1)
  if [ -z "$res" ]; then
    say "没收到 KONKR_RESULT（adb 断线？）。设备端忽略了 SIGHUP，会把流程跑完；等它结束再读结果…"
    local i st
    for i in $(seq 1 30); do
      sleep 3
      adb connect "$D" >/dev/null 2>&1
      st=$(rsh "[ -d $REMOTE/.lock ] && echo busy || cat $REMOTE/state" 2>/dev/null | tr -d '\r') || continue
      [ -n "$st" ] || continue
      [ "$st" = busy ] && continue
      break
    done
    say "设备端日志（最近 25 行）:"
    rsh "sh $REMOTE/konkr.sh log 25" 2>/dev/null | tr -d '\r' | grep -v '^KONKR_RESULT' | tee -a "$SWAPLOG"
    res=$(printf '%s\n' "${st:-}" | sed -n 's/^LAST_RESULT=//p')
    [ -n "$res" ] || die "无法确定结果，请手动 tools/deploy/deploy.sh status"
    echo "KONKR_RESULT=${res}（来自设备端 state）" | tee -a "$SWAPLOG"
  fi
  [ "$res" = OK ]
}

# ---------- 只针对现有 bundle 的命令 ----------
case "$TARGET" in
  status|log)
    rsh "[ -f $REMOTE/konkr.sh ]" || die "设备上还没有部署过 bundle（${REMOTE}）"
    rsh "sh $REMOTE/konkr.sh $TARGET ${2:-}" | tr -d '\r'; exit "${PIPESTATUS[0]}";;
  revert)
    rsh "[ -f $REMOTE/konkr.sh ]" || die "设备上还没有部署过 bundle（${REMOTE}）"
    start_dmesg revert; run_remote revert "${2:-}"; exit $?;;
esac

case "$CMD" in apply|check) ;; *) usage;; esac

# ---------- 1. 准备 bundle ----------
TMP=$(mktemp -d); trap 'stop_dmesg; rm -rf "$TMP"' EXIT
if [[ "$TARGET" == *@* ]]; then
  PROF=${TARGET%@*}; TAG=${TARGET#*@}
  command -v gh >/dev/null || die "需要 gh（GitHub CLI）来下载 Release"
  if [ "$TAG" = latest ]; then
    TAG=$(gh release view -R "$GH_REPO" --json tagName -q .tagName) || die "取不到最新 Release"
  fi
  REL="$KONKR_ROOT/build/releases/$TAG"; mkdir -p "$REL"
  if [ ! -f "$REL/konkr-$PROF.tar.gz" ] || [ ! -f "$REL/SHA256SUMS" ]; then
    say "下载 Release $TAG 的 konkr-$PROF.tar.gz …"
    gh release download "$TAG" -R "$GH_REPO" -D "$REL" --clobber -p "konkr-$PROF.tar.gz" -p SHA256SUMS \
      || die "下载失败（Release $TAG 里没有 profile ${PROF}？）"
  fi
  ( cd "$REL" && grep " konkr-$PROF.tar.gz\$" SHA256SUMS | sha256sum -c --quiet - ) \
    || die "konkr-$PROF.tar.gz 与 Release $TAG 的 SHA256SUMS 不符"
  say "Release ${TAG}：konkr-$PROF.tar.gz sha256 已与 Release 的 SHA256SUMS 核对一致"
  TARGET="$REL/konkr-$PROF.tar.gz"
fi
if [ -f "$TARGET" ] && [[ "$TARGET" == *.tar.gz ]]; then
  tar -xzf "$TARGET" -C "$TMP" || die "解包失败: $TARGET"
  BUNDLE="$TMP/konkr"
  [ -f "$BUNDLE/SHA256SUMS" ] || die "$TARGET 不是 konkr bundle（缺 SHA256SUMS）"
  ( cd "$BUNDLE" && shasum -a 256 -c --quiet SHA256SUMS ) || die "bundle 内文件与 SHA256SUMS 不符"
  say "使用现成 bundle: ${TARGET}（tar sha256 $(sha_local "$TARGET")）"
else
  [ -f "$KONKR_ROOT/profiles/$TARGET.conf" ] || die "找不到 profile: profiles/$TARGET.conf"
  say "从源码构建 profile ${TARGET}（开发调试用；正式部署请用 $TARGET@latest）…"
  python3 -I "$KONKR_ROOT/tools/deploy/build_bundle.py" "$TARGET" --out-dir "$TMP/konkr" --tar-dir "$TMP" \
    || die "构建失败（设备未受影响）"
  BUNDLE="$TMP/konkr"
fi
# shellcheck disable=SC1091
NEW_KMODS=$(. "$BUNDLE/manifest"; echo "$KMODS"); NEW_FEATURES=$(. "$BUNDLE/manifest"; echo "$FEATURES")

# ---------- 2. 设备忙？ ----------
adb -s "$D" get-state >/dev/null 2>&1 || die "连不上设备 ${D}（tools/adb-connect.sh <端口>）"
if rsh "[ -d $REMOTE/.lock ]"; then
  rsh "sh $REMOTE/konkr.sh status" >/dev/null 2>&1
  die "设备上有 konkr.sh 操作正在进行或残留锁（$REMOTE/.lock）。确认无进行中操作后可 adb shell rm -r $REMOTE/.lock"
fi

# ---------- 3. 推送到 stage 并逐文件校验 ----------
say "推送到 $STAGE …"
rsh "rm -rf $STAGE && mkdir -p $STAGE" || die "无法创建 $STAGE"
adb -s "$D" push "$BUNDLE/." "$STAGE/" >/dev/null || die "push 失败"
REMOTE_SUMS=$(rsh "sync; cd $STAGE && while read -r h f; do echo \"\$(sha256sum \"\$f\" | cut -d' ' -f1)  \$f\"; done < SHA256SUMS" | tr -d '\r')
if [ "$REMOTE_SUMS" != "$(cat "$BUNDLE/SHA256SUMS")" ]; then
  diff <(cat "$BUNDLE/SHA256SUMS") <(printf '%s\n' "$REMOTE_SUMS") >&2
  die "设备端文件校验失败（未替换任何东西）"
fi
say "设备端 $(wc -l < "$BUNDLE/SHA256SUMS" | tr -d ' ') 个文件 sha256 全部与本地一致"

# ---------- 4. 撤销新 bundle 不再包含的东西 ----------
if rsh "[ -f $REMOTE/manifest ]"; then
  OLD=$(rsh ". $REMOTE/manifest; echo \"\$KMODS|\$FEATURES\"" | tr -d '\r')
  for x in ${OLD#*|}; do
    case " $NEW_FEATURES " in *" $x "*) ;; *)
      say "新 bundle 不含功能 $x → 先用旧 bundle 撤销它"
      [ "$CMD" = check ] && { say "（check 模式：仅提示，不执行）"; continue; }
      run_remote forget "$x" || die "撤销旧功能 $x 失败，已中止（未替换 bundle）";;
    esac
  done
  for x in ${OLD%|*}; do
    case " $NEW_KMODS " in *" $x "*) ;; *)
      say "新 bundle 不含模块 $x → 先恢复原厂"
      [ "$CMD" = check ] && { say "（check 模式：仅提示，不执行）"; continue; }
      start_dmesg "forget-$x"; run_remote forget "$x" || die "恢复 $x 原厂失败，已中止"; stop_dmesg;;
    esac
  done
fi

# ---------- 5. 用 stage 替换程序文件（保留日志与状态） ----------
if [ "$CMD" = check ] && rsh "[ -f $REMOTE/manifest ]"; then
  # check 不替换设备上的现役 bundle：直接在 stage 里跑只读检查
  say "check：在 $STAGE 上做只读检查（现役 bundle 保持不变）"
  out=$(rsh "sh $STAGE/konkr.sh check" | tr -d '\r'); echo "$out"
  rsh "rm -rf $STAGE"
  [[ "$out" == *KONKR_RESULT=OK* ]]; exit $?
fi
rsh "mkdir -p $REMOTE && cd $REMOTE && rm -rf konkr.sh manifest SHA256SUMS BUILDINFO.json kmods features \
     && cp -R $STAGE/. $REMOTE/ && rm -rf $STAGE && sync" || die "替换 $REMOTE 失败"
say "已部署到 ${REMOTE}（profile $(. "$BUNDLE/manifest"; echo "$PROFILE")，git $(. "$BUNDLE/manifest"; echo "$BUNDLE_GIT")）"

# ---------- 6-8. 执行 ----------
[ "$CMD" = apply ] && start_dmesg apply
run_remote "$CMD"; rc=$?
stop_dmesg
exit $rc
