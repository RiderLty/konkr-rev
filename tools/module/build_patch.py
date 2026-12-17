#!/usr/bin/env python3
"""把一段 AArch64 汇编桩"原地"写进 tc_mcu_joystick.ko 的 .text 指定区间，并做全部静态安全检查。

用法（重现当前在用的 v3.1）:
  python3 -I tools/module/build_patch.py \
      --ko firmware/stock/vendor_dlkm/tc_mcu_joystick.ko \
      --stub kmods/tc_mcu_joystick/ghostfix/v3.1/stub.s \
      --start 0x14c8 --end 0x1548 \
      --out /tmp/tc_mcu_joystick_v3.1.ko
  （日常不要直接调用本脚本：用 tools/module/kmod_build.py，它会读 patch.conf、叠加多个补丁、复现校验并跑仿真）
  期望 sha256 = a93d4d60074b005611f3151c0a28cbf536b27724686be17032a1db609a16cd1b

检查项（任何一项不过直接失败，不写文件）:
  1. 桩汇编后 .o 里不能有 .rela.text（= 桩内所有跳转/引用都必须在汇编期解析；
     跳回模块的地址写成 `b.eq s + (0x15d8 - 0x14c8)` 这种相对本地标签的常量，标签不要 .global）
  2. 桩长度 <= 区间长度（不足部分补 NOP，执行会顺序落到 --end）
  3. 区间 [start,end) 内不能有任何 .text 重定位 —— v2 死机的根因！insmod 时内核会回写这些位置，
     覆盖掉桩指令变成垃圾。离线 objdump 看不出来。
  4. 其它 section（__bug_table/__jump_table/.altinstructions 等）不能有指向该区间的重定位
  5. 区间外不能有跳转跳进 (start,end) 内部（只允许从 start 进入）
需要: clang（Xcode CLT 自带，--target=aarch64-none-elf）、llvm-objdump（macOS: /Library/Developer/CommandLineTools/usr/bin/；Linux: PATH，或设 LLVM_OBJDUMP）
"""
import argparse, hashlib, re, struct, subprocess, sys, tempfile, os
import shutil
# 顺序：$LLVM_OBJDUMP > macOS Xcode CLT 路径 > PATH 里的 llvm-objdump（Linux/CI）
OBJDUMP=(os.environ.get('LLVM_OBJDUMP')
         or next((p for p in ['/Library/Developer/CommandLineTools/usr/bin/llvm-objdump'] if os.path.exists(p)), None)
         or shutil.which('llvm-objdump') or 'llvm-objdump')
NOP=0xd503201f

def sections(buf):
    shoff=struct.unpack_from('<Q',buf,0x28)[0]; shes,shn,shstr=struct.unpack_from('<HHH',buf,0x3a)
    def sh(i): return struct.unpack_from('<IIQQQQ',buf,shoff+i*shes)
    stro=sh(shstr)[4]; out={}
    for i in range(shn):
        nm,typ,fl,ad,off,sz=sh(i); out[buf[stro+nm:buf.index(b'\0',stro+nm)].decode()]=(off,sz)
    return out

def die(msg): print('FAIL:',msg); sys.exit(1)

def main():
    ap=argparse.ArgumentParser()
    for k in ('ko','stub','out'): ap.add_argument('--'+k,required=True)
    ap.add_argument('--start',required=True); ap.add_argument('--end',required=True); a=ap.parse_args()
    start,end=int(a.start,0),int(a.end,0)
    with tempfile.TemporaryDirectory() as td:
        o=os.path.join(td,'stub.o')
        subprocess.run(['clang','--target=aarch64-none-elf','-c',a.stub,'-o',o],check=True)
        obj=open(o,'rb').read()
    secs=sections(obj)
    if any(n.startswith('.rela') for n in secs): die(f'桩 .o 含重定位 {[n for n in secs if n.startswith(".rela")]}（检查 1）')
    off,sz=secs['.text']; stub=bytearray(obj[off:off+sz])
    if sz>end-start: die(f'桩长 {sz:#x} > 区间 {end-start:#x}（检查 2）')
    while len(stub)<end-start: stub+=struct.pack('<I',NOP)
    rel=subprocess.run([OBJDUMP,'-r',a.ko],capture_output=True,text=True,check=True).stdout
    sec=None; bad=[]
    for l in rel.splitlines():
        if l.startswith('RELOCATION RECORDS FOR'): sec=l.split('[')[1].split(']')[0]; continue
        p=l.split()
        if len(p)>=3:
            try: addr=int(p[0],16)
            except ValueError: continue
            if sec=='.text' and start<=addr<end: bad.append(f'[检查3] {sec} {l.strip()}')
            m=re.search(r'\.text\+0x([0-9a-f]+)',l)
            if m and start<=int(m.group(1),16)<end: bad.append(f'[检查4] {sec} {l.strip()}')
    dis=subprocess.run([OBJDUMP,'-d',a.ko],capture_output=True,text=True,check=True).stdout
    for l in dis.splitlines():
        m=re.match(r'\s*([0-9a-f]+):\s+[0-9a-f]{8}\s+(b|b\.\w+|bl|cbz|cbnz|tbz|tbnz)\s.*0x([0-9a-f]+)',l)
        if m:
            src,dst=int(m.group(1),16),int(m.group(3),16)
            if start<dst<end and not (start<=src<end): bad.append(f'[检查5] 外部跳入: {l.strip()}')
    if bad: die('\n'+'\n'.join(bad))
    ko=bytearray(open(a.ko,'rb').read()); kof=sections(ko)['.text'][0]
    ko[kof+start:kof+end]=stub
    open(a.out,'wb').write(ko)
    print(f'OK  .text 文件偏移 kof={kof:#x}  写入 .text[{start:#x},{end:#x})  桩 {sz} 字节')
    print('sha256', hashlib.sha256(ko).hexdigest(), a.out, flush=True)
    subprocess.run([OBJDUMP,'-d',f'--start-address={start}',f'--stop-address={end+4}',a.out])

if __name__=='__main__': main()
