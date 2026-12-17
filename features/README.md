# features — 运行期功能

不改内核模块、靠脚本在运行期生效的改动（sysfs 调参、属性、服务配置……）。在 `profiles/*.conf` 里用 `feature <名字>` 启用，按书写顺序 apply、逆序 revert。

## 目录契约

```
features/<名字>/
  feature.conf   DESC=一句话说明
  apply.sh       使其生效
  revert.sh      完全撤销 apply 做的事
  status.sh      只读检查
  README.md      做什么、为什么、风险（不会推到设备上）
```

由 `konkr.sh` 执行，运行环境：

- **root**（经 xsu），SELinux 上下文 `u:r:xsud:s0`
- 当前目录 = 本功能目录；环境变量 `KONKR_DIR=/data/local/tmp/konkr`
- 自己的持久状态放 `$KONKR_DIR/state.d/<名字>*`（部署新 bundle 时不会被清掉）

必须遵守：

1. **apply / revert 幂等**：重复执行无害；已生效就打印「已生效，跳过」并 `exit 0`。开机后可能被执行很多次
2. 成功 `exit 0`，失败非 0；stdout 打印**一行**结果（会被记进 konkr.log）
3. `status.sh` 只读，打印一行，生效 `exit 0`、未生效 `exit 1`
4. 只用设备自带的 toybox/mksh 命令；不写 `/system` `/vendor` 等分区，不改全局安全设置（关 SELinux 等）
5. 如果 apply 改了某个值，先把原值存进 `state.d/`，revert 时恢复原值，不要硬编码「默认值」

模板：[`example-noop/`](example-noop/)（只写/删一个标记文件，`selftest` profile 用它验证管线）。
