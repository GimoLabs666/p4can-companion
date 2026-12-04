import SwiftUI

/// 码表样式共用的输入。每个样式只负责背景和布局，数据、状态条、弹射检测由 ClusterView 统一提供。
struct ClusterSkinContext {
    let reading: ClusterReading
    let launch: Double              // 弹射强度 0…1
    let zeroToHundred: Double?
    let size: CGSize
    let now: Date
    let vehicle: VehicleAppearance
    /// 实时纵向加速度与本次峰值（g）。
    var accelG: Double = 0
    var peakG: Double = 0
    /// 直线加速计时（Plaid 样式用）。
    var dragPhase: DragRun.Phase = .idle
    var dragElapsed: Double = 0
    var dragDistance: Double = 0
    var dragCurrent: DragRun.Result?
    var dragLast: DragRun.Result?

    var landscape: Bool { size.width > size.height }
    /// 内容区左右边距（背景铺满整屏，前景内缩）。
    var inset: CGFloat { landscape ? 20 : 16 }
    /// 去掉边距后的内容宽度。
    var contentWidth: CGFloat { size.width - inset * 2 }
    var speed: Double { reading.speedKph.value ?? 0 }
    var speedText: String { reading.speedKph.value.map { String(format: "%.0f", $0) } ?? "--" }
}

// MARK: - 共用小部件

enum SkinText {
    /// 温度数值（不含单位，单位用 `°C` 单独显示）。
    static func temp(_ v: ClusterReading.Value<Double>) -> String {
        v.value.map { String(format: "%.1f", $0) } ?? "--"
    }
    static func pct(_ v: ClusterReading.Value<Double>) -> String {
        v.value.map { String(format: "%.0f", $0) } ?? "--"
    }
    static func km(_ v: ClusterReading.Value<Double>) -> String {
        v.value.map { String(format: "%.0f", $0) } ?? "--"
    }
}

/// 数据来源小标签：实时不显示，异常才出现（与时空隧道样式同一套语义）。
struct SkinOriginBadge: View {
    let origin: ClusterReading.Origin
    var fontSize: CGFloat = 11

