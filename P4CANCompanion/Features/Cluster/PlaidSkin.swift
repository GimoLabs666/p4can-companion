import SwiftUI

/// 「Plaid 弹射」：参考 Model S Plaid 车机弹射起步时的界面。
///
/// Plaid 的弹射体验分三段，这里一一对应：
/// 1. **准备（Launch Control Ready）**：D 挡静止时，深空背景上星点静止，中间显示
///    「LAUNCH READY」，左侧起步灯（Drag Strip 的 Christmas tree）三盏黄灯常亮
/// 2. **Going to Plaid**：起步瞬间黄灯按 0.4 s 间隔依次熄灭、绿灯亮起，星点被拉成从中心向外的
///    光线（曲速 / 超空间跃迁），加速度越大光线越长越密，画面被蓝白光晕包住
/// 3. **成绩**：跑完后光线收回，右侧保留 Drag Strip 式成绩卡：0–100 km/h、60 ft、330 ft、
///    1/8 mile、1/4 mile 用时与末速；左侧显示峰值 g
///
/// 曲速由加速度驱动（不是车速）：匀速时星空安静。前景用 Plaid 式纤细排版。
struct PlaidSkin: View {
    let ctx: ClusterSkinContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var field = Starfield()

    private let plaidBlue = Color(red: 0.55, green: 0.72, blue: 1)
    private let amber = Color(red: 1, green: 0.72, blue: 0.15)
    private let green = Color(red: 0.25, green: 0.95, blue: 0.45)

    var body: some View {
        ZStack {
            TimelineView(.animation(minimumInterval: ProcessInfo.processInfo.isLowPowerModeEnabled ? 1.0 / 30 : 1.0 / 60)) { tl in
                Canvas(opaque: true, rendersAsynchronously: true) { g, size in
                    field.step(to: tl.date, accelG: ctx.accelG, speedKph: ctx.speed, reduceMotion: reduceMotion)
                    field.draw(in: &g, size: size, center: center(in: size), reduceMotion: reduceMotion)
                }
            }
            .ignoresSafeArea()
            foreground.padding(.horizontal, ctx.inset)
        }
    }

    private func center(in size: CGSize) -> CGPoint {
        CGPoint(x: size.width / 2, y: size.height * (ctx.landscape ? 0.5 : 0.36))
    }

    /// 曲速程度（与 Starfield 同一换算），用于前景辉光。
    private var warp: Double { min(max((ctx.accelG - 0.15) / 0.65, 0), 1) }
    private var running: Bool { ctx.dragPhase == .running }
    private var staged: Bool { ctx.dragPhase == .staged }

    // MARK: - 前景

    private var foreground: some View {
        let short = min(ctx.size.width, ctx.size.height)
        let speedSize = ctx.landscape ? short * 0.34 : ctx.contentWidth * 0.34
        return VStack(spacing: 0) {
            Spacer(minLength: 44)
            if ctx.landscape {
                HStack(alignment: .center, spacing: 0) {
                    leftPanel.frame(width: ctx.contentWidth * 0.24, alignment: .leading)
                    Spacer(minLength: 0)
                    centerStack(speedSize: speedSize)
                    Spacer(minLength: 0)
                    rightPanel.frame(width: ctx.contentWidth * 0.24, alignment: .trailing)
                }
            } else {
                // 竖屏：车速在上，起步灯 / 成绩卡在下半屏，按屏高分布。
                centerStack(speedSize: speedSize)
                Spacer(minLength: 16)
                HStack(alignment: .top, spacing: 16) {
                    leftPanel
                    Spacer(minLength: 0)
                    rightPanel.frame(maxWidth: ctx.contentWidth * 0.52)
                }
            }
            Spacer(minLength: 16)
            bottomRow.padding(.bottom, 12)
        }
    }

    private func centerStack(speedSize: CGFloat) -> some View {
        VStack(spacing: speedSize * 0.04) {
            stateLabel
            Text(ctx.speedText)
                .font(.system(size: speedSize, weight: .thin))
                .monospacedDigit()
                .foregroundStyle(.white)
                .shadow(color: plaidBlue.opacity(0.25 + 0.6 * warp), radius: speedSize * (0.04 + 0.1 * warp))
                .lineLimit(1).minimumScaleFactor(0.5)
            HStack(spacing: 10) {
                Text("km/h").font(.system(size: max(14, speedSize * 0.12), weight: .light)).foregroundStyle(.white.opacity(0.6))
                SkinOriginBadge(origin: ctx.reading.speedKph.origin)
            }
            Text(running ? String(format: "%.2f s  ·  %.0f m", ctx.dragElapsed, ctx.dragDistance) : " ")
                .font(.system(size: 16, weight: .light).monospacedDigit())
                .foregroundStyle(plaidBlue)
                .padding(.top, 4)
        }
        .accessibilityElement(children: .combine)
    }

