import Foundation

/// TSL9（非凡司令官）蓝牙报文。
///
/// 帧格式：`55 7F CMD LEN_HI LEN_LO PAYLOAD… SUM`
/// - `LEN`：载荷长度，大端两字节
/// - `SUM`：从 `CMD` 到 `PAYLOAD` 最后一个字节的算术和，取低 8 位
///
/// 设备端接收状态机在 300 ms 无新字节时复位；这里用 500 ms，比设备宽松，
/// 只在连续两包间隔过大时丢弃半包，不会把正常分包误判成两帧。
///
/// 来源：TSL9 社区逆向工程整理的协议（lockys/tsl9），非同厂文档。
enum TSL9Command: UInt8 {
    case info = 0xA0       // 读模块信息（蓝牙 / 固件版本），空载荷
    case config = 0xA3     // 写 76 字节配置快照（灯光快捷等）
    case action = 0xA7     // 动作：门锁 / 座椅
    case password = 0xA8   // 密码验证
    case vehicle = 0xB0    // 车辆状态，载荷 {1} 请求
    case rawCan = 0xC0     // 原始 CAN 订阅 / 过滤 / 停止
}

struct TSL9Frame: Equatable {
    var command: UInt8
    var payload: Data
}

enum TSL9Codec {
    static let headerByte0: UInt8 = 0x55
    static let headerByte1: UInt8 = 0x7F
    /// 设备解析上限 1040 字节，超过直接丢弃。
    static let maxPayload = 1040

    static func encode(_ command: UInt8, payload: Data = Data()) -> Data {
        var out = Data([headerByte0, headerByte1, command,
                        UInt8((payload.count >> 8) & 0xFF), UInt8(payload.count & 0xFF)])
        out.append(payload)
        var sum = 0
        for byte in out[2...] { sum = (sum + Int(byte)) & 0xFF }
        out.append(UInt8(sum))
        return out
    }

    /// 增量解码：通知可能被拆成多次、也可能一次带多帧。
    final class Decoder {
        private enum State { case idle, header, command, length, lengthLow, payload, checksum }
        private var state: State = .idle
        private var command: UInt8 = 0
        private var expected = 0
        private var buffer = Data()
        private var sum = 0
        private var lastByteAt: TimeInterval = 0
        private let resetGap: TimeInterval

        init(resetGap: TimeInterval = 0.5) {
            self.resetGap = resetGap
        }

        func reset() {
            state = .idle
            command = 0
            expected = 0
            buffer.removeAll(keepingCapacity: true)
            sum = 0
        }

        func push(_ data: Data, at now: TimeInterval) -> [TSL9Frame] {
            if lastByteAt > 0, now - lastByteAt > resetGap { reset() }
            lastByteAt = now
            var frames: [TSL9Frame] = []
            for byte in data {
                switch state {
                case .idle:
                    if byte == TSL9Codec.headerByte0 { state = .header }
                case .header:
                    if byte == TSL9Codec.headerByte1 {
                        state = .command
                    } else if byte != TSL9Codec.headerByte0 {
                        state = .idle
                    }
                case .command:
                    command = byte
                    sum = Int(byte)
                    state = .length
                case .length:
                    expected = Int(byte) << 8
                    sum = (sum + Int(byte)) & 0xFF
                    state = .lengthLow
                case .lengthLow:
                    expected |= Int(byte)
                    sum = (sum + Int(byte)) & 0xFF
                    buffer.removeAll(keepingCapacity: true)
                    if expected > TSL9Codec.maxPayload {
                        reset()
                    } else {
                        state = expected == 0 ? .checksum : .payload
                    }
                case .payload:
                    buffer.append(byte)
                    sum = (sum + Int(byte)) & 0xFF
                    if buffer.count == expected { state = .checksum }
                case .checksum:
                    if (sum & 0xFF) == Int(byte) {
                        frames.append(TSL9Frame(command: command, payload: buffer))
                    }
                    reset()
                }
            }
            return frames
        }
    }
}

// MARK: - 车辆状态

/// `B0` 返回的车辆状态。字段布局来自逆向记录：
/// - 前 4 字节小端：车速 bit0..8、挡位 bit9..11、门位 bit16..19、灯位、电量 bit24..30
/// - 第 4..7 字节：前备箱 bit1、后备箱 bit5、里程（bit6 起，0.1 km）
/// - 第 23 起：车内温度（21 位 ×0.1−40）、车外温度（第 27 字节 ×0.5−40）
///
/// 逆向记录里第 28 字节还有个 12 位电压字段（×0.002），但 12 位最大只到 8.19 V，
/// 装不下 12 V 电瓶，说明位宽或系数在记录里不对。宁可不算，也不显示一个错的电压。
struct TSL9VehicleStatus: Equatable {
    var speedKph: Double?
    var gear: String?
    var socPct: Double?
    var odometerKm: Double?
    var cabinC: Double?
    var outsideC: Double?
    var frunkOpen: Bool?
    var trunkOpen: Bool?
    var receivedAt: Date

    static func parse(_ payload: Data, at date: Date) -> TSL9VehicleStatus? {
        guard payload.count >= 4 else { return nil }
        func le32(_ offset: Int) -> UInt32 {
            guard offset + 4 <= payload.count else { return 0 }
            let base = payload.startIndex + offset
            return UInt32(payload[base])
                | UInt32(payload[base + 1]) << 8
                | UInt32(payload[base + 2]) << 16
                | UInt32(payload[base + 3]) << 24
        }
        var s = TSL9VehicleStatus(receivedAt: date)
        let w = le32(0)
        s.speedKph = Double(w & 0x1FF)
        switch (w >> 9) & 0x7 {
        case 1: s.gear = "P"
        case 2: s.gear = "R"
        case 3: s.gear = "N"
        case 4: s.gear = "D"
        default: s.gear = nil
        }
        let soc = Double((w >> 24) & 0x7F)
        s.socPct = soc <= 100 ? soc : nil

        if payload.count >= 8 {
            let w2 = le32(4)
            s.frunkOpen = (w2 & 2) != 0
            s.trunkOpen = (w2 & 32) != 0
            s.odometerKm = Double(w2 >> 6) / 10.0
        }
        if payload.count >= 33 {
            s.cabinC = Double((le32(23) >> 21) & 0x7FF) * 0.1 - 40
            s.outsideC = Double(payload[payload.startIndex + 27]) * 0.5 - 40
        }
        return s
    }
}

/// `A0` 返回的模块信息。byte3 bit0 置位才允许读车辆状态。
struct TSL9ModuleInfo: Equatable {
    var btVersion: String
    var fwVersion: String
    var vehicleReadsAllowed: Bool
    var raw: Data

    static func parse(_ payload: Data) -> TSL9ModuleInfo {
        func byte(_ i: Int) -> UInt8 { i < payload.count ? payload[payload.startIndex + i] : 0 }
        func version(_ value: UInt8) -> String { "\(value >> 4).\(value & 0x0F)" }
        return TSL9ModuleInfo(
            btVersion: version(byte(1)),
            fwVersion: version(byte(2)),
            vehicleReadsAllowed: (byte(3) & 1) != 0,
            raw: payload)
    }
}

/// `A8` 的回值：1 通过，255 需要密码，其他为拒绝。
enum TSL9AuthResult: Equatable {
    case accepted
    case passwordRequired
    case rejected

    static func from(_ payload: Data) -> TSL9AuthResult {
        switch payload.first.map(Int.init) ?? -1 {
        case 1: return .accepted
        case 255: return .passwordRequired
        default: return .rejected
        }
    }
}
