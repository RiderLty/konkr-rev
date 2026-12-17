#!/usr/bin/env python3
"""统计/分类驱动丢弃的坏帧（补丁驱动打印的 `data invalid: key x y z rz trig`）以及 `Head check failed`。

用法:
  python3 -I tools/analysis/classify_invalid.py logs/<会话>/dmesg.log [--from 1115] [--to 99999]
  --from/--to 是 dmesg 时间（CLOCK_MONOTONIC，不含休眠；不要拿 /proc/uptime 来比）

输出:
  1) 计数: Head check failed / data invalid / 分类
  2) 连续相同帧的 run（连续多帧被丢 = 可能是合法数据被误杀，例如斜推摇杆 z=rz=0x5a81）
  3) 每帧的左右摇杆向量长度 |L| |R|：正常 <= ~32767；明显超出说明某个轴值是从别的槽位"复制"来的坏数据

分类:
  MAGIC  数据区出现包头魔数 0x4159/0x414e/0x454f（key=0x454f 就是幽灵按键）
  cross  左摇杆(x,y) 与 右摇杆(z,rz) 之间值相等
  same   同一摇杆 x==y 或 z==rz（v3 会拦、v3.1 不拦）
  other  其它（v1 规则下的 key/trigger 与轴巧合等）
"""
import argparse, gzip, math, re
MAG={0x4159,0x414e,0x454f}
def s16(v): return v-65536 if v>=32768 else v
def opener(p): return gzip.open(p,'rt',errors='replace') if p.endswith('.gz') else open(p,errors='replace')
def kind(v):
    if any(w in MAG for w in v): return 'MAGIC'
    k,x,y,z,rz,t=v
    if 0 not in (x,) and x in (z,rz) or y!=0 and y in (z,rz): return 'cross'
    if (x and x==y) or (z and z==rz): return 'same'
    return 'other'
def main():
    ap=argparse.ArgumentParser(); ap.add_argument('log'); ap.add_argument('--from',dest='t0',type=float,default=0)
    ap.add_argument('--to',dest='t1',type=float,default=1e12); ap.add_argument('--quiet',action='store_true'); a=ap.parse_args()
    hc=0; rows=[]
    for l in opener(a.log):
        m=re.match(r'^\[\s*([0-9.]+)\]',l)
        if not m: continue
        t=float(m.group(1))
        if not (a.t0<=t<=a.t1): continue
        if 'Head check failed' in l: hc+=1
        m2=re.search(r'data invalid: '+' '.join(['0x([0-9a-fA-F]+)']*6),l)
        if m2: rows.append((t,tuple(int(x,16) for x in m2.groups())))
    from collections import Counter
    c=Counter(kind(v) for _,v in rows)
    print(f"Head check failed={hc}  data invalid={len(rows)}  分类={dict(c)}")
    runs=[]; cur=None
    for t,v in rows:
        if cur and v==cur[2] and t-cur[1]<0.02: cur[1]=t; cur[3]+=1
        else: cur=[t,t,v,1]; runs.append(cur)
    long=[r for r in runs if r[3]>=3]
    print(f"连续>=3帧的run: {len(long)} 个" + ("  ← 可能误杀合法数据，重点看！" if long else ""))
    for r in long: print(f"  {r[0]:.3f} x{r[3]} {(r[1]-r[0])*1000:.0f}ms  "+' '.join('%04x'%x for x in r[2]))
    if a.quiet: return
    for t,v in rows:
        L=math.hypot(s16(v[1]),s16(v[2])); R=math.hypot(s16(v[3]),s16(v[4]))
        print(f"{t:12.3f} {kind(v):5s} {' '.join('%04x'%x for x in v)}   |L|={L:5.0f} |R|={R:5.0f}")
if __name__=='__main__': main()
