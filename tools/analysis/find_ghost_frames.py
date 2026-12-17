#!/usr/bin/env python3
"""在 getevent -lt 原始日志里找"幽灵帧": 同一 SYN_REPORT 帧内 >= N 个按键同时 DOWN。

用法:
  python3 -I tools/analysis/find_ghost_frames.py logs/<会话>/raw_input.log [--min 3] [--dev /dev/input/event8]
  （支持 .gz）
输出: 每个可疑帧的内核时间、DOWN 的键、HAT 变化、以及这些键多久后 UP（幽灵帧典型 4~8ms 全部弹起）。

背景: 本机幽灵帧固定为 key 位图 0x454F = A/B/X/Y + 十字左 + TL + THUMBL + MODE
（evdev 名: BTN_GAMEPAD BTN_EAST BTN_NORTH BTN_WEST BTN_TL BTN_THUMBL BTN_MODE + ABS_HAT0X=-1）。
若某键当时已按住，evdev 不会重复上报，所以会看到 6 个键。见 docs/03-ghost-input-investigation.md。
"""
import argparse, gzip, re, sys
from collections import defaultdict

LINE = re.compile(r'^\[\s*([0-9.]+)\]\s+(/dev/input/event\d+): (\S+)\s+(\S+)\s+(\S+)')
GHOST = {'BTN_GAMEPAD','BTN_SOUTH','BTN_EAST','BTN_NORTH','BTN_WEST','BTN_TL','BTN_THUMBL','BTN_MODE'}

def opener(p): return gzip.open(p,'rt',errors='replace') if p.endswith('.gz') else open(p,errors='replace')

def main():
    ap=argparse.ArgumentParser(); ap.add_argument('log'); ap.add_argument('--min',type=int,default=3)
    ap.add_argument('--dev',default='/dev/input/event8'); a=ap.parse_args()
    frame=[]; frames=[]
    for line in opener(a.log):
        m=LINE.match(line)
        if not m or m.group(2)!=a.dev: continue
        t,typ,code,val=float(m.group(1)),m.group(3),m.group(4),m.group(5)
        if typ=='EV_SYN':
            if frame: frames.append((t,frame)); frame=[]
        else: frame.append((typ,code,val))
    hits=0
    for i,(t,ev) in enumerate(frames):
        downs=[c for ty,c,v in ev if ty=='EV_KEY' and v=='DOWN']
        if len(downs)<a.min: continue
        hits+=1
        hat=[f"{c}={v}" for ty,c,v in ev if ty=='EV_ABS' and c.startswith('ABS_HAT')]
        up_at=None; pend=set(downs)
        for t2,ev2 in frames[i+1:i+50]:
            pend-= {c for ty,c,v in ev2 if ty=='EV_KEY' and v=='UP'}
            if not pend: up_at=t2; break
        dur=f"{(up_at-t)*1000:.1f}ms" if up_at else ">50帧未全UP"
        tag='GHOST(0x454F?)' if set(downs)<=GHOST and len(downs)>=5 else ''
        print(f"{t:14.6f}  {len(downs)}键 {' '.join(downs)} {' '.join(hat)}  全部UP用时 {dur} {tag}")
    print(f"# frames={len(frames)} hits={hits}", file=sys.stderr)

if __name__=='__main__': main()
