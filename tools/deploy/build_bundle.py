#!/usr/bin/env python3
"""把一个 profile 构建成可推到设备的 bundle（确定性构建：同一 commit 任何机器构建结果逐字节相同）。

用法:
  python3 -I tools/deploy/build_bundle.py daily              # → build/bundles/daily/ + build/konkr-daily.tar.gz
  python3 -I tools/deploy/build_bundle.py selftest --out-dir /tmp/b
  python3 -I tools/deploy/build_bundle.py --all              # 构建 profiles/ 下全部 profile（CI 用）

前置: clang(--target=aarch64-none-elf)、llvm-objdump（LLVM_OBJDUMP 或 PATH）、Unicorn 虚拟环境（KONKR_UC_PY）。

bundle 目录结构（= 设备上 /data/local/tmp/konkr/ 的结构）:
  konkr.sh                     设备端脚本（tools/deploy/konkr.sh 原样拷贝）
  manifest                     shell 可 source 的描述：PROFILE、KMODS、FEATURES、每个模块的 sha/build-id/原厂基线
  kmods/<模块>/<模块>.ko        构建期叠加好、已盖章 build-id 的补丁模块
  kmods/<模块>/hooks.sh         模块钩子
  features/<功能>/...           运行期功能（原样拷贝）
  SHA256SUMS                   以上所有文件的 sha256（deploy.sh 推送后在设备上逐个核对）
  BUILDINFO.json               构建详情（各补丁、测试结果），只给人看

确定性：BUNDLE_TIME 取 HEAD 的提交时间而不是当前时间；tar 内文件排序、mtime/uid 固定。
工作区有未提交改动时 BUNDLE_GIT 带 -dirty 后缀（CI 和发布版绝不会是 dirty）。
"""
import argparse, gzip, hashlib, io, json, os, re, shutil, subprocess, sys, tarfile, tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
KMOD_BUILD = os.path.join(ROOT, 'tools', 'module', 'kmod_build.py')
KONKR_SH = os.path.join(ROOT, 'tools', 'deploy', 'konkr.sh')
NAME_RE = re.compile(r'^[A-Za-z0-9_][A-Za-z0-9_.-]*$')


def die(msg):
    print(f'FAIL: {msg}', file=sys.stderr)
    sys.exit(1)


def sh_quote(s):
    return "'" + str(s).replace("'", "'\\''") + "'"


def read_conf(path):
    out = {}
    for line in open(path, encoding='utf-8'):
        line = line.strip()
        if line and not line.startswith('#') and '=' in line:
            k, v = line.split('=', 1)
            out[k.strip()] = v.strip()
    return out


def git(*args):
    try:
        return subprocess.run(['git', '-C', ROOT, *args], capture_output=True, text=True, check=True).stdout.strip()
    except Exception:
        return ''


def parse_profile(name):
    path = os.path.join(ROOT, 'profiles', f'{name}.conf')
    if not os.path.isfile(path):
        die(f'找不到 profiles/{name}.conf')
    kmods, features = [], []
    for n, raw in enumerate(open(path, encoding='utf-8'), 1):
        line = raw.split('#', 1)[0].split()
        if not line:
            continue
        kind, rest = line[0], line[1:]
        if kind == 'kmod':
            if len(rest) < 2:
                die(f'{name}.conf:{n}: kmod 需要 <模块> <关注点>=<版本>...')
            mod, patches = rest[0], rest[1:]
            if not NAME_RE.match(mod) or any(m == mod for m, _ in kmods):
                die(f'{name}.conf:{n}: 模块名非法或重复: {mod}')
            for p in patches:
                if not re.match(r'^[\w.-]+=[\w.-]+$', p):
                    die(f'{name}.conf:{n}: 补丁写法应为 关注点=版本: {p}')
            kmods.append((mod, patches))
        elif kind == 'feature':
            if len(rest) != 1 or not NAME_RE.match(rest[0]) or rest[0] in features:
                die(f'{name}.conf:{n}: feature 行应为 feature <功能名>（且不重复）')
            features.append(rest[0])
        else:
            die(f'{name}.conf:{n}: 未知指令 {kind}（只支持 kmod / feature）')
    if not kmods and not features:
        die(f'profile {name} 是空的')
    return kmods, features