    var body: some View {
        if let (text, color) = label {
            Text(text)
                .font(.system(size: fontSize, weight: .semibold))
                .padding(.horizontal, 7).padding(.vertical, 2)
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

/// 横排挡位：当前挡位用 `active` 颜色，其他灰。
struct SkinGearRow: View {
    let gear: String?
    var fontSize: CGFloat = 26
    var active: Color = .p4OK
    var boxed = false

    var body: some View {
        HStack(spacing: fontSize * 0.55) {
            ForEach(["P", "R", "N", "D"], id: \.self) { g in
                let on = g == gear
                Text(g)
                    .font(.system(size: fontSize, weight: on ? .heavy : .semibold))
                    .foregroundStyle(on ? (boxed ? .white : color(g)) : .white.opacity(0.28))
                    .padding(.horizontal, boxed && on ? fontSize * 0.3 : 0)
                    .padding(.vertical, boxed && on ? fontSize * 0.05 : 0)
                    .background {
                        if boxed && on { RoundedRectangle(cornerRadius: 4).fill(color(g)) }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("挡位 ", "Gear ") + (gear ?? L10n.t("无数据", "no data")))
    }

    private func color(_ g: String) -> Color { g == "R" ? .p4Warn : active }
}

/// 小号标签 + 数值（温度、续航等辅助信息）。
struct SkinStat: View {
    let title: String
    let value: String
    var unit: String = ""
    var valueColor: Color = .white
    var size: CGFloat = 17
    var align: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: align, spacing: 2) {
            Text(title)
                .font(.system(size: max(10, size * 0.6), weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: size, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(value == "--" ? .white.opacity(0.3) : valueColor)
                if !unit.isEmpty {
                    Text(unit).font(.system(size: size * 0.6, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// 斜纹暗底（参考图里的 45° 条纹）。
struct DiagonalStripes: View {
    var opacity: Double = 0.035
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 70
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                path.addLine(to: CGPoint(x: x + size.height + step * 0.5, y: 0))
                path.addLine(to: CGPoint(x: x + step * 0.5, y: size.height))
                path.closeSubpath()
                x += step
            }
            ctx.fill(path, with: .color(.white.opacity(opacity)))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 1. 光爆

/// 参考图 1：中心一团暖色光，放射光束从中心向四周发散（左黄右红），车速放在右侧。
/// 车速越快光束越长越亮、整体缓慢旋转；弹射时中心光团膨胀、光束闪烁加剧。
struct BurstSkin: View {
    let ctx: ClusterSkinContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { tl in
                Canvas(opaque: true, rendersAsynchronously: true) { g, size in
                    drawBurst(&g, size: size, t: tl.date.timeIntervalSinceReferenceDate)
                }
            }
            .ignoresSafeArea()
            layout.padding(.horizontal, ctx.inset)
        }
    }

    private func drawBurst(_ g: inout GraphicsContext, size: CGSize, t: Double) {
        g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
        let center = CGPoint(x: size.width * (ctx.landscape ? 0.42 : 0.5), y: size.height * (ctx.landscape ? 0.5 : 0.36))
        let span = max(size.width, size.height)
        let energy = min(1, ctx.speed / 140) * 0.7 + ctx.launch * 0.5
        let spin = reduceMotion ? 0 : t * (0.04 + 0.12 * energy)

        var lit = g
        lit.blendMode = .plusLighter
        // 放射光束：36 根，左半偏黄、右半偏红，长度与亮度随车速。
        let rays = 36
        for i in 0..<rays {
            let base = Double(i) / Double(rays) * 2 * .pi + spin
            let jitter = reduceMotion ? 0 : 0.5 + 0.5 * sin(t * (2 + Double(i % 5)) + Double(i))
            let len = span * (0.35 + 0.45 * energy) * (0.75 + 0.35 * jitter)
            let end = CGPoint(x: center.x + cos(base) * len, y: center.y + sin(base) * len)
            let warm = (cos(base) + 1) / 2          // 1 = 右侧，0 = 左侧
            let color = Color(red: 1, green: 0.78 - 0.55 * warm, blue: 0.12 - 0.08 * warm)
            var ray = Path()
            ray.move(to: center); ray.addLine(to: end)
            let a = (0.18 + 0.35 * energy) * (0.6 + 0.4 * jitter)
            lit.stroke(ray, with: .linearGradient(Gradient(colors: [color.opacity(a), color.opacity(0)]),
                                                  startPoint: center, endPoint: end),
                       style: StrokeStyle(lineWidth: 10, lineCap: .round))
            lit.stroke(ray, with: .linearGradient(Gradient(colors: [color.opacity(min(1, a * 2.2)), color.opacity(0)]),
                                                  startPoint: center, endPoint: end),
                       style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
        // 中心光团：车速越快越大，弹射时膨胀。
        let r = span * (0.10 + 0.08 * energy + 0.08 * ctx.launch)
        lit.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                 with: .radialGradient(Gradient(colors: [Color(red: 1, green: 0.95, blue: 0.75),
                                                         Color(red: 1, green: 0.62, blue: 0.1).opacity(0.6),
                                                         .clear]),
                                       center: center, startRadius: 0, endRadius: r))
        // 中心两层细框（参考图里的方框），随速度缓慢放大。
        for (k, scale) in [0.06, 0.30].enumerated() {
            let w = span * scale * (1 + 0.1 * energy)
            let rect = CGRect(x: center.x - w / 2, y: center.y - w / 2, width: w, height: w)
            g.stroke(Path(rect), with: .color(Color(red: 0.75, green: 0.6, blue: 1).opacity(k == 0 ? 0.6 : 0.35)), lineWidth: 1)
        }
        // 四周压暗，保证右侧车速可读。
        g.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
            Gradient(colors: [.clear, .black.opacity(0.7)]), center: center,
            startRadius: span * 0.25, endRadius: span * 0.75))
    }

    @ViewBuilder private var layout: some View {
        let h = min(ctx.size.width, ctx.size.height)
        if ctx.landscape {
            HStack {
                Spacer()
                speedBlock(size: h * 0.30)
                    .frame(width: ctx.contentWidth * 0.3)
            }
            .padding(.top, 44)
        } else {
            VStack {
                Spacer()
                speedBlock(size: ctx.size.width * 0.28)
                Spacer().frame(height: ctx.size.height * 0.12)
            }
        }
    }

    private func speedBlock(size: CGFloat) -> some View {
        VStack(spacing: 6) {
            Text(ctx.speedText)
                .font(.system(size: size, weight: .black, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.8), radius: 10)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text("KM/H").font(.system(size: max(14, size * 0.18), weight: .bold)).foregroundStyle(.white.opacity(0.75))
            SkinOriginBadge(origin: ctx.reading.speedKph.origin)
            SkinGearRow(gear: ctx.reading.gear.value, fontSize: max(16, size * 0.2), active: Color(red: 1, green: 0.7, blue: 0.2))
                .padding(.top, 6)
            HStack(spacing: 14) {
                SkinStat(title: L10n.t("电量", "Battery"), value: SkinText.pct(ctx.reading.socPct), unit: "%", size: 16, align: .center)
                SkinStat(title: L10n.t("续航", "Range"), value: SkinText.km(ctx.reading.rangeKm), unit: "km", size: 16, align: .center)
            }
            .padding(.top, 4)
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 2. 环形

/// 参考图 2 / 3 上：中间发光圆环表盘（大号车速 + 续航 / 电量胶囊 + 进度条 + 挡位），
/// 左侧电池 / 车外温度，右侧车辆外观图。环的颜色随车速从蓝到红。
struct RingSkin: View {
    let ctx: ClusterSkinContext

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.08).ignoresSafeArea()
            DiagonalStripes().ignoresSafeArea()
            Group { if ctx.landscape { landscape } else { portrait } }
                .padding(.horizontal, ctx.inset)
        }
    }

    private var ringColor: Color {
        // 0→蓝，100→黄，140+→红（参考图 2 的红环）。
        let s = ctx.speed
        if s >= 120 { return Color(red: 0.95, green: 0.2, blue: 0.2) }
        if s >= 80 { return Color(red: 1, green: 0.75, blue: 0.1) }
        return Color(red: 0.25, green: 0.55, blue: 1)
    }

    private var landscape: some View {
        let h = ctx.size.height
        let dial = min(h * 0.82, ctx.size.width * 0.4)
        return HStack(spacing: 0) {
            leftPanel.frame(width: ctx.contentWidth * 0.24, alignment: .leading)
            Spacer(minLength: 0)
            ringDial(size: dial)
            Spacer(minLength: 0)
            vehiclePanel(height: ctx.size.height * 0.42).frame(width: ctx.contentWidth * 0.24)
        }
        .padding(.top, 44)
        .padding(.bottom, 8)
    }

    private var portrait: some View {
        // 竖屏：圆环 → 温度 / 辅助驾驶 + 车辆图并排，按屏高分布（大屏不留大片空白）。
        let dial = min(ctx.contentWidth * 0.82, ctx.size.height * 0.42)
        return VStack(spacing: 0) {
            Spacer(minLength: 44)
            ringDial(size: dial)
            Spacer(minLength: 16)
            HStack(alignment: .center, spacing: 16) {
                leftPanel.frame(maxWidth: .infinity, alignment: .leading)
                vehiclePanel(height: min(ctx.size.height * 0.2, 200))
                    .frame(maxWidth: ctx.contentWidth * 0.46)
            }
            Spacer(minLength: 16)
        }
    }

    private func ringDial(size: CGFloat) -> some View {
        let line = size * 0.055
        let fraction = min(ctx.speed / 200, 1)
        return ZStack {
            Circle().fill(Color.black.opacity(0.55))
            Circle().stroke(ringColor.opacity(0.25), lineWidth: line)
            Circle().stroke(ringColor, lineWidth: line)
                .shadow(color: ringColor.opacity(0.8), radius: size * 0.04)
                .shadow(color: ringColor.opacity(0.5 + 0.4 * ctx.launch), radius: size * (0.08 + 0.06 * ctx.launch))
                .animation(.easeOut(duration: 0.4), value: ringColor)
            VStack(spacing: size * 0.025) {
                HStack(spacing: 8) {
                    capsule(SkinText.km(ctx.reading.rangeKm) + "km")
                    capsule(SkinText.pct(ctx.reading.socPct) + "%")
                }
                Text(ctx.speedText)
                    .font(.system(size: size * 0.30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(ctx.speed >= 80 ? ringColor : .white)
                    .lineLimit(1).minimumScaleFactor(0.5)
                SkinOriginBadge(origin: ctx.reading.speedKph.origin)
                // 进度条：0–200 km/h
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.15))
                        Capsule().fill(Color.white).frame(width: max(6, g.size.width * fraction))
                    }
                }
                .frame(width: size * 0.45, height: 4)
                SkinGearRow(gear: ctx.reading.gear.value, fontSize: size * 0.075, active: .p4OK)
                    .padding(.top, size * 0.02)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .contain)
    }

    private func capsule(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Color.white.opacity(0.12), in: Capsule())
    }

    private var leftPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(L10n.t("电池", "Battery"), systemImage: "battery.75percent")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            HStack(spacing: 16) {
                SkinStat(title: L10n.t("高", "High"), value: SkinText.temp(ctx.reading.packMaxC), unit: "°C", size: 18)
                SkinStat(title: L10n.t("低", "Low"), value: SkinText.temp(ctx.reading.packMinC), unit: "°C", size: 18)
            }
            Divider().overlay(Color.white.opacity(0.15))
            Label(L10n.t("车外", "Outside"), systemImage: "sun.max")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            SkinStat(title: "", value: SkinText.temp(ctx.reading.outsideC), unit: "°C", valueColor: .p4OK, size: 20)
            Divider().overlay(Color.white.opacity(0.15))
            HStack(spacing: 10) {
                assist("AP", ctx.reading.apActive.value)
                assist("NOA", ctx.reading.noaActive.value)
            }
        }
    }

    private func assist(_ title: String, _ on: Bool?) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .bold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background((on == true ? Color.p4OK : Color.white).opacity(on == true ? 0.25 : 0.08), in: Capsule())
            .foregroundStyle(on == true ? Color.p4OK : .white.opacity(0.6))
    }

    private func vehiclePanel(height: CGFloat) -> some View {
        VStack(spacing: 10) {
            VehicleHeroImage(appearance: ctx.vehicle, angle: VehicleAngle.forGear(ctx.reading.gear.value))
                .equatable()
                .frame(height: height)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.white.opacity(0.08)))
            Text(L10n.t("扭矩 ", "Torque ") + (ctx.reading.torqueNm.value.map { String(format: "%.2f N·m", $0) } ?? "--"))
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.6))
        }
    }
}

