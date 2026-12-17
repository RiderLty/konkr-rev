#!/system/bin/sh
# konkr.sh —— 设备端自包含应用脚本。由 tools/deploy/deploy.sh 连同 bundle 一起推到 /data/local/tmp/konkr/。
#
# 用法（在设备上，adb shell 即可，非 root 会经厂商 xsu 自动提权）:
#   sh /data/local/tmp/konkr/konkr.sh status            # 只读：运行中模块的真实版本、各功能状态、上次操作
#   sh /data/local/tmp/konkr/konkr.sh check             # 只读：apply 的全部前置检查，不改任何东西
#   sh /data/local/tmp/konkr/konkr.sh apply             # 应用 manifest 描述的 profile（可重入、幂等）
#   sh /data/local/tmp/konkr/konkr.sh revert [--force]  # 恢复原厂（功能逆序撤销 → 模块换回只读分区里的原厂 .ko）
#   sh /data/local/tmp/konkr/konkr.sh log [N]           # 看最近 N 行操作日志（默认 60）
# 输出最后一行固定为 KONKR_RESULT=OK|FAIL，供上位机解析；退出码 0/1 同义。
#
# 可重入保证（开机后执行任意多次都没有副作用）:
#   - 内核模块：运行中模块的 build-id 已等于目标 → 跳过，不 rmmod、不碰屏幕、不断开手柄
#   - 功能：每个 feature 的 apply/revert 自身必须幂等（见 features/README.md）
#   - 锁：同一时刻只允许一个 apply/revert；锁里记 boot_id+pid，重启残留或进程已死的锁自动失效
#   - 换模块期间忽略 SIGHUP/SIGPIPE：adb 断线（灭屏→亮屏时 WiFi 可能掉）也会把整个换装流程跑完，
#     不会停在"已 rmmod、未 insmod"的半截状态；结果事后用 status / log 查
#
# 安全（详见 docs/08-deploy-and-profiles.md）:
#   - 动手前：补丁 .ko sha256 == manifest；设备原厂 .ko sha256 == manifest 基线（OTA 改过驱动 → 拒绝）
#   - 换完核对 build-id + 模块钩子 kmod_verify；任何一步失败 → 自动换回原厂（只读分区副本，不会坏）
#   - 已知盲区：没盖章的旧手工补丁（2026-12-17 之前的 v1/v3/v3.1）build-id 与原厂相同，会被认成"原厂"；
#     revert 时用 --force 强制重新加载原厂即可

DIR=$(cd "$(dirname "$0")" && pwd)
CMD=${1:-status}
OPT=$2

# 测试注入点：tests/test_konkr_sh.sh 在 CI 的模拟环境里跑本脚本时设置；真机上这些变量都不设，取默认值。
P_MODULES=${KONKR_T_MODULES:-/proc/modules}
P_SYSMOD=${KONKR_T_SYSMOD:-/sys/module}
P_BOOTID=${KONKR_T_BOOTID:-/proc/sys/kernel/random/boot_id}

if [ "$(id -u)" != 0 ] && [ -z "$KONKR_T_ROOT" ]; then
  exec /product/bin/xsu "sh $DIR/konkr.sh $CMD $OPT"
fi

LOG=$DIR/konkr.log
LOG_MAX=262144           # 256 KiB 轮转一次，保留 konkr.log.1
BOOT_ID=$(cat "$P_BOOTID" 2>/dev/null)
RESULT=OK
T0=$(date +%s)

case "$CMD" in apply|revert|check|forget) WRITES_LOG=1;; *) WRITES_LOG=0;; esac

if [ "$WRITES_LOG" = 1 ] && [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt $LOG_MAX ]; then
  mv -f "$LOG" "$LOG.1"
fi

