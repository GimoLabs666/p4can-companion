# 封禁 / TLSSC 恢复：eapnr4

eapnr4 在 eapnr3 基础上收紧了 0x331 的发送，并补齐排查「挂 P 档车机随机重启」需要的计数。补发窗口的开窗、结束规则与 eapnr3 完全相同。

部分做法参考了 [VictorHall6055/P4can-universal-noreboot-plus](https://github.com/VictorHall6055/P4can-universal-noreboot-plus) 的 `tlssc_norestart.h`。它更激进的部分（6 s / 4.5 s 开窗、改写失败即补发、最高发送优先级、与原版改写并行）**没有引入**：这些会在车机醒着时额外写 0x331，正是车机重启的已知诱因。

## 改了什么

| # | 改动 | 原因 |
|---|---|---|
| 1 | **Model Y L 不改写、不补发**；恢复开关在 YL 上只能关闭，打开返回 `409 profile-unsupported` | YL 的物理控制器分工不同，0x331 的路由与字段语义没有实车确认 |
| 2 | 车端 0x331 的 byte0 低 6 位**已经是 `0x1B`** 时不再重复发送 | 以前每帧都会再发一份，总线上的 0x331 翻倍，车机读配置时碰到两份帧的机会也翻倍 |
| 3 | 逐帧改写计数细分：发出 / 失败 / 已是恢复值 / 让位（锁忙或队列满）/ 未放行（挂起、被动、epoch、帧超 100 ms） | 以前全部计入 `restoreTxFail`，看不出逐帧改写到底发了多少 |
| 4 | 记录最近一次改写发出距今的毫秒数和车端原值 | 车机重启时对照时间，判断是否由逐帧改写触发 |

## 新增字段

`GET /api/service-mode/stats`：

| 字段 | 含义 |
|---|---|
| `restoreProfileOk` | 车型是否支持（Model Y L 为 `false`） |
| `restoreActive` | 恢复开关已开且车型支持 |
| `restoreTxOk` / `restoreTxFail` | 改写发出 / 真正发送失败 |
| `restoreAlready` | 车端已是恢复值、跳过的帧数 |
| `restoreBusy` | 锁忙或发送队列满（让位，不是失败） |
| `restoreGated` | 发送条件未满足（挂起、USB 被动、epoch 变化、帧超 100 ms） |
| `restoreLastTxValid` / `restoreLastTxAgeMs` | 最近一次改写发出距今毫秒数 |
| `restoreLastStock0` | 最近一次被改写的车端 byte0，如 `0x09` |

App 3.74 起在「系统 → Service Mode → 逐帧改写」显示这些字段。

## 排查车机重启

推荐顺序：

1. 只开「TLSSC 恢复 / 封禁」，关闭「EAP 防重启补发」，挂 P 档 30 分钟。
2. 车机重启后立即查看「逐帧改写」：
   - **最近一次发出**紧挨着重启时间：重启由逐帧改写触发。
   - **车端已是恢复值**一直在涨、**发出**不涨：车端本来就是恢复值，逐帧改写没有在发，原因在别处。
3. 再打开「EAP 防重启补发」重复一次，看「EAP 补发状态」里本轮是否被唤醒触发、补发帧数是否大于 0。

## 测试

- `tests/eap_norestart_host_test.cpp`：27 项（新增 Model Y L 不开窗、不补发）
- `source/p4can-3353-*-eapnr4/tests/test_service_settings_echo.cpp`：逐帧改写（改写内容、已是恢复值跳过、YL 拦截与只允许关闭、锁忙 / 队列满 / 发送失败 / 条件未满足分别计数、错误总线与长度、保存失败）

```bash
cd tests && c++ -std=c++17 -w -I. eap_norestart_host_test.cpp -o /tmp/t && /tmp/t
cd ../source/p4can-3353-zh-eapnr4 && c++ -std=c++17 -Wall -Wextra -Wno-unused-function -Wno-unused-variable -o /tmp/t tests/test_service_settings_echo.cpp && /tmp/t
```

未做实车验证。
