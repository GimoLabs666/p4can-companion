// TSL9 报文编解码离线测试（不依赖 App、不需要硬件）
//   swiftc -O ../../P4CANCompanion/Core/TSL9/TSL9Protocol.swift main.swift -o t && ./t
import Foundation

var fails = 0
func check(_ ok: Bool, _ msg: String) {
    if ok { print("  ok: \(msg)") } else { print("  FAIL: \(msg)"); fails += 1 }
}

// 1. 编码格式：55 7F CMD LEN_HI LEN_LO PAYLOAD SUM
let frame = TSL9Codec.encode(0xA7, payload: Data([22]))
check(frame == Data([0x55, 0x7F, 0xA7, 0x00, 0x01, 0x16, 0xBE]), "encode A7[22] matches 55 7F A7 00 01 16 BE")

// 空载荷：校验和只含 CMD+LEN
let empty = TSL9Codec.encode(0xA0)
check(empty == Data([0x55, 0x7F, 0xA0, 0x00, 0x00, 0xA0]), "encode A0 empty payload")

// 2. 往返：各种长度
var rng = SystemRandomNumberGenerator()
for len in [0, 1, 4, 33, 76, 300, 1040] {
    let payload = Data((0..<len).map { _ in UInt8.random(in: 0...255, using: &rng) })
    let cmd = UInt8.random(in: 0...255, using: &rng)
    let encoded = TSL9Codec.encode(cmd, payload: payload)
    let dec = TSL9Codec.Decoder()
    let out = dec.push(encoded, at: 1.0)
    check(out.count == 1 && out[0].command == cmd && out[0].payload == payload, "roundtrip len=\(len) cmd=0x\(String(cmd, radix: 16))")
}

// 3. 分片：逐字节喂入
do {
    let payload = Data(repeating: 0x5A, count: 40)
    let encoded = TSL9Codec.encode(0xB0, payload: payload)
    let dec = TSL9Codec.Decoder()
    var got: [TSL9Frame] = []
    for (i, b) in encoded.enumerated() {
        got += dec.push(Data([b]), at: 1.0 + Double(i) * 0.01)
    }
    check(got.count == 1 && got[0].payload == payload, "byte-by-byte fragmentation")
}

// 4. 一次带多帧
do {
    let a = TSL9Codec.encode(0xA0), b = TSL9Codec.encode(0xB0, payload: Data([1]))
    let dec = TSL9Codec.Decoder()
    let out = dec.push(a + b, at: 2.0)
    check(out.count == 2 && out[0].command == 0xA0 && out[1].command == 0xB0, "two frames in one notification")
}

// 5. 前置噪音 + 半个帧头
do {
    let enc = TSL9Codec.encode(0xA7, payload: Data([23]))
    var noisy = Data([0x00, 0x55, 0x00, 0x55, 0x7F])
    noisy.append(enc.dropFirst(2)) // 去掉自己的 55 7F，用前面的假帧头
    let dec = TSL9Codec.Decoder()
    let out = dec.push(noisy, at: 3.0)
    check(out.count == 1 && out[0].payload == Data([23]), "noise then half header 55 7F + rest")
}

// 6. 校验和错误必须丢弃
do {
    var bad = TSL9Codec.encode(0xA7, payload: Data([22]))
    bad[bad.count - 1] ^= 0xFF
    let dec = TSL9Codec.Decoder()
    check(dec.push(bad, at: 4.0).isEmpty, "bad checksum dropped")
}

// 7. 超长长度字段丢弃且能继续接下一帧
do {
    var evil = Data([0x55, 0x7F, 0xA7, 0x10, 0x00]) // 4096 字节
    let dec = TSL9Codec.Decoder()
    _ = dec.push(evil, at: 5.0)
    evil = TSL9Codec.encode(0xB0, payload: Data([1]))
    let out = dec.push(evil, at: 5.2)
    check(out.count == 1 && out[0].command == 0xB0, "oversize length rejected, next frame still decoded")
}

// 8. 半包超时重置，不会被下一包接上
do {
    let enc = TSL9Codec.encode(0xA7, payload: Data([22, 33]))
    let dec = TSL9Codec.Decoder(resetGap: 0.5)
    _ = dec.push(enc.prefix(4), at: 10.0)
    let out = dec.push(enc.dropFirst(4), at: 11.0) // 超过 500 ms
    check(out.isEmpty, "stale half frame discarded after gap")
}

