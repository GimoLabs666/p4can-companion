# P4-CAN v3.35.3 + 前后爆闪（App 一键触发）

## 基线

- 上游 **tag 3.35.3**：GitHub 目前最新公开源码；`main` 相对该 tag 只改了 README，代码一致
- 分区 `app3M_fat9M_16MB`，与官方 `Compile-P4-Variants.ps1` 一致
- 版本号：英文 `v3.35.3-strobe1`，中文 `v3.35.3-strobe1-zh`
- 可直接从官方 3.35.3 OTA，不需要串口

## 加了什么

### 前大灯爆闪

`/api/headlight-strobe/{config,stats,trigger,stop}`

- 0x249 高灯位，PULL / IDLE 交替
- 次数 1–30、半周期 50–1000 ms
- 三种结束方式：按次数 / 固定总时长 / 手动停（最长 60 s 兜底）
- 按住拨杆触发：`holdEnabled` + `holdDelayMs`（默认 2500 ms，防误触）
- 爆闪期间 `sendStalkFrameCanA/CanB` 让位，避免和 BlinkA 抢 0x249
- 与 3.35.3 的 Lighting 子系统互斥：爆闪时暂停 `lightingObserve/lightingService`
- 配置写 NVS（`hstrobe`），掉电保留

### 后雾灯爆闪

`/api/rear-fog-strobe/{stats,start,stop}`

- 0x273 后雾灯位，20 次脉冲，最长 30 s
- 结束自动恢复原车状态；收不到整车 0x273 时返回 409
- 统计：`active / remainingMs / totalMs / intervalMs / pulses / txOk / txFail / stockFogOn / templateValid / frameAgeMs / stopReason`

## App 兼容（P4CAN Companion 3.60–3.68）

| App 页面 | 接口 | 关键字段 |
|---|---|---|
| 功能 → 前大灯爆闪 | `GET/POST /api/headlight-strobe/config` | count、intervalMs、trigger、holdEnabled、holdDelayMs、durationMs、stopMode、maxRunMs、mode、supported、stalkVariant |
| | `GET /api/headlight-strobe/stats` | active、state、flashesDone、flashesTotal、elapsedMs、totalMs、blockReason、txOk、txFail |
| | `POST /api/headlight-strobe/trigger` / `stop` | 触发入口匹配、409 防重入 |
| 功能 → 后雾灯爆闪 | `GET /api/rear-fog-strobe/stats` | 见上一节全部字段 |
| | `POST /api/rear-fog-strobe/start` / `stop` | 409 = 已在运行 / 未收到 0x273 |
| 功能 → 灯光功能 | `/api/lighting/*` | 3.35.3 自带的 AP 强制远光、动态刹车灯 |

App 通过 `GET /api/headlight-strobe/stats` 探测能力，返回 200 才显示爆闪入口；本固件全部实现。3.68 仍沿用同一套接口与字段。

## 文件

| 文件 | 芯片 | 语言 | 大小 | SHA-256 |
|---|---|---|---|---|
| `P4CAN-v3.35.3-strobe-app-OTA-REV3.X.bin` | P4 **v3.x** | 英文 | 1,563,680 | `a9eda117…b407a0` |
| `P4CAN-v3.35.3-strobe-app-OTA-REV1.X.bin` | P4 **v1.x** | 英文 | 1,561,920 | `2b8f8af0…d4240e` |
| `P4CAN-v3.35.3-strobe-app-zh-OTA-REV3.X.bin` | P4 **v3.x** | 中文 | 1,568,496 | `6cfeccdd…fe0d2d` |
| `P4CAN-v3.35.3-strobe-app-zh-OTA-REV1.X.bin` | P4 **v1.x** | 中文 | 1,566,752 | `9051f754…398924` |

中文版使用官方 `zh-CN/dashboard_source.zh-CN.html` 重新生成 `index_html.h`，功能与英文版一致。

## 刷写

1. App → 设置 → 固件升级 → 选择对应 `.bin`（不要选 `.merged.bin`）
2. P4 芯片 **v3.x** 用 REV3，**v1.x** 用 REV1；不确定先试 REV3
3. 刷完确认 `system/stats` 的 `fwVersion` 是 `v3.35.3-strobe1` 或 `v3.35.3-strobe1-zh`
4. X179 线束首次启动后到 **设置 → CAN GPIO** 改成 `BODY 4/5、CHASSIS 2/3、PARTY 26/27`

## 与官方 3.35.8 的取舍

- 官方 3.35.8 已内置爆闪，但只有「授权开关 + 拨杆手势」，**没有一键触发接口**
- 3.35.8 源码未公开，无法在它上面加接口
- 本包基于 3.35.3，保留一键触发，但没有 3.35.6/3.35.8 的 TLSSC 测试项、Developer Test、网页语言切换、R79 驻车暂停

## 验证

```bash
# 版本
curl -s http://192.168.4.1/api/system/stats | grep -o '"fwVersion":"[^"]*"'

# 前大灯配置（应含 count/intervalMs/mode/supported/stalkVariant）
curl -s http://192.168.4.1/api/headlight-strobe/config

# 一键触发 + 停止（驻车、拨杆车型）
curl -s -X POST http://192.168.4.1/api/headlight-strobe/trigger
curl -s -X POST http://192.168.4.1/api/headlight-strobe/stop

# 后雾灯
curl -s http://192.168.4.1/api/rear-fog-strobe/stats
curl -s -X POST http://192.168.4.1/api/rear-fog-strobe/start
curl -s -X POST http://192.168.4.1/api/rear-fog-strobe/stop
```

预期：

- `config` 返回 200，`supported` 在拨杆车型为 true
- 触发后 `stats.active=true`，`flashesDone` 递增，结束后 `state=COMPLETE`
- 后雾灯 `templateValid=true` 才能 start，`pulses` 到 20 自动停
- 爆闪期间 BlinkA 与灯光测试不抢 0x249，CAN 无 bus-off