def build(profile, out_dir, skip_tests=False):
    kmods, features = parse_profile(profile)
    if os.path.exists(out_dir):
        shutil.rmtree(out_dir)
    os.makedirs(out_dir)

    rev = git('rev-parse', '--short=12', 'HEAD') or 'nogit'
    if git('status', '--porcelain', '--untracked-files=no'):
        rev += '-dirty'
    when = git('log', '-1', '--format=%cd', '--date=format:%Y-%m-%d %H:%M:%S') or 'unknown'
    epoch = int(git('log', '-1', '--format=%ct') or 0)

    man = [f'# konkr bundle manifest —— 由 tools/deploy/build_bundle.py 生成，勿手改',
           f'PROFILE={sh_quote(profile)}', f'BUNDLE_GIT={sh_quote(rev)}', f'BUNDLE_TIME={sh_quote(when)}',
           f'KMODS={sh_quote(" ".join(m for m, _ in kmods))}',
           f'FEATURES={sh_quote(" ".join(features))}']
    info = {'profile': profile, 'git': rev, 'time': when, 'kmods': [], 'features': features}

    for mod, patches in kmods:
        mdir = os.path.join(ROOT, 'kmods', mod)
        mc = read_conf(os.path.join(mdir, 'module.conf'))
        dst = os.path.join(out_dir, 'kmods', mod)
        os.makedirs(dst)
        ko = os.path.join(dst, f'{mod}.ko')
        with tempfile.TemporaryDirectory() as td:
            js = os.path.join(td, 'r.json')
            cmd = [sys.executable, '-I', KMOD_BUILD, '--module', mdir, '--out', ko, '--json', js]
            for p in patches:
                cmd += ['--patch', p]
            if skip_tests:
                cmd.append('--skip-tests')
            print(f'── kmod {mod}: {" ".join(patches)}', flush=True)
            if subprocess.run(cmd).returncode != 0:
                die(f'kmod_build 失败: {mod}')
            r = json.load(open(js, encoding='utf-8'))
        if not r.get('stamped'):
            die(f'{mod}: 产物没有盖章 build-id，设备端无法识别')
        hooks = ''
        if mc.get('HOOKS'):
            shutil.copyfile(os.path.join(mdir, mc['HOOKS']), os.path.join(dst, 'hooks.sh'))
            hooks = f'kmods/{mod}/hooks.sh'
        p = f'KMOD_{mod}_'
        man += [f'{p}FILE={sh_quote(f"kmods/{mod}/{mod}.ko")}', f'{p}SHA256={r["sha256"]}', f'{p}BUILDID={r["buildid"]}',
                f'{p}STOCK={sh_quote(mc["STOCK_PATH"])}', f'{p}STOCK_SHA256={mc["BASE_SHA256"]}',
                f'{p}STOCK_BUILDID={mc["BASE_BUILDID"]}', f'{p}PATCHES={sh_quote(" ".join(patches))}',
                f'{p}HOOKS={sh_quote(hooks)}']
        info['kmods'].append(r)

    for f in features:
        src = os.path.join(ROOT, 'features', f)
        for s in ('apply.sh', 'revert.sh', 'status.sh'):
            if not os.path.isfile(os.path.join(src, s)):
                die(f'功能 {f} 缺少 {s}')
        shutil.copytree(src, os.path.join(out_dir, 'features', f),
                        ignore=shutil.ignore_patterns('README.md', '__pycache__', '.*'))

    shutil.copyfile(KONKR_SH, os.path.join(out_dir, 'konkr.sh'))
    open(os.path.join(out_dir, 'manifest'), 'w', encoding='utf-8').write('\n'.join(man) + '\n')
    json.dump(info, open(os.path.join(out_dir, 'BUILDINFO.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

    files = []
    for dp, dn, fn in os.walk(out_dir):
        dn.sort()
        for n in sorted(fn):
            files.append(os.path.relpath(os.path.join(dp, n), out_dir))
    files = sorted(x for x in files if x != 'SHA256SUMS')
    with open(os.path.join(out_dir, 'SHA256SUMS'), 'w') as fh:
        for rel in files:
            fh.write(f'{hashlib.sha256(open(os.path.join(out_dir, rel), "rb").read()).hexdigest()}  {rel}\n')
    files.append('SHA256SUMS')
    return files, epoch


def make_tar(out_dir, files, epoch, tar_path):
    """确定性 tar.gz：固定顺序、mtime、属主、权限；gzip 头不含文件名和时间。"""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w', format=tarfile.PAX_FORMAT) as tf:
        top = 'konkr'
        for rel in sorted(files):
            data = open(os.path.join(out_dir, rel), 'rb').read()
            ti = tarfile.TarInfo(f'{top}/{rel}')
            ti.size, ti.mtime, ti.uid, ti.gid, ti.uname, ti.gname = len(data), epoch, 0, 0, '', ''
            ti.mode = 0o755 if rel.endswith('.sh') else 0o644
            tf.addfile(ti, io.BytesIO(data))
    with open(tar_path, 'wb') as fh:
        with gzip.GzipFile(filename='', mode='wb', fileobj=fh, mtime=0) as gz:
            gz.write(buf.getvalue())
    return hashlib.sha256(open(tar_path, 'rb').read()).hexdigest()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('profile', nargs='?')
    ap.add_argument('--all', action='store_true', help='构建 profiles/ 下所有 profile')
    ap.add_argument('--out-dir', help='bundle 目录（默认 build/bundles/<profile>）；--all 时为父目录')
    ap.add_argument('--tar-dir', default=os.path.join(ROOT, 'build'), help='tar.gz 输出目录（默认 build/）')
    ap.add_argument('--skip-tests', action='store_true', help='跳过 Unicorn 回测（不要用于上机）')
    a = ap.parse_args()
    if a.all:
        profiles = sorted(f[:-5] for f in os.listdir(os.path.join(ROOT, 'profiles')) if f.endswith('.conf'))
    elif a.profile:
        profiles = [a.profile]
    else:
        ap.error('需要 <profile> 或 --all')
    os.makedirs(a.tar_dir, exist_ok=True)
    for prof in profiles:
        if not NAME_RE.match(prof):
            die(f'profile 名非法: {prof}')
        if a.out_dir:
            od = os.path.join(a.out_dir, prof) if a.all else a.out_dir
        else:
            od = os.path.join(ROOT, 'build', 'bundles', prof)
        files, epoch = build(prof, od, a.skip_tests)
        tp = os.path.join(a.tar_dir, f'konkr-{prof}.tar.gz')
        tsha = make_tar(od, files, epoch, tp)
        print(f'OK bundle {prof}: {os.path.relpath(od, os.getcwd())}  ({len(files)} 个文件)')
        print(f'   tar {tp}  sha256 {tsha}')
        for line in open(os.path.join(od, 'manifest'), encoding='utf-8'):
            if '_SHA256=' in line or '_BUILDID=' in line or line.startswith(('PROFILE', 'BUNDLE_GIT', 'FEATURES')):
                print('   ' + line.rstrip())


if __name__ == '__main__':
    main()
