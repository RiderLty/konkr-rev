// Replaces dup-check loop at .text 0x14c8..0x1547 (32 insns) in mcu_joystick_read_data.
// Buffer at sp: [0]=key [1]=x [2]=y [3]=z [4]=rz [5]=trig [6..8]=heads (already verified).
// Falls through to 0x1548 (accept frame); rejects by branching to 0x15d8 ("data invalid").
.text
.global s
s:
    mov  w4, #0x4159
    mov  w5, #0x414e
    mov  w6, #0x454f
    mov  x9, #0
magic:                              // rule 1: any data word == a header magic -> reject
    ldrh w3, [sp, x9, lsl #1]
    cmp  w3, w4
    ccmp w3, w5, #4, ne
    ccmp w3, w6, #4, ne
    b.eq reject
    add  x9, x9, #1
    cmp  x9, #6
    b.ne magic
    mov  x9, #1                     // rule 2: duplicate among axes x,y,z,rz (idx 1..4)
outer:
    ldrh w3, [sp, x9, lsl #1]
    sxth w7, w3
    eor  w7, w7, w7, asr #31        // ones'-complement |v|: 0/-1 -> 0, 0x7fff/0x8000 -> 0x7fff
    add  w7, w7, #1
    tst  w7, #0x7ffe                // zero iff value is 0, 0xffff, 0x7fff or 0x8000 -> ignore
    b.eq next
    add  x10, x9, #1
inner:
    ldrh w2, [sp, x10, lsl #1]
    cmp  w2, w3
    b.eq reject
    add  x10, x10, #1
    cmp  x10, #5
    b.ne inner
next:
    add  x9, x9, #1
    cmp  x9, #4
    b.ne outer
    b    accept
reject:
    .word 0                         // placeholder -> b 0x15d8
accept:
