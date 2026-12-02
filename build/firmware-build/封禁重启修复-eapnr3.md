# 封禁 / TLSSC 恢复导致车机重启：eapnr3 复查与修复

## 结论

eapnr2 只修了「运行中打开恢复会立即补发」这一条，复查源码后还有 5 处会让车机重启或封禁失效。eapnr3 全部修掉，默认开启，不需要任何开关或手动重启设备。

## eapnr2 遗留问题

| # | 问题 | 后果 |
|---|---|---|
| 1 | 缓存和补发固定按 **8 字节**发 0x331，原车是 **6 字节**（`chinaRestoreEcho` 只处理 `dlc==6`） | 车机收到长度不对的 DAS 配置帧，最可能直接导致解析异常 / 重启 |
| 2 | 补发窗口从 P4 上电就开，**不管总线上有没有车** | 车辆休眠时 P4 向休眠网络连发 60 s，会唤醒或拖住整车网络 |
| 3 | P4 **软件重启**（App 重启设备、OTA 升级、自恢复）同样开窗 | 车机正醒着时被连续写 0x331，正是 eapnr1 的重启原因 |
| 4 | P4 常电时只在 P4 上电那一次补发，之后每次车辆唤醒都**不补** | 车机仍然锁存封禁，要手动重启车机 |
| 5 | 原车 0x331 间隔 > 2 s 时，补发与原车帧**交替**发送 | 车机看到配置来回跳 |

另外两处小问题：任何总线上的 0x331 都会写入缓存（应只认 CHASSIS）；缓存写 NVS 发生在 CAN 任务里（可能卡住 CAN 收发几十毫秒）。

## eapnr3 规则

补发只在「车辆刚从休眠或断电醒来」时进行：

1. **开窗**：CHASSIS 总线安静 ≥ 10 s 之后出现第一帧报文。P4 断电上电（POWERON / BROWNOUT）视为刚经历过安静。
2. **不开窗**：P4 软件重启、OTA、看门狗复位、运行中切换恢复开关、唤醒第一批报文里已经有车端 0x331。
3. **结束**（任一）：看到车端 0x331、60 s、600 帧、总线再次安静 1 s、关闭恢复或补发开关。结束后本轮唤醒不再补发。
4. **帧格式**：固定 6 字节，与 `chinaRestoreEcho` 一致；只缓存 CHASSIS 总线的 0x331。
5. **NVS**：缓存在 `loop()` 里写入，每次上电最多一次。启动时删除 eapnr1/2 写的 8 字节旧缓存（键 `frame`），新键 `frame6`。

## 使用

1. 刷入对应 REV 的包，确认 `fwVersion = v3.35.3-strobe1-eapnr3[-zh]`
2. App / 网页打开「恢复 TLSSC」
3. 正常用车即可。第一次需要车辆发过一帧 0x331 让 P4 抓到缓存；之后每次车辆唤醒自动补发
4. 不需要手动重启 P4

从 eapnr2 升级：旧缓存会被删除，**升级后第一次唤醒没有缓存，不会补发**；车辆正常发出 0x331 后缓存自动建立，下一次唤醒开始生效。

## 状态字段

`GET /api/service-mode/stats` → `eapNr`：

| 字段 | 含义 |
|---|---|
| `version` | `3` |
| `cacheValid` / `cacheLen` / `cacheHex` | 缓存是否有效、长度（应为 6）、内容（以 `1B` 开头） |
| `persisted` | 缓存已写入 NVS |
| `windowActive` / `windowDone` | 补发窗口进行中 / 本轮已结束 |
| `armReason` | `poweron` 断电上电后唤醒、`wake` 休眠唤醒、`none` 未开过 |
| `endReason` | `stock` 车端已发、`timeout` 60 s、`max-frames` 600 帧、`bus-quiet` 总线又安静、`disabled` 开关关闭 |
| `asleep` | 当前判定为车辆休眠 |
| `wakeCount` | P4 本次运行期间检测到的唤醒次数 |
| `powerOnBoot` / `resetReason` | 本次 P4 启动是否为断电上电、复位原因代码 |
| `burst` / `replayOk` / `replayFail` / `replayBusy` | 本轮补发帧数、成功、失败、让位 |

正常一次唤醒的预期：`armReason=wake`（或 `poweron`），`burst` 几帧到几十帧，`endReason=stock`。

## 判读

| 现象 | 含义 |
|---|---|
| `armReason=none`，`wakeCount=0` | P4 一直醒着、车也一直醒着，本来就不需要补发 |
| `endReason=stock` 且 `burst=0` | 车端先发了 0x331，没有补发必要 |
| `cacheValid=false` | 还没抓到车端 0x331（刚从 eapnr2 升级或恢复没开） |
| `endReason=timeout` 且车机仍封禁 | 车机在补发结束前没读配置；把实测 `burst`、`stockRx` 发来再分析 |
| 车机仍然重启 | 记录 `resetReason`、`armReason`、`endReason`、`burst`，基本可排除补发；看是否有其他功能在注入 |

## 验证

- 主机端状态机测试：`tests/eap_norestart_host_test.cpp`，26 项场景全部通过（冷上电、软件重启、常电休眠唤醒、无车端帧超时、窗口内总线安静、运行中开恢复、旧缓存迁移、错误总线、首批已有车端帧、开关关闭）
- 四个包均通过 `arduino-cli` 编译，首字节 `0xE9`，镜像内含版本号与新逻辑
- **未做实车验证**
