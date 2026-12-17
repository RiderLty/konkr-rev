#!/usr/bin/env python3
"""把一个内核模块的若干「关注点」补丁叠加成一个 .ko（构建期组合）。

同一个模块在内存里只能有一个 .ko，所以改同一模块的多个功能必须在这里叠进同一个文件，
而不是各 insmod 各的。见 docs/08-deploy-and-profiles.md。

用法:
  python3 -I tools/module/kmod_build.py --module kmods/tc_mcu_joystick \\
      --patch ghostfix=v3.1 [--patch report-rate=v1] --out /tmp/x.ko [--json result.json]
      [--no-stamp] [--skip-tests]

流程（任何一步失败都不写输出文件）:
  1. 读 module.conf，校验仓库里的原厂基线 sha256 == BASE_SHA256
  2. 逐个读 <关注点>/<版本>/patch.conf：
       STATUS=crashed → 拒绝；STATUS=superseded → 警告但允许
       同一关注点只能选一个版本；所有补丁的 [START,END) 区间不得重叠
  3. 复现校验：每个补丁「单独」打在原厂基线上，sha256 必须等于 STANDALONE_SHA256
  4. 链式叠加：基线 → 补丁1 → 补丁2 …（每一步都由 build_patch.py 做 5 项静态检查）
  5. 盖章：把 .note.gnu.build-id 改写为 sha1(本文件且 build-id 清零)[:20]。
     设备上 /sys/module/<模块>/notes/.note.gnu.build-id 能读到运行中模块的 build-id，
     konkr.sh status 就是靠它如实判断「现在跑的到底是哪个 .ko」。--no-stamp 用于复现历史产物。
  6. 测试：对每个声明了 TEST_RULE 的补丁，用 Unicorn 在「最终叠加产物」上跑 emulate_readdata.py
"""
import argparse, hashlib, json, os, shutil, struct, subprocess, sys, tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
BUILD_PATCH = os.path.join(ROOT, 'tools', 'module', 'build_patch.py')
EMULATE = os.path.join(ROOT, 'tools', 'module', 'emulate_readdata.py')
UC_PY = os.environ.get('KONKR_UC_PY', '/tmp/uc-venv/bin/python')


def die(msg):
    print(f'FAIL: {msg}', file=sys.stderr)
    sys.exit(1)


def read_conf(path):
    if not os.path.isfile(path):
        die(f'找不到 {os.path.relpath(path, ROOT)}')
    out = {}
    for line in open(path, encoding='utf-8'):
        line = line.strip()
        if not line or line.startswith('#') or '=' not in line:
            continue
        k, v = line.split('=', 1)
        out[k.strip()] = v.strip()
    return out


def sha256(b): return hashlib.sha256(b).hexdigest()


def sections(buf):
    shoff = struct.unpack_from('<Q', buf, 0x28)[0]
    shes, shn, shstr = struct.unpack_from('<HHH', buf, 0x3a)
    def sh(i): return struct.unpack_from('<IIQQQQ', buf, shoff + i * shes)
    stro = sh(shstr)[4]
    out = {}
    for i in range(shn):
        nm, typ, fl, ad, off, sz = sh(i)
        out[buf[stro + nm:buf.index(b'\0', stro + nm)].decode()] = (off, sz)
    return out


def buildid_slot(buf):
    """返回 build-id 描述符在文件中的 (offset, length)。"""
    off, sz = sections(buf)['.note.gnu.build-id']
    namesz, descsz, typ = struct.unpack_from('<III', buf, off)
    name_end = off + 12 + ((namesz + 3) & ~3)
    if typ != 3 or buf[off + 12:off + 12 + namesz] != b'GNU\0':
        die('.note.gnu.build-id 格式不认识')
    return name_end, descsz


def get_buildid(buf):
    o, n = buildid_slot(buf)
    return buf[o:o + n].hex()


def stamp(buf):
    buf = bytearray(buf)
    o, n = buildid_slot(buf)
    tmp = bytearray(buf); tmp[o:o + n] = b'\0' * n
    buf[o:o + n] = hashlib.sha1(tmp).digest()[:n]
    return bytes(buf)


