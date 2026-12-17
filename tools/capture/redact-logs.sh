#!/usr/bin/env bash
# 从一次采集里生成「可公开」的日志副本：只保留手柄驱动相关的行。
# 用法: tools/capture/redact-logs.sh <会话名>
#
# 为什么需要：原始 dmesg 里混有 WiFi 驱动打印的 AP BSSID、音频/背光刷屏等与课题无关的内容；
# logcat 全量日志含已装应用清单、账号同步、进程活动；dumpsys 快照和截图含窗口标题与游戏画面。
# 这些都在 .gitignore 里，只留本地；公开仓库里放的是本脚本产出的 *.mcu.log* 。
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; D="$ROOT/logs/${1:?需要会话名}"
F='mcu_joystick|AYANEO Controller'
[ -f "$D/dmesg.log" ] && grep -E "$F" "$D/dmesg.log" > "$D/dmesg.mcu.log" && echo "→ dmesg.mcu.log $(wc -l < "$D/dmesg.mcu.log") 行"
[ -f "$D/dmesg_stream.log.gz" ] && zcat < "$D/dmesg_stream.log.gz" | grep -E "$F" | gzip -9 > "$D/dmesg_stream.mcu.log.gz" && echo "→ dmesg_stream.mcu.log.gz"
echo "[i] 公开前自查: zcat <文件> | grep -i -E 'bssid|ssid|account|imei' 应为空"
