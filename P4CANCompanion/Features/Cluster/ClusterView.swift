import SwiftUI
import UIKit

/// 码表 / 仪表台：手机横放当车辆仪表用。
///
/// 背景是「时空隧道」（三角形激光网格向中心延伸并流动，速度越快越猛，弹射起步时冲刺）；
/// 前景只放核心信息，层级从强到弱：
/// 1. 车速：隧道尽头的暗区里，超大数字
/// 2. 挡位：左侧竖排 P R N D，当前挡位放大发光
/// 3. AP / NOA：右侧两个状态块
/// 4. 电量 / 续航 / 扭矩：底部一行
/// 5. 连接与数据来源：顶部细条，只有异常时才醒目
///
/// 不显示转速：电驱车单速比，转速与车速一一对应，没有额外信息。
struct ClusterView: View {
    @Environment(AppEnvironment.self) private var environment

    @AppStorage("p4can.cluster.mode") private var modeRaw = ClusterSourceMode.automatic.rawValue
    @AppStorage("p4can.cluster.keepAwake") private var keepAwake = true
    @AppStorage("p4can.cluster.skin") private var skinRaw = ClusterSkin.tunnel.rawValue

    @State private var reading = ClusterReading()
    @State private var live: LiveClusterDataSource?
    @State private var demo = SimulatedClusterDataSource()
    @State private var meter = LaunchMeter()
    @State private var launch = 0.0
    @State private var zeroToHundred: Double?
    @State private var now = Date()
    @State private var stats = SpeedStats()
    @State private var peakKph: Double?
    @State private var avgKph: Double?
    @State private var skinToast: String?
    @State private var accelG = 0.0
    @State private var peakG = 0.0
    @State private var drag = DragRun()
    @State private var dragPhase: DragRun.Phase = .idle
    @State private var dragElapsed = 0.0
    @State private var dragDistance = 0.0
    @State private var dragCurrent: DragRun.Result?
    @State private var dragLast: DragRun.Result?

    private var skin: ClusterSkin { ClusterSkin(rawValue: skinRaw) ?? .tunnel }

    private var mode: ClusterSourceMode { ClusterSourceMode(rawValue: modeRaw) ?? .automatic }

    /// 自动模式下，设备离线且没有任何缓存时才用演示数据。
    private var usingDemo: Bool {
        if mode == .tsl9 { return false }   // TSL9 有自己的状态条，不算演示数据
        return mode == .demo || (!environment.isOnline && !environment.hasRenderableData)
    }

