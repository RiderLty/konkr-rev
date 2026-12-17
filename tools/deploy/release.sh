#!/usr/bin/env bash
# release.sh —— 发布：打时间戳标签 → 推送 → 等 CI（测试 + 构建 + 发布）→ 下载并校验 Release 产物。
#
# 用法:
#   tools/deploy/release.sh                 # 发布当前 HEAD
#   tools/deploy/release.sh --deploy daily  # 发布后立刻部署 daily（等价于再执行 deploy.sh daily@<新标签>）
#
# 约定（用户 2026-12-17 授权 Agent 随时发布，不必再问）:
#   - 标签 v<YYYYMMDD>-<HHMMSS>（CI 只认 v*）
#   - 只发布 main 上、已推送、工作区干净的 commit；设备上用的永远是 CI 测试并构建出的产物，不依赖本地环境
# 产物下载到 build/releases/<标签>/（gitignore）。
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd); cd "$ROOT"
DEPLOY=""
[ "${1:-}" = --deploy ] && DEPLOY=${2:?--deploy 需要 profile 名}
say() { printf '\033[1m[release]\033[0m %s\n' "$*"; }
die() { printf '\033[31m[release] ✗ %s\033[0m\n' "$*" >&2; exit 1; }

REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner) || die "gh 不可用或未登录"
[ "$(git rev-parse --abbrev-ref HEAD)" = main ] || die "只从 main 发布"
[ -z "$(git status --porcelain --untracked-files=no)" ] || die "工作区有未提交改动"
git fetch -q origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || die "HEAD 与 origin/main 不一致，先 push"
SHA=$(git rev-parse HEAD)

TAG=v$(date +%Y%m%d-%H%M%S)
say "标签 $TAG → ${SHA:0:12}"
git tag -a "$TAG" -m "release $TAG" && git push -q origin "$TAG"

say "等待 CI（测试 → 构建 → 发布）…"
RID=""
for _ in $(seq 1 30); do
  RID=$(gh run list -R "$REPO" -w build -b "$TAG" -L 1 --json databaseId -q '.[0].databaseId' 2>/dev/null || true)
  [ -n "$RID" ] && break; sleep 4
done
[ -n "$RID" ] || die "没找到 $TAG 的 CI 运行"
if ! gh run watch "$RID" -R "$REPO" --exit-status --interval 10 > /dev/null; then
  gh run view "$RID" -R "$REPO" --log-failed | tail -40 >&2
  die "CI 失败（https://github.com/$REPO/actions/runs/${RID}）。Release 未生成；标签 $TAG 保留作记录"
fi

OUT=build/releases/$TAG; mkdir -p "$OUT"
gh release download "$TAG" -R "$REPO" -D "$OUT" --clobber
( cd "$OUT" && sha256sum -c --quiet SHA256SUMS ) || die "下载的产物与 SHA256SUMS 不符"
say "✓ 已发布 https://github.com/$REPO/releases/tag/$TAG"
( cd "$OUT" && cat SHA256SUMS )

if [ -n "$DEPLOY" ]; then
  exec "$ROOT/tools/deploy/deploy.sh" "$DEPLOY@$TAG"
fi
