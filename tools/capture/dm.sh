#!/system/bin/sh
# 设备端脚本: 每秒增量输出 dmesg 新行（过滤 SELinux audit 噪声）。
# 由 start-capture.sh 推送到 /data/local/tmp/dm.sh 后用 `adb shell sh /data/local/tmp/dm.sh` 运行。
# 为什么不用 dmesg -w: shell 用户下 dmesg -w 会被 /dev/kmsg 阻塞/中断；用 root(xsu) 时可直接 `dmesg -w`。
dmesg 2>/dev/null | grep -v 'type=1400' | awk '{ t=$2; gsub(/\]/,"",t); if (t+0 > m) m=t+0 } END { printf "%.6f", m }' > /data/local/tmp/dmesg_last
while true; do
  dmesg 2>/dev/null | grep -v 'type=1400' | awk -v f=/data/local/tmp/dmesg_last '
    BEGIN { getline last < f; if (last == "") last = 0 }
    { t = $2; gsub(/\]/, "", t); if (t + 0 > last + 0) { print; last = t } }
    END { printf "%.6f", last > f; close(f) }'
  sleep 1
done