def apply_one(src_bytes, pdir, pc, td, tag):
    src = os.path.join(td, f'{tag}.in.ko'); dst = os.path.join(td, f'{tag}.out.ko')
    open(src, 'wb').write(src_bytes)
    r = subprocess.run([sys.executable, '-I', BUILD_PATCH, '--ko', src,
                        '--stub', os.path.join(pdir, pc.get('STUB', 'stub.s')),
                        '--start', pc['START'], '--end', pc['END'], '--out', dst],
                       capture_output=True, text=True)
    if r.returncode != 0 or not os.path.exists(dst):
        die(f'{tag}: build_patch.py 检查未通过\n{r.stdout}{r.stderr}')
    return open(dst, 'rb').read()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--module', required=True, help='kmods/<模块> 目录')
    ap.add_argument('--patch', action='append', default=[], help='<关注点>=<版本>，可多次')
    ap.add_argument('--out', required=True)
    ap.add_argument('--json')
    ap.add_argument('--no-stamp', action='store_true')
    ap.add_argument('--skip-tests', action='store_true')
    a = ap.parse_args()

    mdir = os.path.abspath(a.module)
    mc = read_conf(os.path.join(mdir, 'module.conf'))
    base = open(os.path.join(ROOT, mc['BASE_FILE']), 'rb').read()
    if sha256(base) != mc['BASE_SHA256']:
        die(f'原厂基线 sha256 不符：{sha256(base)} != {mc["BASE_SHA256"]}')
    if get_buildid(base) != mc['BASE_BUILDID']:
        die('原厂基线 build-id 与 module.conf 不符')
    if not a.patch:
        die('至少要选一个 --patch <关注点>=<版本>')

    chosen, seen, ranges = [], set(), []
    for sel in a.patch:
        if '=' not in sel:
            die(f'--patch 格式应为 关注点=版本：{sel}')
        concern, ver = sel.split('=', 1)
        if concern in seen:
            die(f'关注点 {concern} 被选了不止一个版本')
        seen.add(concern)
        pdir = os.path.join(mdir, concern, ver)
        pc = read_conf(os.path.join(pdir, 'patch.conf'))
        st = pc.get('STATUS', 'ok')
        if st == 'crashed':
            die(f'{sel} 标记为 STATUS=crashed（会死机），禁止构建。见 {os.path.relpath(pdir, ROOT)}/README.md')
        if st == 'superseded':
            print(f'WARN: {sel} 已被取代（STATUS=superseded），仅用于复现/对比')
        s, e = int(pc['START'], 0), int(pc['END'], 0)
        for (s2, e2, other) in ranges:
            if s < e2 and s2 < e:
                die(f'区间重叠：{sel} [{s:#x},{e:#x}) 与 {other} [{s2:#x},{e2:#x})。'
                    '改同一段代码的两个功能必须合并成一个关注点的新版本')
        ranges.append((s, e, sel))
        chosen.append((sel, pdir, pc))

    with tempfile.TemporaryDirectory() as td:
        # 3. 每个补丁单独复现
        for i, (sel, pdir, pc) in enumerate(chosen):
            alone = apply_one(base, pdir, pc, td, f'alone{i}')
            want = pc.get('STANDALONE_SHA256')
            got = sha256(alone)
            if want and got != want:
                die(f'{sel} 单独构建不可复现：{got} != STANDALONE_SHA256 {want}')
            print(f'OK  {sel:<22} [{pc["START"]},{pc["END"]})  单独构建 sha256 {got[:16]}…' +
                  ('（与记录一致）' if want else '（未记录期望值）'))
        # 4. 链式叠加
        cur = base
        for i, (sel, pdir, pc) in enumerate(chosen):
            cur = apply_one(cur, pdir, pc, td, f'chain{i}')
        if not a.no_stamp:
            cur = stamp(cur)
        out_sha, out_bid = sha256(cur), get_buildid(cur)
        if not a.no_stamp and out_bid == mc['BASE_BUILDID']:
            die('盖章后 build-id 仍等于原厂，设备端将无法区分')
        final = os.path.join(td, 'final.ko'); open(final, 'wb').write(cur)

        # 6. 测试（在最终产物上跑）
        tested = []
        for sel, pdir, pc in chosen:
            rule = pc.get('TEST_RULE')
            if not rule:
                continue
            if a.skip_tests:
                print(f'WARN: 跳过 {sel} 的仿真测试（--skip-tests）'); continue
            if not os.path.exists(UC_PY):
                die(f'找不到 Unicorn 环境 {UC_PY}：python3 -m venv /tmp/uc-venv && /tmp/uc-venv/bin/pip install unicorn '
                    '（或设置 KONKR_UC_PY）')
            cmd = [UC_PY, '-I', EMULATE, '--ko', final, '--rule', rule,
                   '--random', pc.get('TEST_RANDOM', '20000')]
            for lg in pc.get('TEST_LOGS', '').split():
                cmd += ['--log', os.path.join(ROOT, lg)]
            if pc.get('TEST_MAX_DEBUG_REJECT'):
                cmd += ['--max-debug-reject', pc['TEST_MAX_DEBUG_REJECT']]
            r = subprocess.run(cmd, capture_output=True, text=True, cwd=ROOT)
            last = (r.stdout.strip().splitlines() or [''])[-1]
            if r.returncode != 0:
                die(f'{sel} 仿真测试失败\n{r.stdout}{r.stderr}')
            print(f'OK  {sel:<22} 仿真测试（rule={rule}）: {last}')
            tested.append(sel)

        os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
        shutil.copyfile(final, a.out)

    print(f'OUT {a.out}\n    sha256   {out_sha}\n    build-id {out_bid}' +
          ('' if a.no_stamp else '（已盖章）'))
    if a.json:
        json.dump({'module': mc['NAME'], 'patches': [c[0] for c in chosen], 'sha256': out_sha,
                   'buildid': out_bid, 'stamped': not a.no_stamp, 'tested': tested,
                   'stock_path': mc['STOCK_PATH'], 'stock_sha256': mc['BASE_SHA256'],
                   'stock_buildid': mc['BASE_BUILDID'], 'hooks': mc.get('HOOKS', '')},
                  open(a.json, 'w'), ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main()
