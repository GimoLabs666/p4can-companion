import SwiftUI
import UIKit

/// v3.35.2 新增功能的操作页：电池预热 / FSD / Service Mode / SmartShift / R79 时序。
///
/// 这些接口在 v3.29.3 上不存在；页面只在模块入口可见时进入（入口由功能目录控制），
/// 所有写操作都走 `refreshEndpoint` / `storeEndpoint` 的共享缓存，和灯光页一致。

// MARK: - 共用

@MainActor
private func fwWrite(_ environment: AppEnvironment,
                     path: String,
                     query: [P4Param],
                     storeTo: String) async -> P4JSON? {
    do {
        let value = try await environment.api.post(path, query: query)
        environment.storeEndpoint(storeTo, value)
        return value
    } catch {
        environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        return nil
    }
}

private struct FWStatusRows: View {
    let rows: [(String, String)]

    var body: some View {
        ForEach(rows, id: \.0) { row in
            LabeledContent(row.0, value: row.1)
                .font(.subheadline)
        }
    }
}

private func fwNumber(_ value: P4JSON?, _ digits: Int = 1) -> String {
    guard let value, let number = value.doubleValue else { return "—" }
    return String(format: "%.\(digits)f", number)
}

// MARK: - 电池预热

struct PreheatView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false

    private var stats: P4JSON? { environment.endpointValue(P4Route.preheatStats) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var supported: Bool { object["supported"]?.boolValue ?? false }
    private var enabled: Bool { object["enabled"]?.boolValue ?? false }
    private var targetC: Double { object["targetC"]?.doubleValue ?? 40 }

    private var targetOptions: [Int] {
        var values = Array(stride(from: 20, through: 50, by: 5))
        let current = Int(targetC.rounded())
        if !values.contains(current) { values.append(current); values.sort() }
        return values
    }

    private var statusText: String {
        guard supported else { return L10n.t("不可用", "Unavailable") }
        if object["targetReached"]?.boolValue == true { return L10n.t("已达目标", "Target reached") }
        if object["batteryWarm"]?.boolValue == true { return L10n.t("电池已暖", "Battery warm") }
        guard object["active"]?.boolValue == true else {
            if let reason = object["autoOffReason"]?.stringValue, reason != "NONE" {
                return reason == "TARGET_REACHED" ? L10n.t("已达目标自动关闭", "Turned off at target")
                                                   : L10n.t("自动关闭：\(reason)", "Turned off: \(reason)")
            }
            return L10n.t("关闭", "Off")
        }
        if (object["evalAgeMs"]?.intValue ?? 0) > 3000 { return L10n.t("无 CAN 数据", "No CAN data") }
        if object["blocked"]?.boolValue == true {
            return L10n.t("等待：\(object["blockedReason"]?.stringValue ?? "—")", "Blocked: \(object["blockedReason"]?.stringValue ?? "—")")
        }
        let txOk = object["txOk"]?.intValue ?? 0
        let txFail = object["txFail"]?.intValue ?? 0
        if txOk == 0 && txFail > 0 { return L10n.t("发送失败", "Send failed") }
        return L10n.t("加热中", "Heating")
    }

    private var statusTone: P4Tone {
        guard supported else { return .neutral }
        if object["targetReached"]?.boolValue == true || object["batteryWarm"]?.boolValue == true { return .ok }
        guard object["active"]?.boolValue == true else { return .neutral }
        if object["blocked"]?.boolValue == true || (object["evalAgeMs"]?.intValue ?? 0) > 3000 { return .warn }
        if (object["txOk"]?.intValue ?? 0) == 0 && (object["txFail"]?.intValue ?? 0) > 0 { return .err }
        return .info
    }

    private var bmsText: String {
        guard object["bmsSeen"]?.boolValue == true else { return L10n.t("等待 BMS", "Waiting for BMS") }
        if object["heatingActive"]?.boolValue == true { return L10n.t("加热中", "Heating") }
        if object["bmsPreconditionAllowed"]?.boolValue != true { return L10n.t("BMS 拒绝", "Blocked by BMS") }
        if object["bmsHeatingWorthwhile"]?.boolValue == true { return L10n.t("就绪", "Ready") }
        return L10n.t("不需要加热", "Not needed")
    }

    // MARK: 数值读取（与固件网页 Thermal 面板同一套规则）

    /// 热管理帧的新鲜度窗口：10 Hz 帧 5 s，慢帧（PCS / 逆变器 / AP / 信息娱乐）15 s；超时显示为无数据。
    private static let thermalFreshMs: Int64 = 5_000
    private static let thermalSlowMs: Int64 = 15_000

    private func fresh(_ ageKey: String, window: Int64 = thermalFreshMs) -> Bool {
        guard let age = object[ageKey]?.intValue else { return false }
        return age <= window
    }

    private func seen(_ key: String) -> Bool { object[key]?.boolValue == true }

    private func value(_ key: String, digits: Int = 1, unit: String) -> String? {
        guard let number = object[key]?.doubleValue else { return nil }
        return String(format: "%.\(digits)f \(unit)", number)
    }


    private var thermalState: ThermalLoopState { ThermalLoopState(object) }

    private var packAvg: Double? { seen("packSeen") ? object["packTempAvgC"]?.doubleValue : nil }

    // MARK: 视图

    var body: some View {
        List {
            Section {
                heroCard
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                Toggle(L10n.t("启用电池预热", "Enable battery preheat"),
                       isOn: Binding(get: { enabled }, set: { value in
                           Task { await setEnabled(value) }
                       }))
                    .disabled(!supported || busy)

                Picker(L10n.t("目标温度", "Target temperature"), selection: Binding(
                    get: { Int(targetC.rounded()) },
                    set: { value in Task { await setTarget(Double(value)) } }
                )) {
                    ForEach(targetOptions, id: \.self) { Text("\($0) °C").tag($0) }
                }
                .disabled(!supported || busy)
            } header: {
                Text(L10n.t("控制", "Controls"))
            } footer: {
                Text(L10n.t("预热会请求 BMS 加热电池，需车辆上电；达到目标或电池已暖后自动关闭。",
                            "Preheat asks the BMS to heat the pack while the car is powered; it stops at the target or when warm."))
            }

            Section {
                LabeledContent("BMS", value: bmsText)
                optionalRow(L10n.t("定子加热功率", "Stator heating power"),
                            seen("statorFrontSeen") || seen("statorRearSeen")
                                ? value("statorHeatKw", digits: 2, unit: "kW") : nil,
                            detail: statorDetail)
                optionalRow(L10n.t("热泵功率", "Heat pump power"),
                            seen("ptHpPowerSeen") ? value("ptHpPowerW", digits: 0, unit: "W") : nil)
                optionalRow(L10n.t("加热上限", "Heat limit"),
                            seen("ptHeatLimitSeen") ? value("ptHeatLimitKw", digits: 2, unit: "kW") : nil)
                optionalRow(L10n.t("冷却液流量", "Coolant flow"),
                            seen("coolantSeen") ? value("coolantFlowLpm", unit: "L/min") : nil)
                optionalRow(L10n.t("BMS 需求流量", "BMS flow request"),
                            seen("ptFlowReqSeen") ? value("ptFlowReqLpm", digits: 2, unit: "L/min") : nil)
                optionalRow(L10n.t("电芯目标温度", "Cell target temperature"),
                            seen("ptCellTargetSeen") ? value("ptCellTargetC", unit: "°C") : nil)
                optionalRow(L10n.t("最高电池温度", "Max pack temperature"),
                            seen("ptMaxPackSeen") ? value("ptMaxPackC", unit: "°C") : nil)
                optionalRow(L10n.t("环境温度", "Ambient temperature"),
                            seen("ptAmbientSeen") ? value("ptAmbientC", unit: "°C") : nil)
                if seen("bmsSeen") {
                    LabeledContent(L10n.t("保温请求", "Keep-warm request"),
                                   value: seen("bmsKeepWarmRequest") ? L10n.t("是", "Yes") : L10n.t("否", "No"))
                }
            } header: {
                Text(L10n.t("加热", "Heating"))
            }

            Section {
                ThermalLoopDiagram(state: thermalState, language: L10n.resolved)
                    .equatable()
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            } header: {
                HStack {
                    Text(L10n.t("热管理", "Thermal"))
                    Spacer()
                    Text(thermalState.modeLabel)
                        .textCase(nil)
                        .contentTransition(.opacity)
                }
            } footer: {
                Text(hasThermalData
                     ? L10n.t("冷却回路随阀门模式变化，泵在转时管路显示流动方向。绿点为最近收到的数据，灰点为超时（10 Hz 帧 5 秒、慢帧 15 秒）。",
                              "Pipes follow the valve mode and show flow while a pump runs. Green dots are fresh; grey dots are stale (5 s for 10 Hz frames, 15 s for slow frames).")
                     : L10n.t("暂无热管理数据（需车辆上电，帧超过 5–15 秒未更新视为无数据）。",
                              "No thermal data (the car must be awake; frames older than 5–15 s are treated as missing)."))
            }

            Section {
                LabeledContent(L10n.t("发送 / 失败", "Sent / failed")) {
                    Text("\(object["txOk"]?.intValue ?? 0) / \(object["txFail"]?.intValue ?? 0)").monospacedDigit()
                }
                if object["replyTx"] != nil {
                    LabeledContent(L10n.t("应答 发送 / 失败", "Replies sent / failed")) {
                        Text("\(object["replyTx"]?.intValue ?? 0) / \(object["replyFail"]?.intValue ?? 0)").monospacedDigit()
                    }
                    LabeledContent(L10n.t("应答延迟 最近 / 最大", "Reply latency last / max")) {
                        Text("\(object["replyLatLastMs"]?.intValue ?? 0) / \(object["replyLatMaxMs"]?.intValue ?? 0) ms").monospacedDigit()
                    }
                }
                if let drops = object["heatDrops"]?.intValue {
                    LabeledContent(L10n.t("加热中断（近车端）", "Heat drops (near car)")) {
                        Text("\(drops)（\(object["heatDropsNearCar"]?.intValue ?? 0)）").monospacedDigit()
                    }
                }
                if let count = object["autoOffCount"]?.intValue {
                    LabeledContent(L10n.t("自动关闭次数", "Auto-off count")) { Text("\(count)").monospacedDigit() }
                }
                if let skip = object["lastSkipReason"]?.stringValue, !skip.isEmpty, skip != "NONE" {
                    LabeledContent(L10n.t("最近跳过原因", "Last skip reason"), value: skip)
                }
                LabeledContent(L10n.t("行程 ID", "Trip ID"), value: object["tripId"]?.stringValue ?? "—")
            } header: {
                Text(L10n.t("注入", "Injection"))
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("电池预热", "Battery Preheat"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await poll() }
    }

    /// 顶部主卡：平均电池温度大字 + 状态胶囊 + 温度刻度条（最低–最高区间与目标线）。
    private var heroCard: some View {
        VStack(alignment: .leading, spacing: Theme.spacing(1.5)) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("电池平均温度", "Average pack temperature"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(packAvg.map { String(format: "%.1f", $0) } ?? "—")
                            .font(.system(size: 44, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("°C").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: Theme.spacing(1))
                StatusChip(text: statusText, systemImage: statusTone.symbol, tone: statusTone)
            }
            TemperatureScale(
                minC: seen("packSeen") ? object["packTempMinC"]?.doubleValue : nil,
                maxC: seen("packSeen") ? object["packTempMaxC"]?.doubleValue : nil,
                targetC: targetC
            )
        }
        .padding(Theme.spacing(2))
        .frame(maxWidth: .infinity, alignment: .leading)
        .p4CardSurface()
        .accessibilityElement(children: .combine)
    }

    private var statorDetail: String? {
        guard seen("statorFrontSeen") || seen("statorRearSeen") else { return nil }
        let front = value("statorHeatFrontKw", digits: 2, unit: "kW") ?? "—"
        let rear = value("statorHeatRearKw", digits: 2, unit: "kW") ?? "—"
        return L10n.t("前 \(front) · 后 \(rear)", "Front \(front) · Rear \(rear)")
    }

    private var hasThermalData: Bool {
        ["thModeAgeMs", "thSysAgeMs", "thVitalsAgeMs", "thInletsAgeMs", "thFlowsAgeMs"].contains { fresh($0) }
            || ["thPcsAgeMs", "thInvFrontAgeMs", "thInvRearAgeMs", "thApAgeMs", "thInfoAgeMs"]
                .contains { fresh($0, window: Self.thermalSlowMs) }
    }

    /// 只有设备报告了该值才显示这一行，避免一屏「—」。
    @ViewBuilder
    private func optionalRow(_ title: String, _ value: String?, detail: String? = nil) -> some View {
        if let value {
            LabeledContent {
                Text(value).monospacedDigit()
            } label: {
                Text(title)
                if let detail { Text(detail) }
            }
        }
    }

    private func setEnabled(_ value: Bool) async {
        busy = true
        defer { busy = false }
        _ = await fwWrite(environment, path: P4Route.preheatSet,
                          query: [P4Param("enabled", value ? "1" : "0")],
                          storeTo: P4Route.preheatStats)
        Haptics.impact()
    }

    private func setTarget(_ value: Double) async {
        busy = true
        defer { busy = false }
        _ = await fwWrite(environment, path: P4Route.preheatSet,
                          query: [P4Param("targetC", String(format: "%.1f", value))],
                          storeTo: P4Route.preheatStats)
        Haptics.impact()
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.preheatStats)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await environment.refreshEndpoint(P4Route.preheatStats)
        }
    }
}