// 9. B0 车辆状态解析
do {
    var p = Data(count: 33)
    // 车速 87 → bit0..8；挡位 D(4) → bit9..11；电量 63 → bit24..30
    let w: UInt32 = 87 | (4 << 9) | (63 << 24)
    p[0] = UInt8(w & 0xFF); p[1] = UInt8((w >> 8) & 0xFF)
    p[2] = UInt8((w >> 16) & 0xFF); p[3] = UInt8((w >> 24) & 0xFF)
    // 里程 12345.6 km → w2 = 123456 << 6, 后箱开
    let w2: UInt32 = (123456 << 6) | 32 | 2
    p[4] = UInt8(w2 & 0xFF); p[5] = UInt8((w2 >> 8) & 0xFF)
    p[6] = UInt8((w2 >> 16) & 0xFF); p[7] = UInt8((w2 >> 24) & 0xFF)
    // 车内 22.5℃：(x*0.1-40)=22.5 → x=625；放在 bit21 起
    let clim: UInt32 = (625 << 21)
    p[23] = UInt8(clim & 0xFF); p[24] = UInt8((clim >> 8) & 0xFF)
    p[25] = UInt8((clim >> 16) & 0xFF); p[26] = UInt8((clim >> 24) & 0xFF)
    p[27] = UInt8((5.0 + 40) / 0.5) // 车外 5℃
    let st = TSL9VehicleStatus.parse(p, at: Date())
    check(st?.speedKph == 87, "B0 speed 87")
    check(st?.gear == "D", "B0 gear D")
    check(st?.socPct == 63, "B0 soc 63")
    check(st?.odometerKm == 12345.6, "B0 odometer 12345.6 (got \(st?.odometerKm ?? -1))")
    check(st?.frunkOpen == true && st?.trunkOpen == true, "B0 frunk/trunk open")
    check(abs((st?.cabinC ?? 0) - 22.5) < 0.01, "B0 cabin 22.5 (got \(st?.cabinC ?? -99))")
    check(abs((st?.outsideC ?? 0) - 5.0) < 0.01, "B0 outside 5.0 (got \(st?.outsideC ?? -99))")
}

// 10. 挡位映射与无效挡位
do {
    for (raw, label) in [(1, "P"), (2, "R"), (3, "N"), (4, "D")] {
        var p = Data(count: 4)
        let w = UInt32(raw << 9)
        p[0] = UInt8(w & 0xFF); p[1] = UInt8((w >> 8) & 0xFF)
        check(TSL9VehicleStatus.parse(p, at: Date())?.gear == label, "gear raw \(raw) → \(label)")
    }
    var p = Data(count: 4)
    p[1] = 0x0E // gear bits = 7
    check(TSL9VehicleStatus.parse(p, at: Date())?.gear == nil, "invalid gear → nil")
}

// 11. 电量 > 100 视为无效
do {
    var p = Data(count: 4)
    p[3] = UInt8((110 << 24) >> 24)
    let st = TSL9VehicleStatus.parse(p, at: Date())
    check(st?.socPct == nil, "soc 110 rejected")
}

// 12. 太短的 B0 载荷直接拒绝
check(TSL9VehicleStatus.parse(Data([0x01, 0x02]), at: Date()) == nil, "short payload rejected")

// 13. A0 / A8
do {
    let info = TSL9ModuleInfo.parse(Data([0x00, 0x41, 0x28, 0x01]))
    check(info.btVersion == "4.1" && info.fwVersion == "2.8" && info.vehicleReadsAllowed, "A0 info parse + gate bit")
    check(TSL9AuthResult.from(Data([1])) == .accepted, "A8 = 1 accepted")
    check(TSL9AuthResult.from(Data([255])) == .passwordRequired, "A8 = 255 password required")
    check(TSL9AuthResult.from(Data([0])) == .rejected, "A8 = 0 rejected")
    check(TSL9AuthResult.from(Data()) == .rejected, "A8 empty rejected")
}

// 14. 编码长度上限（设备解析上限 1040）
do {
    let enc = TSL9Codec.encode(0xA3, payload: Data(count: 1040))
    check(enc.count == 1046, "1040-byte payload → 1046-byte frame")
}

print(fails == 0 ? "\nALL PASSED" : "\nFAILED (\(fails))")
exit(fails == 0 ? 0 : 1)
