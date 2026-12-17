# v3.1 — ✅ 当前在用

- 位置：`.text [0x14c8, 0x1548)`，正好 32 条指令，执行完顺序落入 0x1548（接受）；拒绝时 `b.eq 0x15d8`（data invalid）
- 规则：
  1. 6 个数据字（key,x,y,z,rz,trig）中任一个等于包头魔数 `0x4159/0x414e/0x454f` → 丢帧（**幽灵键就是 key=0x454f**）
  2. 左摇杆 x、y 中任一个与右摇杆 z、rz 中任一个相等 → 丢帧，但下列情况豁免：令 a = ones'-complement |v|，若 a ∈ {0, 0x7fff}（即 v ∈ {0, 0xffff, 0x7fff, 0x8000}），或者 a>>8 == 0x5a（斜推满附近 0x5a00–0x5aff）
  - 同一根摇杆 x==y、z==rz 不检查（斜推时是合法的）
- 构建（可复现）：
  ```
  # 单独、不盖章（== firmware/built/tc_mcu_joystick_v3.1.ko）
  python3 -I tools/module/kmod_build.py --module kmods/tc_mcu_joystick --patch ghostfix=v3.1 --no-stamp --out /tmp/v31.ko
  # 期望 sha256 a93d4d60074b005611f3151c0a28cbf536b27724686be17032a1db609a16cd1b
  # 盖章版（profile daily 里实际部署的）：sha256 b9aad68b8cad4fa6…，build-id 5b419631c8706a45bd0695536335afc97bb1ec17
  ```
- 仿真（`emulate_readdata.py --rule v3.1`）：mismatches=0，不写内存；`mcu_debug` 记录的 5420 个真实帧中只拒绝 2 个（正好是两个幽灵帧）；最长 103 条指令/帧
- 实测（2026-12-17 02:00 加载，用户专门测试了左右摇杆）：Head check failed 8 次，data invalid 9 次（5 次魔数 + 4 次跨摇杆错位，其中 1 帧是两根摇杆同向推满导致的误杀），**没有连续丢帧**
- 剩余风险：两根摇杆同向推满并保持，且某个轴每帧都精确相等时会连续丢帧（docs/05）
- 加载：`tools/deploy/deploy.sh daily`（重启后失效，需要重新 apply）。2026-12-17 10:16 起设备上跑的是盖章版