ts()   { date '+%F %T'; }
log()  { echo "$*"; [ "$WRITES_LOG" = 1 ] && echo "$(ts) [$CMD] $*" >> "$LOG"; }
logq() { [ "$WRITES_LOG" = 1 ] && echo "$(ts) [$CMD]   $*" >> "$LOG"; }   # 只进日志不刷屏的细节
fail() { log "✗ $*"; RESULT=FAIL; }
finish() {
  [ "$WRITES_LOG" = 1 ] && log "=== 结束：${RESULT}，用时 $(( $(date +%s) - T0 ))s"
  chown 2000:2000 "$LOG" "$LOG.1" "$DIR/state" 2>/dev/null; chown -R 2000:2000 "$DIR/state.d" 2>/dev/null
  [ -d "$DIR/.lock" ] && [ "$(cat "$DIR/.lock/pid" 2>/dev/null)" = "$$" ] && rm -rf "$DIR/.lock"
  echo "KONKR_RESULT=$RESULT"
  [ "$RESULT" = OK ]; exit $?
}

if [ "$CMD" = log ]; then tail -n "${OPT:-60}" "$LOG" 2>/dev/null; echo "KONKR_RESULT=OK"; exit 0; fi

[ -f "$DIR/manifest" ] || { echo "找不到 $DIR/manifest（还没部署过 bundle？）"; RESULT=FAIL; finish; }
. "$DIR/manifest"

getv()       { eval "echo \"\${KMOD_${1}_${2}}\""; }
sha()        { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }
short()      { echo "$1" | cut -c1-12; }
loaded()     { grep -q "^$1 " "$P_MODULES"; }
loaded_bid() {
  f=$P_SYSMOD/$1/notes/.note.gnu.build-id
  if [ -r "$f" ]; then od -An -tx1 -v "$f" | tr -d ' \n' | cut -c33-72; else echo none; fi
}
load_hooks() {
  kmod_pre_unload() { :; }; kmod_post_load() { :; }; kmod_verify() { :; }; kmod_describe() { :; }
  h=$(getv "$1" HOOKS); [ -n "$h" ] && [ -f "$DIR/$h" ] && . "$DIR/$h"
}
classify() {   # $1=模块 → 一句话说明运行中的是谁
  b=$(loaded_bid "$1")
  if   [ "$b" = "$(getv "$1" BUILDID)" ];       then echo "补丁版 [$(getv "$1" PATCHES)] build-id $(short "$b")"
  elif [ "$b" = "$(getv "$1" STOCK_BUILDID)" ]; then echo "原厂 build-id $(short "$b")"
  elif [ "$b" = none ];                         then echo "未加载！"
  else echo "其他版本 build-id $(short "$b")（不是当前 bundle 构建的）"; fi
}
# 以内核时间戳为界（环形缓冲区满了以后行数不再增长，不能按行数截）
dmesg_mark() { dmesg 2>/dev/null | tail -n 1 | sed 's/^\[ *\([0-9.]*\)\].*/\1/'; }
dmesg_since() {   # $1=dmesg_mark 的时间戳 → 把之后与模块相关的内核日志写进 konkr.log
  dmesg 2>/dev/null | awk -v t="${1:-0}" '{ s=$0; sub(/^\[ */,"",s); sub(/\].*/,"",s); if (s+0 > t+0) print }' \
    | grep -iE "mcu_joystick|tc_mcu|AYANEO|Oops|BUG:|Unable to handle|Internal error|module" \
    | tail -n 40 | while IFS= read -r l; do logq "dmesg| $l"; done
}

lock() {
  if ! mkdir "$DIR/.lock" 2>/dev/null; then
    if [ "$(cat "$DIR/.lock/boot_id" 2>/dev/null)" != "$BOOT_ID" ]; then
      rm -rf "$DIR/.lock"; mkdir "$DIR/.lock" || { echo "无法加锁"; RESULT=FAIL; finish; }
      log "清理了上一个开机周期残留的锁"
    elif ! kill -0 "$(cat "$DIR/.lock/pid" 2>/dev/null)" 2>/dev/null; then
      rm -rf "$DIR/.lock"; mkdir "$DIR/.lock" || { echo "无法加锁"; RESULT=FAIL; finish; }
      log "清理了本次开机内已退出进程留下的锁"
    else
      fail "另一个 konkr.sh（pid $(cat "$DIR/.lock/pid")）正在执行，本次未做任何事，稍后再试"; finish
    fi
  fi
  echo "$BOOT_ID" > "$DIR/.lock/boot_id"; echo $$ > "$DIR/.lock/pid"
  # 从这里起不能被半路打断：adb 掉线 → SIGHUP；stdout 管道断 → SIGPIPE。都忽略，日志照写。
  trap '' HUP PIPE
}

