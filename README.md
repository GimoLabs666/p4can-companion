<div align="center">

# P4管家 · P4CAN Companion

P4-CAN Universal / T2CAN Universal 的原生 iOS / iPadOS / macOS 控制台<br>
Native iOS / iPadOS / macOS companion for P4-CAN Universal and T2CAN Universal

[![version](https://img.shields.io/badge/version-3.81%20(102)-34C759?style=flat-square)](https://github.com/Kaiser-DMr/p4can-companion/releases/latest) [![iOS](https://img.shields.io/badge/iOS-17%2B-007AFF?style=flat-square&logo=apple)](#下载与安装) [![macOS](https://img.shields.io/badge/macOS-14%2B-007AFF?style=flat-square&logo=apple)](#下载与安装) [![license](https://img.shields.io/badge/license-GPL--3.0-FF9500?style=flat-square)](LICENSE)

**[下载 / Download](https://github.com/Kaiser-DMr/p4can-companion/releases/latest)** · [简体中文](#简体中文) · [English](#english)

</div>

> [!WARNING]
> 本项目与 Tesla, Inc. 无关联。CAN 注入有风险，请只在驻车或封闭场地使用，并遵守当地法律。<br>
> Not affiliated with Tesla, Inc. CAN injection is risky. Use only while parked or on a closed course, and follow local laws.

<table align="center">
  <tr>
    <td align="center"><img src="docs/screenshots/status.png" width="230" alt="状态页"><br><sub><b>状态</b> · Status</sub></td>
    <td align="center"><img src="docs/screenshots/features.png" width="230" alt="功能页"><br><sub><b>功能</b> · Features</sub></td>
    <td align="center"><img src="docs/screenshots/lighting.png" width="230" alt="灯光功能"><br><sub><b>灯光</b> · Lighting</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/vehicle-appearance.png" width="230" alt="车辆外观"><br><sub><b>车辆外观</b> · Vehicle Appearance</sub></td>
    <td align="center"><img src="docs/screenshots/live-activity.jpg" width="230" alt="锁屏实时活动"><br><sub><b>锁屏实时活动</b> · Live Activity</sub></td>
    <td align="center"><img src="docs/screenshots/t2-status.png" width="230" alt="T2CAN 状态页"><br><sub><b>T2CAN 状态</b> · T2CAN Status</sub></td>
  </tr>
</table>

<p align="center"><b>仪表台 · 6 种码表样式</b>（iPhone 18 Pro Max 横屏，演示数据）<br><sub>Cluster · 6 styles (iPhone 18 Pro Max, landscape, demo data)</sub></p>

<table align="center">
  <tr>
    <td align="center"><img src="docs/screenshots/cluster-tunnel.jpg" width="440" alt="时空隧道"><br><sub><b>时空隧道</b> · Time Tunnel</sub></td>
    <td align="center"><img src="docs/screenshots/cluster-plaid.jpg" width="440" alt="Plaid 弹射"><br><sub><b>Plaid 弹射</b> · Plaid Launch</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/cluster-burst.jpg" width="440" alt="光爆"><br><sub><b>光爆</b> · Light Burst</sub></td>
    <td align="center"><img src="docs/screenshots/cluster-ring.jpg" width="440" alt="环形"><br><sub><b>环形</b> · Ring</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/cluster-minimal.jpg" width="440" alt="极简"><br><sub><b>极简</b> · Minimal</sub></td>
    <td align="center"><img src="docs/screenshots/cluster-track.jpg" width="440" alt="赛道"><br><sub><b>赛道</b> · Track</sub></td>
  </tr>
</table>

---

## 简体中文

### 简介

支持两种硬件：

- **P4-CAN Universal**（ESP32-P4，三路 CAN）
- **T2CAN Universal**（LilyGO T-2Can，MCP2515 + TWAI 两路 CAN）

SwiftUI + UIKit，不是网页套壳；所有状态直接来自设备 HTTP API，写入后回读校验。

### 下载与安装

- 从 [Releases](https://github.com/Kaiser-DMr/p4can-companion/releases) 下载 ad-hoc IPA，用 AltStore / Sideloadly 以自己的 Apple ID 重签安装
- **系统要求：** 最低 iOS / iPadOS 17.0（Mac 需 macOS 14 及以上）。不支持 iOS 15 / 16：用巨魔（TrollStore）等方式强行安装后会启动即闪退
- 锁屏 / 灵动岛实时活动要求主 App 与 Widget 用同一 Team 签名（AltStore / Sideloadly / zsign 均可）
- **更新提示：** App 回到前台时检查本仓库 Release（每 6 小时最多一次），有新版本时弹窗，可选择前往更新、下次再说或不再提示该版本
- **固件单独仓库：** [P4CAN-固件-封禁重启修复](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix) · 3.35.3 中英文 + 前后爆闪 + 封禁/TLSSC 恢复免重启（eapnr3），REV1/REV3 八个包、源码与原理文档

### 硬件兼容

| 硬件 | CAN | App 适配 |
|---|---|---|
| P4-CAN Universal | 3 路 TWAI：BODY / CHASSIS / PARTY | 全部功能，含 GPIO、灯光爆闪、SmartShift、R79 时序 |
| T2CAN Universal | 2 路：MCP2515（CAN A）+ TWAI（CAN B） | 状态/NAG/ISA/DMS/TLSSC/ALC/踏板/预热/R79/FSD/Service Mode 等；P4 专属项自动隐藏 |

设备家族由 `/api/system/stats` 自动识别（P4 看 `chipModel`，T2 看 `mcpReady`），无需手动切换。

### 功能

底部四个标签：**状态 / 功能 / 蓝牙 / 系统**。

- **状态**：车辆图、设备在线、固件版本、CAN 收发与 Bus-Off（P4 三路；T2 两路 MCP2515 + TWAI）、挡位 / AP / NOA / 扭矩、扭矩趋势、电池信息（固件提供时）；点「电池」卡片查看健康度、容量对比与健康度趋势（batt 固件）
- **码表 / 仪表台**：状态页「码表 / 仪表台」卡片进入，全屏、支持横屏，把手机当车辆仪表用（见下方「仪表台」）
- **功能**：**灯光**（P4 专属爆闪）→ **功能**（NAG、ISA、DMS、限速、BlinkA、召唤、TLSSC、ALC、踏板、AP 加速/回收、灯光功能、电池预热，以及 R79 AP/状态、车窗、研究捕获、DMS 捕获、Mode H 等实验工具）→ **实验**（R79、FSD、SmartShift、地区、Lane Change、常驻 AP、Developer Test）。两列圆角卡片，支持搜索、长按置顶
- **蓝牙**：S3XY 按键扫描/配对/连接、单击/双击/长按动作绑定、自动重连、日志导出
- **App 语言**：简体中文、繁體中文（台湾用语）、English；默认跟随系统，可在「系统 → 语言」单独选择，也可在 iOS「设置 → P4管家 → 语言」指定
- **系统**：车型卡片与更改车型（P4 5 种 / T2 6 种含 Model S/X）、车辆外观、锁屏/灵动岛实时活动、语言（P4 设备网页 EN/简中/繁中）、无线、外观、刷新间隔、CAN GPIO（仅 P4）、诊断/恢复、OTA 升级、重启、两级重置、恢复出厂、Service Mode、诊断导出

#### 车辆图与实时活动

- **车辆图：** 特斯拉配置器官方车图，覆盖 Model Y（新款、旧款、Model Y L）、Model 3（新款、旧款）、Model S / X（2016–2021、2021 起）共 88 个版本，可在「系统 → 车辆外观」选择车型、版本、车漆与轮毂；默认跟随设备车型
- 按挡位切换视角（P 斜前方、D / N 侧面、R 斜后方）；未连接时大图，连接后缩小到标题右侧
- 车图首次显示需要联网，之后保存在本机，启动即显示；无网络时显示内置车型图
- **锁屏 / 灵动岛：** 「车辆外观」车图、挡位徽章、电量 / 续航 / AP / 扭矩、三路总线在线与每秒收帧数、NAG / 爆闪 / TLSSC；断开连接时显示总线离线，1 分钟后结束
- 开着实时活动时，App 切到后台或锁屏后会用静音音频保活，继续轮询设备并更新锁屏与灵动岛（不出声、不打断音乐）；设备离线超过 1 分钟、关闭实时活动或回到前台时自动停止。保活会多一些耗电

#### 按固件显示的页面

新功能页面按固件能力自动显示，不会在旧固件上留下死入口：

- **灯光功能**：AP 强制远光、动态刹车灯（关/轻踩/重踩）、官方远光/后雾爆闪开关与运行状态
- **Developer Test**：CHASSIS 0x3FD 六路 UI 信号覆盖 + 原厂读值
- **召唤版本标识**：0x259 `APP_summonVersionIdentifier`，P 档/召唤门控
- **语言**：写 `/api/dashboard/language`，只改设备网页语言，不改 App
- **Service Mode**：进入维护模式、中国市场恢复帧、TLSSC 0x331 强制注入与间隔（10–60000 ms）
- **NAG 高级参数**：新增「变道时暂停」

### 仪表台

状态页点「码表 / 仪表台」进入。横放手机铺满屏幕，竖放为上下排列；从 iPhone 17e 到 18 Pro Max、iPad 按屏幕尺寸等比缩放。

**6 种码表样式**，右上角菜单「码表样式」选择，或在仪表台上**左右滑动**切换（会记住上次的选择）：

| 样式 | 特点 |
|---|---|
| 时空隧道（默认） | 三角形激光网格透视隧道持续流动，弹射起步时冲刺 |
| Plaid 弹射 | 参考 Model S Plaid 车机：D 挡停稳显示 LAUNCH READY 与起步灯，起步时黄灯依次熄灭、绿灯亮起、星空曲速跃迁（GOING TO PLAID），跑完显示 0–100 km/h、60 ft、330 ft、1/8、1/4 mile 成绩 |
| 光爆 | 暖色放射光束随车速拉长、缓慢旋转，车速在右侧 |
| 环形 | 发光圆环表盘（蓝 → 黄 → 红随车速），左侧电池最高 / 最低温度与车外温度，右侧车辆外观图 |
| 极简 | 超大斜体车速 + 能量条，四角温度 / 扭矩 / 续航 |
| 赛道 | 红色扇形从 12 点顺时针扫过表示车速，两侧本次峰值与平均车速 |

通用：

- **背景「时空隧道」**：三角形激光网格以透视纵深向画面中心延伸，持续朝你流动；线条带发光边缘，光脉冲每隔几秒从远处扫过。流速跟车速走，停车时缓慢漂移
- **弹射起步**：按车速变化估算加速度（约 0.3 g 起触发，0.6 g 最强），网格流速最多 2.8 倍、视野前冲、脉冲连发、速度光线拉长；静止起步到 100 km/h 后显示「0–100」成绩 10 秒
- **前景信息**：车速、P / R / N / D、AP / NOA、电量、续航、扭矩，各样式按自己的布局排；不显示转速
- **数据来源**：车速 `/api/nag/stats` 的 `vehicleSpeedKph`（0x257，P4 与 T2CAN 都有，4 Hz）；挡位 `r79.gearName`；电量 / 续航来自 batt 固件的电池数据；扭矩 / AP `nag`，NOA `blink`；车外温度与电池包温度 `/api/preheat/stats`（10 秒一次）
- **加速度与计时**：由车速变化估算加速度（g）；Plaid 弹射的分段成绩按车速对时间积分估算，误差零点几秒，没有反应时间，仅供娱乐
- **数据状态**：顶部显示实时（绿）/ 离线显示缓存及几秒前（橙）/ 未连接（红）/ 演示数据（蓝，注明非车辆真实读数）；单项过期、模拟、无数据分别标注
- **不混入假数据**：连上设备时，缺失的项显示「--」。只有完全离线且无缓存，或在右上角菜单选「演示数据」时，才用模拟工况（含 0–100 约 4 秒的弹射）
- **低干扰**：网格平时约三分之一亮度、近处大圈提前淡出，读数压在深色底板上；数字直接跳到新值不做滚动动画。默认保持屏幕常亮（菜单可关）；「减弱动态效果」时只保留缓慢漂移；低电量模式降到 30 帧
- **接入新数据源**：实现 `ClusterDataSource`（`Features/Cluster/ClusterData.swift`），界面不用改
- **新增样式**：在 `ClusterSkin` 加一项，在 `Features/Cluster/ClusterSkins.swift` 写对应视图

### TSL9 蓝牙模块（只读）

「系统 → TSL9 蓝牙模块」。TSL9（非凡司令官）是另一家的蓝牙模块，走 BLE，不经过 Wi-Fi：

- **连接**：服务 `FFF0`、特征 `FFF1`（写 + 通知），帧格式 `55 7F CMD LEN PAYLOAD SUM`
- **密码**：模块自己的密码，存在本机钥匙串，验证通过前不读车辆状态
- **只读内容**：模块信息（蓝牙 / 固件版本）、车速、挡位、电量、里程、车内 / 车外温度、前后备箱
- **仪表台**：数据来源里可选「TSL9 蓝牙」，没接 P4 也能用码表
- **不含车控写入**：门锁、座椅、灯光等写操作没有做。协议是社区逆向整理的，写入类动作风险高
- 模拟器没有蓝牙，调试版有「载入虚拟设备数据」看界面；协议本身有离线测试（`Tests/TSL9Protocol`）

### 固件兼容

| 固件 | 支持情况 |
|---|---|
| 官方 v3.29.3 | 基础功能；无爆闪接口时自动隐藏爆闪入口 |
| 自编 v3.29.3 + 爆闪（fix5） | 独立的前/后爆闪页 |
| 自编 v3.35.3-strobe-app | 3.35.3 全部功能 + 前后爆闪 + App 一键触发（中/英，REV1/REV3） — [下载](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix/releases/tag/fw-3.35.3-strobe-app) |
| 自编 v3.35.3-strobe1-zh | 上一版的纯中文包（已被上面的新包覆盖） — [下载](https://github.com/Kaiser-DMr/p4can-companion/releases/tag/fw-3.35.3-strobe1) |
| 自编 v3.35.3-eapnr4-batt2 | 封禁重启修复 eapnr4 + 电池电量 / 健康度（中/英，REV1/REV3）；Model Y L 不改写 0x331 — [下载](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix/releases/tag/fw-eapnr4) |
| 自编 T2CAN v3.30.3-batt2 | 上游 T2CAN 3.30.3 + 电池电量 / 健康度（中/英） — [下载](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix/releases/tag/fw-batt2) |
| 自编 v3.35.3-eapnr3 | 爆闪 + TLSSC 免重启（每次车辆唤醒补发、车端接管即停，修复封禁后车机重启；中/英，REV1/REV3） — [下载](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix/releases/tag/fw-3.35.3-eapnr3) |
| 自编 v3.35.3-eapnr2 | 已撤下：补发帧长度错误、P4 重启也补发，请改用 eapnr3 |
| 自编 v3.35.3-eapnr1-zh | 上一版免重启（运行中开恢复会重复补帧，已被 eapnr2 取代） — [下载](https://github.com/Kaiser-DMr/p4can-companion/releases/tag/fw-3.35.3-strobe1) |
| 官方 v3.35.6 | 灯光页内远光/后雾爆闪、Developer Test、语言、Service 强制注入、召唤版本 |
| 官方 v3.35.8 | 语言（EN / 简中 / 繁中）、灯光爆闪与动态刹车灯、R79 驻车/召唤暂停、内置 0x331 缓存补发（TLSSC 免重启）；Service Mode 可看补发计数 |
| 官方 T2CAN v3.30.x | 两路 CAN、车型含 Model S/X、NAG/ISA/DMS/TLSSC/ALC/踏板/预热/R79/ULC/FSD/Service Mode；自动隐藏 P4 专属项 |

所有页面通过 `supportKey` 或端点探测（404 即隐藏）适配，不写死车型；Model 3 / Y / YL 通用。

### GPIO

固件默认（标准接线）：

| 总线 | TX | RX |
|---|---|---|
| CAN 1 BODY | 20 | 21 |
| CAN 2 CHASSIS | 22 | 23 |
| CAN 3 PARTY | 26 | 27 |

X179 线束：

| 总线 | TX | RX |
|---|---|---|
| BODY | 4 | 5 |
| CHASSIS | 2 | 3 |
| PARTY | 26 | 27 |

如果线束是反接版本，交换 BODY/CHASSIS：`BODY 2/3、CHASSIS 4/5`。
GPIO 存在独立 NVS（`p4gpio`），**跨 OTA 保留**；刷完新固件先确认三路 RX 再动车。

### 构建 App

要求：Xcode 16+、iOS 17+ / macOS 14+（Mac Catalyst）。

```bash
git clone https://github.com/Kaiser-DMr/p4can-companion.git
cd p4can-companion
open P4CANCompanion.xcodeproj
```

- Scheme：`P4CANCompanion`
- 无 SPM / CocoaPods 依赖
- 真机安装需要在 Signing & Capabilities 选择自己的 Team
- Release 构建可导出 ad-hoc IPA，用 AltStore / Sideloadly 自签安装

### 构建固件

固件源码在 `build/firmware-build/`：

- `P4-CAN-Universal-v3.35.3/`：英文 + 爆闪
- `P4-CAN-Universal-v3.35.3-zh/`：中文 Dashboard + 爆闪
- `3.35.3-爆闪移植.md`：移植点、产物哈希、GPIO 说明

```bash
cd build/firmware-build/P4-CAN-Universal-v3.35.3-zh
arduino-cli compile \
  --fqbn "esp32:esp32:esp32p4:ChipVariant=postv3,FlashSize=32M,PartitionScheme=app3M_fat9M_16MB,PSRAM=enabled,USBMode=hwcdc,CDCOnBoot=cdc,FlashMode=qio" \
  --output-dir ../../out-3353-zh .
```

- P4 v1.x 用 `ChipVariant=prev3`
- 中文页面：替换 `dashboard_source.html` 后运行 `python3 tools/build_dashboard.py`
- 官方 v3.35.6 / v3.35.8 源码未公开，App 通过 `/api/lighting/*`、`/api/r79/ap-control/*` 等接口兼容官方包

### 安全

- 本项目会直接向车辆 CAN 总线注入报文，可能导致车辆报错、功能异常或损坏；风险自负
- 只在驻车或封闭道路测试；不要在公共道路使用爆闪、强制远光等功能
- 不绕过任何法律法规或车辆安全机制
- 无任何明示或暗示担保

### 许可

GNU GPL v3.0，见 [LICENSE](LICENSE)。固件部分基于
[P4can-universal-unlock](https://github.com/06066060606060/P4can-universal-unlock)（GPL-3.0）；
第三方组件见 [NOTICE.md](NOTICE.md)。

---

## English

### Overview

Two boards are supported:

- **P4-CAN Universal** (ESP32-P4, three CAN buses)
- **T2CAN Universal** (LilyGO T-2Can, MCP2515 + TWAI, two CAN buses)

Built with SwiftUI + UIKit — not a web wrapper. Every value comes from the device HTTP API, and writes are read back for confirmation.

### Download and install

- Download the ad-hoc IPA from [Releases](https://github.com/Kaiser-DMr/p4can-companion/releases) and re-sign it with your own Apple ID using AltStore / Sideloadly
- **Requirements:** iOS / iPadOS 17.0 or later (macOS 14 or later on Mac). iOS 15 and 16 are not supported; installing anyway (for example with TrollStore) crashes on launch
- The Lock Screen / Dynamic Island Live Activity needs the app and the widget signed with the same Team (AltStore, Sideloadly and zsign all work)
- **Update check:** when the app returns to the foreground it checks this repository's Releases (at most once every 6 hours) and offers Update, Later, or Don't Remind Me for that version
- **Firmware repository:** [P4CAN Firmware — Ban / TLSSC Restore Reboot Fix](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix) · 3.35.3 EN/ZH, front/rear strobes plus the ban/restore no-reboot fix (eapnr3), eight packages, sources and design notes

### Hardware support

| Board | CAN | App coverage |
|---|---|---|
| P4-CAN Universal | 3 × TWAI: BODY / CHASSIS / PARTY | Everything, including GPIO, strobes, SmartShift and R79 timing |
| T2CAN Universal | 2 × CAN: MCP2515 (CAN A) + TWAI (CAN B) | Status, NAG, ISA, DMS, TLSSC, ALC, pedal, preheat, R79, FSD, Service Mode; P4-only pages are hidden |

The app detects the board from `/api/system/stats` (`chipModel` on P4, `mcpReady` on T2); no manual switch.

### Features

Four tabs: **Status / Features / Bluetooth / Settings**.

- **Status**: vehicle image, device online state, firmware, CAN buses (three on P4; MCP2515 + TWAI on T2) with RX/TX and bus-off counters, gear / AP / NOA / torque, torque trend, battery info when provided; tap the Battery card for health, a capacity comparison and the health trend (batt firmware)
- **Speedometer / Cluster**: open it from the Status page; full screen with landscape support, turning the phone into a vehicle cluster (see "Cluster" below)
- **Features**: **Lighting** (P4 only) → **Features** (NAG, ISA, DMS, vision speed, BlinkA, Summon, TLSSC, ALC, pedal, AP accel/regen, Lighting Features, preheat, plus lab tools such as R79 AP/status, window, research capture, DMS capture, Mode H) → **Experimental** (R79, FSD, SmartShift, country, lane change, continuous AP, Developer Test). Two-column rounded cards with search and long-press pinning
- **Bluetooth**: S3XY button scan/pair/connect, single/double/long-press action mapping, auto-reconnect, log export
- **App language**: Simplified Chinese, Traditional Chinese (Taiwan wording) and English. Follows the iPhone language by default; pick one in Settings → Language or in iOS Settings → P4管家 → Language
- **Settings**: vehicle profile (5 on P4, 6 on T2 including Model S/X), Vehicle Appearance, Live Activity, language (P4 dashboard EN/简体/繁體), wireless, appearance, refresh interval, CAN GPIO (P4 only), diagnostics/recovery, OTA, reboot, resets, factory reset, Service Mode, diagnostics export

#### Vehicle image and Live Activity

- **Vehicle image:** official Tesla configurator renders for 88 trims across Model Y (Juniper, legacy, Model Y L), Model 3 (Highland, legacy) and Model S / X (2016–2021, 2021+). Pick model, trim, paint and wheels in Settings → Vehicle Appearance; it follows the device's vehicle profile by default
- The view follows the gear (P front three-quarter, D / N side, R rear three-quarter); large while disconnected, compact beside the title once connected
- Images need a network connection the first time, are then stored on the device and appear on launch; without a network the built-in model image is shown
- **Lock Screen / Dynamic Island:** the Vehicle Appearance image, gear badge, battery / range / AP / torque, online state and frames per second for each bus, NAG / strobe / TLSSC; buses show offline after a disconnect and the activity ends after one minute
- While the Live Activity is on, the app stays alive in the background with silent audio and keeps polling the device, so the Lock Screen and Dynamic Island stay current (no sound, mixes with other audio). It stops after the device has been offline for 1 minute, when the Live Activity is turned off, or when the app returns to the foreground. This uses some extra battery

#### Firmware-gated pages

New pages appear only when the firmware supports them:

- **Lighting Features**: AP forced high beam, dynamic brake light (off/light/hard), official high-beam and rear-fog strobe toggles with running state
- **Developer Test**: six CHASSIS 0x3FD UI overrides plus stock readback
- **Summon Version**: 0x259 `APP_summonVersionIdentifier`, gated to P/summon
- **Language**: writes `/api/dashboard/language`; changes the device dashboard only
- **Service Mode**: enter service mode, China restore frames, TLSSC 0x331 force injection with 10–60000 ms interval
- **NAG advanced**: new “pause during lane change” toggle

### Cluster

Tap "Speedometer / Cluster" on the Status page. Turn the phone sideways for the full layout; in portrait it stacks vertically. Everything scales with the screen, from iPhone 17e to 18 Pro Max and iPad.

**Six styles**: pick one under "Style" in the top-right menu, or **swipe left / right** on the cluster (the choice is remembered):

| Style | What it looks like |
|---|---|
| Time Tunnel (default) | Triangular laser-grid tunnel flowing toward you, rushing on launch |
| Plaid Launch | Modelled on the Model S Plaid: LAUNCH READY and the tree when stopped in D; on launch the ambers drop one by one, green lights and the starfield jumps to warp (GOING TO PLAID); afterwards 0–100 km/h, 60 ft, 330 ft, 1/8 and 1/4 mile times |
| Light Burst | Warm rays that stretch and slowly turn with speed; speed on the right |
| Ring | Glowing ring (blue → yellow → red with speed), pack high / low and outside temperature on the left, your vehicle on the right |
| Minimal | Huge italic speed with an energy bar; temperatures, torque and range in the corners |
| Track | Red sweep from 12 o'clock for speed, session peak and average on the sides |

Common to all styles:

- **"Time tunnel" background**: a triangular laser grid recedes in perspective toward the centre and keeps flowing toward you, with glowing edges and a light pulse sweeping in every few seconds. Flow speed follows vehicle speed and drifts slowly when stopped
- **Launch**: acceleration is estimated from the speed signal (triggers from about 0.3 g, full at 0.6 g): up to 2.8× flow, a forward lunge of the view, back-to-back pulses and longer speed streaks. After a standing start to 100 km/h the 0–100 time is shown for 10 s
- **Readouts**: speed, P / R / N / D, AP / NOA, battery, range and torque, laid out per style. No RPM
- **Data**: speed from `/api/nag/stats` `vehicleSpeedKph` (0x257, on both P4 and T2CAN, 4 Hz); gear `r79.gearName`; battery and range from batt firmware; torque / AP from `nag`, NOA from `blink`; outside and pack temperature from `/api/preheat/stats` (every 10 s)
- **Acceleration and timing**: g is estimated from the speed signal; Plaid Launch split times integrate speed over time, so they are off by a few tenths, have no reaction time and are for fun only
- **Data status**: the top bar shows Live (green), Offline · cached with age (orange), Not connected (red) or Demo data (blue, labelled as not real vehicle data); stale, simulated and missing items are marked individually
- **No fake values while connected**: missing items show "--". Simulated data (including a ~4 s 0–100 launch) is used only when fully offline with no cache, or when Demo data is picked in the top-right menu
- **Low distraction**: the grid runs at about a third of full brightness, near rings fade out early, readouts sit on dark plates, and numbers jump straight to new values. The screen stays awake by default (toggle in the menu); Reduce Motion keeps only a slow drift; Low Power Mode drops to 30 fps
- **New data sources**: implement `ClusterDataSource` (`Features/Cluster/ClusterData.swift`); the UI does not change
- **New styles**: add a case to `ClusterSkin` and its view in `Features/Cluster/ClusterSkins.swift`

### TSL9 Bluetooth module (read-only)

Settings → TSL9 Bluetooth module. TSL9 is a third-party module that speaks BLE instead of Wi-Fi:

- **Connection**: service `FFF0`, characteristic `FFF1` (write + notify), frames `55 7F CMD LEN PAYLOAD SUM`
- **Password**: the module's own password, kept in the local keychain; vehicle status is not read before it passes
- **Read-only data**: module info (Bluetooth / firmware version), speed, gear, battery, odometer, cabin / outside temperature, frunk / trunk
- **Cluster**: pick "TSL9 Bluetooth" as the data source, so the cluster works without a P4
- **No writes**: lock, seat and lighting actions are not implemented. The protocol comes from community reverse engineering, and write actions carry real risk
- No Bluetooth in the simulator: debug builds can load virtual device data; the codec has offline tests in `Tests/TSL9Protocol`

### Firmware compatibility

| Firmware | Support |
|---|---|
| Official v3.29.3 | Core features; strobe entries hidden when endpoints are absent |
| Custom v3.29.3 + strobe (fix5) | Dedicated headlight / rear fog strobe pages |
| Custom v3.35.3-strobe-app | All v3.35.3 features + front/rear strobes + one-tap app trigger (EN/ZH, REV1/REV3) — [download](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix/releases/tag/fw-3.35.3-strobe-app) |
| Custom v3.35.3-strobe1-zh | Previous Chinese-only build (superseded) — [download](https://github.com/Kaiser-DMr/p4can-companion/releases/tag/fw-3.35.3-strobe1) |
| Custom v3.35.3-eapnr4-batt2 | Ban-reboot fix eapnr4 + battery SOC / health (EN/ZH, REV1/REV3); no 0x331 rewrite on Model Y L — [download](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix/releases/tag/fw-eapnr4) |
| Custom T2CAN v3.30.3-batt2 | Upstream T2CAN 3.30.3 + battery SOC / health (EN/ZH) — [download](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix/releases/tag/fw-batt2) |
| Custom v3.35.3-eapnr3 | Strobes + TLSSC no-reboot replay on every vehicle wake-up, yields to stock 0x331 (EN/ZH, REV1/REV3) — [download](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix/releases/tag/fw-3.35.3-eapnr3) |
| Custom v3.35.3-eapnr2 | Withdrawn: wrong replay frame length and replays on P4 reboot; use eapnr3 |
| Custom v3.35.3-eapnr1-zh | Previous replay build (re-armed at runtime; superseded by eapnr2) — [download](https://github.com/Kaiser-DMr/p4can-companion/releases/tag/fw-3.35.3-strobe1) |
| Official v3.35.6 | Lighting-page strobes, Developer Test, language, Service force injection, Summon Version |
| Official v3.35.8 | Language (EN / Simplified / Traditional), lighting strobes and dynamic brake lights, R79 park/summon pause, built-in 0x331 cached replay (TLSSC no-reboot); Service Mode shows replay counters |
| Official T2CAN v3.30.x | Two CAN buses, Model S/X profile, NAG/ISA/DMS/TLSSC/ALC/pedal/preheat/R79/ULC/FSD/Service Mode; P4-only pages hidden automatically |

Pages are gated by `supportKey` or endpoint probes (404 hides the entry). No hard-coded vehicle model; Model 3 / Y / YL are supported through capability bits.

### GPIO

Firmware defaults (standard wiring):

| Bus | TX | RX |
|---|---|---|
| CAN 1 BODY | 20 | 21 |
| CAN 2 CHASSIS | 22 | 23 |
| CAN 3 PARTY | 26 | 27 |

X179 harness:

| Bus | TX | RX |
|---|---|---|
| BODY | 4 | 5 |
| CHASSIS | 2 | 3 |
| PARTY | 26 | 27 |

For the reversed X179 harness, swap BODY/CHASSIS: `BODY 2/3, CHASSIS 4/5`.
GPIO lives in a separate NVS namespace (`p4gpio`) and **survives OTA**. Verify all three buses after flashing before driving.

### Build the app

Requirements: Xcode 16+, iOS 17+ / macOS 14+ (Mac Catalyst).

```bash
git clone https://github.com/Kaiser-DMr/p4can-companion.git
cd p4can-companion
open P4CANCompanion.xcodeproj
```

- Scheme: `P4CANCompanion`
- No SPM / CocoaPods dependencies
- Select your own Team for on-device builds
- Export an ad-hoc IPA for AltStore / Sideloadly

### Build the firmware

Firmware sources live under `build/firmware-build/`:

- `P4-CAN-Universal-v3.35.3/`: English + strobe
- `P4-CAN-Universal-v3.35.3-zh/`: Chinese dashboard + strobe
- `3.35.3-爆闪移植.md`: patch points, artifact hashes, GPIO notes

```bash
cd build/firmware-build/P4-CAN-Universal-v3.35.3-zh
arduino-cli compile \
  --fqbn "esp32:esp32:esp32p4:ChipVariant=postv3,FlashSize=32M,PartitionScheme=app3M_fat9M_16MB,PSRAM=enabled,USBMode=hwcdc,CDCOnBoot=cdc,FlashMode=qio" \
  --output-dir ../../out-3353-zh .
```

- Use `ChipVariant=prev3` for P4 v1.x
- Chinese dashboard: replace `dashboard_source.html`, then run `python3 tools/build_dashboard.py`
- Official v3.35.6 / v3.35.8 sources are not public; the app targets `/api/lighting/*`, `/api/r79/ap-control/*` and related endpoints

### Safety

- This project injects CAN frames into the vehicle. It can cause faults, break features, or damage hardware. Use at your own risk.
- Test only while parked or on a closed course. Do not use strobe or forced-high-beam features on public roads.
- Do not use it to bypass laws or vehicle safety systems.
- No warranty of any kind.

### License

GNU GPL v3.0 — see [LICENSE](LICENSE). Firmware is based on
[P4can-universal-unlock](https://github.com/06066060606060/P4can-universal-unlock) (GPL-3.0).
Third-party notices are in [NOTICE.md](NOTICE.md).
