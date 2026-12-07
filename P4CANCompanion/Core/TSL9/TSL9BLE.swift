@preconcurrency import CoreBluetooth
import Foundation

/// TSL9 蓝牙连接：扫描 → 连接 → 分片写入 → 通知解码。
///
/// 服务 `FFF0`、特征 `FFF1`（可写 + 通知）、描述符 `2902`。
/// iOS 不支持模拟器蓝牙，真机才有意义。
@MainActor
final class TSL9BLE: NSObject {
    enum Link: Equatable {
        case unsupported      // 模拟器 / 蓝牙不可用
        case unauthorized
        case poweredOff
        case idle
        case scanning
        case connecting(String)
        case discovering
        case ready
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .scanning, .connecting, .discovering: return true
            default: return false
            }
        }
        var isReady: Bool { self == .ready }
    }

    struct Found: Identifiable, Equatable {
        let id: UUID
        let name: String
        let rssi: Int
    }

    // 用函数而不是 static let：CBCentralManagerDelegate 的方法是非隔离的，
    // 引用 @MainActor 类型上的 static 常量会触发并发检查。
    nonisolated static func serviceUUID() -> CBUUID { CBUUID(string: "FFF0") }
    nonisolated static func dataUUID() -> CBUUID { CBUUID(string: "FFF1") }

    /// 收到一帧时回调（已解码、校验和正确）。
    var onFrame: ((TSL9Frame) -> Void)?
    /// 连接状态变化。
    var onLink: ((Link) -> Void)?

    private(set) var link: Link = .idle {
        didSet { if oldValue != link { onLink?(link) } }
    }
    private(set) var found: [Found] = []

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var characteristic: CBCharacteristic?
    private var decoder = TSL9Codec.Decoder()
    private var chunkSize = 20
    private var queue: [Data] = []
    private var sending: Data?
    private var sendOffset = 0
    private var sendTimer: Task<Void, Never>?
    private var scanTimeout: Task<Void, Never>?

    /// 创建中心管理器并得知蓝牙状态（模拟器会立即变成 .unsupported）。
    func prepare() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main, options: [
                CBCentralManagerOptionShowPowerAlertKey: false
            ])
        }
    }

    func startScan() {
        prepare()
        beginScanIfPossible()
    }

    func stopScan() {
        central?.stopScan()
        if link == .scanning { link = .idle }
    }

    func connect(_ found: Found) {
        guard let central, let target = central.retrievePeripherals(withIdentifiers: [found.id]).first else { return }
        central.stopScan()
        peripheral = target
        target.delegate = self
        link = .connecting(found.name)
        central.connect(target, options: nil)
    }

    func disconnect() {
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        reset()
        link = .idle
    }

    /// 发送一帧，自动按 MTU 分片、排队。
    func send(_ command: UInt8, payload: Data = Data()) {
        guard link.isReady else { return }
        queue.append(TSL9Codec.encode(command, payload: payload))
        pump()
    }

    // MARK: - 内部

    private func beginScanIfPossible() {
        guard let central, central.state == .poweredOn else { return }
        found.removeAll()
        link = .scanning
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])
        // 15 秒后自动停，避免一直扫。重新扫描时取消上一次的计时，免得旧计时提前停掉新的扫描。
        scanTimeout?.cancel()
        scanTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, self.link == .scanning else { return }
            self.central?.stopScan()
            self.link = .idle
        }
    }

    private func reset() {
        queue.removeAll()
        sending = nil
        sendOffset = 0
        sendTimer?.cancel()
        sendTimer = nil
        decoder = TSL9Codec.Decoder()
        characteristic = nil
        peripheral?.delegate = nil
        peripheral = nil
    }

    private func pump() {
        guard link.isReady, let peripheral, let characteristic else { return }
        if sending != nil { return }
        guard !queue.isEmpty else { return }
        sending = queue.removeFirst()
        sendOffset = 0
        writeNextChunk(peripheral: peripheral, characteristic: characteristic)
    }

    private func writeNextChunk(peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        guard let frame = sending else { return }
        let end = min(sendOffset + chunkSize, frame.count)
        let chunk = frame.subdata(in: sendOffset..<end)
        sendOffset = end
        // 有响应写更可靠；没有就用无响应写，但每包之间要留一点间隔。
        let type: CBCharacteristicWriteType =
            characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(chunk, for: characteristic, type: type)
        if type == .withoutResponse { scheduleNextChunk() }
        // 带响应的等 didWriteValueFor 回调再继续。
    }

    private func scheduleNextChunk() {
        sendTimer?.cancel()
        sendTimer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            guard let self else { return }
            self.advanceAfterChunk()
        }
    }

    private func advanceAfterChunk() {
        guard let frame = sending else { return }
        if sendOffset >= frame.count {
            sending = nil
            sendOffset = 0
            pump()
            return
        }
        guard let peripheral, let characteristic else { return }
        writeNextChunk(peripheral: peripheral, characteristic: characteristic)
    }
}

