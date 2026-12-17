# 07 · 待办与后续方向

## 手柄

- [ ] **开机自动加载**。现在每次重启都要手动执行 `tools/deploy/deploy.sh daily@latest`。`konkr.sh apply` 已经可重入、会自动提权、失败会回滚，所以自启方案只需要在开机后调用 `sh /data/local/tmp/konkr/konkr.sh apply`。可选方案：
  - 用一个有开机自启能力的 App（或 DroidDeck 配置）在开机后通过 `/dev/socket/xsud` 执行它；
  - 研究系统是否有可写的 init 脚本钩子（`/data/…` 下厂商脚本、`init.svc` 触发器）；
  - 任何方案都必须保留"insmod 失败就加载原厂模块"的回退，而且要在亮屏后再做模式恢复。
- [ ] v3.1 剩余风险：两根摇杆同向推满并保持时可能连续丢帧。可选改进：用向量长度判断（\|L\|、\|R\| 都 ≤ 32767 + 容差时放行），或者扩大补丁区（例如同时利用 0x1614 `brk` 等不可达位置，需要检查重定位）。
- [ ] 回报率 1000Hz 实验（docs/06），用户目前暂缓。
- [ ] 虚拟 DS5 + 机身陀螺仪（给 Moonlight 串流用）：调研完成，暂缓，见 docs/09。
- [ ] 息屏不注销手柄（keepdev）：进行中，见 `kmods/tc_mcu_joystick/keepdev/`。
- [ ] 统计亮屏后头几秒的 `Head check failed`/`data invalid` 密度，看错位是否集中在 MCU 刚上电之后（docs/04「息屏/亮屏」）。
- [ ] 弄清楚 SPI 错位的真正来源：DT 节点 5MHz 和控制器 50MHz 的关系、`mcu_delay` 与 MCU 固件响应时序、ROCKNIX 的"异步震动写入与轮询并发访问 SPI"假说（看 `ff_report_work` 是否和 `poll_work` 共用 `spi_lock`）。
- [ ] 研究 `mcu_key_val`/`mcu_stick_val`/`mcu_trigger_val` 的 store 函数：可能可以注入按键（自动化测试用）。
- [ ] 研究 `vendor.xbox_controller_simulator` 服务和 xpad 模式（`Microsoft X-Box 360 pad`）。
- [ ] 把证据反馈给 AYANEO 售后（docs/03 末尾的证据包），同时报告 xsu 后门的安全问题。

## 系统

- [ ] xsu 协议完整逆向（`firmware/stock/product_bin/xsud`）：是否有白名单或调用者校验？目前看没有。
- [ ] 分区与 OTA（`com.adups.fota`）：OTA 会不会覆盖 `/vendor_dlkm`，以及更新后驱动是否修复。系统更新后要重新比对 `tc_mcu_joystick.ko` 的 sha256（原厂 `f18cf542…`）。**如果变了，所有补丁地址都要重新确认。**
- [ ] 风扇曲线（`pwm-fan` 的 hwmon）、性能模式、RGB（gpio-keys 热键背后的服务）。
- [ ] DroidDeck PadBridge：如果以后有源码，可以在用户态做幽灵帧过滤，作为双保险。
