import Foundation

/// 电池健康度历史：每台设备每天最多一个点，存在本机 UserDefaults。
///
/// 健康度变化以月计，按天记录足够画趋势，也不会无限增长（最多保留 400 天）。
/// 同一天多次读到时保留当天最后一个值：满充校准后的读数更准。
struct BatteryHealthPoint: Codable, Hashable, Identifiable {
    var day: Date            // 当天 0 点（本地时区）
    var healthPct: Double
    var fullPackKwh: Double?

    var id: Date { day }
}

enum BatteryHealthHistory {
    private static let maxDays = 400

    private static func key(_ host: String) -> String { "p4can.battery.health.\(host)" }

    static func load(host: String) -> [BatteryHealthPoint] {
        guard let data = UserDefaults.standard.data(forKey: key(host)),
              let points = try? JSONDecoder().decode([BatteryHealthPoint].self, from: data) else { return [] }
        return points.sorted { $0.day < $1.day }
    }

    /// 写入今天的点；值与今天已存的相同则不写盘。返回更新后的序列。
    @discardableResult
    static func record(host: String, healthPct: Double, fullPackKwh: Double?, now: Date = Date()) -> [BatteryHealthPoint] {
        guard healthPct.isFinite, (0...150).contains(healthPct) else { return load(host: host) }
        let day = Calendar.current.startOfDay(for: now)
        var points = load(host: host)
        let rounded = (healthPct * 10).rounded() / 10
        if let last = points.last, last.day == day {
            guard last.healthPct != rounded || last.fullPackKwh != fullPackKwh else { return points }
            points[points.count - 1] = BatteryHealthPoint(day: day, healthPct: rounded, fullPackKwh: fullPackKwh)
        } else {
            points.append(BatteryHealthPoint(day: day, healthPct: rounded, fullPackKwh: fullPackKwh))
        }
        if points.count > maxDays { points.removeFirst(points.count - maxDays) }
        if let data = try? JSONEncoder().encode(points) {
            UserDefaults.standard.set(data, forKey: key(host))
        }
        return points
    }
}