    /// 顶部状态字：准备 / GOING TO PLAID / 平时。
    @ViewBuilder private var stateLabel: some View {
        if running && (warp > 0.08 || ctx.dragElapsed < 1.5) {
            Text("GOING TO PLAID")
                .font(.system(size: 15, weight: .medium).width(.expanded))
                .kerning(4)
                .foregroundStyle(plaidBlue)
                .shadow(color: plaidBlue.opacity(0.8), radius: 6)
        } else if running {
            // 冲刺结束、继续计时到 1/4 mile。
            Text("DRAG RUN")
                .font(.system(size: 15, weight: .light).width(.expanded))
                .kerning(5)
                .foregroundStyle(plaidBlue.opacity(0.7))
        } else if staged {
            Text("LAUNCH READY")
                .font(.system(size: 15, weight: .medium).width(.expanded))
                .kerning(4)
                .foregroundStyle(green)
                .shadow(color: green.opacity(0.6), radius: 6)
        } else {
            Text("PLAID")
                .font(.system(size: 15, weight: .light).width(.expanded))
                .kerning(6)
                .foregroundStyle(.white.opacity(0.45))
        }
    }

    // MARK: - 左：起步灯

    private var leftPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("起步灯", "TREE"))
                .font(.system(size: 11, weight: .semibold).width(.expanded)).kerning(2)
                .foregroundStyle(.white.opacity(0.4))
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { i in lamp(amber, on: amberOn(i)) }
                    lamp(green, on: running)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(staged ? L10n.t("D 挡静止", "Staged in D")
                         : running ? L10n.t("计时中", "Timing")
                         : L10n.t("D 挡停稳即可准备", "Stop in D to stage"))
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.65))
                    SkinStat(title: L10n.t("加速度", "Accel"), value: String(format: "%.2f", max(0, ctx.accelG)), unit: "g",
                             valueColor: warp > 0.05 ? plaidBlue : .white, size: 22)
                    SkinStat(title: L10n.t("峰值", "Peak"), value: String(format: "%.2f", max(0, ctx.peakG)), unit: "g", size: 15)
                }
            }
        }
    }

    /// 准备时三盏黄灯全亮；起步后每 0.4 s 熄灭一盏（第一盏在 0.4 s 熄灭）。
    private func amberOn(_ i: Int) -> Bool {
        if staged { return true }
        guard running else { return false }
        return ctx.dragElapsed < 0.4 * Double(i + 1)
    }

    private func lamp(_ color: Color, on: Bool) -> some View {
        Circle()
            .fill(on ? color : color.opacity(0.12))
            .frame(width: 18, height: 18)
            .overlay(Circle().stroke(color.opacity(on ? 0.9 : 0.3), lineWidth: 1))
            .shadow(color: on ? color.opacity(0.9) : .clear, radius: 8)
            .animation(.easeOut(duration: 0.12), value: on)
    }

    // MARK: - 右：成绩卡

    private var rightPanel: some View {
        let r = ctx.dragCurrent ?? ctx.dragLast
        return VStack(alignment: .trailing, spacing: 7) {
            Text(running ? L10n.t("本次", "THIS RUN") : L10n.t("上次成绩", "LAST RUN"))
                .font(.system(size: 11, weight: .semibold).width(.expanded)).kerning(2)
                .foregroundStyle(.white.opacity(0.4))
            row("0–100 km/h", r?.t0to100, nil, highlight: true)
            row("60 ft", r?.t60ft, nil)
            row("330 ft", r?.t330ft, nil)
            row("1/8 mi", r?.t8th, r?.v8th)
            row("1/4 mi", r?.t4th, r?.v4th)
            Text(L10n.t("按车速估算，仅供娱乐", "Estimated from speed, for fun"))
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.3))
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ label: String, _ t: Double?, _ v: Double?, highlight: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                .fixedSize()
                .layoutPriority(1)
            Spacer(minLength: 4)
            Text(t.map { String(format: "%.2f s", $0) } ?? "--")
                .font(.system(size: highlight ? 18 : 15, weight: highlight ? .regular : .light).monospacedDigit())
                .foregroundStyle(t == nil ? .white.opacity(0.3) : (highlight ? plaidBlue : .white))
                .fixedSize()
                .layoutPriority(2)
            Text(v.map { String(format: "%.0f", $0) } ?? "")
                .font(.system(size: 11, weight: .light).monospacedDigit())
                .foregroundStyle(.white.opacity(0.45))
                .frame(width: 28, alignment: .trailing)
        }
        .lineLimit(1)
    }

    // MARK: - 底部

    private var bottomRow: some View {
        HStack(alignment: .lastTextBaseline) {
            HStack(spacing: 18) {
                SkinStat(title: L10n.t("电量", "Battery"), value: SkinText.pct(ctx.reading.socPct), unit: "%", size: 20)
                SkinStat(title: L10n.t("续航", "Range"), value: SkinText.km(ctx.reading.rangeKm), unit: "km", size: 20)
                if ctx.landscape {
                    SkinStat(title: L10n.t("电池温度", "Pack"), value: SkinText.temp(ctx.reading.packAvgC), unit: "°C", size: 20)
                }
            }
            Spacer()
            SkinGearRow(gear: ctx.reading.gear.value, fontSize: 22, active: .white)
            Spacer()
            HStack(spacing: 10) {
                chip("AP", ctx.reading.apActive.value)
                chip("NOA", ctx.reading.noaActive.value)
            }
        }
        .frame(maxWidth: ctx.landscape ? min(ctx.contentWidth, 900) : .infinity)
    }

    private func chip(_ title: String, _ on: Bool?) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(Capsule().stroke(on == true ? plaidBlue : .white.opacity(0.2)))
            .foregroundStyle(on == true ? plaidBlue : .white.opacity(0.5))
    }
}