/// 电池温度刻度条：0–50 °C（区间超出时自动扩展），填充段为电芯最低–最高温度，竖线为目标温度。
private struct TemperatureScale: View {
    let minC: Double?
    let maxC: Double?
    let targetC: Double

    private var lower: Double { min(0, (minC ?? 0) - 5) }
    private var upper: Double { max(50, (maxC ?? 0) + 5, targetC + 5) }

    private func position(_ value: Double, width: CGFloat) -> CGFloat {
        CGFloat((value - lower) / (upper - lower)) * width
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.p4Tile)
                    if let minC, let maxC {
                        let start = position(minC, width: width)
                        Capsule()
                            .fill(LinearGradient(colors: [P4Palette.blue, P4Palette.orange],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(position(maxC, width: width) - start, 8))
                            .offset(x: start)
                    }
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary)
                        .frame(width: 2, height: 16)
                        .offset(x: position(targetC, width: width) - 1)
                }
                .frame(height: 10)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 16)
            HStack {
                Text(minC.map { String(format: "%.1f–%.1f °C", $0, maxC ?? $0) } ?? L10n.t("等待电池数据", "Waiting for pack data"))
                Spacer()
                Text(L10n.t("目标 \(Int(targetC.rounded())) °C", "Target \(Int(targetC.rounded())) °C"))
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("电芯温度区间与目标温度", "Cell temperature range and target"))
        .accessibilityValue(minC.map { String(format: "%.1f–%.1f °C", $0, maxC ?? $0) } ?? "—")
    }
}

// MARK: - FSD 注入

struct FSDInjectionView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false

    private var stats: P4JSON? { environment.endpointValue(P4Route.fsdStats) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var enabled: Bool { object["enabled"]?.boolValue ?? false }
    private var suspendAP: Bool { object["suspendDuringAp"]?.boolValue ?? false }
    private var visualisation: Bool { ((object["values"]?.intValue ?? 0) & 2) != 0 }

    var body: some View {
        List {
            Section {
                Toggle(L10n.t("启用 FSD 注入", "Enable FSD injection"),
                       isOn: Binding(get: { enabled }, set: { value in Task { await update(enabled: value) } }))
                    .disabled(busy)
                Toggle(L10n.t("FSD 可视化", "FSD visualisation"),
                       isOn: Binding(get: { visualisation }, set: { value in Task { await update(visualisation: value) } }))
                    .disabled(busy || !enabled)
                Toggle(L10n.t("AP 激活时暂停", "Suspend during AP"),
                       isOn: Binding(get: { suspendAP }, set: { value in Task { await update(suspend: value) } }))
                    .disabled(busy || !enabled)
            } header: {
                Text(L10n.t("控制", "Controls"))
            } footer: {
                Text(L10n.t("在 CHASSIS 上注入 FSD 可视化标志；AP 激活且开启暂停时自动让出。",
                            "Injects the FSD visualisation flag on CHASSIS and yields while AP is active if suspend is on."))
            }

            Section(L10n.t("状态", "Status")) {
                FWStatusRows(rows: [
                    (L10n.t("状态", "State"), statusText),
                    (L10n.t("CHASSIS 原始值", "CHASSIS stock"),
                     object["mux0Fresh"]?.boolValue == true ? (object["stock1"]?.stringValue ?? "—") : "—"),
                    (L10n.t("发送 / 失败", "Sent / failed"),
                     "\(object["txOk"]?.intValue ?? 0) / \(object["txFail"]?.intValue ?? 0)"),
                ])
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("FSD 注入", "FSD Injection"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await poll() }
    }

    private var statusText: String {
        guard !enabled else {
            if suspendAP && object["apBlocked"]?.boolValue == true { return L10n.t("已暂停（AP）", "Suspended (AP)") }
            return L10n.t("生效中", "Echo enabled")
        }
        return L10n.t("关闭", "Echo disabled")
    }

    private func update(enabled newEnabled: Bool? = nil,
                        visualisation newVisualisation: Bool? = nil,
                        suspend newSuspend: Bool? = nil) async {
        busy = true
        defer { busy = false }
        let e = newEnabled ?? enabled
        let v = newVisualisation ?? visualisation
        let s = newSuspend ?? suspendAP
        _ = await fwWrite(environment, path: P4Route.fsdUpdate, query: [
            P4Param("enabled", e ? "1" : "0"),
            P4Param("values", v ? "2" : "0"),
            P4Param("suspendDuringAp", s ? "1" : "0"),
        ], storeTo: P4Route.fsdStats)
        Haptics.impact()
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.fsdStats)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await environment.refreshEndpoint(P4Route.fsdStats)
        }
    }
}

// MARK: - T2CAN FSD 面板

/// T2CAN 的 FSD 在 `/api/lab/fsd/*`，写接口是 `field=enable|profile|pauseOnAp`
/// 而不是 P4 的 `enabled/values/suspendDuringAp`，所以单独一页。
struct T2FSDView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false

    private var stats: P4JSON? { environment.endpointValue(P4Route.fsdStats) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var supported: Bool { object["supported"]?.boolValue ?? false }
    private var labEnabled: Bool { object["labEnabled"]?.boolValue ?? false }
    private var apBlocked: Bool { object["apBlocked"]?.boolValue ?? false }
    private var enableEcho: Bool { object["enableEcho"]?.boolValue ?? false }
    private var profileEcho: Bool { object["profileEcho"]?.boolValue ?? false }
    private var pauseOnAp: Bool { object["pauseOnAp"]?.boolValue ?? false }

    var body: some View {
        List {
            if !supported {
                Section {
                    Label(L10n.t("当前车型或拓扑不支持 FSD 可视化（需要 CHASSIS CAN B，Model S/X 不支持）。",
                                 "This profile or topology does not support FSD visualisation (CHASSIS CAN B required; not available on Model S/X)."),
                          systemImage: "nosign")
                        .font(.footnote)
                        .foregroundStyle(.p4Warn)
                }
            }

            Section {
                Toggle(L10n.t("启用 FSD 可视化", "Enable FSD visualisation"),
                       isOn: Binding(get: { enableEcho }, set: { value in
                           Task { await setField("enable", enabled: value, value: "0") }
                       }))
                    .disabled(busy || !supported)

                Toggle(L10n.t("车型配置信号（profile）", "Profile signal"),
                       isOn: Binding(get: { profileEcho }, set: { value in
                           Task { await setField("profile", enabled: value, value: value ? "2" : "0") }
                       }))
                    .disabled(busy || !supported)

                Toggle(L10n.t("AP 激活时暂停", "Suspend during AP"),
                       isOn: Binding(get: { pauseOnAp }, set: { value in
                           Task { await setField("pauseOnAp", enabled: value, value: "0") }
                       }))
                    .disabled(busy || !supported)
            } header: {
                Text(L10n.t("控制", "Controls"))
            } footer: {
                Text(L10n.t("T2CAN 的 FSD 面板需要先开启 LAB 菜单。打开后会阻断 AP，并可能引起自动泊车报错，只在需要时开。",
                            "The T2CAN FSD panel requires LAB. Enabling it blocks AP and may cause autopark errors; turn it on only when needed."))
            }

            Section(L10n.t("状态", "Status")) {
                FWStatusRows(rows: [
                    (L10n.t("支持", "Supported"), supported ? L10n.t("是", "Yes") : L10n.t("否", "No")),
                    (L10n.t("LAB 菜单", "LAB menu"), labEnabled ? L10n.t("开", "On") : L10n.t("关", "Off")),
                    (L10n.t("AP", "AP"), apBlocked ? L10n.t("已阻断", "Blocked") : L10n.t("未阻断", "Not blocked")),
                    (L10n.t("enable TX 成功 / 失败", "enable TX ok / fail"),
                     "\(object["enableTxOk"]?.intValue ?? 0) / \(object["enableTxFail"]?.intValue ?? 0)"),
                    (L10n.t("profile TX 成功 / 失败", "profile TX ok / fail"),
                     "\(object["profileTxOk"]?.intValue ?? 0) / \(object["profileTxFail"]?.intValue ?? 0)"),
                ])
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("FSD 可视化", "FSD Visualisation"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await poll() }
    }

    private func setField(_ field: String, enabled: Bool, value: String) async {
        busy = true
        defer { busy = false }
        _ = await fwWrite(environment, path: P4Route.fsdUpdate, query: [
            P4Param("field", field),
            P4Param("enabled", enabled ? "1" : "0"),
            P4Param("value", value),
        ], storeTo: P4Route.fsdStats)
        Haptics.impact()
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.fsdStats)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await environment.refreshEndpoint(P4Route.fsdStats)
        }
    }
}

