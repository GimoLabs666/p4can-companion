### 新增：兼容 baicyber/P4can-No-Reboot 固件

[baicyber/P4can-No-Reboot](https://github.com/baicyber/P4can-No-Reboot) 是基于 v3.29.3 的另一条固件线，接口和官方 3.35.x 不同。以前连这类固件，灯光页和免重启开关都用不了。

- **识别**：探测 `/api/feifan/status`，命中即按 baicyber 固件处理
- **灯光功能**：这一系固件有 `/api/lighting/*` 但没有预热接口，以前入口被隐藏；现在只要灯光接口存在就显示
- **无拨杆车型爆闪**：固件返回 `highStrobeSupported` 时，「前大灯爆闪」开关不再要求拨杆；说明改为「2.5 秒内连按远光键 3 下开始，按到常亮或按住约 0.4 秒停止」
- **运行状态**：兼容 baicyber 的字段名（`strobeRunning` / `fogRunning` / `apRunning`）
- **TLSSC 免重启**：系统页新增入口，读写 `/api/feifan/config?id=eapNr`，显示前提、0x331 缓存、补发成功 / 失败

配套固件：[fw-baicyber-hb3](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix/releases/tag/fw-baicyber-hb3)（无拨杆车型远光键 ×3 爆闪）。

官方 3.35.x 与 eapnr 系列固件的行为不变。

### 说明

- 在模拟器上用 baicyber 接口模拟验证：版本识别为 `v3.29.3-hb3`，灯光页开关可用、文案切换为远光键说明，免重启页读写正常
- 没有接真实 baicyber 设备验证
- 用 Sideloadly 重签安装，最低 iOS 17
