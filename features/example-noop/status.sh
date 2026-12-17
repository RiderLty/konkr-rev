#!/system/bin/sh
# 要求：只读；打印一行人类可读状态；已生效 exit 0，未生效 exit 1。
if [ -f "$KONKR_DIR/state.d/example-noop" ]; then
  echo "已生效（标记写于 $(cat "$KONKR_DIR/state.d/example-noop")）"; exit 0
fi
echo "未生效"; exit 1