    /// TSL9 蓝牙数据源：第一次用到时创建，之后复用。
    @State private var tsl9Source: TSL9ClusterDataSource?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let landscape = size.width > size.height
            ZStack {
                if skin == .tunnel {
                    TunnelBackground(speedKph: reading.speedKph.value, launch: launch)
                }
                if skin == .tunnel {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 44)
                        if landscape {
                            landscapeLayout(size: size)
                        } else {
                            portraitLayout(size: size)
                        }
                    }
                    .padding(.horizontal, landscape ? 20 : 16)
                } else {
                    // 其他样式自己铺满背景，内容边距在样式内部处理。
                    skinView(size: size)
                }
                // 状态条在最上层：所有样式共用同一套连接状态与菜单。
                VStack {
                    ClusterStatusBar(reading: reading, usingDemo: usingDemo, now: now,
                                     onClose: close, menu: { menu })
                        .padding(.horizontal, landscape ? 20 : 16)
                    Spacer()
                }
                if let skinToast {
                    Text(skinToast)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .environment(\.colorScheme, .dark)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .contentShape(Rectangle())
            // 左右滑动切换样式。
            .gesture(DragGesture(minimumDistance: 40).onEnded { v in
                guard abs(v.translation.width) > abs(v.translation.height) * 1.5,
                      abs(v.translation.width) > 80 else { return }
                cycleSkin(v.translation.width < 0 ? 1 : -1)
            })
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onAppear {
            #if DEBUG
            // 本地联调：SIMCTL_CHILD_P4CAN_CLUSTER_MODE=tsl9 指定数据源，并可用虚拟设备填充。
            if let forcedMode = ProcessInfo.processInfo.environment["P4CAN_CLUSTER_MODE"],
               ClusterSourceMode(rawValue: forcedMode) != nil {
                modeRaw = forcedMode
                if forcedMode == ClusterSourceMode.tsl9.rawValue,
                   ProcessInfo.processInfo.environment["P4CAN_TSL9_VIRTUAL"] == "1" {
                    environment.tsl9.loadVirtualDevice()
                }
            }
            // 本地联调：SIMCTL_CHILD_P4CAN_CLUSTER_SKIN=plaid 等直接指定样式（便于截图）。
            if let forced = ProcessInfo.processInfo.environment["P4CAN_CLUSTER_SKIN"],
               ClusterSkin(rawValue: forced) != nil { skinRaw = forced }
            #endif
            if live == nil { live = LiveClusterDataSource(environment: environment) }
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: keepAwake) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
        .task(id: modeRaw) { await loop() }
    }

    @ViewBuilder
    private func skinView(size: CGSize) -> some View {
        let ctx = ClusterSkinContext(reading: reading, launch: launch, zeroToHundred: zeroToHundred,
                                     size: size, now: now, vehicle: environment.vehicleAppearance,
                                     accelG: accelG, peakG: peakG,
                                     dragPhase: dragPhase, dragElapsed: dragElapsed, dragDistance: dragDistance,
                                     dragCurrent: dragCurrent, dragLast: dragLast)
        switch skin {
        case .tunnel: EmptyView()
        case .burst: BurstSkin(ctx: ctx)
        case .ring: RingSkin(ctx: ctx)
        case .minimal: MinimalSkin(ctx: ctx)
        case .track: TrackSkin(ctx: ctx, peakKph: peakKph, avgKph: avgKph)
        case .plaid: PlaidSkin(ctx: ctx)
        }
    }

    private func cycleSkin(_ step: Int) {
        let all = ClusterSkin.allCases
        let i = all.firstIndex(of: skin) ?? 0
        selectSkin(all[(i + step + all.count) % all.count])
    }

    private func selectSkin(_ next: ClusterSkin) {
        guard next != skin else { return }
        Haptics.impact()
        withAnimation(.easeInOut(duration: 0.25)) {
            skinRaw = next.rawValue
            skinToast = next.title
        }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if skinToast == next.title { withAnimation(.easeOut(duration: 0.3)) { skinToast = nil } }
        }
    }

    // MARK: - 布局

    private func landscapeLayout(size: CGSize) -> some View {
        // 横屏：高度是短边。车速字号按高度算，侧栏宽度按宽度算。
        let h = size.height
        let side = min(size.width * 0.17, 170)
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                GearColumn(gear: reading.gear, size: h * 0.62)
                    .frame(width: side)
                Spacer(minLength: 0)
                SpeedReadout(value: reading.speedKph, fontSize: h * 0.40,
                             zeroToHundred: zeroToHundred, launch: launch)
                Spacer(minLength: 0)
                AssistColumn(ap: reading.apActive, noa: reading.noaActive, width: side)
                    .frame(width: side)
            }
            .frame(maxHeight: .infinity)
            ClusterBottomStrip(reading: reading, compact: false)
                .padding(.bottom, 10)
        }
    }

    private func portraitLayout(size: CGSize) -> some View {
        let w = size.width
        return VStack(spacing: 18) {
            Spacer(minLength: 0)
            SpeedReadout(value: reading.speedKph, fontSize: w * 0.34,
                         zeroToHundred: zeroToHundred, launch: launch)
            GearRow(gear: reading.gear, size: w * 0.13)
            HStack(spacing: 10) {
                AssistChip(title: "AP", value: reading.apActive)
                AssistChip(title: "NOA", value: reading.noaActive)
            }
            Spacer(minLength: 0)
            ClusterBottomStrip(reading: reading, compact: true)
            Label(L10n.t("横放手机，仪表会铺满屏幕", "Turn the phone sideways for the full cluster"),
                  systemImage: "rectangle.landscape.rotate")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.45))
                .padding(.bottom, 8)
        }
    }

    private var menu: some View {
        Menu {
            Section(L10n.t("码表样式（左右滑动也可切换）", "Style (or swipe left / right)")) {
                ForEach(ClusterSkin.allCases) { s in
                    Button { selectSkin(s) } label: {
                        if s == skin {
                            Label(s.title, systemImage: "checkmark")
                        } else {
                            Text(s.title)
                        }
                        Text(s.subtitle)
                    }
                }
            }
            Picker(L10n.t("数据来源", "Data source"), selection: $modeRaw) {
                ForEach(ClusterSourceMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            Toggle(L10n.t("保持屏幕常亮", "Keep screen on"), isOn: $keepAwake)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(L10n.t("仪表台设置", "Cluster settings"))
    }

    private func close() {
        var top = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        while let next = top?.presentedViewController { top = next }
        top?.dismiss(animated: true)
    }

    // MARK: - 刷新

    private func loop() async {
        while !Task.isCancelled {
            // 退到后台时不轮询；回到前台自动继续。
            if UIApplication.shared.applicationState == .background {
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            let source: ClusterDataSource
            if mode == .tsl9 {
                if tsl9Source == nil { tsl9Source = TSL9ClusterDataSource(device: environment.tsl9) }
                source = tsl9Source ?? demo
            } else if usingDemo {
                source = demo
            } else if let live {
                source = live
            } else {
                source = demo
            }
            await source.refresh()
            let next = source.reading()
            // 数字直接跳到新值（行车时一眼读数，不能带滚动过渡）。
            if next != reading { reading = next }
            now = Date()
            meter.update(speedKph: next.speedKph.value, at: now)
            if meter.intensity != launch { launch = meter.intensity }
            let g = (meter.g * 100).rounded() / 100
            if g != accelG { accelG = g }
            if meter.peakG != peakG { peakG = meter.peakG }
            drag.update(speedKph: next.speedKph.origin == .missing ? nil : next.speedKph.value,
                        gear: next.gear.value, at: now)
            if drag.phase != dragPhase { dragPhase = drag.phase }
            let el = (drag.elapsed(at: now) * 100).rounded() / 100
            if el != dragElapsed { dragElapsed = el }
            let dist = drag.distance.rounded()
            if dist != dragDistance { dragDistance = dist }
            if drag.current != dragCurrent { dragCurrent = drag.current }
            if drag.last != dragLast { dragLast = drag.last }
            if meter.lastZeroToHundred != zeroToHundred { zeroToHundred = meter.lastZeroToHundred }
            stats.add(next.speedKph.origin == .missing ? nil : next.speedKph.value)
            if stats.peak != peakKph { peakKph = stats.peak }
            let avg = stats.average.map { ($0 * 1).rounded() }
            if avg != avgKph { avgKph = avg }
            try? await Task.sleep(for: source.refreshInterval)
        }
    }
}

// MARK: - 承载与横屏

/// 仪表台用独立的 UIHostingController 全屏呈现：方向由它自己决定（竖屏 + 横屏），
/// 关闭后回到只支持竖屏的主界面，系统自动转回竖屏。
@MainActor
enum ClusterPresenter {
    static func present(environment: AppEnvironment) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController else { return }
        var top = root
        while let next = top.presentedViewController { top = next }
        let host = ClusterHostingController(rootView: AnyView(ClusterView().environment(environment)))
        host.modalPresentationStyle = .fullScreen
        top.present(host, animated: true)
    }
}

final class ClusterHostingController: UIHostingController<AnyView> {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        traitCollection.userInterfaceIdiom == .phone ? [.portrait, .landscapeLeft, .landscapeRight] : .all
    }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark
    }

    #if DEBUG
    /// 本地联调：SIMCTL_CHILD_P4CAN_CLUSTER_LANDSCAPE=1 打开后自动转横屏（便于截图）。
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard ProcessInfo.processInfo.environment["P4CAN_CLUSTER_LANDSCAPE"] == "1" else { return }
        view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
    }
    #endif
}

