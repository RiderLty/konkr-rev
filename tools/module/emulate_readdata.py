#!/usr/bin/env python3
"""用 Unicorn 直接执行补丁 .ko 里 mcu_joystick_read_data 的"重复检查"段真实机器码，验证判定逻辑。
（v2 教训: 只看反汇编不够，必须跑真实字节；但注意本仿真不施加内核重定位——所以 build_patch.py 的
 "区间内无重定位"检查同样必不可少。）

环境: python3 -m venv /tmp/uc-venv && /tmp/uc-venv/bin/pip install unicorn
用法:
  /tmp/uc-venv/bin/python -I tools/module/emulate_readdata.py --ko firmware/built/tc_mcu_joystick_v3.1.ko \
      --rule v3.1 --log logs/2026-12-17-ghost-input/dmesg_stream.mcu.log.gz --log logs/2026-12-17-ghost-input/dmesg_v31.log --random 30000

做什么:
  - 从 0x14c8 开始单步执行，直到 PC 到 0x1548（接受帧）或 0x15d8（data invalid 丢帧）
  - 栈 buf: [key,x,y,z,rz,trig,h0,h1,h2]（h=0x4159 0x414e 0x454f，即已通过包头校验）
  - 断言: 不写内存、sp/x19/x29 不变、PC 不越出 read_data、每帧 <500 条指令
  - 帧来源: 日志里的 `data invalid:` 行（被丢的坏帧）+ `key=... x=...` 行（mcu_debug=1 时每帧打印，
    基本都是正常帧——用来测"误杀率"）+ 随机/边界帧
  - --rule 给出 Python 参考规则并比对，任何不一致都会打印
"""
import argparse, gzip, random, re, struct, sys
from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM, UC_HOOK_MEM_WRITE
from unicorn.arm64_const import UC_ARM64_REG_PC, UC_ARM64_REG_SP, UC_ARM64_REG_X19, UC_ARM64_REG_X29
MAG={0x4159,0x414e,0x454f}
def s16(v): return v-65536 if v>=32768 else v
def ones_abs(v): s=s16(v); return s if s>=0 else ~s
def rule_v3(v):
    if any(w in MAG for w in v[:6]): return 'reject'
    ax=v[1:5]
    for i in range(4):
        if ones_abs(ax[i]) in (0,0x7fff): continue
        for j in range(i+1,4):
            if ax[i]==ax[j]: return 'reject'
    return 'accept'
def rule_v31(v):
    if any(w in MAG for w in v[:6]): return 'reject'
    for i in (1,2):
        a=ones_abs(v[i])
        if a in (0,0x7fff) or (a>>8)==0x5a: continue
        if v[i] in (v[3],v[4]): return 'reject'
    return 'accept'
RULES={'v3':rule_v3,'v3.1':rule_v31,'none':None}

def sections(buf):
    shoff=struct.unpack_from('<Q',buf,0x28)[0]; shes,shn,shstr=struct.unpack_from('<HHH',buf,0x3a)
    def sh(i): return struct.unpack_from('<IIQQQQ',buf,shoff+i*shes)
    stro=sh(shstr)[4]; return {buf[stro+sh(i)[0]:buf.index(b'\0',stro+sh(i)[0])].decode():sh(i)[4:] for i in range(shn)}

