### 改进
- **Service Mode 新增「逐帧改写」一栏**：显示封禁恢复是否生效、改写发出 / 失败、车端已是恢复值（跳过）、让位 / 未放行，以及最近一次发出距今多久和车端原值。车机重启时可以直接看是否紧挨着最近一次改写。
- **Model Y L**：0x331 路由未经实车确认，固件不再改写和补发；App 里 TLSSC 开关置灰（已打开的仍可关闭）并显示提示。

### 配套固件
请刷 [fw-eapnr4](https://github.com/Kaiser-DMr/p4can-firmware-ban-reboot-fix/releases/tag/fw-eapnr4)（P4 中英 REV1/REV3）。旧固件上「逐帧改写」一栏不显示，其余功能不变。

### 排查挂 P 档车机重启
只开「TLSSC 恢复 / 封禁」，关闭「EAP 防重启补发」，挂 P 档 30 分钟；如果车机重启，立即截图「逐帧改写」一栏。

用 Sideloadly 重签安装，最低 iOS 17。