// MARK: - 3. 极简

/// 参考图 3 中：顶部挡位一行，中间超大斜体车速，下方能量条 + 电量 / 续航，四角放温度与时间。
struct MinimalSkin: View {
    let ctx: ClusterSkinContext

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07).ignoresSafeArea()
            DiagonalStripes(opacity: 0.03).ignoresSafeArea()
            content.padding(.top, 44).padding(.horizontal, ctx.inset)
        }
    }

    private var content: some View {
        let short = min(ctx.size.width, ctx.size.height)
        let speedSize = ctx.landscape ? short * 0.42 : ctx.size.width * 0.38
        return VStack(spacing: 0) {
            HStack(alignment: .top) {
                SkinStat(title: L10n.t("车外", "OUTSIDE"), value: SkinText.temp(ctx.reading.outsideC), unit: "°C", valueColor: .p4Info, size: 15)
                SkinStat(title: L10n.t("电池", "PACK"), value: SkinText.temp(ctx.reading.packAvgC), unit: "°C", valueColor: .p4OK, size: 15)
                    .padding(.leading, 18)
                Spacer()
                SkinGearRow(gear: ctx.reading.gear.value, fontSize: short * 0.07, active: .p4OK)
                Spacer()
                SkinStat(title: L10n.t("扭矩", "TORQUE"),
                         value: ctx.reading.torqueNm.value.map { String(format: "%.2f", $0) } ?? "--", unit: "N·m", size: 15, align: .trailing)
            }
            Spacer(minLength: 0)
            Text(ctx.speedText)
                .font(.system(size: speedSize, weight: .heavy).italic())
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.5)
            HStack(spacing: 10) {
                Text("KM / H").font(.system(size: 14, weight: .semibold)).kerning(3).foregroundStyle(.white.opacity(0.5))
                SkinOriginBadge(origin: ctx.reading.speedKph.origin)
            }
            Spacer(minLength: 0)
            energyBar
                .padding(.bottom, 10)
        }
    }

    private var energyBar: some View {
        let soc = ctx.reading.socPct.value
        return VStack(spacing: 8) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(Color.white).frame(width: g.size.width * min(max((soc ?? 0) / 100, 0), 1))
                }
            }
            .frame(height: 4)
            HStack(alignment: .lastTextBaseline) {
                SkinStat(title: L10n.t("电量", "Car Energy"), value: SkinText.pct(ctx.reading.socPct), unit: "%", size: 26)
                Spacer()
                HStack(spacing: 8) {
                    dot("AP", ctx.reading.apActive.value)
                    dot("NOA", ctx.reading.noaActive.value)
                }
                Spacer()
                SkinStat(title: L10n.t("预估续航", "Est. Range"), value: SkinText.km(ctx.reading.rangeKm), unit: "km", size: 26, align: .trailing)
            }
        }
        .frame(maxWidth: ctx.landscape ? ctx.contentWidth * 0.7 : .infinity)
    }

    private func dot(_ title: String, _ on: Bool?) -> some View {
        HStack(spacing: 4) {
            Circle().fill(on == true ? Color.p4OK : .white.opacity(0.25)).frame(width: 7, height: 7)
            Text(title).font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(on == true ? 0.9 : 0.45))
        }
    }
}

