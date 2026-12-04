# TSL9 协议离线测试

不需要 App 工程，也不需要硬件。协议实现在 `P4CANCompanion/Core/TSL9/TSL9Protocol.swift`。

```bash
cd Tests/TSL9Protocol
swiftc -O ../../P4CANCompanion/Core/TSL9/TSL9Protocol.swift main.swift -o t && ./t
```

覆盖：帧编码、各类长度往返、逐字节分片、一包多帧、前置噪音与半个帧头、校验和错误、
超长长度字段、半包超时、`B0` 车辆状态各字段（车速 / 挡位 / 电量 / 里程 / 车内车外温度 /
前后备箱）、`A0` 模块信息、`A8` 密码回值。

字段布局来自社区逆向记录（lockys/tsl9），未在实车逐项核对；电压字段因位宽矛盾未采用。
