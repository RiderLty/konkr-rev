#!/usr/bin/env bash
# 仓库自己的 shell 规则（shellcheck 查不出来）：
#   变量后面紧跟非 ASCII 字符（中文全角标点、汉字）时必须写成 ${VAR}。
#   bash 在 UTF-8 locale 下会把多字节字符当成变量名的一部分 → "VAR�: 未绑定的变量"。2026-12-17 一天内踩了三次。
set -u
cd "$(dirname "$0")/.." || exit 1
bad=$(git ls-files '*.sh' | xargs env LC_ALL=C grep -nE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~]' || true)
if [ -n "$bad" ]; then
  echo "✗ 变量后紧跟非 ASCII 字符，请改成 \${VAR}："; echo "$bad"; exit 1
fi
echo "✓ lint_shell：$(git ls-files '*.sh' | wc -l | tr -d ' ') 个脚本，无 \$VAR+中文 问题"
