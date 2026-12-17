// ghostfix v1: 把 read_data 去重阈值 cmp w8,#2 改成 #1（.text 0x1540，单条指令）
// 区间 [0x1540,0x1544)，原指令 7100091f -> 7100051f
.text
s:
    cmp  w8, #1
