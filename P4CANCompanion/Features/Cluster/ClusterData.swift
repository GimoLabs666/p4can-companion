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
    var id: String { rawValue }
}

// MARK: - 模拟数据

/// 可替换的模拟数据：60 秒一圈的工况（P 挡静止 → 弹射起步 0–100 约 4 秒 → 巡航 → 减速 → 停车）。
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
        case ..<0.15: return launchCurve((p - 0.08) / 0.07) * 100       // 弹射：0→100 约 4 秒
        case ..<0.45: return 100 + 4 * sin((p - 0.15) * 30)             // 巡航
        case ..<0.62: return 100 - smooth((p - 0.45) / 0.17) * 50       // 减速到 50
        case ..<0.80: return 50 + 3 * sin((p - 0.62) * 50)
        case ..<0.90: return 50 * (1 - smooth((p - 0.80) / 0.10))      // 停车
        default: return 0
        }
    }

    /// 弹射：起步最猛、接近目标时收敛（1 - (1-t)^2.2）。
    private func launchCurve(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return 1 - pow(1 - t, 2.2)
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
    }
}