// MARK: - 星空

/// 3D 星点：随机分布在视锥内，朝观察者移动；曲速时画成「较远位置 → 当前位置」的光线。
final class Starfield {
    private struct Star {
        var x: Double      // -1.6…1.6
        var y: Double      // -1…1
        var z: Double      // 深度，越小越近
    }

    private var stars: [Star] = []
    private var lastDate: Date?
    private var warp = 0.0          // 平滑后的曲速程度 0…1
    private var cruise = 0.0        // 平滑后的车速项
    private let zFar = 3.0
    private let zNear = 0.05

    init(count: Int = 420) {
        stars = (0..<count).map { _ in Self.spawn(z: .random(in: 0.05...3.0)) }
    }

    private static func spawn(z: Double) -> Star {
        var x = 0.0, y = 0.0
        repeat {
            x = .random(in: -1.6...1.6)
            y = .random(in: -1.0...1.0)
        } while x * x + y * y < 0.03
        return Star(x: x, y: y, z: z)
    }

    func step(to date: Date, accelG: Double, speedKph: Double, reduceMotion: Bool) {
        let dt = min(max(date.timeIntervalSince(lastDate ?? date), 0), 0.1)
        lastDate = date

        // 曲速跟加速度走：起得快（0.15 s），收得稍慢（0.6 s）。
        let target = reduceMotion ? 0 : min(max((accelG - 0.15) / 0.65, 0), 1)
        let tau = target > warp ? 0.15 : 0.6
        warp += (target - warp) * min(1, dt / tau)
        cruise += (min(speedKph, 200) / 200 - cruise) * min(1, dt / 0.5)

        let v = reduceMotion ? 0.04 : 0.08 + 0.42 * cruise + 5.5 * warp * warp
        for i in stars.indices {
            stars[i].z -= v * dt
            if stars[i].z < zNear { stars[i] = Self.spawn(z: zFar - .random(in: 0...0.3)) }
        }
    }

