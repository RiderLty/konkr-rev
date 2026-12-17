# logs

## 入库（可公开）的内容

- `module-swaps.log`：所有热替换/回滚的记录（`tools/deploy/deploy.sh` / `rollback.sh` 自动追加；2026-12-17 10:15 之前的条目来自已删除的 `swap-module.sh`；2026-12-17 之前的内容来自旧现场 `exp2_patch.log`）
- `2026-12-17-ghost-input/`：第一次排查的现场，公开版只保留手柄驱动相关的行
  - `raw_input.log.gz`：`getevent -lt` 全部输入事件（内核时间 1324 → ~7094s，含 **29 次幽灵帧**，最后一次 5291.017）
  - `dmesg_stream.mcu.log.gz`：**主证据**，14584 行。含 1002 次 `Head check failed`、实验 1 `mcu_debug=1` 期间的 **5420 行 `key=…` 原始帧**（其中 2 帧是 `key=0x454f`）、v1 期间的 **447 条 `data invalid`**
  - `dmesg_v3.log`（v3 加载于 dmesg 约 563s）、`dmesg_v31.log`（v3.1 约 1119s）：采集时就已按驱动关键字过滤
  - `dmesg_early.mcu.log`：早期 `dmesg -w -T` 里的驱动行
  - `sync.txt`：墙钟对齐基准（host 2026-12-16 23:59:52 ↔ device epoch 1797436794 / uptime 1324.91）
- 注意：v2 死机前后（dmesg 约 7270s → 重启）**没有内核日志**，设备没有 pstore/ramoops

## 仅本地保留、不入库的内容（见 `.gitignore`）

| 文件 | 为什么不公开 |
|---|---|
| `logcat.log.gz`（35MB） | 含已装应用清单、账号同步、进程活动等系统记录 |
| `snapshots/snap_bug1..4/`（截图 + dumpsys） | 含窗口标题、应用列表、游戏画面 |
| `baseline_*.txt` | dumpsys input/window/activity 基线，同上 |
| `state.log.gz` | 每秒焦点窗口轮询，等于应用使用记录 |
| `dmesg_stream.log.gz`、`dmesg.log` | 未过滤，含 WiFi 驱动打印的 AP BSSID 等无关内容 |

新采集完成后，用 `tools/capture/redact-logs.sh <会话名>` 生成可公开的 `*.mcu.log*` 副本再提交。
