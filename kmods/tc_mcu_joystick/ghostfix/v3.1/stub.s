// v3.1: replaces 0x14c8..0x1547 (32 insns), falls through to 0x1548 (accept); reject = b.eq 0x15d8.
.text
s:
    mov  w4, #0x4159
    mov  w5, #0x414e
    mov  w6, #0x454f
    mov  x9, #0
magic:                              // rule 1: any data word == header magic
    ldrh w3, [sp, x9, lsl #1]
    cmp  w3, w4
    ccmp w3, w5, #4, ne
    ccmp w3, w6, #4, ne
    b.eq s + (0x15d8 - 0x14c8)
    add  x9, x9, #1
    cmp  x9, #6
    b.ne magic
    mov  x9, #1                     // rule 2: left axis (x,y idx1..2) == right axis (z,rz idx3..4)
outer:
    ldrh w3, [sp, x9, lsl #1]
    sxth w7, w3
    eor  w7, w7, w7, asr #31        // ones'-complement |v|
    add  w8, w7, #1
    tst  w8, #0x7ffe                // 0/ffff/7fff/8000 -> ignore
    b.eq next
    lsr  w8, w7, #8
    cmp  w8, #0x5a                  // |v| in 0x5a00..0x5aff (full-throw diagonal) -> ignore
    b.eq next
    mov  x10, #3
inner:
    ldrh w2, [sp, x10, lsl #1]
    cmp  w2, w3
    b.eq s + (0x15d8 - 0x14c8)
    add  x10, x10, #1
    cmp  x10, #5
    b.ne inner
next:
    add  x9, x9, #1
    cmp  x9, #3
    b.ne outer