    func draw(in g: inout GraphicsContext, size: CGSize, center: CGPoint, reduceMotion: Bool) {
        let rect = CGRect(origin: .zero, size: size)
        g.fill(Path(rect), with: .color(Color(red: 0.0, green: 0.005, blue: 0.02)))
        let scale = max(size.width, size.height) * 0.5

        if warp > 0.02 {
            let r = scale * (0.25 + 0.5 * warp)
            g.fill(Path(rect), with: .radialGradient(
                Gradient(colors: [Color(red: 0.55, green: 0.7, blue: 1).opacity(0.28 * warp), .clear]),
                center: center, startRadius: 0, endRadius: r))
        }

        var lit = g
        lit.blendMode = .plusLighter
        // 读数区挖空：车速所在椭圆内不画光线，边缘由下面的暗区渐变柔化。
        let hole = CGRect(x: center.x - size.width * 0.2, y: center.y - size.height * 0.34,
                          width: size.width * 0.4, height: size.height * 0.68)
        var clip = Path(rect)
        clip.addEllipse(in: hole)
        lit.clip(to: clip, style: FillStyle(eoFill: true))

        let trail = 0.015 + 0.9 * warp * warp
        var bands = [Path(), Path(), Path()]
        var dots = [Path(), Path(), Path()]
        for s in stars {
            let f = 1 / s.z
            let p = CGPoint(x: center.x + s.x * scale * f, y: center.y + s.y * scale * f)
            guard rect.insetBy(dx: -40, dy: -40).contains(p) else { continue }
            let nearness = 1 - min(1, s.z / zFar)
            let band = nearness > 0.75 ? 2 : (nearness > 0.4 ? 1 : 0)
            if warp > 0.03 {
                let fz = 1 / (s.z + trail)
                let q = CGPoint(x: center.x + s.x * scale * fz, y: center.y + s.y * scale * fz)
                bands[band].move(to: q)
                bands[band].addLine(to: p)
            } else {
                let r = 0.5 + 1.6 * nearness
                dots[band].addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            }
        }
        let alphas = [0.35, 0.6, 0.95]
        let widths: [CGFloat] = [0.8, 1.2, 1.8]
        let streakColor = Color(red: 0.8, green: 0.88, blue: 1)
        for i in 0..<3 {
            if warp > 0.03 {
                let a = alphas[i] * (0.5 + 0.5 * warp)
                lit.stroke(bands[i], with: .color(Color(red: 0.45, green: 0.6, blue: 1).opacity(a * 0.35)),
                           style: StrokeStyle(lineWidth: widths[i] + 3, lineCap: .round))
                lit.stroke(bands[i], with: .color(streakColor.opacity(a)),
                           style: StrokeStyle(lineWidth: widths[i], lineCap: .round))
            } else {
                lit.fill(dots[i], with: .color(.white.opacity(alphas[i])))
            }
        }

        let core = max(size.width * 0.26, size.height * 0.45)
        g.fill(Path(rect), with: .radialGradient(
            Gradient(stops: [
                .init(color: .black.opacity(0.9), location: 0),
                .init(color: .black.opacity(0.6), location: 0.55),
                .init(color: .clear, location: 1),
            ]),
            center: center, startRadius: 0, endRadius: core))
        // 横屏时左右两侧（起步灯 / 成绩卡）压暗；上下（状态条 / 底部一行）压暗。
        if size.width > size.height {
            g.fill(Path(CGRect(x: 0, y: 0, width: size.width * 0.3, height: size.height)),
                   with: .linearGradient(Gradient(colors: [.black.opacity(0.75), .clear]),
                                         startPoint: .zero, endPoint: CGPoint(x: size.width * 0.3, y: 0)))
            g.fill(Path(CGRect(x: size.width * 0.7, y: 0, width: size.width * 0.3, height: size.height)),
                   with: .linearGradient(Gradient(colors: [.clear, .black.opacity(0.75)]),
                                         startPoint: CGPoint(x: size.width * 0.7, y: 0),
                                         endPoint: CGPoint(x: size.width, y: 0)))
        }
        g.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.16)),
               with: .linearGradient(Gradient(colors: [.black.opacity(0.85), .clear]),
                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height * 0.16)))
        g.fill(Path(CGRect(x: 0, y: size.height * 0.6, width: size.width, height: size.height * 0.4)),
               with: .linearGradient(Gradient(colors: [.clear, .black.opacity(0.88)]),
                                     startPoint: CGPoint(x: 0, y: size.height * 0.6),
                                     endPoint: CGPoint(x: 0, y: size.height)))
        if warp > 0.5 {
            g.fill(Path(rect), with: .radialGradient(
                Gradient(colors: [.clear, Color(red: 0.25, green: 0.4, blue: 1).opacity(0.25 * (warp - 0.5) * 2)]),
                center: center, startRadius: max(size.width, size.height) * 0.35,
                endRadius: max(size.width, size.height) * 0.75))
        }
    }
}
