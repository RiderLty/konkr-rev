#!/system/bin/sh
# 运行环境（由 konkr.sh 保证）：root；当前目录=本功能目录；$KONKR_DIR=/data/local/tmp/konkr
# 要求：幂等——已生效就什么都不做并说明；成功 exit 0，失败非 0；输出一行给日志。
M="$KONKR_DIR/state.d/example-noop"
if [ -f "$M" ]; then echo "已生效（标记写于 $(cat "$M")），跳过"; exit 0; fi
mkdir -p "$KONKR_DIR/state.d" && date '+%F %T' > "$M" && echo "已写入标记"