// MARK: - 4. 赛道

/// 参考图 3 下：中间黑色圆盘，红色扇形从顶部顺时针扫过表示车速，内圈大数字；
/// 左右两侧显示峰值车速与平均车速（本次打开以来），底部电量 / 续航与挡位。
struct TrackSkin: View {
    let ctx: ClusterSkinContext
    let peakKph: Double?
    let avgKph: Double?

    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.06).ignoresSafeArea()
            DiagonalStripes(opacity: 0.03).ignoresSafeArea()
            RadialGradient(colors: [Color(red: 0.5, green: 0.05, blue: 0.05).opacity(0.35), .clear],
                           center: .center, startRadius: 0, endRadius: max(ctx.size.width, ctx.size.height) * 0.45)
                .ignoresSafeArea()
            Group { if ctx.landscape { landscape } else { portrait } }
                .padding(.horizontal, ctx.inset)
        }
    }

    private var landscape: some View {
        let dial = min(ctx.size.height * 0.84, ctx.size.width * 0.42)
        return VStack(spacing: 0) {
            HStack(alignment: .center) {
                sideStat(L10n.t("峰值", "PEAK"), peakKph, align: .leading)
                Spacer()
                gauge(size: dial)
                Spacer()
                sideStat(L10n.t("平均", "AVG"), avgKph, align: .trailing)
            }
            .frame(maxHeight: .infinity)
            bottomRow
        }
        .padding(.top, 44)
        .padding(.bottom, 10)
    }

    private var portrait: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 44)
            gauge(size: ctx.contentWidth * 0.84)
            HStack {
                sideStat(L10n.t("峰值", "PEAK"), peakKph, align: .leading)
                Spacer()
                sideStat(L10n.t("平均", "AVG"), avgKph, align: .trailing)
            }
            Spacer(minLength: 0)
            bottomRow.padding(.bottom, 10)
        }
    }

    private func gauge(size: CGFloat) -> some View {
        let fraction = min(ctx.speed / 200, 1)
        let red = Color(red: 0.85, green: 0.1, blue: 0.1)
        return ZStack {
            Circle().fill(Color(red: 0.08, green: 0.08, blue: 0.09))
            // 扇形：从 12 点方向顺时针。
            SweepShape(fraction: fraction)
                .fill(LinearGradient(colors: [red.opacity(0.35), red], startPoint: .top, endPoint: .bottom))
                .shadow(color: red.opacity(0.4 + 0.5 * ctx.launch), radius: 14 + 20 * ctx.launch)
                .animation(.linear(duration: 0.25), value: fraction)
            // 刻度
            ForEach(0..<40, id: \.self) { i in
                Rectangle()
                    .fill(Color.white.opacity(i % 5 == 0 ? 0.5 : 0.18))
                    .frame(width: i % 5 == 0 ? 2 : 1, height: i % 5 == 0 ? size * 0.04 : size * 0.02)
                    .offset(y: -size * 0.47)
                    .rotationEffect(.degrees(Double(i) * 9))
            }
            // 内圈
            Circle().fill(Color(red: 0.06, green: 0.06, blue: 0.07))
                .frame(width: size * 0.56, height: size * 0.56)
                .overlay(Circle().stroke(Color.white.opacity(0.08)).frame(width: size * 0.56))
                .shadow(color: .black.opacity(0.8), radius: 12)
            VStack(spacing: 2) {
                Text("SPEED").font(.system(size: max(10, size * 0.035), weight: .bold)).kerning(2).foregroundStyle(.white.opacity(0.35))
                Text(ctx.speedText)
                    .font(.system(size: size * 0.2, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.5)
                Text("KM/H").font(.system(size: max(10, size * 0.035), weight: .bold)).kerning(2).foregroundStyle(.white.opacity(0.35))
                SkinOriginBadge(origin: ctx.reading.speedKph.origin)
            }
            SkinGearRow(gear: ctx.reading.gear.value, fontSize: max(14, size * 0.055), active: red, boxed: true)
                .offset(y: size * 0.37)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .contain)
    }

    private func sideStat(_ title: String, _ value: Double?, align: HorizontalAlignment) -> some View {
        VStack(alignment: align, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value.map { String(format: "%.0f", $0) } ?? "--")
                    .font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.white)
                Text("KM/H").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.4))
            }
            Rectangle()
                .fill(LinearGradient(colors: align == .leading ? [.white.opacity(0.7), .clear] : [.clear, .white.opacity(0.7)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: 120, height: 1.5)
            Text(title).font(.system(size: 11, weight: .bold)).kerning(2).foregroundStyle(.white.opacity(0.45))
        }
        .accessibilityElement(children: .combine)
    }

    private var bottomRow: some View {
        HStack {
            Image(systemName: "battery.75percent").foregroundStyle(.white.opacity(0.7))
            Text(SkinText.pct(ctx.reading.socPct) + "%").monospacedDigit()
            Text(SkinText.km(ctx.reading.rangeKm) + " KM").monospacedDigit().foregroundStyle(.white.opacity(0.6))
            Spacer()
            Text(SkinText.temp(ctx.reading.outsideC) + "°C").monospacedDigit().foregroundStyle(.white.opacity(0.6))
            Text(ctx.now, format: .dateTime.hour().minute()).monospacedDigit().foregroundStyle(.white.opacity(0.6))
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white)
    }
}

/// 从 12 点方向顺时针的实心扇形。
private struct SweepShape: Shape {
    var fraction: Double
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        var p = Path()
        guard fraction > 0.001 else { return p }
        p.move(to: c)
        p.addArc(center: c, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
        p.closeSubpath()
        return p
    }
}

// MARK: - 本次峰值 / 平均

/// 赛道样式两侧的峰值与平均车速（只统计行驶中，>3 km/h）。
final class SpeedStats {
    private(set) var peak: Double?
    private var sum = 0.0
    private var count = 0

    var average: Double? { count > 0 ? sum / Double(count) : nil }

    func add(_ kph: Double?) {
        guard let v = kph, v > 3 else { return }
        peak = max(peak ?? 0, v)
        sum += v
        count += 1
    }
}