header() {
  log "=== $CMD${OPT:+ $OPT}  profile=$PROFILE  bundle git=$BUNDLE_GIT 构建于 $BUNDLE_TIME"
  logq "pid=$$ boot_id=$BOOT_ID uptime=$(cut -d' ' -f1 /proc/uptime 2>/dev/null)s kernel=$(uname -r)"
}

precheck() {   # $1=模块；只读。返回 0=可以动手
  m=$1; ok=0
  f="$DIR/$(getv "$m" FILE)"
  if [ "$(sha "$f")" = "$(getv "$m" SHA256)" ]; then logq "$m: 补丁 .ko sha256 $(short "$(getv "$m" SHA256)") ✓"
  else fail "$m: 补丁 .ko 校验失败（$f 损坏或缺失）"; ok=1; fi
  st=$(getv "$m" STOCK)
  if [ "$(sha "$st")" = "$(getv "$m" STOCK_SHA256)" ]; then logq "$m: 原厂 $st sha256 $(short "$(getv "$m" STOCK_SHA256)") ✓"
  else fail "$m: 原厂驱动 $st 的 sha256 与构建基线不符——系统更新过？补丁地址已失效，拒绝加载"; ok=1; fi
  return $ok
}

# 把模块 $1 换成 $2（.ko 路径），期望 build-id $3。返回 0=成功 1=失败(需回滚) 2=没动(rmmod 失败)
swap_to() {
  m=$1; ko=$2; want=$3
  mark=$(dmesg_mark)
  kmod_pre_unload
  if loaded "$m"; then
    if ! out=$(rmmod "$m" 2>&1); then log "  rmmod $m 失败（${out}）——模块被占用？未做任何改动"; return 2; fi
    logq "rmmod $m ✓"
  fi
  if ! out=$(insmod "$ko" 2>&1); then log "  insmod $ko 失败：$out"; dmesg_since "$mark"; return 1; fi
  logq "insmod $ko ✓"
  kmod_post_load; logq "post_load 完成：$(kmod_describe)"
  dmesg_since "$mark"
  now=$(loaded_bid "$m")
  [ "$now" = "$want" ] || { log "  加载后 build-id=${now}，预期 $want"; return 1; }
  if ! v=$(kmod_verify 2>&1); then log "  模块自检失败：$v"; return 1; fi
  logq "build-id $(short "$now") ✓  kmod_verify ✓"
  return 0
}

rollback_stock() {
  m=$1; log "→ 回滚：换回原厂 $(getv "$m" STOCK)"
  mark=$(dmesg_mark)
  rmmod "$m" 2>/dev/null
  if out=$(insmod "$(getv "$m" STOCK)" 2>&1); then
    kmod_post_load; dmesg_since "$mark"
    if [ "$(loaded_bid "$m")" = "$(getv "$m" STOCK_BUILDID)" ]; then log "  已回滚到原厂：$(kmod_describe)"; return 0; fi
  else
    logq "insmod 原厂失败：$out"
  fi
  log "  !!! 回滚也失败了——请重启设备（重启必定加载原厂驱动）"; return 1
}

apply_kmod() {
  m=$1; load_hooks "$m"
  precheck "$m" || return 1
  want=$(getv "$m" BUILDID)
  if [ "$(loaded_bid "$m")" = "$want" ]; then
    log "· $m 已是目标版本 [$(getv "$m" PATCHES)] build-id $(short "$want")，跳过（未触碰模块）"; return 0
  fi
  log "· $m: 当前 $(classify "$m") → 目标 [$(getv "$m" PATCHES)]（手柄断开约 6 秒，屏幕灭一下再亮）"
  swap_to "$m" "$DIR/$(getv "$m" FILE)" "$want"; rc=$?
  case $rc in
    0) log "✓ $m 已加载补丁版：$(kmod_describe)";;
    2) fail "$m 未改动";;
    *) fail "$m 加载补丁版失败"; rollback_stock "$m";;
  esac
}

