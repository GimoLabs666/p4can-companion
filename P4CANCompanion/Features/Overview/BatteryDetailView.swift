import Charts
import SwiftUI

/// 电池健康度（状态页「电池」卡片点进来）。只讲健康度：
/// 1. 容量对比：当前满充容量与出厂容量两根条，健康度就是两者之比；
/// 2. 健康度趋势：App 每天在本机记一个点，用得越久越有参考价值。
///
/// 数据来自固件 `GET /api/battery/stats`（P4 与 T2CAN 同一接口）。数值无效时固件返回 null，
/// 这里显示「—」；健康度算不出来时直接说明原因（等待出厂容量 / 数据过期 / 字段矛盾等）。
struct BatteryDetailView: View {
    @Environment(AppEnvironment.self) private var environment

    private var stats: [String: P4JSON] {
        environment.endpointValue(P4Route.batteryStats)?.objectValue ?? [:]
    }
    private func number(_ key: String) -> Double? { stats[key]?.doubleValue }

    private var health: Double? { number("healthPct") ?? environment.batteryHealthPct }
    private var rawHealth: Double? { number("healthRawPct") ?? health }
    private var fullPack: Double? { number("fullPackKwh") ?? environment.batteryFullPackKwh }
    private var original: Double? { number("beginningOfLifeKwh") ?? environment.batteryOriginalKwh }
    private var healthStatus: String {
        stats["healthStatus"]?.stringValue ?? environment.group("battery")["healthStatus"]?.stringValue ?? "NO_DATA"
    }
    private var history: [BatteryHealthPoint] { environment.batteryHealthHistory }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.spacing(2)) {
                summaryCard
                capacityCard
                trendCard
                Text(L10n.t("健康度 = 当前满充容量 ÷ 出厂容量。新电池可能略高于 100%，显示时封顶 100%。读数随温度和最近一次满充校准浮动，看长期趋势更有意义。",
                            "Health = full pack energy ÷ original capacity. A new pack can read slightly above 100 % and is shown capped at 100 %. Readings vary with temperature and the last full-charge calibration; the long-term trend matters more."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.spacing(0.5))
            }
            .padding(.horizontal, Theme.spacing(2))
            .padding(.top, Theme.spacing(1))
            .padding(.bottom, Theme.spacing(2))
            .containerRelativeFrame(.horizontal) { length, _ in min(length, Theme.Layout.contentMaxWidth) }
        }
        // 底部留出浮动标签栏的高度，最后一段说明不被遮住。
        .contentMargins(.bottom, 96, for: .scrollContent)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("电池健康度", "Battery health"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await poll() }
    }

    // MARK: - 概要

    private var summaryCard: some View {
        Card(title: L10n.t("健康度", "Health"), systemImage: "heart.text.square", tint: P4Palette.green) {
            HStack(alignment: .center, spacing: Theme.spacing(2.5)) {
                RingGauge(value: (health ?? 0) / 100, tint: health == nil ? .secondary : healthTone, lineWidth: 11) {
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text(health.map { String(format: "%.0f", $0) } ?? "—")
                            .font(.system(.largeTitle, design: .rounded).weight(.bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        if health != nil {
                            Text("%").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 124, height: 124)

                VStack(alignment: .leading, spacing: Theme.spacing(1.5)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("评价", "Rating")).font(.caption).foregroundStyle(.secondary)
                        Text(rating).font(.system(.title3, design: .rounded).weight(.semibold))
                            .foregroundStyle(health == nil ? .secondary : healthTone)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("容量衰减", "Capacity lost")).font(.caption).foregroundStyle(.secondary)
                        Text(lostText).font(.system(.headline, design: .rounded)).monospacedDigit()
                    }
                    if healthStatus != "OK" {
                        Label(statusName(healthStatus), systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(healthStatus == "NO_BASELINE" || healthStatus == "STALE" || healthStatus == "NO_DATA" ? Color.p4Warn : Color.p4Err)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - 容量对比

    private struct CapacityBar: Identifiable {
        let id: String
        let label: String
        let kwh: Double
        let color: Color
    }

    private var capacityBars: [CapacityBar] {
        var bars: [CapacityBar] = []
        if let original { bars.append(CapacityBar(id: "bol", label: L10n.t("出厂容量", "Original"), kwh: original, color: Color.secondary.opacity(0.45))) }
        if let fullPack { bars.append(CapacityBar(id: "now", label: L10n.t("当前满充", "Full now"), kwh: fullPack, color: healthTone)) }
        return bars
    }

    private var capacityCard: some View {
        Card(title: L10n.t("容量对比", "Capacity"), systemImage: "chart.bar.xaxis", tint: P4Palette.teal) {
            if capacityBars.isEmpty {
                placeholder(L10n.t("等待固件上报电池容量…", "Waiting for capacity from the device…"))
            } else {
                Chart(capacityBars) { bar in
                    BarMark(
                        x: .value("kWh", bar.kwh),
                        y: .value(L10n.t("项目", "Item"), bar.label)
                    )
                    .foregroundStyle(bar.color)
                    .cornerRadius(6)
                    .annotation(position: .trailing, alignment: .leading) {
                        Text(String(format: "%.1f kWh", bar.kwh))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .chartXScale(domain: 0...((capacityBars.map(\.kwh).max() ?? 100) * 1.22))
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks { _ in
                        AxisValueLabel().font(.caption)
                    }
                }
                .frame(height: CGFloat(capacityBars.count) * 38 + 8)
                .accessibilityLabel(L10n.t("出厂容量与当前满充容量对比", "Original vs current full capacity"))
            }
        }
    }

    // MARK: - 趋势

    private var trendCard: some View {
        Card(title: L10n.t("健康度趋势", "Health trend"), systemImage: "chart.xyaxis.line", tint: P4Palette.orange) {
            if history.isEmpty {
                placeholder(L10n.t("连上设备后每天自动记录一次，用一段时间后这里会出现健康度曲线。",
                                   "Recorded once a day while connected; the curve appears after some use."))
            } else {
                let values = history.map(\.healthPct)
                let low = max(0, (values.min() ?? 90) - 3)
                let high = min(110, (values.max() ?? 100) + 2)
                Chart(history) { point in
                    if history.count > 1 {
                        AreaMark(
                            x: .value(L10n.t("日期", "Date"), point.day, unit: .day),
                            yStart: .value("", low),
                            yEnd: .value(L10n.t("健康度", "Health"), point.healthPct)
                        )
                        .foregroundStyle(.linearGradient(colors: [healthTone.opacity(0.24), healthTone.opacity(0.02)],
                                                         startPoint: .top, endPoint: .bottom))
                        LineMark(
                            x: .value(L10n.t("日期", "Date"), point.day, unit: .day),
                            y: .value(L10n.t("健康度", "Health"), point.healthPct)
                        )
                        .foregroundStyle(healthTone)
                    }
                    PointMark(
                        x: .value(L10n.t("日期", "Date"), point.day, unit: .day),
                        y: .value(L10n.t("健康度", "Health"), point.healthPct)
                    )
                    .foregroundStyle(healthTone)
                    .symbolSize(history.count > 1 ? 18 : 60)
                }
                .chartYScale(domain: low...high)
                .chartXScale(domain: xDomain)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                        AxisValueLabel {
                            if let v = value.as(Double.self) { Text(String(format: "%.0f%%", v)).font(.caption2) }
                        }
                    }
                }
                .chartXAxis {
                    // 刻度取实际记录的日期（最多 4 个），不会出现同一天重复标注。
                    AxisMarks(values: xTicks) {
                        AxisValueLabel(format: .dateTime.month(.defaultDigits).day(), centered: false).font(.caption2)
                    }
                }
                .frame(height: 160)
                .accessibilityLabel(L10n.t("健康度随时间变化", "Battery health over time"))

                HStack {
                    Text(L10n.t("\(history.count) 天记录", "\(history.count) days recorded"))
                    Spacer()
                    if let first = history.first, let last = history.last, history.count > 1 {
                        let delta = last.healthPct - first.healthPct
                        Text(L10n.t("区间变化 ", "Change ") + String(format: "%+.1f%%", delta))
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    /// 横轴至少跨 7 天：只有一两天记录时点落在中间，不会挤在边上。
    private var xDomain: ClosedRange<Date> {
        let cal = Calendar.current
        guard let first = history.first?.day, let last = history.last?.day else {
            let today = cal.startOfDay(for: Date())
            return today...today.addingTimeInterval(86_400)
        }
        let span = last.timeIntervalSince(first)
        if span >= 7 * 86_400 { return first...last }
        let pad = (7 * 86_400 - span) / 2
        return first.addingTimeInterval(-pad)...last.addingTimeInterval(pad)
    }

    /// 刻度：首尾必有，中间按记录均匀取，总数不超过 4。
    private var xTicks: [Date] {
        let days = history.map(\.day)
        guard days.count > 4 else { return days }
        let step = Double(days.count - 1) / 3
        return (0...3).map { days[Int((Double($0) * step).rounded())] }
    }

    // MARK: - 辅助

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
    }

    private var healthTone: Color {
        guard let health else { return .secondary }
        return health < 70 ? .p4Err : (health < 85 ? .p4Warn : .p4OK)
    }

    private var rating: String {
        guard let health else { return "—" }
        switch health {
        case 95...: return L10n.t("很好", "Excellent")
        case 85..<95: return L10n.t("良好", "Good")
        case 70..<85: return L10n.t("一般", "Fair")
        default: return L10n.t("偏低", "Low")
        }
    }

    private var lostText: String {
        guard let original, let fullPack else { return "—" }
        let lost = max(0, original - fullPack)
        let pct = max(0, 100 - (rawHealth ?? 100))
        return String(format: "%.1f kWh · %.1f%%", lost, pct)
    }

    private func statusName(_ code: String) -> String {
        switch code {
        case "STALE": return L10n.t("数据过期，等待新数据", "Stale, waiting for new data")
        case "SNA": return L10n.t("车辆未提供容量", "Capacity not available")
        case "OUT_OF_RANGE": return L10n.t("读数超出范围", "Reading out of range")
        case "INCONSISTENT": return L10n.t("读数矛盾，可能报文格式不同", "Inconsistent reading")
        case "BAD_DLC": return L10n.t("报文长度异常", "Bad frame length")
        case "NO_BASELINE": return L10n.t("等待车辆上报出厂容量", "Waiting for original capacity")
        default: return L10n.t("还没收到电池数据", "No battery data yet")
        }
    }

    private func poll() async {
        _ = await environment.refreshEndpoint(P4Route.batteryStats)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            _ = await environment.refreshEndpoint(P4Route.batteryStats)
        }
    }
}
