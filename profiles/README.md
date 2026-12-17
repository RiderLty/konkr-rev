# profiles — 一组改动的命名组合

```
# 注释
kmod <模块> <关注点>=<版本> [<关注点>=<版本> ...]    同一模块的补丁在构建期叠成一个 .ko
feature <功能名>                                      按书写顺序 apply、逆序 revert
```

| profile | 内容 | 用途 |
|---|---|---|
| `daily` | ghostfix=v3.1 + keepdev=v1 | 日常：只放确认稳定的东西 |
| `exp-keepdev` | ghostfix=v3.1 + keepdev=v1 | 实验用，已于 2026-12-17 合进 daily（保留作记录） |
| `selftest` | ghostfix=v3.1 + example-noop | 验证 kmod 与 feature 两条管线 |

实验性改动另建 profile（例如 `exp-1000hz.conf`），不要直接改 `daily`。部署：`tools/deploy/deploy.sh <profile>`，详见 [docs/08](../docs/08-deploy-and-profiles.md)。