revert_kmod() {
  m=$1; load_hooks "$m"
  sb=$(getv "$m" STOCK_BUILDID)
  if [ "$(loaded_bid "$m")" = "$sb" ] && [ "$OPT" != --force ]; then
    log "· $m 已是原厂 build-id，跳过（若怀疑是没盖章的旧手工补丁，用 revert --force）"; return 0
  fi
  log "· $m: 当前 $(classify "$m") → 原厂"
  swap_to "$m" "$(getv "$m" STOCK)" "$sb"; rc=$?
  case $rc in
    0) log "✓ $m 已恢复原厂：$(kmod_describe)";;
    2) fail "$m 未改动";;
    *) fail "$m 恢复原厂失败"; rollback_stock "$m";;
  esac
}

run_feature() {   # $1=功能 $2=apply|revert|status
  ( cd "$DIR/features/$1" && KONKR_DIR=$DIR sh "./$2.sh" ) 2>&1
}

write_state() {
  { echo "LAST_ACTION='$CMD${OPT:+ $OPT}'"; echo "LAST_RESULT=$RESULT"; echo "LAST_TIME='$(ts)'"
    echo "BOOT_ID=$BOOT_ID"; echo "PROFILE=$PROFILE"; echo "BUNDLE_GIT=$BUNDLE_GIT"; } > "$DIR/state"
}

case "$CMD" in
  status)
    echo "bundle: profile=$PROFILE  git=$BUNDLE_GIT  构建于 $BUNDLE_TIME"
    for m in $KMODS; do load_hooks "$m"; echo "[kmod]    $m: $(classify "$m")"; echo "          $(kmod_describe)"; done
    for f in $FEATURES; do s=$(run_feature "$f" status); echo "[feature] $f: $s"; done
    if [ -f "$DIR/state" ]; then
      ( . "$DIR/state"
        note=""; [ "$BOOT_ID" != "$(cat "$P_BOOTID")" ] && note="（上一个开机周期的事；重启后内核补丁已失效，需要重新 apply）"
        echo "上次操作: $LAST_ACTION → $LAST_RESULT @ $LAST_TIME $note" )
    else
      echo "上次操作: （无）"
    fi
    finish;;
  check)
    header
    for m in $KMODS; do load_hooks "$m"; precheck "$m" && log "✓ $m 前置检查通过；当前运行：$(classify "$m")"; done
    for f in $FEATURES; do
      for s in apply revert status; do [ -f "$DIR/features/$f/$s.sh" ] || fail "功能 $f 缺少 $s.sh"; done
    done
    [ "$RESULT" = OK ] && log "✓ 全部前置检查通过（未改动任何东西）"
    finish;;
  apply)
    lock; header
    for m in $KMODS; do apply_kmod "$m"; done
    if [ "$RESULT" = OK ]; then
      for f in $FEATURES; do
        if out=$(run_feature "$f" apply); then log "✓ feature $f: $out"; else fail "feature $f 应用失败: $out"; fi
      done
    else
      log "内核模块步骤失败，跳过运行期功能"
    fi
    write_state; finish;;
  revert)
    lock; header
    rev=""; for f in $FEATURES; do rev="$f $rev"; done
    for f in $rev; do
      if out=$(run_feature "$f" revert); then log "✓ feature $f: $out"; else fail "feature $f 撤销失败: $out"; fi
    done
    for m in $KMODS; do revert_kmod "$m"; done
    write_state; finish;;
  forget)
    # 内部命令：deploy.sh 换成不再包含某模块/功能的新 bundle 之前，先用「旧」bundle 把它单独撤销
    lock; header
    found=0
    for f in $FEATURES; do [ "$f" = "$OPT" ] || continue; found=1
      if out=$(run_feature "$f" revert); then log "✓ feature $f: $out"; else fail "feature $f 撤销失败: $out"; fi
    done
    for m in $KMODS; do [ "$m" = "$OPT" ] || continue; found=1; revert_kmod "$m"; done
    [ $found = 1 ] || log "· 当前 bundle 里没有 ${OPT}，无事可做"
    finish;;
  *)
    echo "用法: konkr.sh {status|check|apply|revert [--force]|log [N]|forget <名字>}"; RESULT=FAIL; finish;;
esac
