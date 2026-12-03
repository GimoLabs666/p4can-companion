# 电池电量与健康度读取（batt1）

P4（3.35.3-eapnr3-batt1）与 T2CAN（3.30.3-batt1）都新增了只读的电池电量（SOC）与健康度（SOH）。不发送任何报文。

## 数据来源

信号定义来自社区 Model 3 DBC（joshwardell/model3dbc，`Model3CAN.dbc`，VehicleBus，小端 @1），不是特斯拉官方。

| 报文 | 信号 | 单位 |
|---|---|---|
| `0x292` BMS_SOC | SOCmin 0..9、SOCUI 10..19、SOCmax 20..29、SOCave 30..39 | 0.1 % |
|  | BattBeginningOfLifeEnergy 40..49（SNA 1023） | 0.1 kWh |
| `0x352` BMS_energyStatus | nominalFullPackEnergy 0..10、nominalEnergyRemaining 11..21（SNA 2047） | 0.1 kWh |
|  | energyBuffer 55..62（SNA 255）、fullChargeComplete 63 | |

- **电量**：优先用车机显示值 SOCUI（0x292）；0x292 缺失或无效时，用 0x352 估算 `(剩余 − 缓冲) ÷ (满充 − 缓冲)`。
- **健康度**：`当前满充容量 ÷ 出厂容量`。超过 100 % 时显示封顶 100 %，原始比值另给。

## 读哪条总线

| 硬件 | Vehicle/Body 总线 |
|---|---|
| P4 | 物理 BODY 控制器（与预热模块读 BMS 帧相同） |
| T2CAN 标准 Body+Chassis | CAN A（MCP2515） |
| T2CAN Model Y L（PARTY+VH） | CAN B（TWAI） |
| T2CAN Party+Chassis | 没有 Vehicle 总线，不读，状态为 `NO_DATA` |

T2 的总线按车型档案判定，与预热模块 `preheatRuntimeIngestCanA/B` 一致。

## 异常处理

| 状态 | 含义 |
|---|---|
| `OK` | 正常 |
| `STALE` | 超过 10 s 没有新的有效帧 |
| `SNA` | 车辆标记该信号不可用 |
| `OUT_OF_RANGE` | 电量 > 100 %，或电池容量不在 30–110 kWh |
| `INCONSISTENT` | 同帧字段矛盾（最低 > 平均 > 最高、剩余 > 满充、健康度不在 50–115 %） |
| `BAD_DLC` | 帧长度不是 8 |
| `NO_BASELINE` | 还没收到有效出厂容量，算不出健康度 |

- 坏帧不覆盖上一次的正确值，只增加 `bad292 / bad352` 计数，并记下 `lastBadReason / lastBadId`。
- 出厂容量收到一次后，本次上电都保留。
- 数值无效时 JSON 返回 `null`，不是 0。

## 接口

首页慢快照 `GET /api/snapshot?groups=home-fast&slow=1` → `slow.battery`：

```json
{"batterySoc": 68.4, "socStatus": "OK", "healthPct": 92.5, "healthStatus": "OK"}
```

完整数据 `GET /api/battery/stats`：

```json
{"ok":true,"batterySoc":68.4,"socStatus":"OK","healthPct":92.5,"healthStatus":"OK",
 "socSource":"ui","socAgeMs":420,"socMin":67.9,"socMax":68.8,"socAve":68.3,
 "healthRawPct":92.5,"fullPackKwh":72.9,"nominalRemainingKwh":51.3,"bufferKwh":3.8,
 "beginningOfLifeKwh":78.8,"fullChargeComplete":false,"energyStatus":"OK","energyAgeMs":610,
 "rx292":1843,"rx352":1840,"bad292":0,"bad352":0,"lastBadReason":"NO_DATA","lastBadId":""}
```

## App

P4管家 3.72 起：状态页「电池」卡片显示电量与健康度，点进去是电池详情页（两个圆环、电量来源、电芯电量范围、满充 / 出厂 / 剩余 / 缓冲能量、各项状态与数据年龄、收帧与坏帧计数）。

## 源码与测试

| 硬件 | 源码 | 改动 |
|---|---|---|
| P4 | `source/p4can-3353-{zh,en}-batt1/` | 新增 `battery_pure.h`、`battery_runtime.h`；`can_runtime.h` 三处接收旁接入；`web_api.h` 接口与慢快照 |
| T2CAN | `source/t2can-3303-batt1/`（上游 `06066060606060/t2can-universal-unlock` main `7463e08`） | 同上，接收走 `batteryRuntimeIngestCanA/B`；完整差异见 `docs/t2can-3.30.3-battery.patch` |

主机测试（都已通过）：

```bash
cd source/p4can-3353-zh-batt1
c++ -std=c++17 -Wall -Wextra -o /tmp/t tests/test_battery_pure.cpp && /tmp/t
c++ -std=c++17 -Wall -Wextra -o /tmp/t tests/test_battery_runtime.cpp && /tmp/t

cd ../t2can-3303-batt1   # 运行时测试额外覆盖 CAN A / CAN B / 无 Vehicle 总线三种拓扑
c++ -std=c++17 -Wall -Wextra -o /tmp/t tests/test_battery_runtime.cpp && /tmp/t
```

T2 编译需要 `autowp-mcp2515` 1.3.1，FQBN：

```
esp32:esp32:esp32s3:FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,PSRAM=opi,USBMode=hwcdc,CDCOnBoot=cdc,EventsCore=1,LoopCore=1
```

中文版先把 `zh-CN/dashboard_source_zh-CN.html` 复制为 `dashboard_source.html`，再运行 `python3 tools/build_dashboard.py`。

## 实车验证（未做）

1. `curl http://192.168.4.1/api/battery/stats`：`rx292 / rx352` 增长，`bad292 / bad352` 为 0
2. `batterySoc` 与车机屏幕电量相差 ≤ 1 %
3. 健康度与 TeslaMate / Scan My Tesla 的读数比较
4. 坏帧持续增长或 `lastBadReason = INCONSISTENT`：说明这台车的报文布局和 DBC 不同，需要 CAN 日志校准