/// 主界面只支持竖屏。Info.plist 必须声明横屏，否则仪表台也转不过来。
@MainActor
enum ClusterOrientation {
    static var mask: UIInterfaceOrientationMask { .portrait }
}

// MARK: - 顶部状态条

private struct ClusterStatusBar<Menu: View>: View {
    let reading: ClusterReading
    let usingDemo: Bool
    let now: Date
    let onClose: () -> Void
    @ViewBuilder let menu: () -> Menu

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.t("关闭仪表台", "Close cluster"))

            HStack(spacing: 6) {
                Circle().fill(tone).frame(width: 8, height: 8)
                Text(title).font(.subheadline.weight(.semibold))
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.white.opacity(0.55)) }
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 8)
            Text(now, format: .dateTime.hour().minute())
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
            menu()
        }
        .frame(height: 44)
    }

    private var tone: Color {
        if usingDemo { return .p4Info }
        switch reading.link {
        case .online: return .p4OK
        case .cached: return .p4Warn
        case .offline: return .p4Err
        case .simulated: return .p4Info
        }
    }

    private var title: String {
        if usingDemo { return L10n.t("演示数据", "Demo data") }
        switch reading.link {
        case .online: return L10n.t("实时", "Live")
        case .cached: return L10n.t("离线 · 显示缓存", "Offline · cached")
        case .offline: return L10n.t("设备未连接", "Not connected")
        case .simulated: return L10n.t("演示数据", "Demo data")
        }
    }

    private var detail: String? {
        if usingDemo || reading.link == .simulated { return L10n.t("非车辆真实读数", "not real vehicle data") }
        guard reading.link != .online, let at = reading.updatedAt else { return nil }
        let s = Int(now.timeIntervalSince(at))
        return s < 60 ? L10n.t("\(s) 秒前", "\(s)s ago") : L10n.t("\(s / 60) 分钟前", "\(s / 60) min ago")
    }
}