// MARK: - CBCentralManagerDelegate

// CBCentralManager 用 .main 队列创建，回调都在主线程；用 assumeIsolated 直接进主隔离，
// 避免把非 Sendable 的 CBPeripheral 跨隔离传进 Task（Swift 6 会报数据竞争）。
extension TSL9BLE: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                if link == .unsupported || link == .poweredOff { link = .idle }
                beginScanIfPossible()
            case .poweredOff: link = .poweredOff
            case .unauthorized: link = .unauthorized
            case .unsupported: link = .unsupported
            default: break
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        // 名字与广播内容先在非隔离侧取成值类型，再进主隔离。
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let matches = name.uppercased().contains("TSL") || services.contains(CBUUID(string: "FFF0"))
        let id = peripheral.identifier
        let rssi = RSSI.intValue
        guard matches, rssi != 127 else { return }
        MainActor.assumeIsolated {
            if let index = self.found.firstIndex(where: { $0.id == id }) {
                self.found[index] = Found(id: id, name: name, rssi: rssi)
            } else {
                self.found.append(Found(id: id, name: name.isEmpty ? "TSL9" : name, rssi: rssi))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            self.link = .discovering
            peripheral.discoverServices([Self.serviceUUID()])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        let reason = error?.localizedDescription ?? "connect-failed"
        MainActor.assumeIsolated {
            self.reset()
            self.link = .failed(reason)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        let reason = error?.localizedDescription ?? "disconnected"
        let id = peripheral.identifier
        MainActor.assumeIsolated {
            // 用户点「断开」时 disconnect() 已清掉当前外设并回到 idle，这次回调不是故障。
            guard self.peripheral?.identifier == id else { return }
            self.reset()
            self.link = .failed(reason)
        }
    }
}

// MARK: - CBPeripheralDelegate

extension TSL9BLE: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard error == nil,
                  let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID() }) else {
                self.link = .failed("service-missing")
                return
            }
            peripheral.discoverCharacteristics([Self.dataUUID()], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        MainActor.assumeIsolated {
            guard error == nil,
                  let characteristic = service.characteristics?.first(where: { $0.uuid == Self.dataUUID() }) else {
                self.link = .failed("characteristic-missing")
                return
            }
            self.characteristic = characteristic
            let writeLength = max(peripheral.maximumWriteValueLength(for: .withResponse),
                                  peripheral.maximumWriteValueLength(for: .withoutResponse))
            self.chunkSize = max(20, min(244, writeLength))
            peripheral.setNotifyValue(true, for: characteristic)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        MainActor.assumeIsolated {
            if error != nil {
                self.link = .failed("notify-failed")
            } else {
                self.link = .ready
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        guard error == nil, let data = characteristic.value, !data.isEmpty else { return }
        let now = Date().timeIntervalSinceReferenceDate
        MainActor.assumeIsolated {
            let frames = self.decoder.push(data, at: now)
            for frame in frames { self.onFrame?(frame) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didWriteValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        MainActor.assumeIsolated {
            if error != nil {
                self.sending = nil
                self.sendOffset = 0
                self.pump()
                return
            }
            self.advanceAfterChunk()
        }
    }
}
