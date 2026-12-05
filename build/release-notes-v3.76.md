### 新增：仪表台 6 种码表样式

右上角菜单「码表样式」选择，或在仪表台上左右滑动切换，会记住上次的选择。

| 时空隧道 | Plaid 弹射 |
|---|---|
| ![时空隧道](https://raw.githubusercontent.com/Kaiser-DMr/p4can-companion/main/docs/screenshots/cluster-tunnel.jpg) | ![Plaid 弹射](https://raw.githubusercontent.com/Kaiser-DMr/p4can-companion/main/docs/screenshots/cluster-plaid.jpg) |
| **光爆** | **环形** |
| ![光爆](https://raw.githubusercontent.com/Kaiser-DMr/p4can-companion/main/docs/screenshots/cluster-burst.jpg) | ![环形](https://raw.githubusercontent.com/Kaiser-DMr/p4can-companion/main/docs/screenshots/cluster-ring.jpg) |
| **极简** | **赛道** |
| ![极简](https://raw.githubusercontent.com/Kaiser-DMr/p4can-companion/main/docs/screenshots/cluster-minimal.jpg) | ![赛道](https://raw.githubusercontent.com/Kaiser-DMr/p4can-companion/main/docs/screenshots/cluster-track.jpg) |

- **时空隧道**（默认）：三角形激光网格隧道，弹射起步时冲刺
- **Plaid 弹射**：参考 Model S Plaid 车机。D 挡停稳显示 LAUNCH READY 与起步灯；起步时黄灯依次熄灭、绿灯亮起，星空曲速跃迁（GOING TO PLAID）；跑完显示 0–100 km/h、60 ft、330 ft、1/8、1/4 mile 成绩和峰值 g
- **光爆**：暖色放射光束随车速拉长、缓慢旋转
- **环形**：发光圆环随车速由蓝变黄再变红，显示电池最高 / 最低温度、车外温度和你的车辆外观
- **极简**：超大斜体车速 + 能量条
- **赛道**：红色扇形扫过表示车速，两侧显示本次峰值与平均车速

### 其他改进
- 新增车外温度与电池包温度（来自现有固件，不用刷新固件）
- 适配 iPhone 18 Pro Max：6 种样式横竖屏都核对过，环形与 Plaid 竖屏重新排布

### 说明
- 加速度与 Plaid 分段成绩按车速（每秒 4 次）估算，误差零点几秒，没有反应时间，**仅供娱乐**
- 仪表台仍不显示转速；连上设备时不混入模拟数据
- **未做实车验证**。动画样式（时空隧道、Plaid）为 60 帧，长时间使用比普通页面更耗电、更热

用 Sideloadly 重签安装，最低 iOS 17。
