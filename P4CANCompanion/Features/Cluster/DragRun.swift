import Foundation

/// 直线加速计时（参考 Model S Plaid 的 Drag Strip 模式）。
///
/// 只用车速：从静止起步开始计时，按车速对时间积分得到距离，记录
/// 60 ft / 330 ft / 1/8 mile / 1/4 mile 用时与 1/8、1/4 的末速，以及 0–100 km/h。
///
/// 局限：设备车速 4 Hz，距离是积分估算，误差在几米量级；没有反应时间（拿不到刹车 / 起步灯信号）。
final class DragRun {
    enum Phase: Equatable {
        case idle       // 未挂 D 或不在静止
        case staged     // D 挡静止：随时可以起步
        case running    // 计时中
    }

    struct Result: Equatable {
        var t60ft: Double?
        var t330ft: Double?
        var t8th: Double?
        var v8th: Double?
        var t4th: Double?
        var v4th: Double?
        var t0to100: Double?
        var peakKph: Double = 0
        var at: Date
    }

    /// 计时距离点（米）。
    static let marks: [(label: String, meters: Double)] = [
        ("60 ft", 18.288), ("330 ft", 100.584), ("1/8 mi", 201.168), ("1/4 mi", 402.336),
    ]

    private(set) var phase: Phase = .idle
    private(set) var distance = 0.0
    private(set) var current: Result?
    private(set) var last: Result?
    private var start: Date?
    private var lastSpeed: Double?
    private var lastAt: Date?

    func elapsed(at now: Date) -> Double {
        guard phase == .running, let start else { return 0 }
        return now.timeIntervalSince(start)
    }

    func update(speedKph: Double?, gear: String?, at now: Date) {
        guard let v = speedKph else { lastSpeed = nil; lastAt = nil; return }
        defer { lastSpeed = v; lastAt = now }
        guard let v0 = lastSpeed, let t0 = lastAt else {
            phase = v < 1 && gear == "D" ? .staged : .idle
            return
        }
        let dt = now.timeIntervalSince(t0)
        guard dt > 0, dt < 2 else { return }

        switch phase {
        case .idle, .staged:
            if v < 1 {
                phase = (gear == "D" || gear == nil) ? .staged : .idle
            } else if v0 < 1 && (gear == "D" || gear == nil) {
                // 起步：按线性插值估计离开 1 km/h 的时刻，再往前推到 0。
                let f = (1 - v0) / max(v - v0, 0.001)
                start = t0.addingTimeInterval(dt * f - 0.05)
                distance = 0
                current = Result(at: now)
                phase = .running
                integrate(v0: 1, v1: v, dt: dt * (1 - f), now: now)
            } else {
                phase = .idle
            }
        case .running:
            integrate(v0: v0, v1: v, dt: dt, now: now)
            guard var run = current else { return }
            run.peakKph = max(run.peakKph, v)
            current = run
            let tooLong = start.map { now.timeIntervalSince($0) > 40 } ?? true
            if distance >= Self.marks[3].meters || v < 1 || v < run.peakKph - 15 || tooLong {
                finish()
            }
        }
    }

    private func integrate(v0: Double, v1: Double, dt: Double, now: Date) {
        guard var run = current, let start else { return }
        let d0 = distance
        let d1 = d0 + (v0 + v1) / 2 / 3.6 * dt
        let tEnd = now.timeIntervalSince(start)
        let tStart = tEnd - dt
        func at(_ meters: Double) -> Double { tStart + dt * (meters - d0) / max(d1 - d0, 0.0001) }
        func speedAt(_ meters: Double) -> Double { v0 + (v1 - v0) * (meters - d0) / max(d1 - d0, 0.0001) }
        if run.t60ft == nil, d1 >= Self.marks[0].meters { run.t60ft = at(Self.marks[0].meters) }
        if run.t330ft == nil, d1 >= Self.marks[1].meters { run.t330ft = at(Self.marks[1].meters) }
        if run.t8th == nil, d1 >= Self.marks[2].meters {
            run.t8th = at(Self.marks[2].meters); run.v8th = speedAt(Self.marks[2].meters)
        }
        if run.t4th == nil, d1 >= Self.marks[3].meters {
            run.t4th = at(Self.marks[3].meters); run.v4th = speedAt(Self.marks[3].meters)
        }
        if run.t0to100 == nil, v0 < 100, v1 >= 100 {
            run.t0to100 = tStart + dt * (100 - v0) / max(v1 - v0, 0.0001)
        }
        distance = d1
        current = run
    }

    private func finish() {
        if let run = current, run.t60ft != nil { last = run }
        current = nil
        start = nil
        phase = .idle
    }
}
