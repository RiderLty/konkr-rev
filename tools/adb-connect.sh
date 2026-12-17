#!/usr/bin/env bash
# 连接掌机的无线调试 ADB，并把地址写入仓库根的 .device（供其它脚本使用）。
# 用法:
#   tools/adb-connect.sh 37659          # 已知端口（看掌机 设置→开发者选项→无线调试 里显示的端口）
#   tools/adb-connect.sh                # 不给端口时尝试 mDNS 发现（_adb-tls-connect._tcp）
# 注意: 无线调试端口每次重启/开关无线调试都会变；设备息屏久了 WiFi 休眠也会掉线（不是死机）。
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IP="${KONKR_IP:-}"
PORT="${1:-}"
if [ -z "$PORT" ] || [ -z "$IP" ]; then
  echo "[*] 缺少 IP 或端口，尝试 mDNS 发现..."
  LINE=$(adb mdns services 2>/dev/null | awk -v ip="${IP:-.}" '$2 ~ /_adb-tls-connect/ && $3 ~ ip {print $3; exit}')
  [ -z "$LINE" ] && { echo "[-] mDNS 没发现设备。请在掌机「开发者选项→无线调试」里看 IP 和端口，然后: KONKR_IP=<IP> $0 <端口>"; exit 1; }
  IP="${IP:-${LINE%%:*}}"; PORT="${PORT:-${LINE##*:}}"
fi
adb connect "$IP:$PORT" || exit 1
echo "$IP:$PORT" > "$ROOT/.device"
adb -s "$IP:$PORT" shell 'echo "model=$(getprop ro.product.model) build=$(getprop ro.build.display.id) uptime=$(cut -d" " -f1 /proc/uptime)"'
echo "[+] 已写入 $ROOT/.device"
