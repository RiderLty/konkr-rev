#!/usr/bin/env python3
"""v1: 把 read_data 去重阈值 cmp w8,#2 改成 #1。用法: python3 -I patch_v1.py <stock.ko> <out.ko>"""
import sys, hashlib
src,dst=sys.argv[1],sys.argv[2]
b=bytearray(open(src,'rb').read()); off=0x45f4+0x1540
assert b[off:off+4]==bytes.fromhex('1f090071'), '原厂字节不符，底包不是 f18cf542… 吗？'
b[off:off+4]=bytes.fromhex('1f050071'); open(dst,'wb').write(b)
print('sha256',hashlib.sha256(b).hexdigest())   # 期望 fdeeac5a1897a9730d246954fdbaea1f12ab4607aa4d719aa919af861b60665f
