#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
@preconcurrency import ActivityKit
#endif
import Foundation

#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)

/// 管理「灵动岛 / 锁屏」实时活动生命周期（iOS / iPadOS）。
///
/// 实时活动的生命周期长于 App 进程：App 被系统回收、手动划掉或覆盖安装后，
/// 上一个进程创建的活动仍留在锁屏。因此启动时先接管 `Activity.activities` 里已有的活动，
/// 多余的全部结束，保证同一时间只有一个；关闭时同样结束全部，而不只是本进程创建的那个。
///
/// 并发策略：ActivityKit 的 `Activity` 句柄不是 Sendable，整个控制器固定在主隔离域（`@MainActor`），
/// 句柄不跨隔离域传递。推送串行执行且只推最新状态：`activity.update` 会挂起，
/// 并发的多次推送可能乱序到达，让较旧的状态覆盖较新的状态。
@MainActor
final class LiveActivityController {

    static let shared = LiveActivityController()

    private var current: Activity<CanActivityAttributes>?
    /// 正在启动：并发的两次启动会各自请求一个活动，后到的直接返回。
    private var starting = false
    /// 每次 `end()` 加一：启动过程中被关闭时，启动完成后要把刚建好的活动结束掉。
    private var endGeneration = 0
    /// 等待推送的最新状态；推送任务每轮取走一次，期间到达的新状态只保留最后一个。
    private var pendingState: CanActivityAttributes.ContentState?
    /// 最近一次要求推送的状态，活动从 pending 转 active 时补推用。
    private var latestState: CanActivityAttributes.ContentState?
    private var pushTask: Task<Void, Never>?

    private var pushCount = 0
    private var lastPushAt: Date?

    /// 以系统状态为准：用户在锁屏划掉或系统结束后，句柄还在但已不再显示。
    /// `.stale`（后台挂起超过陈旧时间）与 `.pending`（iOS 26 起刚请求、尚未上屏）仍可更新。
    var isActive: Bool {
        guard let current else { return false }
        return Self.isShowing(current)
    }

    var isSupported: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// 维护页显示：当前活动状态、累计推送次数与上次推送时间。
    var diagnostics: (state: String, pushes: Int, lastPush: Date?) {
        let state: String
        switch current?.activityState {
        case .active?: state = "active"
        case .stale?: state = "stale"
        case .ended?: state = "ended"
        case .dismissed?: state = "dismissed"
        case nil: state = "none"
        default: state = "pending"
        }
        return (state, pushCount, lastPushAt)
    }

    /// - Returns: 是否有活动在显示（接管已有的或新建成功；系统关闭实时活动、达到上限时为 false）。
    @discardableResult
    func start(deviceName: String, state: CanActivityAttributes.ContentState) async -> Bool {
        guard !starting else { return isActive }
        starting = true
        defer { starting = false }
        let generation = endGeneration
        let shown = await startInternal(deviceName: deviceName, state: state)
        guard generation == endGeneration else {
            await endAll()
            return false
        }
        return shown
    }

    /// 推送一帧。调用方负责节流；这里保证串行、按到达顺序只推最新状态。
    func update(state: CanActivityAttributes.ContentState) {
        pendingState = state
        latestState = state
        guard pushTask == nil else { return }
        pushTask = Task { [weak self] in
            while let self, let state = self.pendingState {
                self.pendingState = nil
                guard let activity = self.current, Self.isShowing(activity) else { continue }
                await activity.update(Self.content(state))
                self.pushCount += 1
                self.lastPushAt = Date()
                #if DEBUG
                NSLog("[P4LA] updated state=%@ gear=%@ buses=%d",
                      String(describing: activity.activityState), state.gear, state.buses.count)
                #endif
            }
            self?.pushTask = nil
        }
    }

    func end() {
        endGeneration += 1
        pendingState = nil
        latestState = nil
        Task { await self.endAll() }
    }

    // MARK: - 内部

    private static func isShowing(_ activity: Activity<CanActivityAttributes>) -> Bool {
        switch activity.activityState {
        case .ended, .dismissed: return false
        default: return true
        }
    }

    private static func content(_ state: CanActivityAttributes.ContentState) -> ActivityContent<CanActivityAttributes.ContentState> {
        // 5 分钟没有新数据就提示陈旧（数据每 0.25–1 s 刷新一次）。
        ActivityContent(state: state, staleDate: Date().addingTimeInterval(5 * 60), relevanceScore: 100)
    }

    private func startInternal(
        deviceName: String,
        state: CanActivityAttributes.ContentState
    ) async -> Bool {
        guard isSupported else {
            await endAll()
            return false
        }
        let existing = Activity<CanActivityAttributes>.activities
        // 优先沿用本进程的句柄，其次接管上一个进程留下的同一设备活动。
        let reusable = ([current].compactMap { $0 } + existing).first { activity in
            Self.isShowing(activity) && activity.attributes.deviceName == deviceName
        }
        #if DEBUG
        NSLog("[P4LA] start existing=%d reuse=%d", existing.count, reusable == nil ? 0 : 1)
        #endif
        for activity in existing where activity.id != reusable?.id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        if let reusable {
            current = reusable
            update(state: state)
            return true
        }
        do {
            let activity = try Activity.request(
                attributes: CanActivityAttributes(deviceName: deviceName),
                content: Self.content(state),
                pushType: nil
            )
            current = activity
            latestState = state
            pushCount += 1
            lastPushAt = Date()
            #if DEBUG
            NSLog("[P4LA] requested id=%@ state=%@", activity.id, String(describing: activity.activityState))
            #endif
            if activity.activityState != .active {
                Task { [weak self] in await self?.pushWhenActive(activity, initial: state) }
            }
            return true
        } catch {
            current = nil
            #if DEBUG
            NSLog("[P4LA] request failed %@", String(describing: error))
            #endif
            return false
        }
    }

    /// iOS 26 起活动先进入 pending，pending 期间推的内容系统会丢掉。
    /// 等活动转为 active 后再推一帧：期间有新状态就推新状态，否则重推创建时的状态。
    private func pushWhenActive(_ activity: Activity<CanActivityAttributes>, initial: CanActivityAttributes.ContentState) async {
        let requested = activity.activityState
        if requested != .active {
            // 只等离开请求时的状态（pending）；订阅前已转为 active 的情况由上面的判断覆盖。
            for await state in activity.activityStateUpdates where state != requested {
                break
            }
        }
        guard current?.id == activity.id, activity.activityState == .active else { return }
        update(state: latestState ?? initial)
    }

    /// 结束本 App 的全部实时活动（包括之前进程遗留的）。
    private func endAll() async {
        current = nil
        for activity in Activity<CanActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}

#else

/// Mac Catalyst 版：ActivityKit 不可用（Mac 没有灵动岛/锁屏实时活动），
/// 保留完全相同的 API 以便上层代码无需分支，`isSupported` 恒为 false，
/// 设置页会自动隐藏「锁屏与灵动岛」开关。
@MainActor
final class LiveActivityController {

    static let shared = LiveActivityController()

    var isActive: Bool { false }
    var isSupported: Bool { false }
    var diagnostics: (state: String, pushes: Int, lastPush: Date?) { ("none", 0, nil) }

    @discardableResult
    func start(deviceName: String, state: CanActivityAttributes.ContentState) async -> Bool { false }
    func update(state: CanActivityAttributes.ContentState) {}
    func end() {}
}

#endif
