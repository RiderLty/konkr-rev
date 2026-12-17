#!/usr/bin/env bash
# 全部测试。CI 每次 push / 打标签都会跑（.github/workflows/build.yml），失败则不会构建、不会发布。
# 本机：tests/run_all.sh            （设备端脚本用本机有的 shell 跑：mksh 优先，其次 dash、sh）
# 只跑一部分：tests/test_konkr_sh.sh mksh ；tests/test_build.sh
set -u
cd "$(dirname "$0")/.." || exit 1
rc=0
tests/lint_shell.sh || rc=1
shells=${KONKR_TEST_SHELLS:-}
if [ -z "$shells" ]; then for s in mksh dash; do command -v $s >/dev/null && shells="$shells $s"; done; fi
[ -n "$shells" ] || shells="sh"
for s in $shells; do tests/test_konkr_sh.sh "$s" || rc=1; echo; done
tests/test_build.sh || rc=1
echo; [ $rc = 0 ] && echo "全部测试通过" || echo "有测试失败"
exit $rc