// MARK: - 车速

/// 隧道尽头的超大车速。数字白色、细微青色辉光；弹射时辉光加强。
/// 下方小字：单位、数据来源（异常时）、最近一次 0–100 成绩（10 秒内）。
private struct SpeedReadout: View {
    let value: ClusterReading.Value<Double>
    let fontSize: CGFloat
    let zeroToHundred: Double?
    let launch: Double

    var body: some View {
        VStack(spacing: fontSize * 0.04) {
            Text(value.value.map { String(format: "%.0f", $0) } ?? "--")
                .font(.system(size: fontSize, weight: .heavy, design: .default).width(.condensed))
                .monospacedDigit()
                .kerning(-fontSize * 0.02)
                .foregroundStyle(value.value == nil ? .white.opacity(0.3) : .white)
                .shadow(color: Color(red: 0.3, green: 0.9, blue: 1).opacity(0.35 + 0.45 * launch),
                        radius: fontSize * (0.06 + 0.08 * launch))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            HStack(spacing: 10) {
                Text("KM/H")
                    .font(.system(size: max(13, fontSize * 0.1), weight: .semibold).width(.expanded))
                    .kerning(2)
                    .foregroundStyle(.white.opacity(0.55))
                ClusterOriginBadge(origin: value.origin, fontSize: max(11, fontSize * 0.075))
            }
            if let t = zeroToHundred {
                Text("0–100  " + String(format: "%.1f s", t))
                    .font(.system(size: max(13, fontSize * 0.09), weight: .bold).width(.expanded).monospacedDigit())
                    .foregroundStyle(Color(red: 0.4, green: 0.95, blue: 1))
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .overlay(HardFrame(cut: 6).stroke(Color(red: 0.4, green: 0.95, blue: 1).opacity(0.6), lineWidth: 1))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.3), value: zeroToHundred)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("车速 ", "Speed ") + (value.value.map { String(format: "%.0f km/h", $0) } ?? L10n.t("无数据", "no data")))
    }
}