def main():
    ap=argparse.ArgumentParser(); ap.add_argument('--ko',required=True); ap.add_argument('--rule',default='none',choices=RULES)
    ap.add_argument('--log',action='append',default=[]); ap.add_argument('--random',type=int,default=0)
    ap.add_argument('--max-debug-reject',type=int,default=-1,help='mcu_debug 正常帧里允许被拒的最大帧数（-1=不检查）')
    ap.add_argument('--entry',default='0x14c8'); ap.add_argument('--accept',default='0x1548'); ap.add_argument('--reject',default='0x15d8')
    a=ap.parse_args(); ENTRY,ACC,REJ=(int(x,0) for x in (a.entry,a.accept,a.reject))
    ko=open(a.ko,'rb').read(); off,sz=sections(ko)['.text']
    TEXT=0x100000; SP=0x200000
    mu=Uc(UC_ARCH_ARM64,UC_MODE_ARM); mu.mem_map(TEXT,(sz+0xfff)&~0xfff); mu.mem_write(TEXT,ko[off:off+sz]); mu.mem_map(SP-0x1000,0x2000)
    writes=[]; mu.hook_add(UC_HOOK_MEM_WRITE,lambda *x: writes.append(x[2]))
    def run(v):
        mu.mem_write(SP,struct.pack('<9H',*v[:6],0x4159,0x414e,0x454f)); mu.reg_write(UC_ARM64_REG_SP,SP)
        mu.reg_write(UC_ARM64_REG_X19,0x1919); mu.reg_write(UC_ARM64_REG_X29,0x2929)
        pc=TEXT+ENTRY; n=0
        while pc not in (TEXT+ACC,TEXT+REJ):
            mu.emu_start(pc,0,count=1); pc=mu.reg_read(UC_ARM64_REG_PC); n+=1
            assert n<500 and TEXT+0x1428<=pc<=TEXT+REJ, f'PC 越界 {pc-TEXT:#x}'
        assert mu.reg_read(UC_ARM64_REG_SP)==SP and mu.reg_read(UC_ARM64_REG_X19)==0x1919 and mu.reg_read(UC_ARM64_REG_X29)==0x2929
        return ('accept' if pc==TEXT+ACC else 'reject'), n
    sets={}
    for p in a.log:
        f=gzip.open(p,'rt',errors='replace') if p.endswith('.gz') else open(p,errors='replace')
        inv=[]; dbg=[]
        for l in f:
            m=re.search(r'data invalid: '+' '.join(['0x([0-9a-fA-F]+)']*6),l)
            if m: inv.append([int(x,16) for x in m.groups()]); continue
            m=re.search(r'key=0x([0-9a-f]+) x=0x([0-9a-f]+) y=0x([0-9a-f]+) z=0x([0-9a-f]+) rz=0x([0-9a-f]+) trigger=0x([0-9a-f]+)',l)
            if m: dbg.append([int(x,16) for x in m.groups()])
        if inv: sets[f'{p} [data invalid]']=inv
        if dbg: sets[f'{p} [mcu_debug 正常帧]']=dbg
    if a.random:
        random.seed(1); edge=[0,1,0xffff,0x7fff,0x8000,0x5a81,0xa57e,0x5a00,0x5aff,0x5b00,0x4159,0x414e,0x454f,0x0200]
        r=[]
        for _ in range(a.random):
            v=[random.choice(edge) if random.random()<0.5 else random.randrange(65536) for _ in range(6)]
            if random.random()<0.4: i,j=random.sample(range(1,5),2); v[j]=v[i]
            r.append(v)
        sets['random']=r
    ref=RULES[a.rule]; mism=0; maxn=0; dbg_rej=0
    for name,frames in sets.items():
        acc=rej=0; rej_samples=[]
        for v in frames:
            g,n=run(v); maxn=max(maxn,n); acc+=g=='accept'; rej+=g=='reject'
            if g=='reject' and len(rej_samples)<5: rej_samples.append(' '.join('%04x'%x for x in v))
            if ref and ref(v)!=g:
                mism+=1
                if mism<=10: print('MISMATCH',name,[hex(x) for x in v],'emu=',g)
        if 'mcu_debug' in name: dbg_rej+=rej
        print(f'{name}: frames={len(frames)} reject={rej} accept={acc}' + (f'   e.g. reject: {rej_samples[:3]}' if 'debug' in name and rej else ''))
    print(f'mismatches={mism} mem_writes={len(writes)} max_insns/frame={maxn}')
    over = a.max_debug_reject>=0 and dbg_rej>a.max_debug_reject
    if over: print(f'FAIL: mcu_debug 真实正常帧被拒 {dbg_rej} 帧 > 允许上限 {a.max_debug_reject}（规则开始误杀）')
    sys.exit(1 if mism or writes or over else 0)
if __name__=='__main__': main()
