.section .text
.global stub_start
stub_start:
    mov w4, #0x4159
    mov w5, #0x414e
    mov w6, #0x454f
    mov x10, sp
    mov w9, #6
magic_loop:
    ldrh w3, [x10], #2
    cmp w3, w4
    b.eq invalid
    cmp w3, w5
    b.eq invalid
    cmp w3, w6
    b.eq invalid
    subs w9, w9, #1
    b.ne magic_loop
    mov w4, #0x7fff
    mov w5, #0x8000
    ldrh w2, [sp, #2]
    ldrh w3, [sp, #4]
    cmp w2, w3
    b.ne p2
    cbz w2, p2
    cmp w2, w4
    b.eq p2
    cmp w2, w5
    b.eq p2
    b invalid
p2:
    ldrh w2, [sp, #2]
    ldrh w3, [sp, #6]
    cmp w2, w3
    b.ne p3
    cbz w2, p3
    cmp w2, w4
    b.eq p3
    cmp w2, w5
    b.eq p3
    b invalid
p3:
    ldrh w2, [sp, #2]
    ldrh w3, [sp, #8]
    cmp w2, w3
    b.ne p4
    cbz w2, p4
    cmp w2, w4
    b.eq p4
    cmp w2, w5
    b.eq p4
    b invalid
p4:
    ldrh w2, [sp, #4]
    ldrh w3, [sp, #6]
    cmp w2, w3
    b.ne p5
    cbz w2, p5
    cmp w2, w4
    b.eq p5
    cmp w2, w5
    b.eq p5
    b invalid
p5:
    ldrh w2, [sp, #4]
    ldrh w3, [sp, #8]
    cmp w2, w3
    b.ne p6
    cbz w2, p6
    cmp w2, w4
    b.eq p6
    cmp w2, w5
    b.eq p6
    b invalid
p6:
    ldrh w2, [sp, #6]
    ldrh w3, [sp, #8]
    cmp w2, w3
    b.ne valid
    cbz w2, valid
    cmp w2, w4
    b.eq valid
    cmp w2, w5
    b.eq valid
    b invalid
valid:
    .word 0x14000000
invalid:
    .word 0x14000000
