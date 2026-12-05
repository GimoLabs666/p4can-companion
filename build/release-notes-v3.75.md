### 新增：码表 / 仪表台

状态页「码表 / 仪表台」卡片进入，全屏、支持横屏，把手机当车辆仪表用。

![仪表台：实时数据](https://raw.githubusercontent.com/Kaiser-DMr/p4can-companion/main/docs/screenshots/cluster-tunnel.jpg)
![仪表台：Plaid 弹射（演示数据）](https://raw.githubusercontent.com/Kaiser-DMr/p4can-companion/main/docs/screenshots/cluster-plaid.jpg)

- **时空隧道背景**：三角形激光网格以透视纵深向中心延伸并持续流动，发光边缘、光脉冲；流速跟车速走
- **弹射起步**：加速度大时网格加速、视野前冲、脉冲连发、速度光线拉长；静止到 100 km/h 显示「0–100」成绩
- **核心信息**：超大车速、P/R/N/D 挡位、AP / NOA、电量（带电池条）、续航、方向盘扭矩；不显示转速
- **数据状态**：顶部实时 / 离线缓存 / 未连接 / 演示数据；单项过期、模拟、无数据分别标注。连上设备时不混入模拟值
- **低干扰**：网格平时低亮度、数字不做滚动动画、默认屏幕常亮（可关）；支持「减弱动态效果」，低电量模式降到 30 帧
- 适配不同尺寸：已在 iPhone 18 Pro 与 iPhone 17e 横竖屏核对

### 数据来源
车速来自固件 `/api/nag/stats`（0x257，P4 与 T2CAN 现有固件都有，不需要刷新固件）；电量 / 续航需要 batt 固件。

用 Sideloadly 重签安装，最低 iOS 17。**未做实车验证**：隧道动画为 60 帧，长时间使用比普通页面更耗电、更热。