// MARK: - Service Mode

struct ServiceModeView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false
    @State private var confirmEnter = false
    @State private var intervalDraft = "150"
    @State private var intervalLoaded = false

    private var stats: P4JSON? { environment.endpointValue(P4Route.serviceModeStats) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var isT2: Bool { environment.deviceFamily == .t2can }
    /// T2CAN 用 available，P4 用 canEnter。
    private var canEnter: Bool {
        object["canEnter"]?.boolValue ?? object["available"]?.boolValue ?? false
    }
    private var chinaRestore: Bool { object["chinaRestore"]?.boolValue ?? false }
    /// eapnr4 起返回：Model Y L 的 0x331 路由未经实车确认，固件拒绝打开恢复，开关置灰。旧固件没有此字段时视为支持。
    private var restoreProfileOk: Bool { object["restoreProfileOk"]?.boolValue ?? true }
    /// eapnr4 起返回逐帧改写的细分计数。
    private var hasRestoreDetail: Bool { object["restoreAlready"] != nil }
    private var restoreForce: Bool { object["restoreForce"]?.boolValue ?? false }
    private var restoreInterval: Int { Int(object["restoreIntervalMs"]?.intValue ?? 150) }
    /// 3.35.7 起固件移除了 /api/service-mode/force，只有 3.35.6 会返回这两个字段。
    private var hasForce: Bool { object["restoreForce"] != nil || object["restoreIntervalMs"] != nil }
    private var eapNr: [String: P4JSON] { object["eapNr"]?.objectValue ?? [:] }
    private var eapNrEnabled: Bool { eapNr["enabled"]?.boolValue ?? false }

    /// EAP 补发状态：`bootEligible` / `windowDone` 只有 eapnr2 起才返回，旧固件自动省略这两行。
    private var eapNrRows: [(String, String)] {
        var rows: [(String, String)] = [
            (L10n.t("前提", "Prerequisite"),
             eapNr["prereq"]?.boolValue == true ? L10n.t("已满足", "Ready") : L10n.t("需开启恢复帧", "Turn on restore frames")),
            (L10n.t("缓存", "Cache"),
             eapNr["cacheValid"]?.boolValue == true ? (eapNr["cacheHex"]?.stringValue ?? "—") : "—"),
            (L10n.t("车端 0x331", "Stock 0x331"), "\(eapNr["stockRx"]?.intValue ?? 0)"),
            (L10n.t("补发 / 成功 / 失败 / 让位", "Burst / ok / fail / busy"),
             "\(eapNr["burst"]?.intValue ?? 0) / \(eapNr["replayOk"]?.intValue ?? 0) / \(eapNr["replayFail"]?.intValue ?? 0) / \(eapNr["replayBusy"]?.intValue ?? 0)"),
        ]
        if let arm = eapNr["armReason"]?.stringValue {
            // eapnr3：按车辆唤醒开窗，不需要重启设备。
            let armText: String
            switch arm {
            case "wake": armText = L10n.t("车辆唤醒", "Vehicle wake")
            case "poweron": armText = L10n.t("断电上电", "Power-on")
            default: armText = L10n.t("未触发（车辆一直在线）", "Not armed (vehicle stayed awake)")
            }
            rows.insert((L10n.t("本轮补发触发", "Armed by"), armText), at: 1)
            let end: String
            switch eapNr["endReason"]?.stringValue ?? "" {
            case "stock": end = L10n.t("车端已接管", "Stock 0x331 took over")
            case "timeout": end = L10n.t("60 秒到期", "60 s elapsed")
            case "max-frames": end = L10n.t("达到 600 帧", "600 frames")
            case "bus-quiet": end = L10n.t("总线又安静", "Bus went quiet")
            case "disabled": end = L10n.t("已关闭", "Disabled")
            default: end = eapNr["windowActive"]?.boolValue == true ? L10n.t("进行中", "Active") : "—"
            }
            rows.append((L10n.t("补发窗口", "Replay window"), end))
            rows.append((L10n.t("唤醒次数", "Wake-ups"), "\(eapNr["wakeCount"]?.intValue ?? 0)"))
            return rows
        }
        if eapNr["bootEligible"] != nil {
            let armed = eapNr["bootEligible"]?.boolValue == true
            rows.insert((L10n.t("本次上电可补发", "Eligible this boot"),
                         armed ? L10n.t("是", "Yes") : L10n.t("否 · 需重启设备", "No · reboot device")), at: 1)
        }
        if eapNr["windowDone"] != nil {
            let done = eapNr["windowDone"]?.boolValue == true
            rows.append((L10n.t("补发窗口", "Replay window"),
                         done ? L10n.t("已结束", "Finished") : L10n.t("进行中", "Active")))
        }
        return rows
    }

    // v3.35.8 把免重启补发合并进 service-mode/stats（扁平的 cacheValid… 字段）。
    private var replayPresent: Bool { object["cacheValid"] != nil }
    private var replayCacheValid: Bool { object["cacheValid"]?.boolValue ?? false }
    private var replayCacheHex: String { object["cacheHex"]?.stringValue ?? "—" }
    private var replayPersisted: Bool { object["persisted"]?.boolValue ?? false }
    private var replayWindowExpired: Bool { object["windowExpired"]?.boolValue ?? false }

    var body: some View {
        List {
            Section {
                Button {
                    confirmEnter = true
                } label: {
                    Label(L10n.t("进入 Service Mode", "Enter Service Mode"), systemImage: "wrench.and.screwdriver.fill")
                        .labelStyle(.titleAndIcon)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.p4Warn)
                .disabled(!canEnter || busy)

                if !isT2 {
                    Toggle(L10n.t("恢复红绿灯 / 停车标志辅助（TLSSC）", "Restore Traffic Light & Stop Sign Control"),
                           isOn: Binding(get: { chinaRestore }, set: { value in Task { await setRestore(value) } }))
                        // Model Y L 只允许关闭（旧版本可能已打开），不允许打开。
                        .disabled(busy || (!restoreProfileOk && !chinaRestore))
                    if !restoreProfileOk {
                        Label(L10n.t("Model Y L 的 0x331 路由未经实车确认，固件不改写也不补发。",
                                     "0x331 routing on Model Y L is unverified; the firmware neither rewrites nor replays it."),
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(Color.p4Warn)
                    }
                }

                if hasForce, !isT2 {
                    Toggle(L10n.t("强制注入 0x331", "Force 0x331 injection"),
                           isOn: Binding(get: { restoreForce }, set: { value in
                               Task { await setForce(value, interval: restoreInterval) }
                           }))
                        .disabled(busy)

                    HStack {
                        Text(L10n.t("注入间隔（毫秒）", "Interval (ms)"))
                        Spacer()
                        TextField("150", text: $intervalDraft)
                            .keyboardType(.numberPad)
                            .p4NumberField()
                        Button(L10n.t("保存", "Save")) {
                            Task { await setForce(restoreForce, interval: Int(intervalDraft) ?? 150) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(busy)
                    }
                }
            } header: {
                Text(L10n.t("控制", "Controls"))
            } footer: {
                if isT2 {
                    Text(L10n.t("T2CAN 需要先在设备网页开启 LAB 菜单。每次点击只发送一帧 0x339 进入维护模式，不会自动重发。",
                                "T2CAN requires LAB to be enabled in the device dashboard. Each tap sends a single 0x339 frame; it is not retried automatically."))
                } else {
                    Text(L10n.t("进入后需要在车机屏幕上确认；固件只发一次请求，不会自动重试。TLSSC 恢复会开启 EAP 完整版，可能影响车辆账号安全，平时不要开启。",
                                "Confirm Service Mode on the vehicle screen. The request is sent once. TLSSC restore enables full EAP and may affect your vehicle account; leave it off in daily use."))
                }
            }

            if replayPresent {
                Section {
                    FWStatusRows(rows: replayRows)
                } header: {
                    Text(L10n.t("重启修复自检", "Restart fix self-check"))
                } footer: {
                    Text(L10n.t("开启 TLSSC 恢复、让车发过一次 0x331 后，下次上电的前 60 秒应看到补发帧数与成功数增长；车自己开始发 0x331 后会提前让位。",
                                "With TLSSC Restore on and one 0x331 seen, the next power-up should show burst/replayOk rising within the first 60 s; it yields early once the car sends its own 0x331."))
                }
            }

            if !eapNr.isEmpty {
                Section {
                    Toggle(L10n.t("EAP 防重启补发", "EAP anti-restart replay"),
                           isOn: Binding(get: { eapNrEnabled }, set: { value in
                               Task { await setEapNr(value) }
                           }))
                        .disabled(busy)
                } header: {
                    Text(L10n.t("TLSSC 免重启", "TLSSC no-reboot"))
                } footer: {
                    Text(eapNr["armReason"] != nil
                         ? L10n.t("车辆从休眠或断电醒来时自动补发，车端开始发 0x331 后立即停止；设备重启、OTA 和运行中切换不会补发。",
                                  "Replays automatically when the vehicle wakes from sleep or power-off and stops as soon as the car sends its own 0x331. Device reboots, OTA and runtime toggles never replay.")
                         : L10n.t("只在设备上电后的 60 秒内补发；运行中才打开恢复不会补发，需要重启一次设备。车自己开始发 0x331 后自动让位。",
                                  "Replay runs only in the first 60 s after the device boots. Turning restore on while running does not replay — reboot the device once. It yields once the car sends its own 0x331."))
                }

                Section(L10n.t("EAP 补发状态", "EAP replay")) {
                    FWStatusRows(rows: eapNrRows)
                }
            }

            if hasRestoreDetail {
                Section {
                    FWStatusRows(rows: restoreRows)
                } header: {
                    Text(L10n.t("逐帧改写", "Per-frame rewrite"))
                } footer: {
                    Text(L10n.t("车端每发一帧 0x331，固件改成恢复值再发一帧。车端已经是恢复值时不重复发送。排查车机重启时，看「最近一次发出」是否紧挨着重启时间。",
                                "For each stock 0x331 the firmware sends one rewritten copy, and skips it when the car already sends the restore value. When chasing head-unit reboots, check whether the last send is right before the reboot."))
                }
            }

            Section(L10n.t("状态", "Status")) {
                FWStatusRows(rows: statusRows)
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("Service Mode", "Service Mode"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .confirmationDialog(L10n.t("确认进入 Service Mode？", "Enter Service Mode?"),
                            isPresented: $confirmEnter, titleVisibility: .visible) {
            Button(L10n.t("进入", "Enter"), role: .destructive) { Task { await enter() } }
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.t("车辆需在驻车状态，进入后还要在车机屏幕上确认。", "Park the car first, then confirm on the car's screen."))
        }
        .task { await poll() }
    }

    private var restoreRows: [(String, String)] {
        let lastText: String
        if object["restoreLastTxValid"]?.boolValue == true, let age = object["restoreLastTxAgeMs"]?.intValue {
            let seconds = age / 1000
            let ago = seconds < 1 ? L10n.t("刚刚", "just now")
                : seconds < 120 ? L10n.t("\(seconds) 秒前", "\(seconds) s ago")
                : L10n.t("\(seconds / 60) 分钟前", "\(seconds / 60) min ago")
            let stock = object["restoreLastStock0"]?.stringValue ?? ""
            lastText = stock.isEmpty ? ago : "\(ago) · " + L10n.t("原值 ", "stock ") + stock
        } else {
            lastText = L10n.t("未发送过", "Never")
        }
        return [
            (L10n.t("当前", "State"),
             object["restoreActive"]?.boolValue == true ? L10n.t("生效中", "Active")
                : (restoreProfileOk ? L10n.t("未开启", "Off") : L10n.t("车型不支持", "Unsupported model"))),
            (L10n.t("发出 / 失败", "Sent / failed"),
             "\(object["restoreTxOk"]?.intValue ?? 0) / \(object["restoreTxFail"]?.intValue ?? 0)"),
            (L10n.t("车端已是恢复值", "Already restored"), "\(object["restoreAlready"]?.intValue ?? 0)"),
            (L10n.t("让位 / 未放行", "Busy / gated"),
             "\(object["restoreBusy"]?.intValue ?? 0) / \(object["restoreGated"]?.intValue ?? 0)"),
            (L10n.t("最近一次发出", "Last sent"), lastText),
        ]
    }

    private var replayRows: [(String, String)] {
        [
            (L10n.t("缓存帧", "Cached frame"), replayCacheValid ? replayCacheHex : L10n.t("未捕获", "Not captured")),
            (L10n.t("已写入 NVS", "Saved to NVS"), replayPersisted ? L10n.t("是", "Yes") : L10n.t("否", "No")),
            (L10n.t("补发 成功 / 失败 / 让位 / 跳过", "Replay ok / fail / busy / skip"),
             "\(object["replayOk"]?.intValue ?? 0) / \(object["replayFail"]?.intValue ?? 0) / \(object["replayBusy"]?.intValue ?? 0) / \(object["replaySkip"]?.intValue ?? 0)"),
            (L10n.t("补发帧数", "Burst frames"), "\(object["burst"]?.intValue ?? 0)"),
            (L10n.t("60 秒窗口", "60 s window"), replayWindowExpired ? L10n.t("已结束", "Expired") : L10n.t("进行中", "Active")),
            (L10n.t("最后错误", "Last error"), object["lastErrName"]?.stringValue ?? "—"),
        ]
    }

    private var statusRows: [(String, String)] {
        if isT2 {
            return [
                (L10n.t("支持", "Supported"), object["supported"]?.boolValue == true ? L10n.t("是", "Yes") : L10n.t("否", "No")),
                (L10n.t("可用", "Available"), canEnter ? L10n.t("是", "Yes") : L10n.t("否", "No")),
                (L10n.t("总线", "Bus"), object["bus"]?.stringValue ?? "—"),
            ]
        }
        var rows: [(String, String)] = [
            (L10n.t("可进入", "Can enter"), canEnter ? L10n.t("是", "Yes") : L10n.t("否", "No")),
            (L10n.t("恢复帧", "Restore frames"), chinaRestore ? L10n.t("开", "On") : L10n.t("关", "Off")),
        ]
        if hasForce {
            rows.append((L10n.t("强制注入", "Force injection"), restoreForce ? L10n.t("开", "On") : L10n.t("关", "Off")))
            rows.append((L10n.t("注入间隔", "Interval"), "\(restoreInterval) ms"))
        }
        // eapnr4 起计数放在「逐帧改写」分区，这里不再重复。
        if !hasRestoreDetail {
            rows.append((L10n.t("恢复发送 / 失败", "Restore TX / fail"),
                         "\(object["restoreTxOk"]?.intValue ?? 0) / \(object["restoreTxFail"]?.intValue ?? 0)"))
        }
        return rows
    }

    private func enter() async {
        busy = true
        defer { busy = false }
        // T2CAN 的 /api/lab/service-mode/send 要求 enabled=1；P4 的 /enter 不带参数。
        let query = isT2 ? [P4Param("enabled", "1")] : []
        _ = await fwWrite(environment, path: P4Route.serviceModeEnter, query: query,
                          storeTo: P4Route.serviceModeStats)
        Haptics.success()
    }

    private func setForce(_ enabled: Bool, interval: Int) async {
        busy = true
        defer { busy = false }
        let clamped = min(max(interval, 10), 60000)
        _ = await fwWrite(environment, path: P4Route.serviceModeForce, query: [
            P4Param("enabled", enabled ? "1" : "0"),
            P4Param("intervalMs", String(clamped)),
        ], storeTo: P4Route.serviceModeStats)
        Haptics.impact()
    }

    private func setEapNr(_ value: Bool) async {
        busy = true
        defer { busy = false }
        _ = await fwWrite(environment, path: P4Route.serviceModeEapNr,
                          query: [P4Param("enabled", value ? "1" : "0")],
                          storeTo: P4Route.serviceModeStats)
        Haptics.impact()
    }

    private func setRestore(_ value: Bool) async {
        busy = true
        defer { busy = false }
        _ = await fwWrite(environment, path: P4Route.serviceModeRestore,
                          query: [P4Param("enabled", value ? "1" : "0")],
                          storeTo: P4Route.serviceModeStats)
        Haptics.impact()
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.serviceModeStats)
        if !intervalLoaded, stats != nil {
            intervalDraft = String(restoreInterval)
            intervalLoaded = true
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await environment.refreshEndpoint(P4Route.serviceModeStats)
        }
    }
}

// MARK: - SmartShift

struct SmartShiftView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false
    @State private var numbers: [String: String] = [:]
    @State private var draftsLoaded = false

    private struct NumberSpec: Identifiable {
        /// 状态 JSON（`config` 对象）里的字段名
        let key: String
        /// `/api/smartshift/update` 接受的参数名。固件读写两侧用的不是同一套名字：
        /// 以前直接拿 JSON 名去写，固件不认（`missing settings`），数值参数一直保存不上。
        let param: String
        let label: String
        let labelEN: String
        let range: ClosedRange<Int>
        var id: String { key }
    }

    private let numberSpecs: [NumberSpec] = [
        NumberSpec(key: "maxSpeedKph", param: "maxKph", label: "最高换挡车速 (km/h)", labelEN: "Max shift speed (km/h)", range: 0...8),
        NumberSpec(key: "hardCutSpeedKph", param: "hardCutKph", label: "硬切断车速 (km/h)", labelEN: "Hard cut-off speed (km/h)", range: 1...30),
        NumberSpec(key: "cooldownMs", param: "cooldownMs", label: "冷却时间 (ms)", labelEN: "Cooldown (ms)", range: 0...10000),
        NumberSpec(key: "obstacleThresholdCm", param: "obstacleCm", label: "障碍物阈值 (cm)", labelEN: "Obstacle threshold (cm)", range: 1...499),
        NumberSpec(key: "parkConfirmDeg", param: "pDeg", label: "P 挡确认角度 (°)", labelEN: "Park confirm angle (°)", range: 1...720),
        NumberSpec(key: "driveReverseConfirmDeg", param: "drDeg", label: "D/R 确认角度 (°)", labelEN: "D/R confirm angle (°)", range: 1...720),
        NumberSpec(key: "obstacleConfirmDeg", param: "obstacleDeg", label: "障碍物确认角度 (°)", labelEN: "Obstacle confirm angle (°)", range: 1...720),
    ]

    /// baicyber v3.29.3 起：按压右滚轮挂 P（0 关 / 1 单击 / 2 长按 0.6 s）。旧固件没有此字段。
    private var pressParkMode: Int? { config["pressParkMode"]?.intValue.map { Int($0) } }

    private var stats: P4JSON? { environment.endpointValue(P4Route.smartShiftStats) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var config: [String: P4JSON] { object["config"]?.objectValue ?? [:] }
    private var supported: Bool { object["profileSupported"]?.boolValue ?? false }

    private func flag(_ key: String) -> Bool {
        key == "enabled" ? (object["executionEnabled"]?.boolValue ?? false)
                         : (config[key]?.boolValue ?? false)
    }

    var body: some View {
        List {
            Section {
                ForEach([("enabled", "启用自动换挡", "Automatic shifting"),
                         ("requireSeatbelt", "要求安全带", "Require seat belt"),
                         ("steeringFallback", "D/R 转向确认", "D/R steering confirmation"),
                         ("parkSteeringFallback", "P 挡转向选择", "Park steering selection"),
                         ("requireSteering", "障碍物转向确认", "Obstacle steering confirmation")],
                        id: \.0) { item in
                    Toggle(L10n.t(item.1, item.2), isOn: Binding(
                        get: { flag(item.0) },
                        set: { value in Task { await updateFlag(item.0, value) } }
                    ))
                    .disabled(!supported || busy)
                }

                Picker(L10n.t("协议", "Protocol"), selection: Binding(
                    get: { object["protocol"]?.stringValue ?? "AUTO" },
                    set: { value in Task { await updateValue("protocol", value) } }
                )) {
                    Text("AUTO").tag("AUTO")
                    Text("V12 · 0x229").tag("V12")
                    Text("V13/V14 · 0x678").tag("V13V14")
                }
                .disabled(!supported || busy)

                Picker(L10n.t("车速来源", "Speed source"), selection: Binding(
                    get: { String(config["speedBus"]?.intValue ?? 2) },
                    set: { value in Task { await updateValue("speedBus", value) } }
                )) {
                    Text("BODY").tag("0")
                    Text("CHASSIS").tag("1")
                    Text("PARTY").tag("2")
                }
                .disabled(!supported || busy)

                if let mode = pressParkMode {
                    Picker(L10n.t("右滚轮按压 → P", "Right wheel press → P"), selection: Binding(
                        get: { mode },
                        set: { value in Task { await updateValue("pressParkMode", String(value)) } }
                    )) {
                        Text(L10n.t("关闭", "Off")).tag(0)
                        Text(L10n.t("单击", "Single click")).tag(1)
                        Text(L10n.t("长按（0.6 秒）", "Hold (0.6 s)")).tag(2)
                    }
                    .disabled(!supported || busy)
                    if mode != 0 {
                        LabeledContent(L10n.t("右滚轮按键", "Right wheel key"), value: pressKeyText)
                            .font(.subheadline)
                    }
                }
            } header: {
                Text(L10n.t("控制", "Controls"))
            } footer: {
                Text(L10n.t("实验性功能：刹车确认后才会发出挡位请求；不满足车速、安全带或障碍物条件时不动作。",
                            "Experimental: gear requests are sent only after brake confirmation and the speed, belt and obstacle gates pass."))
            }

            Section {
                ForEach(numberSpecs) { spec in
                    HStack {
                        Text(L10n.t(spec.label, spec.labelEN))
                            .font(.subheadline)
                        Spacer()
                        TextField("—", text: Binding(
                            get: { numbers[spec.key] ?? "" },
                            set: { numbers[spec.key] = $0 }
                        ))
                        .keyboardType(.numberPad)
                        .p4NumberField()
                    }
                }
                Button(L10n.t("保存数值参数", "Save numeric settings")) {
                    Task { await saveNumbers() }
                }
                .disabled(!supported || busy)
            } header: {
                Text(L10n.t("数值参数", "Numeric settings"))
            }

            Section(L10n.t("状态", "Status")) {
                FWStatusRows(rows: [
                    (L10n.t("状态", "State"), object["state"]?.stringValue ?? "—"),
                    (L10n.t("候选 / 来源", "Candidate / source"),
                     "\(object["prearm"]?.objectValue?["candidate"]?.stringValue ?? object["target"]?.stringValue ?? "NONE") / \(object["prearm"]?.objectValue?["source"]?.stringValue ?? object["source"]?.stringValue ?? "NONE")"),
                    (L10n.t("原因", "Reason"), object["reason"]?.stringValue ?? "—"),
                    (L10n.t("发送 / 确认 / 失败", "Sent / confirmed / failed"),
                     "\(object["engine"]?.objectValue?["sends"]?.intValue ?? 0) / \(object["engine"]?.objectValue?["confirmations"]?.intValue ?? 0) / \(object["engine"]?.objectValue?["failures"]?.intValue ?? 0)"),
                    (L10n.t("模板", "Templates"),
                     "V12 \((object["templates"]?.objectValue?["v12"]?.objectValue?["ready"]?.boolValue ?? false) ? "READY" : "WAIT") · V13/14 \((object["templates"]?.objectValue?["v13V14"]?.objectValue?["ready"]?.boolValue ?? false) ? "READY" : "WAIT")"),
                    (L10n.t("车型支持", "Profile support"), supported ? L10n.t("是", "Yes") : L10n.t("否", "No")),
                ])
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("SmartShift 自动换挡", "SmartShift"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await poll() }
    }

    /// 固件在 `scroll.pressSeen / pressed` 回报右滚轮按键位；一直「无帧」说明这台车不发这一位。
    private var pressKeyText: String {
        let scroll = object["scroll"]?.objectValue ?? [:]
        guard scroll["pressSeen"]?.boolValue == true else { return L10n.t("无帧", "No frame") }
        return scroll["pressed"]?.boolValue == true ? L10n.t("按下", "Down") : L10n.t("松开", "Up")
    }

    private func updateFlag(_ key: String, _ value: Bool) async {
        busy = true
        defer { busy = false }
        _ = await fwWrite(environment, path: P4Route.smartShiftUpdate,
                          query: [P4Param(key, value ? "1" : "0")],
                          storeTo: P4Route.smartShiftStats)
        Haptics.impact()
    }

    private func updateValue(_ key: String, _ value: String) async {
        busy = true
        defer { busy = false }
        _ = await fwWrite(environment, path: P4Route.smartShiftUpdate,
                          query: [P4Param(key, value)],
                          storeTo: P4Route.smartShiftStats)
        Haptics.impact()
    }

    /// 一次提交全部数值：固件对整组做 `configValid`（例如硬切断车速不能低于最高换挡车速），
    /// 逐项提交会在中间状态被拒。只提交与当前值不同的项；超出范围的直接提示，不静默跳过。
    private func saveNumbers() async {
        var query: [P4Param] = []
        for spec in numberSpecs {
            let raw = (numbers[spec.key] ?? "").trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty else { continue }
            guard let value = Int(raw), spec.range.contains(value) else {
                environment.toast = P4Toast(
                    message: L10n.t("\(spec.label) 超出范围 \(spec.range.lowerBound)–\(spec.range.upperBound)",
                                    "\(spec.labelEN) must be \(spec.range.lowerBound)–\(spec.range.upperBound)"),
                    style: .failure)
                return
            }
            if config[spec.key]?.intValue.map({ Int($0) }) == value { continue }
            query.append(P4Param(spec.param, String(value)))
        }
        guard !query.isEmpty else {
            environment.toast = P4Toast(message: L10n.t("参数没有变化", "Nothing changed"), style: .info)
            return
        }
        busy = true
        defer { busy = false }
        if await fwWrite(environment, path: P4Route.smartShiftUpdate,
                         query: query, storeTo: P4Route.smartShiftStats) != nil {
            environment.toast = P4Toast(message: L10n.t("已保存", "Saved"), style: .success)
            Haptics.success()
        }
    }

    private func syncDrafts() {
        guard !draftsLoaded, !config.isEmpty else { return }
        for spec in numberSpecs {
            if let value = config[spec.key]?.intValue { numbers[spec.key] = String(value) }
        }
        draftsLoaded = true
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.smartShiftStats)
        syncDrafts()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await environment.refreshEndpoint(P4Route.smartShiftStats)
            syncDrafts()
        }
    }
}

// MARK: - R79 时序捕获

struct R79TimingView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false
    @State private var shareURL: URL?
    @State private var showShare = false

    private var stats: P4JSON? { environment.endpointValue(P4Route.r79TimingStatus) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var active: Bool { object["active"]?.boolValue ?? false }
    private var ready: Bool { stats != nil }
    private var exporting: Bool { object["exporting"]?.boolValue ?? false }

    private var hasSession: Bool {
        guard let value = object["session"] else { return false }
        if case .null = value { return false }
        return true
    }

    private var stateText: String {
        guard ready else { return L10n.t("读取中…", "Loading…") }
        if object["allocationFailed"]?.boolValue == true { return L10n.t("PSRAM 不可用", "PSRAM unavailable") }
        if active { return L10n.t("录制中", "Recording") }
        if object["expired"]?.boolValue == true { return L10n.t("10 分钟捕获已结束", "10-minute capture finished") }
        if hasSession { return L10n.t("已停止 · CSV 可导出", "Stopped · CSV ready") }
        return L10n.t("就绪", "Ready")
    }

    private var warnings: [String] {
        var items: [String] = []
        if let dropped = object["dropped"]?.intValue, dropped > 0 { items.append(L10n.t("丢弃 \(dropped) 条", "\(dropped) dropped")) }
        if let lost = object["driverErrorLost"]?.intValue, lost > 0 { items.append(L10n.t("CAN 2 错误丢失 \(lost)", "\(lost) CAN 2 errors lost")) }
        if let failures = object["driverSnapshotFailures"]?.intValue, failures > 0 { items.append(L10n.t("驱动快照失败 \(failures)", "\(failures) snapshot failures")) }
        if object["driverSequenceSaturated"]?.boolValue == true { items.append(L10n.t("CAN 2 错误序号饱和", "CAN 2 error sequence saturated")) }
        if object["driverImportPending"]?.boolValue == true { items.append(L10n.t("CAN 2 错误导入中", "CAN 2 error import pending")) }
        return items
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Button(L10n.t("开始录制", "Start recording")) { Task { await action("start") } }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy || active || !ready || exporting)
                    Spacer()
                    Button(L10n.t("停止", "Stop")) { Task { await action("stop") } }
                        .buttonStyle(.bordered)
                        .disabled(busy || !active || exporting)
                }

                Button {
                    Task { await exportCSV() }
                } label: {
                    Label(L10n.t("导出 CSV", "Export CSV"), systemImage: "square.and.arrow.up")
                }
                .disabled(busy || active || exporting || !hasSession)
            } header: {
                Text(L10n.t("捕获", "Capture"))
            } footer: {
                Text(L10n.t("单次最长 10 分钟；录制中不能导出，停止后 CSV 才可用。",
                            "Up to 10 minutes per capture. Export is available after stopping."))
            }

            Section(L10n.t("状态", "Status")) {
                FWStatusRows(rows: [
                    (L10n.t("状态", "State"), stateText),
                    (L10n.t("记录 / 容量", "Records / capacity"),
                     "\(object["count"]?.intValue ?? 0) / \(object["capacity"]?.intValue ?? 32768)"),
                    (L10n.t("丢弃", "Dropped"), "\(object["dropped"]?.intValue ?? 0)"),
                    (L10n.t("已用时间", "Elapsed"),
                     String(format: "%.1f s", Double(object["elapsedMs"]?.intValue ?? 0) / 1000)),
                ])
                if !warnings.isEmpty {
                    Text(warnings.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.p4Warn)
                }
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("R79 时序捕获", "R79 Timing Capture"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .sheet(isPresented: $showShare) {
            if let shareURL { FWActivityView(items: [shareURL]) }
        }
        .task { await poll() }
    }

    private func action(_ name: String) async {
        busy = true
        defer { busy = false }
        let path = name == "start" ? P4Route.r79TimingStart : P4Route.r79TimingStop
        _ = await fwWrite(environment, path: path, query: [], storeTo: P4Route.r79TimingStatus)
        Haptics.impact()
    }

    private func exportCSV() async {
        busy = true
        defer { busy = false }
        do {
            let data = try await environment.api.downloadData(P4Route.r79TimingCSV)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("P4_R79_Timing.csv")
            try data.write(to: url, options: .atomic)
            shareURL = url
            showShare = true
        } catch {
            environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        }
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.r79TimingStatus)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await environment.refreshEndpoint(P4Route.r79TimingStatus)
        }
    }
}

private struct FWActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - CAN GPIO 设置

struct CanGpioView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var draft: [Int] = [20, 21, 22, 23, 26, 27]
    @State private var loaded = false
    @State private var busy = false
    @State private var confirmSave = false

    private let keys = ["tx1", "rx1", "tx2", "rx2", "tx3", "rx3"]
    private let labels = [
        ("CAN 1 BODY", "TX"), ("CAN 1 BODY", "RX"),
        ("CAN 2 CHASSIS", "TX"), ("CAN 2 CHASSIS", "RX"),
        ("CAN 3 PARTY", "TX"), ("CAN 3 PARTY", "RX"),
    ]

    private var stats: P4JSON? { environment.endpointValue(P4Route.systemCanGpio) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var allowedPins: [Int] {
        (object["allowedPins"]?.arrayValue ?? []).compactMap { Int($0.intValue ?? -1) }
    }

    private func map(_ key: String) -> [[String: P4JSON]] {
        (object[key]?.arrayValue ?? []).compactMap { $0.objectValue }
    }

    private func pinText(_ key: String, _ index: Int) -> String {
        let rows = map(key)
        guard rows.indices.contains(index) else { return "—" }
        let tx = rows[index]["tx"]?.intValue ?? 0
        let rx = rows[index]["rx"]?.intValue ?? 0
        return "TX \(tx) / RX \(rx)"
    }

    var body: some View {
        List {
            Section(L10n.t("当前生效", "Active")) {
                FWStatusRows(rows: [
                    ("CAN 1 BODY", pinText("active", 0)),
                    ("CAN 2 CHASSIS", pinText("active", 1)),
                    ("CAN 3 PARTY", pinText("active", 2)),
                ])
            }

            Section {
                ForEach(0..<6, id: \.self) { index in
                    Picker("\(labels[index].0) \(labels[index].1)", selection: Binding(
                        get: { draft.indices.contains(index) ? draft[index] : 0 },
                        set: { value in
                            if draft.indices.contains(index) { draft[index] = value }
                        }
                    )) {
                        ForEach(allowedPins, id: \.self) { pin in
                            Text("GPIO \(pin)").tag(pin)
                        }
                    }
                    .disabled(busy)
                }
            } header: {
                Text(L10n.t("引脚", "Pins"))
            } footer: {
                Text(L10n.t("X179 线束：CHASSIS 2/3、BODY 4/5、PARTY 26/27；标准接线：20/21、22/23、26/27。保存会停止 CAN 并重启设备。",
                            "X179 harness: CHASSIS 2/3, BODY 4/5, PARTY 26/27. Standard: 20/21, 22/23, 26/27. Saving stops CAN and reboots."))
            }

            Section {
                Button(L10n.t("恢复默认引脚", "Restore defaults")) {
                    loadDefaults()
                }
                .disabled(busy)

                Button(role: .destructive) {
                    confirmSave = true
                } label: {
                    Label(L10n.t("保存并重启", "Save and reboot"), systemImage: "externaldrive.badge.checkmark")
                        .frame(maxWidth: .infinity)
                }
                .disabled(busy || allowedPins.isEmpty)
            }

            Section(L10n.t("状态", "Status")) {
                FWStatusRows(rows: [
                    (L10n.t("映射有效", "Mapping valid"), object["valid"]?.boolValue == true ? L10n.t("是", "Yes") : L10n.t("否", "No")),
                    (L10n.t("需要重启", "Reboot required"), object["rebootRequired"]?.boolValue == true ? L10n.t("是", "Yes") : L10n.t("否", "No")),
                    (L10n.t("CAN 已停止", "CAN stopped"), object["canStopped"]?.boolValue == true ? L10n.t("是", "Yes") : L10n.t("否", "No")),
                    (L10n.t("错误", "Error"), object["error"]?.stringValue ?? ""),
                ])
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("CAN GPIO 设置", "CAN GPIO"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .confirmationDialog(L10n.t("保存 GPIO 并重启？", "Save GPIO and reboot?"),
                            isPresented: $confirmSave, titleVisibility: .visible) {
            Button(L10n.t("保存并重启", "Save and reboot"), role: .destructive) { Task { await save() } }
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.t("设备会停止 CAN、写入引脚并重启；重启后请确认三路总线都有数据。",
                        "The device stops CAN, writes the pins and reboots. Verify all three buses afterwards."))
        }
        .task { await poll() }
        .onChange(of: stats) { _, _ in loadDraftsIfNeeded() }
    }

    private func loadDraftsIfNeeded() {
        guard !loaded else { return }
        let rows = map("saved").isEmpty ? map("active") : map("saved")
        guard rows.count == 3 else { return }
        var values: [Int] = []
        for row in rows {
            values.append(Int(row["tx"]?.intValue ?? 0))
            values.append(Int(row["rx"]?.intValue ?? 0))
        }
        draft = values
        loaded = true
    }

    private func loadDefaults() {
        let rows = map("defaults")
        guard rows.count == 3 else { return }
        var values: [Int] = []
        for row in rows {
            values.append(Int(row["tx"]?.intValue ?? 20))
            values.append(Int(row["rx"]?.intValue ?? 21))
        }
        draft = values
        Haptics.impact()
    }

    private func save() async {
        busy = true
        defer { busy = false }
        let query = zip(keys, draft).map { P4Param($0.0, String($0.1)) }
        _ = await fwWrite(environment, path: P4Route.systemCanGpio, query: query, storeTo: P4Route.systemCanGpio)
        environment.toast = P4Toast(message: L10n.t("GPIO 已保存，设备重启中…", "GPIO saved; device rebooting…"), style: .success)
        Haptics.success()
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.systemCanGpio)
        loadDraftsIfNeeded()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            await environment.refreshEndpoint(P4Route.systemCanGpio)
            loadDraftsIfNeeded()
        }
    }
}

// MARK: - Lighting Features（v3.35.3）

struct LightingFeaturesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false
    @State private var attempted = false

    private var stats: P4JSON? { environment.endpointValue(P4Route.lightingStats) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var apForced: Bool { object["apForcedHighBeam"]?.boolValue ?? false }
    private var brakeMode: Int { Int(object["dynamicBrakeMode"]?.intValue ?? 0) }
    private var stalkSupported: Bool { object["stalkSupported"]?.boolValue ?? false }
    private var unavailable: Bool { attempted && stats == nil }
    private var hasStrobe: Bool { object["highBeamStrobe"] != nil || object["rearFogStrobe"] != nil }
    private var highBeamStrobe: Bool { object["highBeamStrobe"]?.boolValue ?? false }
    private var rearFogStrobe: Bool { object["rearFogStrobe"]?.boolValue ?? false }
    /// 官方固件字段 `highBeamStrobeRunning`；baicyber 分支叫 `strobeRunning`。
    private var highBeamRunning: Bool {
        object["highBeamStrobeRunning"]?.boolValue ?? object["strobeRunning"]?.boolValue ?? false
    }
    /// baicyber v3.29.3 返回：无拨杆车型改读方向盘远光按钮，开关不再要求拨杆。
    private var highStrobeSupported: Bool {
        object["highStrobeSupported"]?.boolValue ?? stalkSupported
    }
    /// baicyber v3.29.3 起固件带触发方式、时长、闪速等可调参数（`highTrig` 等）。
    private var hasGestureConfig: Bool { object["highTrig"] != nil }
    /// 输入源：`button` = 无杆车方向盘远光按钮（0x3C2），否则左拨杆（0x249）。
    private var usesWheelButton: Bool { object["highSource"]?.stringValue == "button" }
    private var highTrig: Int { Int(object["highTrig"]?.intValue ?? 0) }
    private var highTrigMax: Int { max(0, min(2, Int(object["highTrigMax"]?.intValue ?? 2))) }
    private var highSec: Int { Int(object["highSec"]?.intValue ?? 6) }
    private var fogSec: Int { Int(object["fogSec"]?.intValue ?? 6) }
    private var fogTrig: Int? { object["fogTrig"]?.intValue.map { Int($0) } }
    private var halfRange: ClosedRange<Double> {
        let lo = Double(object["halfMin"]?.intValue ?? 40), hi = Double(object["halfMax"]?.intValue ?? 250)
        return lo < hi ? lo...hi : 40...250
    }
    /// 时长档位取固件网页同一组；固件给了 `secMin/secMax` 就再按它裁掉越界项。
    private func durationOptions(includeManual: Bool) -> [Int] {
        let lo = Int(object["secMin"]?.intValue ?? 2), hi = Int(object["secMax"]?.intValue ?? 15)
        let base = [2, 3, 4, 5, 6, 8, 10, 12, 15].filter { $0 >= lo && $0 <= hi }
        return includeManual ? [0] + base : base
    }
    @State private var halfDraft: Double?
    private var rearFogRunning: Bool {
        object["rearFogStrobeRunning"]?.boolValue ?? object["fogRunning"]?.boolValue ?? false
    }

    private var statusText: String {
        if highBeamRunning { return L10n.t("远光爆闪中", "High beam strobe running") }
        if object["apRunning"]?.boolValue == true || (object["running"]?.boolValue == true && object["strobeRunning"] == nil) {
            return L10n.t("AP 强制远光中", "AP forced high beam active")
        }
        if hasGestureConfig, highBeamStrobe {
            if object["stalkFrame"]?.boolValue == false {
                return usesWheelButton ? L10n.t("等待 0x3C2 按键帧", "Waiting for 0x3C2") : L10n.t("等待 0x249 模板", "Waiting for 0x249")
            }
            return usesWheelButton ? L10n.t("已授权 · 用方向盘远光按钮触发", "Enabled · use the wheel high-beam button")
                                   : L10n.t("已授权 · 用左拨杆触发", "Enabled · use the left stalk")
        }
        if !stalkSupported { return L10n.t("需要拨杆车型", "Requires a stalk profile") }
        if apForced { return L10n.t("已授权 · AP 内推拨杆启动", "Enabled · push the stalk in AP to start") }
        return L10n.t("就绪", "Ready")
    }

    var body: some View {
        List {
            if unavailable {
                Section {
                    Label(L10n.t("当前固件不包含灯光功能（需要 v3.35.3 及以上）。",
                                 "This firmware does not include Lighting Features (v3.35.3+ required)."),
                          systemImage: "nosign")
                        .font(.footnote)
                        .foregroundStyle(.p4Warn)
                }
            }

            if hasStrobe {
                Section {
                    Toggle(L10n.t("前大灯爆闪", "High beam strobe"),
                           isOn: Binding(get: { highBeamStrobe }, set: { value in
                               Task { await update("highBeamStrobe", value ? "1" : "0") }
                           }))
                        .disabled(busy || !highStrobeSupported || unavailable)

                    Toggle(L10n.t("后雾灯爆闪", "Rear fog strobe"),
                           isOn: Binding(get: { rearFogStrobe }, set: { value in
                               Task { await update("rearFogStrobe", value ? "1" : "0") }
                           }))
                        .disabled(busy || unavailable)
                } header: {
                    Text(L10n.t("爆闪", "Strobe"))
                } footer: {
                    if hasGestureConfig {
                        Text(strobeHelpText)
                    } else {
                        Text(L10n.t("前大灯爆闪：AP 中用拨杆快速往自己拉三次开始，再拉一次停止，亮灭各 70 ms。后雾灯爆闪：按住右滚轮，把左滚轮向下转，连闪 20 次。",
                                    "High beam strobe: pull the stalk toward you three times in AP to start, once to stop, 70 ms on/off. Rear fog strobe: hold the right scroll wheel and scroll the left wheel down; it flashes 20 times."))
                    }
                }
            }

            if hasGestureConfig {
                strobeSettingsSection
            }

            Section {
                Toggle(L10n.t("AP 强制远光", "AP forced high beam"),
                       isOn: Binding(get: { apForced }, set: { value in
                           Task { await update("apForcedHighBeam", value ? "1" : "0") }
                       }))
                    .disabled(busy || !stalkSupported || unavailable)

                Picker(L10n.t("动态刹车灯", "Dynamic brake light"), selection: Binding(
                    get: { brakeMode },
                    set: { value in Task { await update("dynamicBrakeMode", String(value)) } }
                )) {
                    Text(L10n.t("关闭", "Off")).tag(0)
                    Text(L10n.t("轻踩", "Light press")).tag(1)
                    Text(L10n.t("深踩", "Deep press")).tag(2)
                }
                .disabled(busy || unavailable)
            } header: {
                Text(L10n.t("控制", "Controls"))
            } footer: {
                Text(L10n.t("AP 强制远光只在拨杆车型可用：AP 中把拨杆向前推一次开远光，再推一次关掉并恢复自适应远光。",
                            "AP forced high beam is stalk-only: push the stalk forward once in AP to turn high beam on, again to turn it off and restore adaptive high beam."))
            }

            Section(L10n.t("状态", "Status")) {
                FWStatusRows(rows: [
                    (L10n.t("状态", "State"), statusText),
                    (L10n.t("AP 激活", "AP active"), object["apActive"]?.boolValue == true ? L10n.t("是", "Yes") : L10n.t("否", "No")),
                    (L10n.t("拨杆车型", "Stalk profile"), stalkSupported ? L10n.t("是", "Yes") : L10n.t("否", "No")),
                    (L10n.t("前大灯爆闪运行", "High beam strobe"), highBeamRunning ? L10n.t("运行中", "Running") : L10n.t("—", "—")),
                    (L10n.t("后雾灯爆闪运行", "Rear fog strobe"), rearFogText),
                    (L10n.t("发送 / 失败", "Sent / failed"),
                     "\(object["txOk"]?.intValue ?? 0) / \(object["txFail"]?.intValue ?? 0)"),
                ] + gestureStatusRows)
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("灯光功能", "Lighting Features"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await poll() }
    }

    private var strobeHelpText: String {
        let source = usesWheelButton ? L10n.t("方向盘远光按钮", "wheel high-beam button")
                                     : L10n.t("左拨杆", "left stalk")
        let fog: String
        if fogTrig == 0 {
            fog = L10n.t("后雾灯爆闪：按住右滚轮，把左滚轮向下转。",
                         "Rear fog strobe: hold the right wheel and scroll the left wheel down.")
        } else {
            fog = L10n.t("后雾灯爆闪：快速双击左滚轮开始，闪的时候再双击一次立即停止。",
                         "Rear fog strobe: double-press the left wheel to start; double-press again to stop.")
        }
        return L10n.t("前大灯爆闪用\(source)触发，方式在下方选择：三连 = 快速按三次，按所选时长自动停；按住 = 一直按住爆闪，松手停；二合一 = 两者都生效。无拨杆车按住超过 2.5 秒会把远光交还车机。",
                      "High beam strobe uses the \(source). Triple = press 3 times quickly, stops after the chosen duration. Hold = strobes while held, stops on release. Both = either works. On stalkless cars, holding longer than 2.5 s hands the high beam back to the car.")
            + "\n" + fog
    }

    /// 触发方式、时长、闪速：固件原样提供，取值与固件网页一致。
    @ViewBuilder private var strobeSettingsSection: some View {
        Section {
            Picker(L10n.t("远光触发方式", "High beam trigger"), selection: Binding(
                get: { highTrig },
                set: { value in Task { await update("highTrig", String(value)) } }
            )) {
                Text(L10n.t("三连", "Triple")).tag(0)
                if highTrigMax >= 1 { Text(L10n.t("按住（松手停止）", "Hold (release to stop)")).tag(1) }
                if highTrigMax >= 2 { Text(L10n.t("三连 / 按住（二合一）", "Triple + hold")).tag(2) }
            }
            .disabled(busy || unavailable || !highStrobeSupported)

            Picker(L10n.t("远光爆闪时长", "High beam duration"), selection: Binding(
                get: { highSec },
                set: { value in Task { await update("highSec", String(value)) } }
            )) {
                ForEach(durationOptions(includeManual: true), id: \.self) { sec in
                    Text(sec == 0 ? L10n.t("手动停止（不限时）", "Manual stop") : "\(sec) s").tag(sec)
                }
            }
            .disabled(busy || unavailable || highTrig == 1)

            VStack(alignment: .leading, spacing: 4) {
                let half = halfDraft ?? Double(object["highHalf"]?.intValue ?? 70)
                HStack {
                    Text(L10n.t("远光爆闪速度", "High beam strobe speed"))
                    Spacer()
                    Text(String(format: "%.1f Hz", 1000 / (2 * max(40, half))))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { half }, set: { halfDraft = $0 }),
                       in: halfRange, step: 10) { editing in
                    guard !editing, let value = halfDraft else { return }
                    Task {
                        await update("highHalf", String(Int(value)))
                        halfDraft = nil
                    }
                }
                .disabled(busy || unavailable)
            }

            Picker(L10n.t("后雾灯爆闪时长", "Rear fog duration"), selection: Binding(
                get: { fogSec },
                set: { value in Task { await update("fogSec", String(value)) } }
            )) {
                ForEach(durationOptions(includeManual: false), id: \.self) { sec in
                    Text("\(sec) s").tag(sec)
                }
            }
            .disabled(busy || unavailable)

            if let trig = fogTrig {
                Picker(L10n.t("后雾灯触发方式", "Rear fog trigger"), selection: Binding(
                    get: { trig },
                    set: { value in Task { await update("fogTrig", String(value)) } }
                )) {
                    Text(L10n.t("双击左滚轮", "Double-press left wheel")).tag(1)
                    Text(L10n.t("旧手势（可能动音量）", "Legacy (may change volume)")).tag(0)
                }
                .disabled(busy || unavailable)
            }
        } header: {
            Text(L10n.t("爆闪设置", "Strobe settings"))
        } footer: {
            Text(L10n.t("三连时才按时长自动停；按住模式下时长不生效。速度向左更快。",
                        "Duration applies to Triple only. Slide left for faster."))
        }
    }

    private var rearFogText: String {
        guard rearFogRunning else { return "—" }
        if let edge = object["fogEdge"]?.intValue {
            let total = fogSec * 10
            let hint = object["fogPress"]?.intValue == 1 ? L10n.t(" · 再按一下停止", " · one more press stops") : ""
            return "\(edge)/\(total)" + hint
        }
        return L10n.t("运行中", "Running")
    }

    private var gestureStatusRows: [(String, String)] {
        guard hasGestureConfig else { return [] }
        var rows: [(String, String)] = [
            (L10n.t("输入", "Input"), usesWheelButton ? L10n.t("方向盘远光按钮", "Wheel high-beam button") : L10n.t("左拨杆", "Left stalk")),
        ]
        if usesWheelButton {
            // 三连按之后这个数必须涨；不涨说明手势没进来，涨了不亮说明车没认注入。
            rows.append((L10n.t("0x3C2 注入", "0x3C2 injected"), "\(object["high3c2Tx"]?.intValue ?? 0)"))
        }
        return rows
    }

    private func update(_ key: String, _ value: String) async {
        busy = true
        defer { busy = false }
        _ = await fwWrite(environment, path: P4Route.lightingUpdate,
                          query: [P4Param(key, value)],
                          storeTo: P4Route.lightingStats)
        Haptics.impact()
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.lightingStats)
        attempted = true
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await environment.refreshEndpoint(P4Route.lightingStats)
        }
    }
}

