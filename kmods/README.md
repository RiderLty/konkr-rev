# kmods — 内核模块补丁

一个子目录对应一个要改的内核模块；模块下一个子目录对应一个**关注点**（一个独立问题），关注点下面一个子目录对应一个**版本**。

```
kmods/<模块>/module.conf             原厂基线（sha256 + build-id）、设备上的原厂路径、钩子
kmods/<模块>/hooks.sh                设备端钩子：换模块前后做什么、怎么验证
kmods/<模块>/<关注点>/<版本>/         patch.conf + stub.s + README.md
```

同一模块的多个关注点在**构建期**叠成一个 `.ko`（一个模块在内核里只能有一个实例）。用哪些版本由 `profiles/*.conf` 决定。
构建：`tools/module/kmod_build.py`；部署：`tools/deploy/deploy.sh <profile>`。完整说明见 [docs/08](../docs/08-deploy-and-profiles.md)，改模块的安全流程见 [docs/05](../docs/05-kernel-module-hotpatch.md)。

| 模块 | 关注点 | 当前推荐 | 说明 |
|---|---|---|---|
| `tc_mcu_joystick` | `ghostfix` | `v3.1` | 内置手柄 SPI 驱动：拦截幽灵按键帧 |
| `tc_mcu_joystick` | `keepdev` | `v1` | 息屏时不注销手柄，亮屏后设备不变 |