// MARK: - 挡位

private func gearTint(_ g: String) -> Color {
    switch g {
    case "R": return .p4Warn
    case "D": return Color(red: 0.35, green: 0.92, blue: 1)
    default: return .white
    }
}

/// 横屏左侧：竖排 P R N D，当前挡位大而亮、带切角框。
private struct GearColumn: View {
    let gear: ClusterReading.Value<String>
    let size: CGFloat

    var body: some View {
        let current = gear.value
        VStack(spacing: size * 0.05) {
            ForEach(["P", "R", "N", "D"], id: \.self) { g in
                let on = g == current
                Text(g)
                    .font(.system(size: on ? size * 0.22 : size * 0.12, weight: on ? .heavy : .semibold).width(.condensed))
                    .foregroundStyle(on ? gearTint(g) : .white.opacity(0.22))
                    .frame(width: size * 0.32, height: on ? size * 0.28 : size * 0.15)
                    .background {
                        if on {
                            HardFrame(cut: size * 0.05)
                                .stroke(gearTint(g).opacity(0.7), lineWidth: 1.5)
                                .background(HardFrame(cut: size * 0.05).fill(gearTint(g).opacity(0.10)))
                                .shadow(color: gearTint(g).opacity(0.5), radius: 8)
                        }
                    }
            }
            ClusterOriginBadge(origin: gear.origin, fontSize: max(10, size * 0.05))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("挡位 ", "Gear ") + (current ?? L10n.t("无数据", "no data")))
    }
}

/// 竖屏：横排挡位。
private struct GearRow: View {
    let gear: ClusterReading.Value<String>
    let size: CGFloat

    var body: some View {
        let current = gear.value
        HStack(spacing: size * 0.35) {
            ForEach(["P", "R", "N", "D"], id: \.self) { g in
                let on = g == current
                Text(g)
                    .font(.system(size: on ? size : size * 0.6, weight: on ? .heavy : .semibold).width(.condensed))
                    .foregroundStyle(on ? gearTint(g) : .white.opacity(0.25))
                    .shadow(color: on ? gearTint(g).opacity(0.5) : .clear, radius: 8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("挡位 ", "Gear ") + (current ?? L10n.t("无数据", "no data")))
    }
}

// MARK: - 辅助驾驶

/// 横屏右侧：AP、NOA 两块，开启时青色发光。
private struct AssistColumn: View {
    let ap: ClusterReading.Value<Bool>
    let noa: ClusterReading.Value<Bool>
    let width: CGFloat

    var body: some View {
        VStack(spacing: 12) {
            AssistChip(title: "AP", value: ap, wide: true)
            AssistChip(title: "NOA", value: noa, wide: true)
        }
        .frame(maxWidth: width)
    }
}

private struct AssistChip: View {
    let title: String
    let value: ClusterReading.Value<Bool>
    var wide = false

    var body: some View {
        let on = value.value == true
        let tint = Color(red: 0.35, green: 0.92, blue: 1)
        HStack(spacing: 8) {
            Image(systemName: "steeringwheel")
                .font(.system(size: 15, weight: .semibold))
            Text(title)
                .font(.system(size: 15, weight: .bold).width(.expanded))
            if wide { Spacer(minLength: 0) }
            Text(value.value == nil ? "--" : (on ? L10n.t("开", "ON") : L10n.t("关", "OFF")))
                .font(.system(size: 13, weight: .semibold).width(.expanded))
                .foregroundStyle(on ? tint : .white.opacity(0.45))
        }
        .foregroundStyle(on ? tint : .white.opacity(0.7))
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: wide ? .infinity : nil)
        .background(HardFrame(cut: 7).fill(Color.black.opacity(0.7)))
        .background(HardFrame(cut: 7).fill(on ? tint.opacity(0.14) : Color.white.opacity(0.05)))
        .overlay(HardFrame(cut: 7).stroke(on ? tint.opacity(0.75) : .white.opacity(0.14), lineWidth: 1))
        .shadow(color: on ? tint.opacity(0.4) : .clear, radius: 8)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 底部

private struct ClusterBottomStrip: View {
    let reading: ClusterReading
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            tile(L10n.t("电量", "BATTERY"),
                 reading.socPct.value.map { String(format: "%.0f", $0) } ?? "--", "%",
                 reading.socPct.origin, battery: reading.socPct.value)
            tile(L10n.t("续航", "RANGE"),
                 reading.rangeKm.value.map { String(format: "%.0f", $0) } ?? "--", "km", reading.rangeKm.origin)
            tile(L10n.t("扭矩", "TORQUE"),
                 reading.torqueNm.value.map { String(format: "%.2f", $0) } ?? "--", "N·m", reading.torqueNm.origin)
        }
        .frame(maxWidth: compact ? .infinity : 760)
    }

    /// 每块等高：标题行 + 数值行 + 条形行（只有电量块画出电池条）。
    private func tile(_ title: String, _ value: String, _ unit: String,
                      _ origin: ClusterReading.Origin, battery: Double?? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold).width(.expanded))
                    .kerning(1)
                    .foregroundStyle(.white.opacity(0.5))
                ClusterOriginDot(origin: origin)
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: compact ? 22 : 26, weight: .bold).width(.condensed))
                    .monospacedDigit()
                    .foregroundStyle(value == "--" ? .white.opacity(0.3) : .white)
                Text(unit).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.55))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            batteryBar(battery ?? nil).opacity(battery == nil ? 0 : 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HardFrame(cut: 8).fill(Color.black.opacity(0.78)))
        .overlay(HardFrame(cut: 8).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func batteryBar(_ soc: Double?) -> some View {
        let fraction = min(max((soc ?? 0) / 100, 0), 1)
        let color: Color = soc.map { $0 <= 15 ? .p4Err : ($0 <= 30 ? .p4Warn : Color(red: 0.35, green: 0.92, blue: 1)) } ?? .white.opacity(0.3)
        return GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.10))
                Rectangle().fill(color).frame(width: g.size.width * fraction)
                    .shadow(color: color.opacity(0.6), radius: 3)
            }
        }
        .frame(height: 4)
    }
}

