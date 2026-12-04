import Foundation

/// 仪表台的一帧数据。每项都是可选的：没有就显示「—」，不会用 0 冒充。
///
/// 新增真实数据源时只要实现 `ClusterDataSource`，界面不需要改。
struct ClusterReading: Equatable {
    /// 单项数据从哪来：界面据此给每块仪表打标签（模拟数据必须一眼可辨）。
    enum Origin: Equatable {
        case live       // 设备实时数据
        case stale      // 设备数据，但已超过新鲜阈值
        case simulated  // 模拟数据（没有真实来源时的占位）
        case missing    // 没有任何来源
    }

    struct Value<T: Equatable>: Equatable {
        var value: T?
        var origin: Origin

        static var missing: Value { Value(value: nil, origin: .missing) }
    }

    var speedKph = Value<Double>.missing
    var gear = Value<String>.missing
    var socPct = Value<Double>.missing
    var rangeKm = Value<Double>.missing
    var torqueNm = Value<Double>.missing
    var apActive = Value<Bool>.missing
    var noaActive = Value<Bool>.missing
    /// 车外温度、电池包平均 / 最低 / 最高温度（°C，来自 `/api/preheat/stats`）。
    var outsideC = Value<Double>.missing
    var packAvgC = Value<Double>.missing
    var packMinC = Value<Double>.missing
    var packMaxC = Value<Double>.missing

    /// 整体连接状态，用于顶部状态条。
    var link: Link = .offline
    /// 最近一次收到设备数据的时间。
    var updatedAt: Date?

    enum Link: Equatable {
        case online
        case cached      // 显示的是缓存，设备暂时连不上
        case offline
        case simulated   // 整页模拟演示
    }
}

/// 仪表台数据来源。实现方在 `reading()` 里返回当前值；
/// 界面每 `refreshInterval` 秒调用一次 `refresh()` 再读 `reading()`。
@MainActor
protocol ClusterDataSource: AnyObject {
    var name: String { get }
    var refreshInterval: Duration { get }
    func refresh() async
    func reading() -> ClusterReading
}

// MARK: - 设备实时数据

/// 对接现有数据：
/// - 车速：`/api/nag/stats` 的 `vehicleSpeedKph`（0x257，P4 与 T2CAN 都有），带 `vehicleSpeedFresh`
/// - 挡位：首页快照 `r79.gearName`（P / R / N / D）
/// - 电量 / 续航：`AppEnvironment.batterySoc / batteryRangeKm`（batt 固件的 `slow.battery`）
/// - 扭矩 / AP：首页快照 `nag.torque / nag.apActive`，NOA：`blink.noaActive`
/// - 温度：`/api/preheat/stats` 的 `ptAmbientC`（车外）与 `packTempAvgC / MinC / MaxC`（电池包），10 秒拉一次
///
/// 连接设备时**不混入模拟值**：仪表台可能在开车时看，假的读数比没有读数更危险。
/// `fallback` 只留给调试（传入后，设备缺失的项会用它补上并标成「模拟」）。
@MainActor
final class LiveClusterDataSource: ClusterDataSource {
    let name = "device"
    let refreshInterval: Duration = .milliseconds(250)

    private let environment: AppEnvironment
    private let fallback: ClusterDataSource?

    init(environment: AppEnvironment, fallback: ClusterDataSource? = nil) {
        self.environment = environment
        self.fallback = fallback
    }

    func refresh() async {
        // 首页快照由全局轮询维护；车速在 nag/stats，这里按 4 Hz 单独拉取。
        if environment.isOnline {
            _ = await environment.refreshEndpoint(P4Route.nagStats, maxAge: 0.2)
            // 温度变化慢，10 秒一次足够。
            _ = await environment.refreshEndpoint(P4Route.preheatStats, maxAge: 10)
        }
        await fallback?.refresh()
    }

