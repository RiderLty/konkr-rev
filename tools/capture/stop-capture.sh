#!/usr/bin/env bash
# 停止 start-capture.sh 启动的采集。用法: tools/capture/stop-capture.sh <会话名>
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; OUT="$ROOT/logs/${1:?需要会话名}"
[ -f "$OUT/.pids" ] && while read p; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done < "$OUT/.pids" && rm -f "$OUT/.pids"
echo "[+] stopped. 如设备端仍残留 getevent/while 循环，可: tools/xsu.sh 'pkill getevent'"
