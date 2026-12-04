import Foundation
import Observation
import Security

/// 一台 TSL9 设备的会话：连接、密码验证、读模块信息与车辆状态。
///
/// 只做**只读**：`A0` 信息、`B0` 车辆状态。门锁 / 座椅等写动作留到下一步，
/// 每次都要独立确认，失败即停、不重试。
@MainActor
@Observable
final class TSL9Device {
    enum Auth: Equatable {
        case unknown        // 还没试过
        case required       // 设备要密码
        case accepted
        case rejected
    }

    let ble = TSL9BLE()

    private(set) var auth: Auth = .unknown
    private(set) var info: TSL9ModuleInfo?
    private(set) var status: TSL9VehicleStatus?
    private(set) var lastError: String?
    private(set) var lastFrameAt: Date?
    /// 最近的收发统计，便于判断“连上了但没数据”。
    private(set) var rxFrames = 0

    var link: TSL9BLE.Link { ble.link }
    /// 调试用的虚拟数据：界面要据此标成「模拟」，不能冒充实时。
    private(set) var isVirtual = false
    var found: [TSL9BLE.Found] { ble.found }
    var isReady: Bool { ble.link.isReady }
    /// 有密码且已通过，才允许读车辆状态。
    var canReadVehicle: Bool { isReady && auth == .accepted }

    private var pollTask: Task<Void, Never>?
    private var infoSentAt: Date?

    init() {
        ble.onLink = { [weak self] link in
            guard let self else { return }
            switch link {
            case .ready:
                self.lastError = nil
                self.requestInfo()
                // 之前存过的密码自动试一次；设备不接受就等用户重新输入。
                if let saved = TSL9PasswordStore.load(), !saved.isEmpty {
                    self.ble.send(TSL9Command.password.rawValue, payload: Data(saved.utf8))
                }
            case .failed(let reason):
                self.lastError = reason
                self.stopPolling()
            default:
                break
            }
        }
        ble.onFrame = { [weak self] frame in
            self?.handle(frame)
        }
    }

    // MARK: - 连接

    /// 页面出现时调用：只为拿到蓝牙状态，不开始扫描。
    func prepare() { ble.prepare() }

    func scan() {
        lastError = nil
        ble.startScan()
    }

    func stopScan() { ble.stopScan() }

    func connect(_ device: TSL9BLE.Found) {
        lastError = nil
        ble.connect(device)
    }

    func disconnect() {
        stopPolling()
        #if DEBUG
        virtualTask?.cancel()
        virtualTask = nil
        #endif
        ble.disconnect()
        status = nil
        info = nil
        auth = .unknown
    }

    /// 提交模块密码。密码只存在本机钥匙串，不上传。
    func submitPassword(_ password: String) {
        guard isReady, !password.isEmpty else { return }
        TSL9PasswordStore.save(password)
        ble.send(TSL9Command.password.rawValue, payload: Data(password.utf8))
    }

    // MARK: - 读取

    func requestInfo() {
        guard isReady else { return }
        infoSentAt = Date()
        ble.send(TSL9Command.info.rawValue)
        startPolling()
    }

    /// 打开车辆状态轮询（约 1 Hz，只在页面可见时调用）。
    func startPolling() {
        guard isReady else { return }
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.canReadVehicle {
                    self.ble.send(TSL9Command.vehicle.rawValue, payload: Data([1]))
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: - 收帧

    private func handle(_ frame: TSL9Frame) {
        rxFrames += 1
        lastFrameAt = Date()
        switch frame.command {
        case TSL9Command.info.rawValue:
            info = TSL9ModuleInfo.parse(frame.payload)
        case TSL9Command.password.rawValue:
            switch TSL9AuthResult.from(frame.payload) {
            case .accepted:
                auth = .accepted
                startPolling()
                ble.send(TSL9Command.vehicle.rawValue, payload: Data([1]))
            case .passwordRequired:
                auth = .required
            case .rejected:
                auth = .rejected
            }
        case TSL9Command.vehicle.rawValue:
            if let parsed = TSL9VehicleStatus.parse(frame.payload, at: Date()) {
                status = parsed
            }
        default:
            break
        }
    }

    // MARK: - 调试用虚拟设备（模拟器没有蓝牙）

    #if DEBUG
    /// 用合成数据喂一套状态，方便在模拟器里看界面与仪表台。
    /// 每秒刷新一次，速度缓慢起伏，用来验证「实时 / 过期」的判定。
    func loadVirtualDevice() {
        isVirtual = true
        info = TSL9ModuleInfo(btVersion: "4.1", fwVersion: "1.6", vehicleReadsAllowed: true,
                              raw: Data([0x00, 0x41, 0x16, 0x01]))
        auth = .accepted
        lastError = nil
        virtualTask?.cancel()
        virtualTask = Task { [weak self] in
            var tick = 0.0
            while !Task.isCancelled {
                guard let self else { return }
                // 0 → 45 → 0 的缓起步循环，周期约 24 秒。
                let phase = tick.truncatingRemainder(dividingBy: 24) / 24
                let speed = phase < 0.5 ? phase * 2 * 45 : (1 - phase) * 2 * 45
                self.rxFrames += 1
                self.lastFrameAt = Date()
                self.status = TSL9VehicleStatus(
                    speedKph: (speed * 10).rounded() / 10,
                    gear: speed < 1 ? "P" : "D",
                    socPct: max(40, 62 - tick / 600),
                    odometerKm: 18342.7,
                    cabinC: 21.5,
                    outsideC: 6.0,
                    frunkOpen: false,
                    trunkOpen: false,
                    receivedAt: Date())
                tick += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var virtualTask: Task<Void, Never>?
    #endif
}

/// 模块密码：只存钥匙串，不进 UserDefaults、不写日志。
enum TSL9PasswordStore {
    private static let service = "com.p4can.tsl9"
    private static let account = "module-password"

    static func save(_ password: String) {
        guard let data = password.data(using: .utf8) else { return }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