// MARK: - 数据来源标记

/// 车速、挡位下方的来源标签：实时不显示，异常才出现。
private struct ClusterOriginBadge: View {
    let origin: ClusterReading.Origin
    let fontSize: CGFloat

    var body: some View {
        if let (text, color) = label {
            Text(text)
                .font(.system(size: fontSize, weight: .semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(color.opacity(0.22), in: Capsule())
                .foregroundStyle(color)
        }
    }

    private var label: (String, Color)? {
        switch origin {
        case .live: return nil
        case .stale: return (L10n.t("数据过期", "Stale"), .p4Warn)
        case .simulated: return (L10n.t("模拟", "Simulated"), .p4Info)
        case .missing: return (L10n.t("无数据", "No data"), Color.white.opacity(0.5))
        }
    }
}

/// 底部数据块的来源圆点：实时不显示；过期橙、模拟蓝、无数据灰。
private struct ClusterOriginDot: View {
    let origin: ClusterReading.Origin
    var body: some View {
        switch origin {
        case .live: EmptyView()
        case .stale: dot(.p4Warn, L10n.t("数据过期", "Stale"))
        case .simulated: dot(.p4Info, L10n.t("模拟", "Simulated"))
        case .missing: dot(.white.opacity(0.4), L10n.t("无数据", "No data"))
        }
    }
    private func dot(_ color: Color, _ label: String) -> some View {
        Circle().fill(color).frame(width: 6, height: 6).accessibilityLabel(label)
    }
}

// MARK: - 切角框

/// 硬朗的切角矩形：左上、右下各切一个 45° 角（赛博皮卡式的折线轮廓）。
struct HardFrame: Shape {
    var cut: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = min(cut, rect.width / 3, rect.height / 3)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + c, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - c))
        p.addLine(to: CGPoint(x: rect.maxX - c, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + c))
        p.closeSubpath()
        return p
    }
}