    func reading() -> ClusterReading {
        var r = ClusterReading()
        let online = environment.isOnline
        let cached = environment.isShowingCachedData
        let deviceOrigin: ClusterReading.Origin = online && !cached ? .live : .stale
        r.link = online && !cached ? .online : (environment.hasRenderableData ? .cached : .offline)
        r.updatedAt = environment.lastUpdated

        // 车速：nag/stats 自带新鲜度标记。
        if let nag = environment.endpointValue(P4Route.nagStats)?.objectValue,
           let kph = nag["vehicleSpeedKph"]?.doubleValue,
           nag["vehicleSpeedValid"]?.boolValue != false {
            let fresh = nag["vehicleSpeedFresh"]?.boolValue ?? true
            r.speedKph = .init(value: max(0, kph), origin: online && fresh && !cached ? .live : .stale)
        }

        let r79 = environment.group("r79")
        if let gear = r79["gearName"]?.stringValue, ["P", "R", "N", "D"].contains(gear) {
            r.gear = .init(value: gear, origin: deviceOrigin)
        }
        if let soc = environment.batterySoc {
            r.socPct = .init(value: min(max(soc, 0), 100), origin: deviceOrigin)
        }
        if let range = environment.batteryRangeKm {
            r.rangeKm = .init(value: range, origin: deviceOrigin)
        }
        let nag = environment.group("nag")
        if let torque = nag["torque"]?.doubleValue {
            r.torqueNm = .init(value: torque, origin: deviceOrigin)
        }
        if let ap = nag["apActive"]?.boolValue {
            r.apActive = .init(value: ap, origin: deviceOrigin)
        }
        if let noa = environment.group("blink")["noaActive"]?.boolValue {
            r.noaActive = .init(value: noa, origin: deviceOrigin)
        }
        if let pre = environment.endpointValue(P4Route.preheatStats)?.objectValue {
            if pre["ptAmbientSeen"]?.boolValue == true, let c = pre["ptAmbientC"]?.doubleValue {
                r.outsideC = .init(value: c, origin: deviceOrigin)
            }
            if pre["packSeen"]?.boolValue == true {
                if let c = pre["packTempAvgC"]?.doubleValue { r.packAvgC = .init(value: c, origin: deviceOrigin) }
                if let c = pre["packTempMinC"]?.doubleValue { r.packMinC = .init(value: c, origin: deviceOrigin) }
                if let c = pre["packTempMaxC"]?.doubleValue { r.packMaxC = .init(value: c, origin: deviceOrigin) }
            }
        }

        // 设备没给的项，用回退源补上（会标成「模拟」）。
        if let sim = fallback?.reading() {
            r.fill(from: sim)
        }
        return r
    }
}

// MARK: - 选择数据源

/// 仪表台用哪种数据：自动（连上设备用实时数据，否则演示）或强制演示。
enum ClusterSourceMode: String, CaseIterable, Identifiable {
    case automatic
    case demo
    case tsl9      // 用 TSL9 蓝牙模块的车辆状态
    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return L10n.t("自动（设备优先）", "Automatic (device first)")
        case .demo: return L10n.t("演示数据", "Demo data")
        case .tsl9: return L10n.t("TSL9 蓝牙", "TSL9 Bluetooth")
        }
    }
}

/// 用 TSL9 蓝牙模块的车辆状态喂仪表台。数据来自模块每秒一次的上报。
@MainActor
final class TSL9ClusterDataSource: ClusterDataSource {
    let name = "tsl9"
    let refreshInterval: Duration = .milliseconds(200)

    private let device: TSL9Device

    init(device: TSL9Device) {
        self.device = device
    }

    func refresh() async {
        device.startPolling()
    }

    func reading() -> ClusterReading {
        var r = ClusterReading()
        guard let status = device.status else {
            r.link = device.isReady ? .online : .offline
            return r
        }
        // 模块每秒上报一次，超过 3 秒没更新就标为过期。
        let age = Date().timeIntervalSince(status.receivedAt)
        let origin: ClusterReading.Origin = device.isVirtual ? .simulated : (age <= 3 ? .live : .stale)
        r.link = device.isVirtual ? .simulated : (age <= 3 ? .online : .cached)
        r.updatedAt = status.receivedAt
        r.speedKph = .init(value: status.speedKph, origin: origin)
        if let gear = status.gear { r.gear = .init(value: gear, origin: origin) }
        if let soc = status.socPct { r.socPct = .init(value: soc, origin: origin) }
        if let outside = status.outsideC { r.outsideC = .init(value: outside, origin: origin) }
        return r
    }
}

// MARK: - 码表样式

/// 用户可切换的码表样式。新增样式：在这里加一个 case，在 ClusterSkins.swift 里实现对应视图。
enum ClusterSkin: String, CaseIterable, Identifiable {
    case tunnel    // 时空隧道（默认）
    case burst     // 光爆
    case ring      // 环形
    case minimal   // 极简
    case track     // 赛道
    case plaid     // Plaid 弹射（Drag Strip + Going to Plaid）

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tunnel: return L10n.t("时空隧道", "Time Tunnel")
        case .burst: return L10n.t("光爆", "Light Burst")
        case .ring: return L10n.t("环形", "Ring")
        case .minimal: return L10n.t("极简", "Minimal")
        case .track: return L10n.t("赛道", "Track")
        case .plaid: return L10n.t("Plaid 弹射", "Plaid Launch")
        }
    }

    var subtitle: String {
        switch self {
        case .tunnel: return L10n.t("三角激光网格 · 弹射冲刺", "Triangular laser grid · launch rush")
        case .burst: return L10n.t("暖色放射光束随速度拉长", "Warm light rays stretch with speed")
        case .ring: return L10n.t("发光环形表盘 · 温度与车辆", "Glowing ring · temps and vehicle")
        case .minimal: return L10n.t("超大车速 · 能量条", "Huge speed · energy bar")
        case .track: return L10n.t("红色扫掠表盘 · 赛道风", "Red sweep gauge · track style")
        case .plaid: return L10n.t("起步灯 · 曲速跃迁 · 直线加速成绩", "Launch tree · warp jump · drag times")
        }
    }

    var symbol: String {
        switch self {
        case .tunnel: return "triangle"
        case .burst: return "sun.max"
        case .ring: return "circle.circle"
        case .minimal: return "textformat.size.larger"
        case .track: return "gauge.open.with.lines.needle.67percent.and.arrowtriangle"
        case .plaid: return "sparkles"
        }
    }
}

