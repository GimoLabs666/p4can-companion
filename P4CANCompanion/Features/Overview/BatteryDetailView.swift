import SwiftUI

/// 电池详情：电量与健康度（状态页「电池」卡片点进来）。
///
/// 数据来自固件 `GET /api/battery/stats`（P4 与 T2CAN 同一接口）：
/// - 数值无效时固件返回 null，这里显示「—」，不会把未知显示成 0；
/// - 每块数据带状态码（OK / STALE / SNA / OUT_OF_RANGE / INCONSISTENT / BAD_DLC / NO_BASELINE），
///   异常时直接告诉用户原因。
struct BatteryDetailView: View {
    @Environment(AppEnvironment.self) private var environment

    private var stats: [String: P4JSON] {
        environment.endpointValue(P4Route.batteryStats)?.objectValue ?? [:]
    }
    private func number(_ key: String) -> Double? { stats[key]?.doubleValue }
    private func status(_ key: String) -> String { stats[key]?.stringValue ?? "NO_DATA" }

    private var soc: Double? { number("batterySoc") ?? environment.batterySoc }
    private var health: Double? { number("healthPct") ?? environment.batteryHealthPct }
    private var loaded: Bool { !stats.isEmpty }

    var body: some View {
        List {
            Section {
                HStack(spacing: Theme.spacing(2)) {
                    gauge(value: soc, title: L10n.t("电量", "Charge"), tone: socTone)
                    gauge(value: health, title: L10n.t("健康度", "Health"), tone: healthTone)
                }
                .padding(.vertical, Theme.spacing(1))
                .listRowBackground(Color.clear)
            }

            Section {
                row(L10n.t("当前电量", "State of charge"), percent(soc))
                row(L10n.t("数据来源", "Source"), sourceText)
                if let min = number("socMin"), let max = number("socMax") {
                    row(L10n.t("电芯电量范围", "Brick SOC range"), String(format: "%.1f – %.1f %%", min, max))
                }
                statusRow(status("socStatus"), age: stats["socAgeMs"]?.intValue)
            } header: {
                Text(L10n.t("电量", "Charge"))
            }

            Section {
                row(L10n.t("健康度", "State of health"), percent(health))
                if let raw = number("healthRawPct"), let shown = health, raw > shown + 0.05 {
                    row(L10n.t("原始比值", "Raw ratio"), String(format: "%.1f %%", raw))
                }
                row(L10n.t("当前满充容量", "Full pack energy"), kwh("fullPackKwh"))
                row(L10n.t("出厂容量", "Beginning of life"), kwh("beginningOfLifeKwh"))
                row(L10n.t("剩余能量", "Energy remaining"), kwh("nominalRemainingKwh"))
                row(L10n.t("保留缓冲", "Reserve buffer"), kwh("bufferKwh"))
                statusRow(status("healthStatus"), age: stats["energyAgeMs"]?.intValue)
            } header: {
                Text(L10n.t("健康度", "Health"))
            } footer: {
                Text(L10n.t("健康度 = 当前满充容量 ÷ 出厂容量。新电池可能略高于 100%，显示时封顶 100%。数值随温度和最近一次满充校准浮动，看长期趋势更有意义。",
                            "Health = full pack energy ÷ beginning-of-life energy. A new pack can read slightly above 100 % and is shown capped at 100 %. It varies with temperature and the last full-charge calibration; the long-term trend matters more."))
            }

            Section {
                row("0x292", frames("rx292", "bad292"))
                row("0x352", frames("rx352", "bad352"))
                if status("lastBadReason") != "NO_DATA" {
                    row(L10n.t("最近异常", "Last bad frame"),
                        "\(stats["lastBadId"]?.stringValue ?? "") \(statusName(status("lastBadReason")))")
                }
            } header: {
                Text(L10n.t("诊断", "Diagnostics"))
            } footer: {
                Text(L10n.t("坏帧持续增长或出现「字段矛盾」，说明这台车的报文布局与解码表不一致，请导出 CAN 日志反馈。",
                            "If bad frames keep growing or show \"Inconsistent\", this car's frame layout differs from the decoder; please export a CAN log."))
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("电池", "Battery"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if !loaded && soc == nil {
                ProgressView(L10n.t("正在读取电池数据…", "Reading battery data…"))
            }
        }
        .task { await poll() }
    }

    // MARK: - 组件

    private func gauge(value: Double?, title: String, tone: Color) -> some View {
        VStack(spacing: Theme.spacing(1)) {
            RingGauge(value: value.map { min(max($0 / 100, 0), 1) } ?? 0, tint: tone, lineWidth: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(value.map { String(format: "%.0f", $0) } ?? "—")
                        .font(.system(.title, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    if value != nil {
                        Text("%").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 112, height: 112)
            Text(title).font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(value.map { String(format: "%.0f%%", $0) } ?? L10n.t("未知", "unknown"))")
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title, value: value)
            .font(.subheadline)
            .monospacedDigit()
    }

    private func statusRow(_ code: String, age: Int64?) -> some View {
        LabeledContent {
            HStack(spacing: 4) {
                Circle().fill(code == "OK" ? Color.p4OK : (code == "STALE" || code == "NO_DATA" || code == "NO_BASELINE" ? Color.p4Warn : Color.p4Err))
                    .frame(width: 7, height: 7)
                Text(statusName(code))
                if code == "OK" || code == "STALE", let age {
                    Text("· \(ageText(age))").foregroundStyle(.secondary)
                }
            }
        } label: {
            Text(L10n.t("状态", "Status"))
        }
        .font(.subheadline)
    }

    // MARK: - 文案

    private var socTone: Color {
        guard let soc else { return .secondary }
        return soc <= 15 ? .p4Err : (soc <= 30 ? .p4Warn : .p4OK)
    }

    private var healthTone: Color {
        guard let health else { return .secondary }
        return health < 70 ? .p4Err : (health < 85 ? .p4Warn : .p4OK)
    }

    private var sourceText: String {
        switch stats["socSource"]?.stringValue {
        case "ui": return L10n.t("车机显示值 (0x292)", "Car UI value (0x292)")
        case "energy": return L10n.t("按剩余能量估算 (0x352)", "Estimated from energy (0x352)")
        default: return "—"
        }
    }

    private func percent(_ value: Double?) -> String {
        value.map { String(format: "%.1f %%", $0) } ?? "—"
    }

    private func kwh(_ key: String) -> String {
        number(key).map { String(format: "%.1f kWh", $0) } ?? "—"
    }

    private func frames(_ rx: String, _ bad: String) -> String {
        let r = stats[rx]?.intValue ?? 0, b = stats[bad]?.intValue ?? 0
        return b > 0 ? L10n.t("收 \(r) · 坏 \(b)", "rx \(r) · bad \(b)") : L10n.t("收 \(r)", "rx \(r)")
    }

    private func ageText(_ ms: Int64) -> String {
        ms < 1000 ? L10n.t("刚刚", "just now") : L10n.t("\(ms / 1000) 秒前", "\(ms / 1000) s ago")
    }

    private func statusName(_ code: String) -> String {
        switch code {
        case "OK": return L10n.t("正常", "OK")
        case "STALE": return L10n.t("数据过期", "Stale")
        case "SNA": return L10n.t("车辆未提供", "Not available")
        case "OUT_OF_RANGE": return L10n.t("超出范围", "Out of range")
        case "INCONSISTENT": return L10n.t("字段矛盾", "Inconsistent")
        case "BAD_DLC": return L10n.t("帧长度异常", "Bad frame length")
        case "NO_BASELINE": return L10n.t("等待出厂容量", "Waiting for baseline")
        default: return L10n.t("未收到", "No data")
        }
    }

    private func poll() async {
        _ = await environment.refreshEndpoint(P4Route.batteryStats)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            _ = await environment.refreshEndpoint(P4Route.batteryStats)
        }
    }
}