// MARK: - TLSSC 免重启（baicyber/P4can-No-Reboot）

/// baicyber v3.29.3 分支的免重启开关：状态在 `/api/feifan/status` 的 `eapNr`，
/// 写入走 `/api/feifan/config?id=eapNr&value=0|1`（NVS 持久化，跨上电保持）。
/// 官方 3.35.x 的同名功能在 `/api/service-mode/eapnr`，两者字段不同，分开处理。
struct FeifanNoRebootView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false

    private var eapNr: [String: P4JSON] {
        environment.endpointValue(P4Route.feifanStatus)?.objectValue?["eapNr"]?.objectValue ?? [:]
    }
    private var enabled: Bool { eapNr["enabled"]?.boolValue ?? false }
    private var prereq: Bool { eapNr["prereq"]?.boolValue ?? false }

    var body: some View {
        List {
            Section {
                Toggle(L10n.t("TLSSC 免重启", "TLSSC no-reboot"),
                       isOn: Binding(get: { enabled }, set: { value in Task { await set(value) } }))
                    .disabled(busy || eapNr.isEmpty)
            } footer: {
                Text(L10n.t("缓存车端 0x331 并在每次上电时补发，车机启动就读到改好的配置，不用再重启车机。需要同时打开「封禁车辆」和「TLSSC 恢复」。",
                            "Caches the stock 0x331 and replays it at every power-on so the head unit boots with the patched config. Requires Banned vehicle and TLSSC restore."))
            }
            Section(L10n.t("状态", "Status")) {
                FWStatusRows(rows: [
                    (L10n.t("前提", "Prerequisite"),
                     prereq ? L10n.t("已满足", "Ready") : L10n.t("需开启封禁与 TLSSC 恢复", "Turn on Banned + TLSSC restore")),
                    (L10n.t("缓存", "Cache"),
                     eapNr["cacheValid"]?.boolValue == true ? (eapNr["cacheHex"]?.stringValue ?? "—") : "—"),
                    (L10n.t("车端 0x331", "Stock 0x331"), "\(eapNr["stockRx"]?.intValue ?? 0)"),
                    (L10n.t("补发 成功 / 失败", "Replay ok / fail"),
                     "\(eapNr["replayOk"]?.intValue ?? 0) / \(eapNr["replayFail"]?.intValue ?? 0)"),
                ])
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("TLSSC 免重启", "TLSSC no-reboot"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await poll() }
    }

    private func set(_ value: Bool) async {
        busy = true
        defer { busy = false }
        _ = await fwWrite(environment, path: P4Route.feifanConfig,
                          query: [P4Param("id", "eapNr"), P4Param("value", value ? "1" : "0")],
                          storeTo: "/api/feifan/config#eapNr")
        await environment.refreshEndpoint(P4Route.feifanStatus)
        Haptics.impact()
    }

    private func poll() async {
        while !Task.isCancelled {
            await environment.refreshEndpoint(P4Route.feifanStatus)
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

// MARK: - Developer Test（v3.35.6）

struct DeveloperTestView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false

    private let fields = [
        "UI_showLaneGraph",
        "UI_showTrackLabels",
        "UI_apply2021_1341_DDAW",
        "UI_apply2021_1958_ISA",
        "UI_apply2021_646_ELKS",
        "UI_regulatoryLKA",
    ]

    private var stats: P4JSON? { environment.endpointValue(P4Route.developerTestStats) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var enabled: Bool { object["enabled"]?.boolValue ?? false }
    private var values: Int { Int(object["values"]?.intValue ?? 0) }

    var body: some View {
        List {
            Section {
                Toggle(L10n.t("启用 Developer Test", "Enable Developer Test"),
                       isOn: Binding(get: { enabled }, set: { value in Task { await update(enabled: value) } }))
                    .disabled(busy)

                ForEach(Array(fields.enumerated()), id: \.offset) { index, name in
                    Toggle(name, isOn: Binding(
                        get: { (values & (1 << index)) != 0 },
                        set: { value in Task { await update(bit: index, on: value) } }
                    ))
                    .disabled(busy || !enabled)
                }
            } header: {
                Text(L10n.t("0x3FD 信号覆盖", "0x3FD overrides"))
            } footer: {
                Text(L10n.t("关闭总开关时保留原厂值；开启后每路强制为 1 或 0。仅用于测试。",
                            "When disabled the stock values are kept; when enabled each bit is forced to 1 or 0. Testing only."))
            }

            Section(L10n.t("CHASSIS 读值", "CHASSIS stock")) {
                ForEach(Array(fields.enumerated()), id: \.offset) { index, name in
                    FWStatusRows(rows: [
                        (name, object["stock\(index)"]?.intValue.map { String($0) } ?? "—")
                    ])
                }
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("Developer Test", "Developer Test"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await poll() }
    }

    private func update(enabled newEnabled: Bool? = nil, bit: Int? = nil, on: Bool? = nil) async {
        busy = true
        defer { busy = false }
        let e = newEnabled ?? enabled
        var mask = values
        if let bit, let on {
            if on { mask |= (1 << bit) } else { mask &= ~(1 << bit) }
        }
        _ = await fwWrite(environment, path: P4Route.developerTestUpdate, query: [
            P4Param("enabled", e ? "1" : "0"),
            P4Param("values", String(mask)),
        ], storeTo: P4Route.developerTestStats)
        Haptics.impact()
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.developerTestStats)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await environment.refreshEndpoint(P4Route.developerTestStats)
        }
    }
}

// MARK: - 召唤版本标识（v3.35.6）

struct SummonVersionView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false

    private var stats: P4JSON? { environment.endpointValue(P4Route.summonVersionStats) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var enabled: Bool { object["enabled"]?.boolValue ?? false }
    private var value: Int { Int(object["value"]?.intValue ?? 1) }

    var body: some View {
        List {
            Section {
                Toggle(L10n.t("覆盖 APP_summonVersionIdentifier", "Override APP_summonVersionIdentifier"),
                       isOn: Binding(get: { enabled }, set: { v in Task { await update(enabled: v) } }))
                    .disabled(busy)

                Picker(L10n.t("注入值", "Value"), selection: Binding(
                    get: { value },
                    set: { v in Task { await update(value: v) } }
                )) {
                    Text("1").tag(1)
                    Text("2").tag(2)
                }
                .disabled(busy || !enabled)
            } header: {
                Text(L10n.t("CHASSIS 0x259", "CHASSIS 0x259"))
            } footer: {
                Text(L10n.t("只在 P 档或召唤期间注入；关闭时保留原厂值。",
                            "Injected only while parked or summoning; stock value is kept when disabled."))
            }

            Section(L10n.t("状态", "Status")) {
                FWStatusRows(rows: [
                    (L10n.t("开关", "Enabled"), enabled ? L10n.t("开", "On") : L10n.t("关", "Off")),
                    (L10n.t("原厂值", "Stock"), object["stock"]?.intValue.map { String($0) } ?? "—"),
                    (L10n.t("门控", "Gate"), object["gateAllowed"]?.boolValue == true
                        ? L10n.t("允许注入", "Allowed") : L10n.t("等待 P 档/召唤", "Waiting for P/summon")),
                ])
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("召唤版本标识", "Summon Version"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await poll() }
    }

    private func update(enabled newEnabled: Bool? = nil, value newValue: Int? = nil) async {
        busy = true
        defer { busy = false }
        let e = newEnabled ?? enabled
        let v = newValue ?? value
        _ = await fwWrite(environment, path: P4Route.summonVersionUpdate, query: [
            P4Param("enabled", e ? "1" : "0"),
            P4Param("value", String(v)),
        ], storeTo: P4Route.summonVersionStats)
        Haptics.impact()
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.summonVersionStats)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await environment.refreshEndpoint(P4Route.summonVersionStats)
        }
    }
}

// MARK: - 网页语言（v3.35.6）

struct DashboardLanguageView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var busy = false

    private var stats: P4JSON? { environment.endpointValue(P4Route.dashboardLanguage) }
    private var object: [String: P4JSON] { stats?.objectValue ?? [:] }
    private var language: String { object["language"]?.stringValue ?? "zh-CN" }

    private let options: [(String, String)] = [
        ("zh-CN", "简体中文"),
        ("zh-TW", "繁體中文"),
        ("en", "English"),
    ]

    var body: some View {
        List {
            Section {
                Picker(L10n.t("网页语言", "Dashboard language"), selection: Binding(
                    get: { language },
                    set: { value in Task { await setLanguage(value) } }
                )) {
                    ForEach(options, id: \.0) { code, label in
                        Text(label).tag(code)
                    }
                }
                .disabled(busy)
            } footer: {
                Text(L10n.t("只切换设备网页（192.168.4.1）的语言，不改变 App 语言。",
                            "Changes the device dashboard language only, not the App language."))
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .contentMargins(.bottom, 28, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("语言", "Language"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await poll() }
    }

    private func setLanguage(_ code: String) async {
        busy = true
        defer { busy = false }
        _ = await fwWrite(environment, path: P4Route.dashboardLanguage,
                          query: [P4Param("language", code)], storeTo: P4Route.dashboardLanguage)
        Haptics.impact()
    }

    private func poll() async {
        await environment.refreshEndpoint(P4Route.dashboardLanguage)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            await environment.refreshEndpoint(P4Route.dashboardLanguage)
        }
    }
}