// MARK: - 模拟数据

/// 可替换的模拟数据：60 秒一圈的工况（P 挡静止 → 弹射起步 0–100 约 2.6 秒（峰值约 1.2 g，Plaid 级）→ 巡航 → 减速 → 停车）。
/// 始终标注为模拟。
@MainActor
final class SimulatedClusterDataSource: ClusterDataSource {
    let name = "simulated"
    let refreshInterval: Duration = .milliseconds(100)

    private let start = Date()
    private var socPct = 72.0
    private var lastTick = Date()

    func refresh() async {
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        // 每公里约 0.18% 电量，演示用。
        socPct = max(5, socPct - speed(at: now) / 3600 * dt * 0.18)
    }

    func reading() -> ClusterReading {
        let now = Date()
        let kph = speed(at: now)
        var r = ClusterReading()
        r.link = .simulated
        r.updatedAt = now
        r.speedKph = .init(value: kph, origin: .simulated)
        let p = phase(at: now)
        r.gear = .init(value: kph < 0.5 && (p > 0.92 || p < 0.06) ? "P" : "D", origin: .simulated)
        r.socPct = .init(value: socPct, origin: .simulated)
        r.rangeKm = .init(value: socPct * 4.6, origin: .simulated)
        r.torqueNm = .init(value: 0.3 + 0.4 * sin(now.timeIntervalSince(start) / 3), origin: .simulated)
        r.apActive = .init(value: kph > 40, origin: .simulated)
        r.noaActive = .init(value: kph > 80, origin: .simulated)
        r.outsideC = .init(value: 10.1, origin: .simulated)
        r.packAvgC = .init(value: 24.6, origin: .simulated)
        r.packMinC = .init(value: 23.8, origin: .simulated)
        r.packMaxC = .init(value: 25.4, origin: .simulated)
        return r
    }

    /// 0…1 的工况相位，周期 60 秒。
    private func phase(at date: Date) -> Double {
        date.timeIntervalSince(start).truncatingRemainder(dividingBy: 60) / 60
    }

    private func speed(at date: Date) -> Double {
        let p = phase(at: date)
        switch p {
        case ..<0.08: return 0                                          // 静止约 5 秒
        case ..<0.125: return launchCurve((p - 0.08) / 0.045) * 100    // 弹射：0→100 约 2.7 秒
        case ..<0.45: return 100 + 4 * sin((p - 0.125) * 30)            // 巡航
        case ..<0.62: return 100 - smooth((p - 0.45) / 0.17) * 50       // 减速到 50
        case ..<0.80: return 50 + 3 * sin((p - 0.62) * 50)
        case ..<0.90: return 50 * (1 - smooth((p - 0.80) / 0.10))      // 停车
        default: return 0
        }
    }

    /// 弹射：起步最猛、接近目标时收敛（1 - (1-t)^1.35，峰值约为平均加速度的 1.35 倍）。
    private func launchCurve(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return 1 - pow(1 - t, 1.35)
    }

    private func smooth(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

private extension ClusterReading {
    /// 自己没有值的项，从 other 补上。
    mutating func fill(from other: ClusterReading) {
        func pick<T>(_ mine: inout Value<T>, _ theirs: Value<T>) {
            if mine.value == nil, theirs.value != nil { mine = theirs }
        }
        pick(&speedKph, other.speedKph)
        pick(&gear, other.gear)
        pick(&socPct, other.socPct)
        pick(&rangeKm, other.rangeKm)
        pick(&torqueNm, other.torqueNm)
        pick(&apActive, other.apActive)
        pick(&noaActive, other.noaActive)
        pick(&outsideC, other.outsideC)
        pick(&packAvgC, other.packAvgC)
        pick(&packMinC, other.packMinC)
        pick(&packMaxC, other.packMaxC)
    }
}
