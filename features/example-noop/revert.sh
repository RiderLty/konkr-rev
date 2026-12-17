#!/system/bin/sh
# 要求：幂等——未生效就什么都不做；把 apply.sh 做的事完全撤销。
M="$KONKR_DIR/state.d/example-noop"
if [ ! -f "$M" ]; then echo "本来就未生效，跳过"; exit 0; fi
rm -f "$M" && echo "已移除标记"
