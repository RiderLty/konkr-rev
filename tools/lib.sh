#!/usr/bin/env bash
# 公共函数。用法: source "$(dirname "$0")/../lib.sh"（按脚本所在层级调整）
# 设备地址解析顺序: $KONKR_ADB 环境变量 > 仓库根 .device 文件 > 报错
KONKR_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
konkr_device() {
  if [ -n "${KONKR_ADB:-}" ]; then echo "$KONKR_ADB"; return; fi
  if [ -s "$KONKR_ROOT/.device" ]; then tr -d ' \n' < "$KONKR_ROOT/.device"; return; fi
  echo "ERROR: 未设置设备。先运行 tools/adb-connect.sh <端口>，或 export KONKR_ADB=<IP>:<端口>" >&2
  return 1
}
D="$(konkr_device)" || exit 1
adbx() { adb -s "$D" "$@"; }
# 以 root 执行（厂商后门 xsu，见 docs/01-access-adb-root.md）。参数是一整段 shell 命令字符串。
xsu() { adb -s "$D" shell "/product/bin/xsu '$1'"; }
