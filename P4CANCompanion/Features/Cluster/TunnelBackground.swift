import SwiftUI

/// 仪表台背景：「时空隧道」。
///
/// 一条三角形截面的激光网格隧道向画面中心（消失点）延伸：
/// - 每一圈三角环按透视投影，越远越小越暗；三条边各细分成几段，相邻两圈之间连纵线和斜线，墙面形成三角网格
/// - 网格朝观察者持续流动，流速跟车速走（静止时仍缓慢漂移）；位移按时间积分，车速变化时不会跳
/// - 每段线画三遍（宽淡 → 中 → 细亮），叠加混合，形成发光边缘
/// - 弹射起步（加速度大）时：流速加倍、视野向前一冲、颜色偏白、光脉冲从远处扫过、速度光线变多变长
/// - 中心留一块暗区，车速数字落在隧道尽头的暗处，始终清楚
///
/// 低干扰：整体亮度压低；「减弱动态效果」时只保留缓慢漂移，不画脉冲和光线；低电量模式降到 30 帧。
struct TunnelBackground: View {
    /// 车速（km/h）；nil 视为静止。
    var speedKph: Double?
    /// 弹射强度 0…1（由外部按加速度算好）。
    var launch: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var state = TunnelState()

    var body: some View {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        TimelineView(.animation(minimumInterval: lowPower ? 1.0 / 30 : 1.0 / 60, paused: false)) { timeline in
            Canvas(opaque: true, rendersAsynchronously: true) { context, size in
                state.step(to: timeline.date, speedKph: speedKph ?? 0, launch: launch, reduceMotion: reduceMotion)
                state.draw(in: &context, size: size, reduceMotion: reduceMotion)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

// MARK: - 状态与绘制

/// 隧道的运动状态。引用类型：在 Canvas 闭包里逐帧推进，不触发 SwiftUI 重新计算。
final class TunnelState {
    // 几何
    private let ringCount = 14
    private let spacing = 0.55          // 相邻两圈的深度间隔
    private let zNear = 0.32
    private let subdivisions = 4        // 每条边细分段数
    // 三角形截面（顶点朝上，宽大于高，近似赛博皮卡的硬朗轮廓）
    private let triangle: [CGPoint] = [
        CGPoint(x: 0, y: -1.0),
        CGPoint(x: 1.18, y: 0.72),
        CGPoint(x: -1.18, y: 0.72),
    ]

    // 运动
    private var lastDate: Date?
    private var offset = 0.0            // 累计流动距离
    private var shownSpeed = 0.0        // 平滑后的车速（数据 4 Hz，画面 60 Hz）
    private var energy = 0.0            // 平滑后的弹射强度
    private var time = 0.0
    private var pulses: [Double] = []   // 正在扫过的光脉冲深度
    private var nextIdlePulse = 2.5
    private var lastLaunchTrigger = -10.0
    private var streaks: [Streak] = []

    private struct Streak {
        var angle: Double
        var radius: Double
        var z: Double
        var seed: Double
    }

    private var range: Double { Double(ringCount) * spacing }
    private var zFar: Double { zNear + range }

    init() {
        var rng = SystemRandomNumberGenerator()
        streaks = (0..<90).map { _ in
            Streak(angle: .random(in: 0..<(2 * .pi), using: &rng),
                   radius: .random(in: 0.35...1.25, using: &rng),
                   z: .random(in: 0.3...8, using: &rng),
                   seed: .random(in: 0...1, using: &rng))
        }
    }

    func step(to date: Date, speedKph: Double, launch: Double, reduceMotion: Bool) {
        let dt = min(max(date.timeIntervalSince(lastDate ?? date), 0), 0.1)
        lastDate = date
        time += dt

        // 平滑：车速 0.25 s 跟上，弹射强度起得快、落得慢。
        shownSpeed += (max(0, speedKph) - shownSpeed) * min(1, dt / 0.25)
        let target = reduceMotion ? 0 : min(max(launch, 0), 1)
        let rate = target > energy ? 0.12 : 0.9
        energy += (target - energy) * min(1, dt / rate)

        // 流速：静止 0.18 单位/秒，100 km/h 约 2.6，弹射时最多再翻 1.8 倍。
        let base = reduceMotion ? 0.12 : 0.18 + shownSpeed / 100 * 2.4
        offset += base * (1 + 1.8 * energy) * dt

        guard !reduceMotion else { pulses.removeAll(); return }

        // 光脉冲：从远处向观察者扫过，速度比网格快。
        pulses = pulses.map { $0 - (3.2 + 4 * energy) * dt }.filter { $0 > zNear * 0.6 }
        if energy > 0.45, time - lastLaunchTrigger > 0.9 {
            lastLaunchTrigger = time
            pulses.append(zFar)
        }
        nextIdlePulse -= dt
        if nextIdlePulse <= 0 {
            pulses.append(zFar)
            nextIdlePulse = shownSpeed > 5 ? 2.2 : 4.5
        }

        // 速度光线：朝观察者飞，越过镜头后回到远处。
        let streakSpeed = 0.6 + shownSpeed / 100 * 5 + 6 * energy
        for i in streaks.indices {
            streaks[i].z -= streakSpeed * dt
            if streaks[i].z < 0.2 {
                streaks[i].z += 7.6
                streaks[i].angle = Double.random(in: 0..<(2 * .pi))
            }
        }
    }

    func draw(in context: inout GraphicsContext, size: CGSize, reduceMotion: Bool) {
        let rect = CGRect(origin: .zero, size: size)
        context.fill(Path(rect), with: .color(Color(red: 0.01, green: 0.015, blue: 0.025)))

        let center = CGPoint(x: size.width / 2, y: size.height * 0.5)
        // 视野：弹射时向前一冲（放大约 9%），平时随脉冲轻微呼吸。
        let breathe = reduceMotion ? 0 : 0.012 * sin(time * 1.6)
        let scale = max(size.width, size.height) * 0.42 * (1 + 0.09 * energy + breathe)

        func project(_ p: CGPoint, z: Double) -> CGPoint {
            let f = 1 / z
            return CGPoint(x: center.x + p.x * scale * f, y: center.y + p.y * scale * f)
        }

        // 网格颜色：青色激光，弹射时偏白。
        let laser = Color(red: 0.10 + 0.22 * energy, green: 0.78 + 0.12 * energy, blue: 1.0)
        // 整体压暗：叠加混合下线条交叉处会自己变亮，单根线不需要很亮。
        let brightness = 0.32 + 0.30 * energy

        var g = context
        g.blendMode = .plusLighter

        // 截面周长上的细分点（单位坐标）。
        var perimeter: [CGPoint] = []
        for e in 0..<3 {
            let a = triangle[e], b = triangle[(e + 1) % 3]
            for s in 0..<subdivisions {
                let t = CGFloat(s) / CGFloat(subdivisions)
                perimeter.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        let n = perimeter.count

        // 各圈的深度（由近到远排序）。
        let phase = offset.truncatingRemainder(dividingBy: spacing)
        let depths = (0..<ringCount).map { zNear + Double($0) * spacing + (spacing - phase) }
            .sorted()

        func alpha(_ z: Double) -> Double {
            let far = 1 - smoothstep((z - zNear) / range * 1.05)        // 远处淡出
            let near = smoothstep((z - zNear * 1.1) / (zNear * 2.2))    // 近处提前淡出：大圈不压在读数上
            return max(0, far * near)
        }

        // 墙面网格：每两圈之间的纵线 + 斜线。
        for k in 0..<(depths.count - 1) {
            let z0 = depths[k], z1 = depths[k + 1]
            let a0 = alpha(z0), a1 = alpha(z1)
            let a = (a0 + a1) / 2 * brightness
            guard a > 0.01 else { continue }
            var longitudinal = Path()
            var diagonal = Path()
            for m in 0..<n {
                let p0 = project(perimeter[m], z: z0)
                let p1 = project(perimeter[m], z: z1)
                longitudinal.move(to: p0); longitudinal.addLine(to: p1)
                let q1 = project(perimeter[(m + 1) % n], z: z1)
                diagonal.move(to: p0); diagonal.addLine(to: q1)
            }
            glow(&g, longitudinal, color: laser, alpha: a * 0.7, width: 0.9)
            glow(&g, diagonal, color: laser, alpha: a * 0.32, width: 0.7)
        }

        // 三角环：近处的环更亮、更粗。
        for z in depths {
            let a = alpha(z) * brightness
            guard a > 0.01 else { continue }
            var ring = Path()
            ring.addLines(triangle.map { project($0, z: z) })
            ring.closeSubpath()
            let width = 0.9 + 1.1 * (1 - min(1, (z - zNear) / range))
            glow(&g, ring, color: laser, alpha: a, width: width)
        }

        // 光脉冲：一圈白亮的环从远处扫过来。
        for z in pulses {
            let a = alpha(z) * (0.55 + 0.45 * energy)
            guard a > 0.01 else { continue }
            var ring = Path()
            ring.addLines(triangle.map { project($0, z: z) })
            ring.closeSubpath()
            glow(&g, ring, color: Color(red: 0.55, green: 0.95, blue: 1), alpha: a * 0.8, width: 1.8, spread: 7)
        }

        // 速度光线：沿径向拉长的细线，车速越快越多越长。
        if !reduceMotion {
            let visible = Int(Double(streaks.count) * min(1, 0.15 + shownSpeed / 120 + energy))
            let length = 0.2 + shownSpeed / 100 * 0.6 + 0.9 * energy
            var lines = Path()
            for s in streaks.prefix(visible) {
                let dir = CGPoint(x: cos(s.angle) * s.radius, y: sin(s.angle) * s.radius)
                let head = project(dir, z: s.z)
                let tail = project(dir, z: s.z + length)
                guard s.z > zNear * 1.6, alpha(s.z) > 0.05 else { continue }
                lines.move(to: tail); lines.addLine(to: head)
            }
            glow(&g, lines, color: Color(red: 0.45, green: 0.88, blue: 1), alpha: 0.12 + 0.30 * energy, width: 0.8, spread: 3)
        }

        // 中心暗区：消失点附近压暗，车速数字落在这里。
        let core = min(size.width, size.height)
        context.fill(Path(rect), with: .radialGradient(
            Gradient(stops: [
                .init(color: .black.opacity(0.92), location: 0),
                .init(color: .black.opacity(0.75), location: 0.35),
                .init(color: .black.opacity(0), location: 1),
            ]),
            center: center, startRadius: 0, endRadius: core * 0.55))
        // 四周压暗，让视线集中在中间。
        context.fill(Path(rect), with: .radialGradient(
            Gradient(colors: [.clear, .black.opacity(0.55)]),
            center: center, startRadius: max(size.width, size.height) * 0.35,
            endRadius: max(size.width, size.height) * 0.8))
    }

    /// 发光线条：宽淡 + 中 + 细亮三遍叠加。
    private func glow(_ g: inout GraphicsContext, _ path: Path, color: Color, alpha: Double, width: CGFloat, spread: CGFloat = 5) {
        g.stroke(path, with: .color(color.opacity(alpha * 0.10)), style: StrokeStyle(lineWidth: width + spread, lineCap: .round))
        g.stroke(path, with: .color(color.opacity(alpha * 0.28)), style: StrokeStyle(lineWidth: width + spread * 0.4, lineCap: .round))
        g.stroke(path, with: .color(color.opacity(alpha * 0.9)), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }

    private func smoothstep(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

// MARK: - 弹射检测

/// 按车速变化估算加速度，给出弹射强度与 0–100 km/h 成绩。
/// 只看车速本身：0.3 g 以下为 0，0.6 g 以上为 1（1 g ≈ 35.3 km/h 每秒）。
final class LaunchMeter {
    private(set) var intensity = 0.0
    /// 平滑后的纵向加速度（g，减速为负）。
    var g: Double { accel / 35.3 }
    /// 本次打开以来的最大加速度（g）。
    private(set) var peakG = 0.0
    /// 最近一次 0–100 km/h 用时（秒），显示 10 秒后清掉。
    private(set) var lastZeroToHundred: Double?
    private var lastResultAt: Date?

    private var lastSpeed: Double?
    private var lastAt: Date?
    private var accel = 0.0          // km/h 每秒，平滑后
    private var runStart: Date?

    func update(speedKph: Double?, at now: Date) {
        if let at = lastResultAt, now.timeIntervalSince(at) > 10 { lastZeroToHundred = nil; lastResultAt = nil }
        guard let v = speedKph else { lastSpeed = nil; lastAt = nil; intensity = 0; runStart = nil; return }
        defer { lastSpeed = v; lastAt = now }
        guard let v0 = lastSpeed, let t0 = lastAt else { return }
        let dt = now.timeIntervalSince(t0)
        guard dt > 0.05, dt < 2 else { return }
        let a = (v - v0) / dt
        accel += (a - accel) * min(1, dt / 0.35)
        let g = accel / 35.3
        intensity = min(max((g - 0.3) / 0.3, 0), 1)
        peakG = max(peakG, g)

        // 0–100：从静止起步开始计时，到 100 km/h 停表；中途减速则作废。
        if v0 < 1, v >= 1 { runStart = t0 }
        if let start = runStart {
            if v >= 100 {
                lastZeroToHundred = now.timeIntervalSince(start)
                lastResultAt = now
                runStart = nil
            } else if a < -5 || now.timeIntervalSince(start) > 20 {
                runStart = nil
            }
        }
    }
}
