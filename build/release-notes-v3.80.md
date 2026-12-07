### 兼容 baicyber/P4can-No-Reboot v3.29.3-src2（pressp2）固件

[baicyber/P4can-No-Reboot](https://github.com/baicyber/P4can-No-Reboot/releases/tag/v3.29.3-src2) 是基于 v3.29.3 的另一条固件线，接口和官方 3.35.x 不同。

**能用的**
- **灯光功能**：新增「爆闪设置」，可调远光触发方式（三连 / 按住 / 二合一）、远光时长（含不限时）、闪速、后雾灯时长和触发方式。说明按车型显示「左拨杆」或「方向盘远光按钮」；状态显示输入源、0x3C2 注入计数和后雾灯进度
- **SmartShift**：新增「右滚轮按压 → P」（关闭 / 单击 / 长按 0.6 秒），并显示右滚轮按键回读
- **TLSSC 免重启**：系统页读写这一系固件的开关

**这个固件没有的**：FSD、R79 计时、维护模式。App 逐个探测接口，探测不到就隐藏入口，不再出现点进去报错的页面。

### 修复：SmartShift 数值参数保存不上

以前用读出的字段名（如 `maxSpeedKph`）写入，固件只认 `maxKph` / `hardCutKph` / `pDeg` / `drDeg` / `obstacleDeg` / `obstacleCm`，一直返回 `missing settings`。官方 3.35.3 同样受影响。现在用正确参数名，一次提交全部改动。

### 说明

- 用 baicyber 接口模拟在模拟器上验证过；没有接真实设备
- 官方 3.35.x 与 eapnr 系列固件行为不变
- 用 Sideloadly 重签安装，最低 iOS 17
