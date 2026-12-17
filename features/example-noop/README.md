# example-noop

无副作用的样板功能：`apply` 在设备上写 `$KONKR_DIR/state.d/example-noop`，`revert` 删掉它，`status` 检查它。

两个用途：
1. `profiles/selftest.conf` 用它验证 feature 管线（apply → status → revert）是否正常。
2. 新建运行期功能时复制本目录作模板（见 `features/README.md`）。
