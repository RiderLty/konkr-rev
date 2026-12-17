# 01 · 访问：无线 ADB 与 xsu root 后门

## 无线 ADB

- 设备只开了「开发者选项 → **无线调试**」（ADB over TLS），**5555 端口不监听**。
- 端口是动态的：重启、开关无线调试都会变。已见过的端口：35239 → 41525 → 34273（v2 死机重启后）→ 37659。
- 获取端口：
  1. 问用户（掌机无线调试页面显示的"IP 地址和端口"）；
  2. `adb mdns services`，找 `_adb-tls-connect._tcp`（mDNS 缓存可能还是旧端口）；
  3. `dns-sd -L <实例名> _adb-tls-connect._tcp local.`。
  不要全端口扫描（用户之前拒绝过这种做法），直接问用户最快。
- `tools/adb-connect.sh <端口>` 会连接并把地址写入 `.device`。
- **掉线 ≠ 死机**：息屏一段时间后 WiFi 会休眠（ping 不通，或延迟涨到 100ms 以上），ADB 变成 offline 或 `Connection refused`。等用户点亮屏幕就行。确认是否真的重启过：看 `/proc/uptime` 是否连续，以及 `persist.sys.boot.reason.history`。

## xsu：厂商预留的 root 后门

```
# /product/etc/init/xsud.rc
service xsud /product/bin/xsud --root_seclabel=u:r:su:s0
    user root
    class core
    socket xsud stream 0666 system system
    seclabel u:r:xsud:s0
```

- `xsud` 以 **root** 身份常驻（`CapEff=0x1ffffffffff`，包含 `CAP_SYS_MODULE`），监听 `/dev/socket/xsud`，权限是 **0666，任何 uid 都能连**。
- 客户端 `/product/bin/xsu '<命令字符串>'` 把命令发给 xsud，xsud 用 `popen` 以 root 执行，并把输出传回来。协议头：version=200，type 0=cmd / 3=end；logcat tag 是 `xsu`/`xsud`/`xsu_api`，每条命令都会被记录。
- 实测：`/product/bin/xsu 'id'` → `uid=0(root) gid=0(root) groups=0(root) context=u:r:xsud:s0`。
- 系统自己就在用它，比如 AYA 应用调风扇：`echo 81 > /sys/devices/platform/soc/soc:pwm-fan/hwmon/hwmon0/pwm1`。
- 二进制备份在 `firmware/stock/product_bin/xsu|xsud`（依赖 `firmware/stock/system_lib64/libapexsupport.so`）。
- 安全意义：任何本地 App 都能免提权执行 root 命令，加上 SELinux 是 permissive，这是一个严重的安全问题，可以反馈给 AYANEO。我们只把它当作调试入口使用，见 CLAUDE.md 的红线。

### 用法要点

```bash
adb -s $D shell "/product/bin/xsu 'dmesg | tail'"     # 注意两层引号
tools/xsu.sh 'lsmod | grep tc_mcu'                   # 仓库封装
```
- 命令里有 `$` 时，要转义成 `\$`，避免在本机或 adb shell 层被提前展开。参考 `tools/module/rollback.sh`、`tools/deploy/deploy.sh` 的写法。
- 经 xsu 执行的命令，**退出码传不回来**（总是 0）。需要判断成败时，让命令把结果打印出来（例如 `konkr.sh` 最后一行的 `KONKR_RESULT=`）。
- 长时间阻塞的命令（`dmesg -w`、`cat /dev/kmsg`）会占住一个 xsud 会话；用完要 kill 掉本地的 adb 进程。之前误触发的 `/dev/kmsg` 阻塞读进程需要手动清理：`tools/xsu.sh 'pkill -f kmsg'`。
- shell 用户本身就能读 `dmesg`、`getevent`、`logcat -b all`（属于 input/log 组）；需要 root 的是 `dmesg -w`、sysfs 写入、insmod/rmmod、读 `/vendor_dlkm`（实际 adb pull 也能读到）。

## 时钟

| 时钟 | 谁在用 | 是否含休眠 |
|---|---|---|
| CLOCK_MONOTONIC | `dmesg` 时间戳、`getevent -lt` 时间戳 | **不含** |
| CLOCK_BOOTTIME | `/proc/uptime` | 含 |
| 墙钟 | logcat `-v threadtime`、`date` | — |

设备睡过一次之后，dmesg 时间就会落后于 uptime。2026-12-17 实测：uptime 1240s 时，dmesg 才 1119s。按时间筛选日志时，一律用 dmesg 自己的时间互相比较；需要跨来源对齐时，用 `sync.txt`（同一时刻记录的 epoch 和 uptime）加上 logcat 墙钟。
