import Foundation
import Observation

/// 全局应用状态：设备连接、分组快照轮询、命令执行与结果提示。
///
/// 数据策略（与固件网页完全同源）：
/// - 主数据源 `GET /api/snapshot?groups=home-fast[&slow=1]`，返回 `{fast:{nag,blink,summon,cantraffic,r79}, slow:{...}}`；
/// - 车型能力 `GET /api/profile/status`、功能闸门 `GET /api/features/status` 每 4 拍刷新；
/// - S3XY / OTA / Wi-Fi / 系统统计同频慢刷；
/// - 全部写操作用 query 参数 POST（与网页 `post(url?k=v)` 一致）；
/// - 客户端禁用 HTTP 缓存并发送 no-cache。
///
/// 使用 Observation 按属性追踪：视图只在自己读到的属性变化时重绘。
/// 轮询每拍都会回写的字段经 `setIfChanged` 赋值，值相同不发通知，避免滚动时整页重算。
@MainActor
@Observable
final class AppEnvironment {
    /// TSL9 蓝牙模块会话（只读）。与 HTTP 设备互不影响。
    let tsl9 = TSL9Device()


    enum Phase: Equatable {
        case idle
        case connecting
        case online
        case offline(reason: String)
    }

    // MARK: - 连接状态

    private(set) var phase: Phase = .idle
    private(set) var lastUpdated: Date?
    private(set) var host: String
    private(set) var isBusy = false
    private(set) var otaUploading = false
    /// OTA 上传阶段：上传 → 等待设备重启确认 → 完成 / 失败。
    enum OTAUploadPhase: Equatable {
        case idle
        case uploading
        case verifying
        case done
        case failed
    }
    private(set) var otaUploadPhase: OTAUploadPhase = .idle
    /// 已发送 / 总字节（UI 进度条）。
    private(set) var otaUploadSent = 0
    private(set) var otaUploadTotal = 0
    var toast: P4Toast?

    // MARK: - 离线缓存

    /// 当前展示的是否为磁盘缓存（连不上设备时读上一次成功的数据）。
    private(set) var isShowingCachedData = false
    /// 缓存写入时间（用于界面上的「数据时间」）。
    private(set) var cachedAt: Date?

    /// 是否有任何可渲染的数据（实时或缓存），用于决定首页显示真实内容还是「等待设备」。
    var hasRenderableData: Bool {
        !fastGroups.isEmpty || !slowGroups.isEmpty
            || profileStatus != nil || !mergedStats.isEmpty
    }


    // MARK: - 快照分组（网页同源）

    /// `snapshot?groups=home-fast` 的 `fast` 对象
    private(set) var fastGroups: [String: P4JSON] = [:]
    /// 附带 `&slow=1` 时的 `slow` 对象
    private(set) var slowGroups: [String: P4JSON] = [:]

    // MARK: - 慢变端点

    private(set) var profileStatus: P4JSON?
    private(set) var featuresStatus: P4JSON?
    private(set) var wifiStatus: P4JSON?
    private(set) var otaStatus: P4JSON?
    private(set) var systemStats: P4JSON?
    private(set) var s3xyStats: P4JSON?
    private(set) var dasStats: P4JSON?
    /// 完整 NAG 配置（含 enabled / method / mode），用于首页快捷开关。
    private(set) var nagConfig: P4JSON?
    /// 固件是否提供前后爆闪接口（v3.35.2 官方固件已移除这两个端点）。
    /// nil = 尚未探测或离线不确定；false 时功能列表隐藏两个灯光入口。
    private(set) var strobeSupported: Bool?
    /// 固件是否带 v3.35.2 新功能（预热 / FSD / Service Mode / SmartShift / R79 时序）。
    /// nil = 尚未探测；只有确认存在时才展示这些入口，避免在 v3.29.3 上留下死模块。
    private(set) var newFeaturesSupported: Bool?
    /// 固件是否带 v3.35.3 的 Lighting Features（AP 强制远光 / 动态刹车灯）。
    private(set) var lightingSupported: Bool?
    /// 固件是否是 baicyber/P4can-No-Reboot 分支（带 `/api/feifan/*`）。
    /// 这一系的 TLSSC 免重启开关在 `/api/feifan/config?id=eapNr`，不在 service-mode 下。
    private(set) var feifanSupported: Bool?
    /// 单个接口是否存在。以前用预热接口代表整组 v3.35.2 功能，但 baicyber v3.29.3 分支
    /// 有预热、SmartShift、CAN GPIO，却没有 FSD、R79 计时和维护模式：整组判定会留下点进去全是 404 的入口。
    private(set) var smartShiftSupported: Bool?
    private(set) var fsdSupported: Bool?
    private(set) var r79TimingSupported: Bool?
    private(set) var serviceModeSupported: Bool?
    /// 固件是否带 v3.35.6 功能（Developer Test / 召唤版本）。
    private(set) var v356Supported: Bool?
    /// 固件是否支持网页语言切换（3.35.5 起；3.35.8 仍保留，独立探测）。
    private(set) var dashboardLanguageSupported: Bool?
    /// 当前设备家族（P4-CAN / T2CAN）；由 system/stats 的字段结构判断。
    private(set) var deviceFamily: DeviceFamily = .unknown
    /// 设备显示名，用于界面上的「重启 P4-CAN / T2CAN」等文案。
    var deviceName: String { deviceFamily.displayName }
    /// 各能力探测接口上次得到明确结果的时间，见 `probeCapability`。
    @ObservationIgnored private var lastProbeAt: [String: Date] = [:]

    /// 三路 CAN 总线（CAN 1 BODY / CAN 2 CHASSIS / CAN 3 PARTY）。
    private(set) var canBuses: [CanBusSnapshot] = []
    /// 全部字段扁平合并（供通用键值展示与搜索）。
    private(set) var mergedStats: [String: P4JSON] = [:]
    /// 扭矩趋势采样（Swift Charts 使用，180 s 时间窗，最多 1 s 一点）。
    private(set) var trendSamples: [TrendSample] = []
    /// 是否开启锁屏 / 灵动岛实时活动（持久化）。
    private(set) var liveActivityEnabled = false
    /// 蓝牙标签是否显示：与网页一致，由固件 S3XY 功能闸门决定（功能页的 S3XY 开关）。
    /// 「蓝牙」标签是否显示：与 BLE 总开关解耦。
    /// 开关关闭只影响连接，不应把唯一的重开入口一起删掉。
    private(set) var showsS3XYTab = UserDefaults.standard.bool(forKey: "p4can.tab.s3xy")

    var isS3XYEnabled: Bool {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["P4CAN_BT_TAB"] {
            return raw == "1"
        }
        #endif
        return featuresStatus?["s3xy"]?.boolValue ?? false
    }
    /// 根控制器注入：标签显隐变化时重建标签栏（避免 Combine 跨隔离域捕获）。
    @ObservationIgnored var onBluetoothTabVisibilityChange: (@MainActor () -> Void)?
    /// 语言变化时刷新标签栏标题等 VC 级文案。
    @ObservationIgnored var onLanguageChange: (@MainActor () -> Void)?
    /// 语言（持久化；system = 跟随系统）
    private(set) var language: AppLanguage = .system
    /// 界面外观（持久化；与网页 Settings → Appearance 一致）
    private(set) var appearance: AppAppearance = .system
    /// 主页刷新间隔（毫秒，250 / 500 / 1000；与网页 Settings → Data Refresh Interval 一致）
    private(set) var pollIntervalMs: Int = 500
    /// 根窗口注入：外观变化时同步 overrideUserInterfaceStyle（含 UIKit 侧页面）。
    @ObservationIgnored var onAppearanceChange: (@MainActor () -> Void)?
    @ObservationIgnored private var lastS3XYVisible = false

    private static let appearanceDefaultsKey = "p4can.appearance"
    private static let pollIntervalDefaultsKey = "p4can.poll.ms"
    static let pollIntervalOptions = [250, 500, 1000]

    struct TrendSample: Identifiable, Sendable {
        let id = UUID()
        let date: Date
        let torqueNm: Double
    }

    // MARK: - 数据浏览

    private(set) var endpointPayloads: [String: P4JSON] = [:]
    /// 「全部数据」批量扫描的失败原因；页面轮询的失败记在各自的端点槽位里。
    private(set) var endpointErrors: [String: String] = [:]
    private(set) var endpointsUpdatedAt: Date?
    private(set) var isScanningEndpoints = false

    // MARK: - 端点级共享快照

    /// 单个端点的共享状态：每个路径一个可观察对象。
    ///
    /// 页面只在自己读取的端点变化时重绘；详情页每 0.5–1 s 轮询自己的端点时，
    /// 不会牵连蓝牙页、诊断页等读取其它端点的页面。
    @MainActor
    @Observable
    final class EndpointSlot {
        fileprivate(set) var value: P4JSON?
        fileprivate(set) var fetchedAt: Date?
        fileprivate(set) var error: String?

        fileprivate func clear() {
            value = nil
            fetchedAt = nil
            error = nil
        }
    }

    /// 页面共用的端点数据：同一路径只保留最新一次成功回包与时间戳。
    ///
    /// 以前详情页、灯光两页、功能列表各自持有 `stats` 并各自轮询同一端点，
    /// 同一份数据有多个真相源：A 页写入成功后 B 页要等下一拍，离线时各页新旧不一。
    /// 现在统一走这里，页面只读，不再自己存。
    @ObservationIgnored private var endpointSlots: [String: EndpointSlot] = [:]
    /// 同一路径正在请求中：并发调用复用这次请求，避免多页同时挂载时重复打设备。
    @ObservationIgnored private var endpointInFlight: Set<String> = []

    private func endpointSlot(_ path: String) -> EndpointSlot {
        if let slot = endpointSlots[path] { return slot }
        let slot = EndpointSlot()
        endpointSlots[path] = slot
        return slot
    }

    /// 端点最新一次成功回包（nil = 从未成功）。
    func endpointValue(_ path: String) -> P4JSON? { endpointSlot(path).value }

    /// 端点数据年龄（秒）；nil 表示从未成功。
    func endpointAge(_ path: String) -> TimeInterval? {
        guard let at = endpointSlot(path).fetchedAt else { return nil }
        return Date().timeIntervalSince(at)
    }

    /// 端点最近一次失败原因（成功后清除）。
    func endpointError(_ path: String) -> String? { endpointSlot(path).error }

    /// 写入共享缓存（写接口的回包本身就是最新状态，直接落进来，
    /// 其它页面下一拍就能看到，不必等各自轮询）。
    func storeEndpoint(_ path: String, _ value: P4JSON, at date: Date = Date()) {
        let slot = endpointSlot(path)
        if slot.value != value { slot.value = value }
        slot.fetchedAt = date
        if slot.error != nil { slot.error = nil }
    }

    /// 读取一个端点；`maxAge` 内的缓存直接复用。
    ///
    /// - `maxAge > 0`：节流（如功能列表 4 s 慢轮询，灯光页 800 ms 高频轮询共用一份数据）；
    /// - 同一路径已有请求在飞：不重复发，直接返回当前缓存，等下一拍再取。
    @discardableResult
    func refreshEndpoint(_ path: String, maxAge: TimeInterval = 0) async -> P4JSON? {
        let slot = endpointSlot(path)
        if maxAge > 0, let at = slot.fetchedAt,
           Date().timeIntervalSince(at) <= maxAge {
            return slot.value
        }
        guard !endpointInFlight.contains(path) else { return slot.value }
        endpointInFlight.insert(path)
        let currentClient = client
        defer { if isCurrent(currentClient) { endpointInFlight.remove(path) } }
        do {
            let value = try await currentClient.get(path)
            guard isCurrent(currentClient) else { return nil }
            storeEndpoint(path, value)
            return value
        } catch {
            guard isCurrent(currentClient) else { return nil }
            let message = AppEnvironment.friendly(error)
            if slot.error != message { slot.error = message }
            return nil
        }
    }

    /// 请求发出后设备地址可能已切换：旧地址的迟到回包不能写进新设备的状态。
    private func isCurrent(_ requestClient: P4APIClient) -> Bool {
        requestClient === client
    }

    /// 是否处于独占操作（OTA / 批量扫描）——页面级轮询应据此暂停。
    var isPollingPaused: Bool { exclusiveOperationDepth > 0 }

    static let browseEndpoints: [String] = [
        "/api/snapshot?groups=home-fast&slow=1",
        "/api/snapshot?groups=lab",
        "/api/snapshot?groups=settings",
        P4Route.systemStats,
        P4Route.profileStatus,
        P4Route.featuresStatus,
        P4Route.dasStats,
        P4Route.nagConfig,
        P4Route.nagStats,
        P4Route.nagHProfileStats,
        P4Route.ulcStats,
        P4Route.alcStats,
        P4Route.summonStats,
        P4Route.summonHeartbeatStats,
        P4Route.dmsStats,
        P4Route.dmsConfig,
        P4Route.s3xyStats,
        P4Route.blinkAStats,
        P4Route.visionControlStats,
        P4Route.countryStats,
        P4Route.isaSuppressionConfig,
        P4Route.r79Stats,
        P4Route.r79APControlStats,
        P4Route.pedalMapStats,
        P4Route.continuousAPConfig,
        P4Route.researchCaptureStats,
        P4Route.driverWindowStats,
        P4Route.wifiStatus,
        P4Route.otaStatus,
        // 灯光爆闪：这两条原先没进浏览清单，现场排查时搜不到 beam/held 等字段
        P4Route.headlightStrobeStats,
        P4Route.rearFogStrobeStats,
    ]

    /// 离线时放慢重试；在线间隔由用户设置（默认 500 ms，与网页一致）。
    private var onlineInterval: Duration { .milliseconds(pollIntervalMs) }
    @ObservationIgnored private var offlineInterval: Duration = .seconds(5)

    private static let hostDefaultsKey = "p4can.device.host"
    private static let liveActivityDefaultsKey = "p4can.liveactivity.enabled"
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    private var client: P4APIClient
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var lastLiveActivityAttempt: Date?
    /// 连续离线起点：超过 1 分钟就结束实时活动，避免锁屏长期显示旧状态。
    @ObservationIgnored private var liveActivityOfflineSince: Date?
    /// 上次推送给实时活动的状态：相同则不再调用 `Activity.update`。
    @ObservationIgnored private var lastLiveActivityState: CanActivityAttributes.ContentState?
    /// 上次计算收帧速率时的各总线收帧计数与时间。
    @ObservationIgnored private var lastRxSample: (at: Date, counts: [Int: Int64])?
    @ObservationIgnored private var lastRxRates: [Int: Int] = [:]
    /// 上次真正推送给实时活动的时间（数值类字段节流用）。
    @ObservationIgnored private var lastLiveActivityPushAt: Date?
    /// 上次写缓存的时间（节流用）。
    @ObservationIgnored private var lastCacheWriteAt: Date?
    /// 上次写入包含的端点数量（新端点出现时立刻补写）。
    @ObservationIgnored private var lastCachedEntryCount = 0
    /// >0 时暂停后台轮询（OTA 上传/等待重启期间），避免和单线程的固件 WebServer 抢连接。
    private var exclusiveOperationDepth = 0

    /// 当前可缓存的端点数量。
    private var cacheEntryCount: Int {
        var count = 0
        if !fastGroups.isEmpty { count += 1 }
        if !slowGroups.isEmpty { count += 1 }
        if profileStatus != nil { count += 1 }
        if featuresStatus != nil { count += 1 }
        if systemStats != nil { count += 1 }
        if dasStats != nil { count += 1 }
        if s3xyStats != nil { count += 1 }
        if wifiStatus != nil { count += 1 }
        if otaStatus != nil { count += 1 }
        if nagConfig != nil { count += 1 }
        return count
    }
    private let liveActivity = LiveActivityController.shared

    #if DEBUG
    /// 本地联调：SIMCTL_CHILD_P4CAN_LA_TEST=1 不走网络，直接用假状态起一个实时活动，
    /// 用来区分「ActivityKit / Widget 不显示」和「数据没送到」。
    func startDebugLiveActivityIfRequested() {
        guard ProcessInfo.processInfo.environment["P4CAN_LA_TEST"] == "1" else { return }
        let buses = [
            CanBusActivityState(name: "CAN 1 · BODY", online: true, detail: "RUNNING", shortName: "BODY", rxPerSecond: 120),
            CanBusActivityState(name: "CAN 2 · CHASSIS", online: true, detail: "RUNNING", shortName: "CHASSIS", rxPerSecond: 96),
            CanBusActivityState(name: "CAN 3 · PARTY", online: true, detail: "RUNNING", shortName: "PARTY", rxPerSecond: 64),
        ]
        let state = CanActivityAttributes.ContentState(
            buses: buses, nagEnabled: true, blinkEnabled: false, tlsscEnabled: true,
            gear: "D", vehicleModel: "Model Y (Juniper)", updatedAt: Date(),
            vehicleArtwork: "VehicleModelYJuniper", apActive: true, noaActive: true,
            torque: 1.35, batterySoc: 62, rangeKm: 312, language: "zh",
            vehicleVariant: nil)
        Task { await liveActivity.start(deviceName: "debug-host", state: state) }
    }
    #endif

    // MARK: - 生命周期

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.hostDefaultsKey)
        // 本地联调：可用 SIMCTL_CHILD_P4CAN_HOST=127.0.0.1:8080 覆盖设备地址
        let override = ProcessInfo.processInfo.environment["P4CAN_HOST"]
        let resolved: String
        if let override, !override.isEmpty {
            resolved = override
        } else {
            resolved = (saved?.isEmpty == false) ? saved! : "192.168.4.1"
        }
        self.host = resolved
        self.client = P4APIClient(host: resolved)
        self.liveActivityEnabled = UserDefaults.standard.bool(forKey: Self.liveActivityDefaultsKey)
        let savedLanguage = UserDefaults.standard.string(forKey: L10n.defaultsKey) ?? "system"
        self.language = AppLanguage(rawValue: savedLanguage) ?? .system
        #if DEBUG
        // 本地联调：SIMCTL_CHILD_P4CAN_LANGUAGE=en 强制语言（不写回偏好）
        if let raw = ProcessInfo.processInfo.environment["P4CAN_LANGUAGE"],
           let forced = AppLanguage(rawValue: raw) {
            self.language = forced
        }
        #endif
        L10n.selection = self.language
        let savedAppearance = UserDefaults.standard.string(forKey: Self.appearanceDefaultsKey) ?? "system"
        self.appearance = AppAppearance(rawValue: savedAppearance) ?? .system
        #if DEBUG
        // 本地联调：SIMCTL_CHILD_P4CAN_APPEARANCE=dark 强制外观（不写回偏好）。
        // 必须放在读取偏好之后，否则会被上面的赋值覆盖。
        if let raw = ProcessInfo.processInfo.environment["P4CAN_APPEARANCE"],
           let forced = AppAppearance(rawValue: raw) {
            self.appearance = forced
        }
        #endif
        let savedPoll = UserDefaults.standard.integer(forKey: Self.pollIntervalDefaultsKey)
        self.pollIntervalMs = Self.pollIntervalOptions.contains(savedPoll) ? savedPoll : 500
    }

    var api: P4APIClient { client }

    /// 启动轮询；已在轮询时只补一次立即刷新。
    /// 启动时 willConnectTo 与 didBecomeActive 都会调用：重建任务会取消正在进行的首轮请求，
    /// 快照与能力探测被取消，表现为首次启动偶发离线、新版功能入口晚出现。
    func start() {
        guard pollTask == nil else {
            Task { await refreshOnce() }
            return
        }
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.refreshOnce()
                // 只有确认离线才放慢；连接中或本拍因并发刷新被跳过时按正常间隔重试
                let interval: Duration
                if case .offline = self.phase { interval = self.offlineInterval } else { interval = self.onlineInterval }
                try? await Task.sleep(for: interval)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    @discardableResult
    func updateHost(_ newHost: String) -> Bool {
        let trimmed = newHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != host else { return false }
        guard let normalized = P4APIClient.validatedHost(trimmed) else {
            toast = P4Toast(
                message: L10n.t("地址格式无效：只支持 http(s)://主机[:端口] 或 主机[:端口]，不要带账号、路径或查询参数",
                               "Invalid address: use http(s)://host[:port] or host[:port] without credentials, path or query"),
                style: .failure
            )
            return false
        }
        host = normalized
        UserDefaults.standard.set(normalized, forKey: Self.hostDefaultsKey)
        client = P4APIClient(host: normalized)
        // 换设备必须清状态：否则会继续以新地址的名义显示上一台车的车型/挡位/扭矩，
        // 且 hasRenderableData 为真会让新设备的缓存永不加载。
        resetDeviceState()
        phase = .idle
        stop()
        start()
        restoreCacheIfNeeded()
        toast = P4Toast(
            message: L10n.t("已切换到 \(normalized)", "Now using \(normalized)"),
            style: .info
        )
        return true
    }

    /// 清空与「某台设备」绑定的全部展示状态（切换设备地址时调用）。
    private func resetDeviceState() {
        fastGroups = [:]
        slowGroups = [:]
        profileStatus = nil
        featuresStatus = nil
        wifiStatus = nil
        otaStatus = nil
        systemStats = nil
        s3xyStats = nil
        dasStats = nil
        nagConfig = nil
        strobeSupported = nil
        newFeaturesSupported = nil
        lightingSupported = nil
        feifanSupported = nil
        smartShiftSupported = nil
        fsdSupported = nil
        r79TimingSupported = nil
        serviceModeSupported = nil
        v356Supported = nil
        dashboardLanguageSupported = nil
        // 探测时间也要清空，否则新设备要等 60 s 冷却才会被探测，期间新版功能入口全部隐藏。
        lastProbeAt = [:]
        deviceFamily = .unknown
        DeviceRoute.family = .unknown
        mergedStats = [:]
        canBuses = []
        // 换设备后收帧计数从头开始，旧基准会算出错误的帧率
        lastRxSample = nil
        lastRxRates = [:]
        trendSamples = []
        endpointPayloads = [:]
        endpointErrors = [:]
        // 页面可能正观察着这些槽位：逐个清空而不是换掉字典，否则页面看不到变化。
        for slot in endpointSlots.values { slot.clear() }
        endpointInFlight = []
        endpointsUpdatedAt = nil
        isShowingCachedData = false
        cachedAt = nil
        lastUpdated = nil
        lastS3XYVisible = false
        // 新设备的第一拍也要带上车型与功能闸门
        tick = 0
    }

    // MARK: - 刷新

    func refreshOnce() async {
        guard exclusiveOperationDepth == 0 else { return }
        // 下拉刷新与轮询可能同时触发：旧响应会覆盖新响应，必须串行化。
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // 只有首次连接才显示「连接中」；离线重试不再每 5 s 闪一次。
        if phase == .idle { phase = .connecting }
        let currentClient = client
        tick += 1
        // 首拍就带上慢组与车型/功能闸门：否则启动后要等第 4 拍，功能入口和车型会晚一到两秒才出现
        let includeSlow = tick % 2 == 1
        let includeMeta = tick % 4 == 1

        var snapshotQuery: [P4Param] = [P4Param("groups", "home-fast")]
        if includeSlow { snapshotQuery.append(P4Param("slow", "1")) }

        async let snapshotTask: P4JSON? = try? await currentClient.get(
            P4Route.snapshot, query: snapshotQuery
        )
        async let profileTask: P4JSON? = includeMeta
            ? try? await currentClient.get(
                P4Route.profileStatus,
                query: [P4Param("probe", "\(Int(Date().timeIntervalSince1970 * 1000))")]
            )
            : nil
        async let featuresTask: P4JSON? = includeMeta
            ? try? await currentClient.get(P4Route.featuresStatus) : nil
        async let s3xyTask: P4JSON? = includeMeta
            ? try? await currentClient.get(P4Route.s3xyStats) : nil
        async let otaTask: P4JSON? = includeMeta
            ? try? await currentClient.get(P4Route.otaStatus) : nil
        async let wifiTask: P4JSON? = includeMeta
            ? try? await currentClient.get(P4Route.wifiStatus) : nil
        async let systemTask: P4JSON? = includeMeta
            ? try? await currentClient.get(P4Route.systemStats) : nil
        async let dasTask: P4JSON? = includeMeta
            ? try? await currentClient.get(P4Route.dasStats) : nil
        async let nagConfigTask: P4JSON? = includeMeta
            ? try? await currentClient.get(P4Route.nagConfig) : nil

        let snapshot = await snapshotTask
        let profile = await profileTask
        let features = await featuresTask
        let s3xy = await s3xyTask
        let ota = await otaTask
        let wifi = await wifiTask
        let system = await systemTask
        let das = await dasTask
        let nagCfg = await nagConfigTask
        guard isCurrent(currentClient) else { return }

        if let snapshot {
            if let fast = snapshot["fast"]?.objectValue { setIfChanged(\.fastGroups, fast) }
            if let slow = snapshot["slow"]?.objectValue { setIfChanged(\.slowGroups, slow) }
        }
        if let profile { setIfChanged(\.profileStatus, profile) }
        if let features { setIfChanged(\.featuresStatus, features) }
        // T2CAN 固件（t2can-universal-unlock 3.30.x）没有爆闪、灯光、Developer Test 与网页语言接口：
        // 直接判定为不支持，不再每 60 s 探测一次单线程 WebServer，也让功能页停止轮询爆闪状态。
        let familyNow = DeviceFamily.detect(system: (system ?? systemStats)?.objectValue ?? [:])
        if familyNow == .t2can {
            setIfChanged(\.strobeSupported, false)
            setIfChanged(\.lightingSupported, false)
            setIfChanged(\.feifanSupported, false)
            setIfChanged(\.v356Supported, false)
            setIfChanged(\.dashboardLanguageSupported, false)
        }
        // v3.35.2 起官方固件移除了爆闪接口：探测一次 404 就把两个入口隐藏，
        // 避免列表里留着点进去只有报错的模块。网络错误不判定为“不支持”。
        if includeMeta, features != nil {
            // 爆闪：v3.35.2 起移除；预热：v3.35.2 新功能代表；Lighting：v3.35.3；
            // Developer Test：v3.35.6；网页语言：3.35.8 起不再跟随 Developer Test，单独探测
            if familyNow != .t2can {
                await probeCapability(\.strobeSupported, path: P4Route.headlightStrobeStats, using: currentClient)
            }
            await probeCapability(\.newFeaturesSupported, path: P4Route.preheatStats, using: currentClient)
            // 只在预热存在（v3.35.2 一代或 baicyber）时再逐个确认，旧固件不多打 4 个 404。
            if newFeaturesSupported == true {
                await probeCapability(\.smartShiftSupported, path: P4Route.smartShiftStats, using: currentClient)
                await probeCapability(\.fsdSupported, path: P4Route.fsdStats, using: currentClient)
                await probeCapability(\.r79TimingSupported, path: P4Route.r79TimingStatus, using: currentClient)
                await probeCapability(\.serviceModeSupported, path: P4Route.serviceModeStats, using: currentClient)
            }
            if familyNow != .t2can {
                await probeCapability(\.lightingSupported, path: P4Route.lightingStats, using: currentClient)
                await probeCapability(\.feifanSupported, path: P4Route.feifanStatus, using: currentClient)
                await probeCapability(\.v356Supported, path: P4Route.developerTestStats, using: currentClient)
                await probeCapability(\.dashboardLanguageSupported, path: P4Route.dashboardLanguage, using: currentClient)
            }
        }
        guard isCurrent(currentClient) else { return }
        if let s3xy { setIfChanged(\.s3xyStats, s3xy) }
        if isS3XYEnabled && !showsS3XYTab {
            showsS3XYTab = true
            UserDefaults.standard.set(true, forKey: "p4can.tab.s3xy")
        }
        if let ota { setIfChanged(\.otaStatus, ota) }
        if let wifi { setIfChanged(\.wifiStatus, wifi) }
        if let system { setIfChanged(\.systemStats, system) }
        if let das { setIfChanged(\.dasStats, das) }
        if let nagCfg { setIfChanged(\.nagConfig, nagCfg) }

        // 实时活动等 phase / 缓存标记更新后再推：否则首拍时还是「连接中 + 缓存」，
        // 会被当成离线把总线标红，或用缓存数据创建活动。
        rebuildDerived(pushLiveActivity: false)

        let s3xyVisible = isS3XYEnabled
        if s3xyVisible != lastS3XYVisible {
            lastS3XYVisible = s3xyVisible
            onBluetoothTabVisibilityChange?()
        }

        let gotSnapshot = snapshot != nil
        let gotMeta = includeMeta && (profile != nil || features != nil || system != nil)

        if gotSnapshot || gotMeta {
            setIfChanged(\.phase, .online)
            // 「已同步」只认快照：任一慢端点成功不代表挡位/扭矩是新的。
            // 缓存标记也只在快照成功时清除，否则会出现「已同步 + 缓存数据」。
            if gotSnapshot {
                lastUpdated = Date()
                if isShowingCachedData {
                    isShowingCachedData = false
                    cachedAt = nil
                }
            }
            persistCacheIfDue()
            refreshLiveActivity()
            #if DEBUG
            // 本地联调：SIMCTL_CHILD_P4CAN_LIVEACTIVITY=1 首次联网自动开启实时活动
            if gotSnapshot,
               ProcessInfo.processInfo.environment["P4CAN_LIVEACTIVITY"] == "1",
               !liveActivityEnabled {
                setLiveActivity(true)
            }
            #endif
        } else {
            let reason = await Self.probeReason(client: currentClient)
            guard isCurrent(currentClient) else { return }
            setIfChanged(\.phase, .offline(reason: reason))
            restoreCacheIfNeeded()
            // 离线时没有新快照触发 rebuildDerived，需要在每轮失败后推进实时活动的离线处理
            refreshLiveActivity()
        }
    }

    // MARK: - 离线缓存

    /// 节流写入：轮询间隔 250–1000 ms，没必要每拍都落盘；
    /// 但一旦拿到新的端点（profile/features 等是每 4 拍才拉），要立刻补写。
    private func persistCacheIfDue(force: Bool = false) {
        let now = Date()
        let entryCount = cacheEntryCount
        let gainedEntries = entryCount > lastCachedEntryCount
        if !force, !gainedEntries, let last = lastCacheWriteAt, now.timeIntervalSince(last) < 20 { return }
        var entries: [String: P4JSON] = [:]
        if !fastGroups.isEmpty { entries["fast"] = .object(fastGroups) }
        if !slowGroups.isEmpty { entries["slow"] = .object(slowGroups) }
        if let profileStatus { entries["profile"] = profileStatus }
        if let featuresStatus { entries["features"] = featuresStatus }
        if let systemStats { entries["system"] = systemStats }
        if let dasStats { entries["das"] = dasStats }
        if let s3xyStats { entries["s3xy"] = s3xyStats }
        if let wifiStatus { entries["wifi"] = wifiStatus }
        if let otaStatus { entries["ota"] = otaStatus }
        if let nagConfig { entries["nag"] = nagConfig }
        guard !entries.isEmpty else { return }
        lastCacheWriteAt = now
        lastCachedEntryCount = entries.count
        OfflineCache.save(host: host, entries: entries, at: now)
    }

    /// 连不上且手上没有任何数据时，用上次成功的缓存顶上（不会覆盖实时数据）。
    private func restoreCacheIfNeeded() {
        guard !hasRenderableData, !isShowingCachedData else { return }
        guard let cache = OfflineCache.load(host: host) else { return }
        if let fast = cache.entries["fast"]?.objectValue { fastGroups = fast }
        if let slow = cache.entries["slow"]?.objectValue { slowGroups = slow }
        if let profile = cache.entries["profile"] { profileStatus = profile }
        if let features = cache.entries["features"] { featuresStatus = features }
        if let system = cache.entries["system"] { systemStats = system }
        if let das = cache.entries["das"] { dasStats = das }
        if let s3xy = cache.entries["s3xy"] { s3xyStats = s3xy }
        if let wifi = cache.entries["wifi"] { wifiStatus = wifi }
        if let ota = cache.entries["ota"] { otaStatus = ota }
        if let nag = cache.entries["nag"] { nagConfig = nag }
        guard hasRenderableData else { return }
        isShowingCachedData = true
        cachedAt = cache.savedAt
        lastUpdated = cache.savedAt
        // 缓存数据不写趋势采样，也避免冷启动时拉起实时活动。
        rebuildDerived(appendSample: false, pushLiveActivity: false)
    }

    private func rebuildDerived(appendSample: Bool = true, pushLiveActivity: Bool = true) {
        var merged: [String: P4JSON] = [:]
        for group in Array(fastGroups.values) + Array(slowGroups.values) {
            if let object = group.objectValue {
                merged.merge(object) { _, new in new }
            }
        }
        for source in [profileStatus, featuresStatus, wifiStatus, otaStatus, s3xyStats, dasStats, systemStats] {
            if let object = source?.objectValue {
                merged.merge(object) { _, new in new }
            }
        }
        setIfChanged(\.mergedStats, merged)
        let family = DeviceFamily.detect(system: systemStats?.objectValue ?? [:])
        if family != .unknown {
            setIfChanged(\.deviceFamily, family)
            DeviceRoute.family = family
        }
        setIfChanged(\.canBuses, CanBusResolver.resolve(
            traffic: fastGroups["cantraffic"]?.objectValue ?? [:],
            profile: profileStatus?.objectValue ?? [:],
            system: systemStats?.objectValue ?? [:]
        ))
        if profileStatus != nil {
            let generation = vehicleDeviceGenerationID
            let key = Self.deviceGenerationKey(host)
            if UserDefaults.standard.string(forKey: key) != generation {
                UserDefaults.standard.set(generation, forKey: key)
            }
        }
        if appendSample {
            appendTrendSample()
            recordBatteryHealthIfDue()
        }
        if pushLiveActivity { refreshLiveActivity() }
    }

    /// 设备对应的配置器车型：有车型档案时按档案推断；档案还没拿到（刚启动）时用该设备地址上次的结果，
    /// 车图不会先显示默认车型再切换。
    var vehicleDeviceGenerationID: String {
        if profileStatus == nil, let remembered = UserDefaults.standard.string(forKey: Self.deviceGenerationKey(host)) {
            return remembered
        }
        return VehicleBodyStyle.resolve(profileID: profileID, name: profileName).generationID
    }

    private static func deviceGenerationKey(_ host: String) -> String { "vehicle.deviceGeneration.\(host)" }

    /// 状态页与实时活动当前显示的车辆外观（用户在「车辆外观」中的选择优先，否则跟随设备车型）。
    var vehicleAppearance: VehicleAppearance {
        let defaults = UserDefaults.standard
        return VehicleCatalog.resolve(
            generationID: defaults.string(forKey: VehicleAppearanceKeys.generation) ?? "",
            trim: defaults.string(forKey: VehicleAppearanceKeys.trim) ?? "",
            paint: defaults.string(forKey: VehicleAppearanceKeys.paint) ?? "",
            wheel: defaults.string(forKey: VehicleAppearanceKeys.wheel) ?? "",
            deviceGenerationID: vehicleDeviceGenerationID)
    }

    /// 值相同则不写：Observation 每次赋值都会通知读取者，轮询回写相同数据会让页面无谓重绘。
    private func setIfChanged<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<AppEnvironment, Value>,
        _ value: Value
    ) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// 追加扭矩采样：按 180 s 时间窗（与「近 3 分钟」文案一致），最多 1 s 一点。
    /// 原来按 120 点裁剪，500 ms 档实际只有 1 分钟；250 ms 档点数又会翻倍。
    /// 健康度历史（当前设备）：详情页的趋势图用。
    private(set) var batteryHealthHistory: [BatteryHealthPoint] = []
    @ObservationIgnored private var batteryHistoryHost: String?
    @ObservationIgnored private var lastBatteryHistoryCheck: Date?

    /// 健康度有效时每分钟最多写一次本机历史（每天一个点）。缓存数据不写。
    private func recordBatteryHealthIfDue() {
        if batteryHistoryHost != host {
            batteryHistoryHost = host
            batteryHealthHistory = BatteryHealthHistory.load(host: host)
        }
        guard !isShowingCachedData, let health = batteryHealthPct else { return }
        let now = Date()
        if let last = lastBatteryHistoryCheck, now.timeIntervalSince(last) < 60 { return }
        lastBatteryHistoryCheck = now
        let updated = BatteryHealthHistory.record(host: host, healthPct: health, fullPackKwh: batteryFullPackKwh, now: now)
        if updated != batteryHealthHistory { batteryHealthHistory = updated }
    }

    private func appendTrendSample() {
        guard let torque = fastGroups["nag"]?["torque"]?.doubleValue else { return }
        let now = Date()
        if let last = trendSamples.last, now.timeIntervalSince(last.date) < 0.9 { return }
        trendSamples.append(TrendSample(date: now, torqueNm: torque))
        let cutoff = now.addingTimeInterval(-180)
        let firstFresh = trendSamples.firstIndex { $0.date >= cutoff } ?? trendSamples.count
        if firstFresh > 0 { trendSamples.removeFirst(firstFresh) }
    }

    // MARK: - 界面

    /// 切换外观：持久化并通知根窗口同步（SwiftUI 与 UIKit 页面一起变化）。
    func setAppearance(_ appearance: AppAppearance) {
        guard appearance != self.appearance else { return }
        self.appearance = appearance
        UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceDefaultsKey)
        onAppearanceChange?()
        Haptics.impact()
    }

    /// 切换主页刷新间隔（250 / 500 / 1000 ms）；下一拍轮询即生效。
    func setPollInterval(_ milliseconds: Int) {
        let value = Self.pollIntervalOptions.contains(milliseconds) ? milliseconds : 500
        guard value != pollIntervalMs else { return }
        pollIntervalMs = value
        UserDefaults.standard.set(value, forKey: Self.pollIntervalDefaultsKey)
        Haptics.impact()
    }

    /// 单独拉取车型状态（更改车型、从后台返回时使用）。
    func refreshProfile() async {
        let currentClient = client
        guard let profile = try? await currentClient.get(P4Route.profileStatus),
              isCurrent(currentClient) else { return }
        profileStatus = profile
        rebuildDerived()
    }

    /// 用代表接口探测固件能力：200 → true，404 → false；
    /// 离线、超时或地址已切换 → nil（保持未知，不能把“没连上”当成“不支持”）。
    private func probeEndpoint(_ path: String, using client: P4APIClient) async -> Bool? {
        do {
            _ = try await client.get(path)
            return isCurrent(client) ? true : nil
        } catch let error as P4APIError {
            return isCurrent(client) && error.status == 404 ? false : nil
        } catch {
            return nil
        }
    }

    /// 已确认支持后不再探测；确认不支持（404）后每 60 s 复查一次（设备可能刚升级）。
    /// 结果未知（超时、请求被取消）不计入冷却，下一个元数据轮次立即重试，
    /// 否则启动时一次偶发失败会让新版功能入口隐藏整整一分钟。
    private func probeCapability(
        _ keyPath: ReferenceWritableKeyPath<AppEnvironment, Bool?>,
        path: String,
        using client: P4APIClient
    ) async {
        guard self[keyPath: keyPath] != true else { return }
        if let last = lastProbeAt[path], Date().timeIntervalSince(last) < 60 { return }
        guard let result = await probeEndpoint(path, using: client) else { return }
        lastProbeAt[path] = Date()
        setIfChanged(keyPath, result)
    }

    /// 单独拉取功能闸门（S3XY / 封禁方案），用于开关后立即刷新标签栏。
    func refreshFeatures() async {
        let currentClient = client
        guard let features = try? await currentClient.get(P4Route.featuresStatus),
              isCurrent(currentClient) else { return }
        featuresStatus = features
        rebuildDerived()
        let s3xyVisible = isS3XYEnabled
        if s3xyVisible != lastS3XYVisible {
            lastS3XYVisible = s3xyVisible
            onBluetoothTabVisibilityChange?()
        }
    }

    /// 切换语言：持久化并刷新标签栏文案。
    func setLanguage(_ language: AppLanguage) {
        guard language != self.language else { return }
        self.language = language
        UserDefaults.standard.set(language.rawValue, forKey: L10n.defaultsKey)
        L10n.selection = language
        onLanguageChange?()
        Haptics.impact()
    }

    // MARK: - 锁屏 / 灵动岛

    var isLiveActivitySupported: Bool { liveActivity.isSupported }

    func setLiveActivity(_ enabled: Bool) {
        liveActivityEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.liveActivityDefaultsKey)
        if enabled {
            guard liveActivity.isSupported else {
                liveActivityEnabled = false
                UserDefaults.standard.set(false, forKey: Self.liveActivityDefaultsKey)
                toast = P4Toast(
                    message: L10n.t("系统未允许实时活动：请在 设置 → P4管家 中开启「实时活动」",
                                    "Live Activities are off. Enable them in Settings → P4管家."),
                    style: .failure
                )
                Haptics.impact()
                return
            }
            // 还没拿到实时数据（离线、刚启动或只有缓存）：不要用空状态创建活动，
            // 否则锁屏卡片一出现就是满屏横线。等第一帧快照到了由 refreshLiveActivity 拉起。
            guard isOnline, !isShowingCachedData, !canBuses.isEmpty, !fastGroups.isEmpty else {
                lastLiveActivityAttempt = nil
                updateBackgroundKeepAlive()
                toast = P4Toast(message: L10n.t("连上设备后显示锁屏 / 灵动岛实时状态", "Live Activity will appear once the device is connected"), style: .info)
                Haptics.impact()
                return
            }
            lastLiveActivityAttempt = Date()
            updateBackgroundKeepAlive()
            // 创建结果要回读：系统关闭实时活动时开关不能显示「已开启」。
            Task {
                let ok = await liveActivity.start(deviceName: host, state: activityState())
                if ok {
                    toast = P4Toast(message: L10n.t("已开启锁屏 / 灵动岛实时状态", "Live Activity enabled"), style: .success)
                } else {
                    liveActivityEnabled = false
                    UserDefaults.standard.set(false, forKey: Self.liveActivityDefaultsKey)
                    toast = P4Toast(
                        message: L10n.t("系统未允许实时活动：请在 设置 → P4管家 中开启「实时活动」",
                                        "Live Activities are off. Enable them in Settings → P4管家."),
                        style: .failure
                    )
                }
            }
        } else {
            liveActivity.end()
            updateBackgroundKeepAlive()
            toast = P4Toast(message: L10n.t("已关闭实时状态", "Live Activity disabled"), style: .info)
        }
        Haptics.impact()
    }

    /// App 是否在后台（由 SceneDelegate 维护）。
    @ObservationIgnored private(set) var isInBackground = false

    /// 进入后台：开着实时活动就保活继续轮询；没开就停轮询。
    func enterBackground() {
        isInBackground = true
        if liveActivityEnabled {
            start()
            updateBackgroundKeepAlive()
            // 刚进后台就推一帧：等下一次轮询的这段时间里 iOS 可能已经挂起 App，卡片会停在旧内容。
            if isOnline, !isShowingCachedData, !fastGroups.isEmpty, !canBuses.isEmpty, liveActivity.isActive {
                let state = activityState()
                lastLiveActivityState = state
                lastLiveActivityPushAt = state.updatedAt
                liveActivity.update(state: state)
            }
        } else {
            stop()
        }
    }

    func enterForeground() {
        isInBackground = false
        updateBackgroundKeepAlive()
        start()
    }

    /// 只在「实时活动开着 + 在后台」时播放静音保活；离线超过 1 分钟活动结束后也停掉。
    private func updateBackgroundKeepAlive() {
        let offlineTooLong = liveActivityOfflineSince.map { Date().timeIntervalSince($0) > 60 } ?? false
        if isInBackground, liveActivityEnabled, !offlineTooLong {
            BackgroundKeepAlive.shared.start()
        } else {
            BackgroundKeepAlive.shared.stop()
        }
    }

    /// 维护页显示的实时活动诊断：系统状态、推送次数、上次推送时间、后台保活。
    var liveActivityDiagnostics: (state: String, pushes: Int, lastPush: Date?, keepAlive: Bool) {
        let d = liveActivity.diagnostics
        return (d.state, d.pushes, d.lastPush, BackgroundKeepAlive.shared.isRunning)
    }

    private func activityState() -> CanActivityAttributes.ContentState {
        let now = Date()
        let rates = rxRates(at: now)
        let buses = canBuses.map { bus in
            CanBusActivityState(
                name: bus.displayName,
                online: bus.isOnline,
                detail: bus.stateText,
                shortName: bus.codeName,
                rxPerSecond: rates[bus.index]
            )
        }
        // 挡位：优先 r79 组；老固件或快照里缺这一组时再从全字段兜底找一次。
        let gear = group("r79")["gearName"]?.stringValue
            ?? stat("gearName")?.stringValue
            ?? stat("gear")?.stringValue
            ?? "—"
        let nag = group("nag")
        return CanActivityAttributes.ContentState(
            buses: buses,
            nagEnabled: nagConfig?["enabled"]?.boolValue ?? false,
            blinkEnabled: group("blink")["enabled"]?.boolValue ?? false,
            tlsscEnabled: group("summon")["tlssc"]?.boolValue
                ?? slowGroups["summon"]?["tlssc"]?.boolValue
                ?? false,
            gear: gear,
            vehicleModel: profileName,
            updatedAt: now,
            vehicleArtwork: activityArtwork(),
            apActive: nag["apActive"]?.boolValue,
            noaActive: group("blink")["noaActive"]?.boolValue,
            torque: nag["torque"]?.doubleValue.map { ($0 * 10).rounded() / 10 },
            batterySoc: batterySoc?.rounded(),
            rangeKm: batteryRangeKm?.rounded(),
            language: L10n.resolved.rawValue,
            vehicleVariant: VehicleCatalog.activityAssetName(vehicleAppearance)
        )
    }

    /// 需要立即反映到锁屏的字段：挡位、车型、总线在线、功能开关、AP / NOA、语言。
    private static func keyFields(_ state: CanActivityAttributes.ContentState) -> [String] {
        [state.gear, state.vehicleModel ?? "", state.vehicleArtwork ?? "", state.vehicleVariant ?? "",
         state.buses.map { "\($0.name)\($0.online)" }.joined(),
         "\(state.nagEnabled)\(state.blinkEnabled)\(state.tlsscEnabled)",
         "\(String(describing: state.apActive))\(String(describing: state.noaActive))\(String(describing: state.language))"]
    }

    /// 共享目录车图不可用时的内置车型侧视图，与「车辆外观」当前车型一致。
    private func activityArtwork() -> String {
        VehicleBodyStyle(generationID: vehicleAppearance.generation.id).assetName
    }

    /// 各总线每秒收帧数：两次采样间隔不足 1 s 时沿用上次结果的计算基准；数值按量级取整，减少无意义的推送。
    private func rxRates(at now: Date) -> [Int: Int] {
        var counts: [Int: Int64] = [:]
        for bus in canBuses { if let rx = bus.rxCount { counts[bus.index] = rx } }
        guard let last = lastRxSample else {
            lastRxSample = (now, counts)
            return [:]
        }
        let elapsed = now.timeIntervalSince(last.at)
        guard elapsed >= 1 else { return lastRxRates }
        lastRxSample = (now, counts)
        var rates: [Int: Int] = [:]
        for (index, rx) in counts {
            guard let previous = last.counts[index], rx >= previous else { continue }
            let perSecond = Double(rx - previous) / elapsed
            let step = perSecond >= 1000 ? 100.0 : (perSecond >= 100 ? 10.0 : 1.0)
            rates[index] = Int((perSecond / step).rounded() * step)
        }
        lastRxRates = rates
        return rates
    }

    /// 已开启时同步内容；首次联网时自动拉起活动（带 10s 冷却避免失败重试风暴）。
    private func refreshLiveActivity() {
        guard liveActivityEnabled else { return }
        // 离线：不要继续显示离线前的绿勾。持续 1 分钟后结束活动，恢复在线会自动重建。
        if !isOnline {
            if liveActivityOfflineSince == nil {
                let now = Date()
                liveActivityOfflineSince = now
                if liveActivity.isActive, var state = lastLiveActivityState {
                    state.buses = state.buses.map { bus in
                        var bus = bus
                        bus.online = false
                        bus.rxPerSecond = nil
                        return bus
                    }
                    state.updatedAt = now
                    lastLiveActivityState = state
                    lastLiveActivityPushAt = now
                    liveActivity.update(state: state)
                }
            }
            if let since = liveActivityOfflineSince,
               Date().timeIntervalSince(since) > 60 {
                if liveActivity.isActive { liveActivity.end() }
                // 设备离线超过 1 分钟：后台不再空转，回到前台或重新连上再说。
                if BackgroundKeepAlive.shared.isRunning { updateBackgroundKeepAlive() }
            }
            return
        }
        if liveActivityOfflineSince != nil {
            liveActivityOfflineSince = nil
            updateBackgroundKeepAlive()
        }
        // 只推送实时快照：缓存数据或快照还没到时，状态里挡位 / 扭矩 / AP 都是空的。
        guard !isShowingCachedData, !fastGroups.isEmpty else { return }
        let state = activityState()
        guard !state.buses.isEmpty else { return }
        if liveActivity.isActive {
            if let last = lastLiveActivityState, let pushedAt = lastLiveActivityPushAt {
                let elapsed = state.updatedAt.timeIntervalSince(pushedAt)
                if Self.keyFields(state) == Self.keyFields(last) {
                    // 挡位、在线、开关都没变：数值（帧率、扭矩、电量）最多每 5 s 推一次；
                    // 内容完全相同时每 60 s 心跳一次，避免触发 5 分钟的陈旧提示。
                    var comparable = state
                    comparable.updatedAt = last.updatedAt
                    if comparable == last, elapsed < 60 { return }
                    if elapsed < 5 { return }
                }
            }
            lastLiveActivityState = state
            lastLiveActivityPushAt = state.updatedAt
            liveActivity.update(state: state)
        } else if lastLiveActivityAttempt.map({ Date().timeIntervalSince($0) > 10 }) ?? true {
            lastLiveActivityAttempt = Date()
            lastLiveActivityState = state
            lastLiveActivityPushAt = state.updatedAt
            Task { await liveActivity.start(deviceName: host, state: state) }
        }
    }

    /// 读取快照小组（nag / blink / summon / cantraffic / r79 / s3xy / lab3f8 …）。
    func group(_ name: String) -> [String: P4JSON] {
        if let value = fastGroups[name]?.objectValue { return value }
        if let value = slowGroups[name]?.objectValue { return value }
        return [:]
    }

    /// 读取组内字段。
    func field(_ group: String, _ key: String) -> P4JSON? {
        self.group(group)[key]
    }

    /// 全字段兜底查找。
    func stat(_ key: String) -> P4JSON? {
        if let value = mergedStats[key] { return value }
        for group in fastGroups.values {
            if let value = group[key] { return value }
        }
        for group in slowGroups.values {
            if let value = group[key] { return value }
        }
        return nil
    }

    /// 电池电量（%）：固件不同版本字段名不同，没有上报时为 nil。
    var batterySoc: Double? {
        ["batterySoc", "soc", "batteryLevel", "stateOfCharge"].lazy.compactMap { self.stat($0)?.doubleValue }.first
    }

    /// 剩余续航（km），没有上报时为 nil。
    /// 电池健康度（%）：固件 battery 分组（慢快照）提供，没有基准或数据异常时为 nil。
    var batteryHealthPct: Double? {
        group("battery")["healthPct"]?.doubleValue
    }

    /// 当前满充容量 / 出厂容量（kWh），健康度 = 两者之比；没有数据时为 nil。
    /// 已发布的 batt1 固件慢快照里没有这两项，回退到 `/api/battery/stats` 的缓存值。
    var batteryFullPackKwh: Double? {
        group("battery")["fullPackKwh"]?.doubleValue
            ?? endpointValue(P4Route.batteryStats)?["fullPackKwh"]?.doubleValue
    }
    var batteryOriginalKwh: Double? {
        group("battery")["beginningOfLifeKwh"]?.doubleValue
            ?? endpointValue(P4Route.batteryStats)?["beginningOfLifeKwh"]?.doubleValue
    }

    /// 固件 battery 分组是否存在：存在就能点进电池详情页（即使电量暂时为空）。
    var batteryReportSupported: Bool {
        !group("battery").isEmpty
    }

    var batteryRangeKm: Double? {
        ["rangeKm", "batteryRangeKm", "ratedRangeKm", "idealRangeKm"].lazy.compactMap { self.stat($0)?.doubleValue }.first
    }

    func loadAllEndpoints() async {
        guard !isScanningEndpoints else { return }
        isScanningEndpoints = true
        // 30 个端点扫描期间必须让全局轮询停手：固件是单线程 WebServer，
        // 并发读会把 8 s 超时打穿，扫描结果也会和快照互相覆盖。
        exclusiveOperationDepth += 1
        defer {
            isScanningEndpoints = false
            exclusiveOperationDepth = max(0, exclusiveOperationDepth - 1)
        }

        let currentClient = client
        var payloads: [String: P4JSON] = [:]
        var errors: [String: String] = [:]

        for chunk in Self.browseEndpoints.chunked(into: 4) {
            let results = await withTaskGroup(of: (String, P4JSON?, String?).self) { group in
                for full in chunk {
                    group.addTask {
                        do {
                            return (full, try await Self.fetchRaw(currentClient, full), nil)
                        } catch {
                            let message = (error as? P4APIError)?.message ?? error.localizedDescription
                            return (full, nil, message)
                        }
                    }
                }
                var collected: [(String, P4JSON?, String?)] = []
                for await item in group { collected.append(item) }
                return collected
            }
            guard isCurrent(currentClient) else { return }
            for (path, value, error) in results {
                if let value { payloads[path] = value }
                if let error { errors[path] = error }
            }
        }

        endpointPayloads = payloads
        endpointErrors = errors
        let scannedAt = Date()
        endpointsUpdatedAt = scannedAt
        // 扫描结果也是「刚读到的真相」：同步进共享缓存，页面切过去不用再等一轮。
        for (path, value) in payloads {
            storeEndpoint(path, value, at: scannedAt)
        }

        if let snapshot = payloads["/api/snapshot?groups=home-fast&slow=1"] {
            if let fast = snapshot["fast"]?.objectValue { setIfChanged(\.fastGroups, fast) }
            if let slow = snapshot["slow"]?.objectValue { setIfChanged(\.slowGroups, slow) }
        }
        if let value = payloads[P4Route.systemStats] { systemStats = value }
        if let value = payloads[P4Route.profileStatus] { profileStatus = value }
        if let value = payloads[P4Route.featuresStatus] { featuresStatus = value }
        if let value = payloads[P4Route.nagConfig] { nagConfig = value }
        if let value = payloads[P4Route.wifiStatus] { wifiStatus = value }
        if let value = payloads[P4Route.otaStatus] { otaStatus = value }
        if let value = payloads[P4Route.s3xyStats] { s3xyStats = value }
        if let value = payloads[P4Route.dasStats] { dasStats = value }
        rebuildDerived()
    }

    /// 支持 `/api/snapshot?groups=...` 这类带查询串的浏览项。
    nonisolated private static func fetchRaw(_ client: P4APIClient, _ full: String) async throws -> P4JSON {
        if let questionMark = full.firstIndex(of: "?") {
            let path = String(full[..<questionMark])
            let queryString = String(full[full.index(after: questionMark)...])
            let params = queryString.split(separator: "&").map { pair -> P4Param in
                let parts = pair.split(separator: "=", maxSplits: 1)
                return P4Param(String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
            }
            return try await client.get(path, query: params)
        }
        return try await client.get(full)
    }

    private static func probeReason(client: P4APIClient) async -> String {
        do {
            _ = try await client.get(P4Route.systemStats)
            return L10n.t("设备有响应，但状态快照读取失败", "The device is responding, but the status snapshot could not be read")
        } catch let error as P4APIError {
            return error.message
        } catch {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain {
                switch ns.code {
                case NSURLErrorTimedOut: return L10n.t("连接超时，请确认已加入设备热点", "Connection timed out. Make sure the phone is on the device hotspot.")
                case NSURLErrorCannotFindHost,
                     NSURLErrorCannotConnectToHost: return L10n.t("无法连接设备，请确认网络", "Cannot connect to the device. Check the network.")
                case NSURLErrorNotConnectedToInternet: return L10n.t("未连接网络", "No network connection")
                default: break
                }
            }
            return error.localizedDescription
        }
    }

    // MARK: - 命令

    /// 执行固件写接口：POST + query 参数，然后刷新。
    /// - Returns: 是否真的把命令发出去了。忙时返回 false（调用方不要当成已提交）。
    @discardableResult
    func command(
        _ label: String,
        path: String,
        query: [P4Param] = [],
        refresh: Bool = true
    ) async -> Bool {
        guard !isBusy else {
            // 以前这里直接 return，调用方与用户都以为点成功了。
            toast = P4Toast(message: L10n.t("设备忙，请稍候再试", "Device busy — try again in a moment"), style: .info)
            return false
        }
        isBusy = true
        defer { isBusy = false }
        var succeeded = false
        do {
            _ = try await client.post(path, query: query)
            toast = P4Toast(message: L10n.t("已执行「\(label)」", "\(label): done"), style: .success)
            Haptics.success()
            succeeded = true
        } catch {
            toast = P4Toast(message: L10n.t("「\(label)」失败：", "\(label) failed: ") + Self.friendly(error), style: .failure)
            Haptics.error()
        }
        if refresh { await refreshOnce() }
        return succeeded
    }



    /// OTA 上传入口。
    ///
    /// 固件的行为决定了不能只看 HTTP 结果：`httpOtaFinish()` 回 200 之后约 700 ms 就重启，
    /// 手机侧经常收不到回包（-1005 连接中断）。因此：
    /// 1. 上传期间暂停所有状态轮询（固件是单线程 WebServer，抢连接会让写入变慢甚至中断）；
    /// 2. 请求体发完却拿不到回包 → 不判失败，进入“确认”阶段；
    /// 3. 确认阶段以设备是否重启为准（重启 = 写入成功，因为只有 `Update.end(true)` 成功才重启）。
    func uploadFirmware(named name: String, data: Data) async {
        guard !otaUploading else { return }
        otaUploading = true
        otaUploadPhase = .uploading
        otaUploadSent = 0
        otaUploadTotal = data.count
        exclusiveOperationDepth += 1
        await performUpload(named: name, data: data)
        exclusiveOperationDepth = max(0, exclusiveOperationDepth - 1)
        otaUploading = false
        await refreshOnce()
    }

    /// 清掉已结束的 OTA 进度（进入升级页时调用；上传中不生效）。
    func clearFinishedOTAProgress() {
        guard !otaUploading else { return }
        otaUploadPhase = .idle
        otaUploadSent = 0
        otaUploadTotal = 0
    }

    private func performUpload(named name: String, data: Data) async {
        let attemptBefore = otaStatus?["attempt"]?.intValue ?? 0
        do {
            let json = try await client.uploadFirmware(fileName: name, data: data) { @Sendable [weak self] sent, total in
                Task { @MainActor [weak self] in
                    self?.otaUploadSent = sent
                    self?.otaUploadTotal = max(total, 1)
                }
            }
            otaUploadSent = otaUploadTotal
            if json["ok"]?.boolValue == false {
                let message = json["error"]?.stringValue ?? ""
                otaUploadPhase = .failed
                toast = P4Toast(
                    message: message.isEmpty
                        ? L10n.t("设备拒绝写入固件", "The device refused the firmware.")
                        : L10n.t("固件写入失败：\(message)", "Firmware write failed: \(message)"),
                    style: .failure
                )
                return
            }
            otaUploadPhase = .verifying
            await confirmUpload(attemptBefore: attemptBefore)
        } catch let interrupted as P4UploadInterrupted where interrupted.bodyFullySent {
            // 请求体已全部发出：设备极可能已写入并重启，转到确认阶段而不是直接报失败。
            otaUploadPhase = .verifying
            await confirmUpload(attemptBefore: attemptBefore)
        } catch {
            otaUploadPhase = .failed
            toast = P4Toast(message: L10n.t("固件上传失败：", "Firmware upload failed: ") + Self.friendly(error), style: .failure)
        }
    }

    /// 上传后确认：等设备重启（重启 = 写入成功），或读到设备的失败原因。
    private func confirmUpload(attemptBefore: Int64) async {
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(1200))
            do {
                let status = try await client.get(P4Route.otaStatus)
                let object = status.objectValue ?? [:]
                let error = object["error"]?.stringValue ?? ""
                if !error.isEmpty {
                    otaUploadPhase = .failed
                    toast = P4Toast(message: L10n.t("固件写入失败：", "Firmware write failed: ") + error, style: .failure)
                    return
                }
                let attempt = object["attempt"]?.intValue ?? 0
                let stage = object["stage"]?.stringValue ?? ""
                // 设备自报 complete = 明确写入成功；stage 回到 idle 且 attempt 归零 = 已重启过。
                let rebooted = stage == "idle" && attempt < max(attemptBefore, 1)
                if stage == "complete" {
                    // 设备自报完成，但重启还没发生（固件回包后约 0.7 s 才 restart）。
                    otaUploadPhase = .done
                    toast = P4Toast(message: L10n.t("固件写入完成，设备即将重启", "Firmware written. The device will restart now."), style: .success)
                    return
                }
                // 断线本身不能当成功依据：只有「重启后回到 idle 且 attempt 回落」才算数。
                if rebooted {
                    otaUploadPhase = .done
                    toast = P4Toast(message: L10n.t("固件已写入，设备已重启", "Firmware written. The device has restarted."), style: .success)
                    return
                }
                if object["inProgress"]?.boolValue == true { continue }
            } catch {
                // 连不上：设备可能正在重启，继续等它回来；不据此判成功。
            }
        }
        otaUploadPhase = .failed
        toast = P4Toast(
            message: L10n.t("固件已发送，但没能确认设备重启；请到「状态」页看是否已恢复在线",
                           "Firmware sent, but the restart could not be confirmed. Check the Status tab to see if the device is back online."),
            style: .info
        )
    }

    func exportLogFile(_ log: P4LogFile) async throws -> URL {
        let data = try await client.downloadData(log.path)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(log.fileName)
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - 便捷读取

    var isOnline: Bool { phase == .online }

    var isBluetoothEnabled: Bool { s3xyStats?["bluetoothEnabled"]?.boolValue ?? false }
    var isSetupMode: Bool { profileStatus?["setupMode"]?.boolValue ?? false }
    var profileName: String? { profileStatus?["profileName"]?.stringValue }

    /// 车型编号：1 YL / 2 YJ / 3 Y / 4 3H / 5 3 / 6 S·X（T2CAN 才有 6）。
    var profileID: Int? { profileStatus?["profile"]?.intValue.map { Int($0) } }
    var topologyName: String? { profileStatus?["topologyName"]?.stringValue }

    /// 车型能力位（profile/status 与 features/status 共用命名）。
    func capability(_ key: String) -> Bool? {
        if let value = featuresStatus?[key]?.boolValue { return value }
        return profileStatus?[key]?.boolValue
    }

    // MARK: - 诊断

    /// App 版本 + build，来自 Info.plist。
    var appVersionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// 一眼能看懂的诊断摘要：版本、连接、固件、拓扑、总线、OTA。
    /// 「复制诊断信息」和诊断包里的 diagnostics.txt 用的是同一份内容。
    var diagnosticsSummary: String {
        let buses = canBuses
        let online = buses.filter(\.isOnline).count
        let firmware = systemStats?["fwVersion"]?.stringValue ?? "—"
        let profile = profileName ?? "—"
        let topology = topologyName ?? "—"
        let busCount = max(buses.count, 1)
        var lines: [String] = [
            "P4 管家 \(appVersionText)",
            isOnline ? L10n.t("设备 \(host) · 在线", "Device \(host) · online")
                     : L10n.t("设备 \(host) · 离线", "Device \(host) · offline"),
            L10n.t("固件 \(firmware) · \(profile)", "Firmware \(firmware) · \(profile)"),
            L10n.t("拓扑 \(topology)", "Topology \(topology)"),
            isBluetoothEnabled ? L10n.t("CAN \(online)/\(busCount) 在线 · 蓝牙开", "CAN \(online)/\(busCount) online · Bluetooth on")
                               : L10n.t("CAN \(online)/\(busCount) 在线 · 蓝牙关", "CAN \(online)/\(busCount) online · Bluetooth off"),
        ]
        if let date = lastUpdated {
            let time = L10n.dateTime(date)
            lines.append(L10n.t("最后更新 \(time)", "Last updated \(time)"))
        }
        if isShowingCachedData, let cachedAt {
            let time = L10n.dateTime(cachedAt)
            lines.append(L10n.t("当前显示缓存 · \(time)", "Showing cached data · \(time)"))
        }
        for bus in buses {
            let rx = bus.rxCount.map(String.init) ?? "—"
            let tx = bus.txAccepted.map(String.init) ?? "—"
            lines.append("· \(bus.displayName) \(bus.stateText) rx=\(rx) tx=\(tx)")
        }
        if let ota = otaStatus?.objectValue {
            let stage = ota["stage"]?.stringValue ?? "-"
            let attempt = ota["attempt"]?.displayText ?? "-"
            let error = ota["error"]?.stringValue ?? ""
            lines.append("OTA stage=\(stage) attempt=\(attempt) error=\(error.isEmpty ? "-" : error)")
        }
        return lines.joined(separator: "\n")
    }

    /// 生成诊断包 zip：摘要 + 网络日志 CSV + 最近一次快照 JSON。
    func makeDiagnosticsArchive() throws -> URL {
        let stamp = Self.diagnosticsStamp.string(from: Date())
        let log = NetworkLog.shared.snapshot()
        let iso = ISO8601DateFormatter()
        var csv = "time,method,path,query,status,durationMs,bytes,error\n"
        for entry in log {
            let fields = [
                iso.string(from: entry.date),
                entry.method,
                entry.path,
                entry.query.replacingOccurrences(of: ",", with: ";"),
                entry.statusCode.map(String.init) ?? "",
                String(entry.durationMs),
                String(entry.bytes),
                (entry.error ?? "").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: ",", with: ";"),
            ]
            csv += fields.joined(separator: ",") + "\n"
        }
        let snapshot = (try? JSONEncoder().encode(mergedStats)) ?? Data("{}".utf8)
        let archive = ZipArchive.make(entries: [
            ("diagnostics.txt", Data(diagnosticsSummary.utf8)),
            ("network-log.csv", Data(csv.utf8)),
            ("snapshot.json", snapshot),
        ])
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("P4CAN-diagnostics-\(stamp).zip")
        try archive.write(to: url, options: .atomic)
        return url
    }

    private static let diagnosticsStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    /// 把系统网络错误翻成“能照做”的中文提示。
    ///
    /// URLSession 的本地化错误对车主没意义（"The request timed out."），
    /// 这里按失败类型给出下一步动作，避免用户只能反复重试。
    static func friendly(_ error: Error) -> String {
        if let apiError = error as? P4APIError { return L10n.chinese(deviceMessage(apiError)) }
        if let upload = error as? P4UploadInterrupted { return upload.description }
        guard let urlError = error as? URLError else { return error.localizedDescription }
        switch urlError.code {
        case .timedOut:
            return L10n.t("设备响应超时：确认手机仍连在 P4-CAN 的热点上，或稍后重试", "The device timed out. Make sure the phone is still on the P4-CAN hotspot, or try again later.")
        case .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet:
            return L10n.t("连不上设备：检查「设置 → 设备地址」是否为设备当前 IP，并确认已连上它的 Wi-Fi", "Cannot reach the device. Check that the device address is its current IP and that the phone is on its Wi-Fi.")
        case .dnsLookupFailed:
            return L10n.t("地址解析失败：设备地址应为 IP，例如 192.168.4.1", "Address lookup failed. Use an IP address such as 192.168.4.1.")
        case .appTransportSecurityRequiresSecureConnection:
            return L10n.t("系统拦截了明文连接：设备地址需以 http:// 开头", "The system blocked a plain-text connection. The address must start with http://.")
        case .cancelled:
            return L10n.t("请求已取消", "Request cancelled")
        default:
            return urlError.localizedDescription
        }
    }

    /// 固件错误码 → 可执行的中文提示。
    ///
    /// 固件把「为什么不允许」直接写在 `error` 里（多为英文常量），App 以前原样透传，
    /// 用户只看到 `lab-disabled` / `ALREADY_ACTIVE` 这类字符串。这里按语义翻译，
    /// 保留原文的接口留给诊断（网络日志里仍记录原始 error）。
    private static func deviceMessage(_ error: P4APIError) -> String {
        guard let raw = error.deviceError else { return error.message }
        // 中文提示由下方映射翻译；英文界面直接显示固件返回的英文原文
        if L10n.isEnglish { return raw }
        if let mapped = deviceErrorText[raw] { return mapped }

        // 前缀类：`<Action> unavailable for current profile/topology`、
        // `<xxx> requires ...`、`... must be ...` 等带参数的文案。
        if raw.hasPrefix("driver monitoring control unavailable") {
            return "当前车型不支持驾驶员监控控制（DMS）"
        }
        if raw.hasPrefix("ISA suppression unavailable") {
            return "当前车型不支持 ISA 抑制"
        }
        if raw.hasPrefix("NAG unavailable") || raw.hasPrefix("NAG method unavailable") {
            return "当前车型/拓扑不支持该 NAG 方式"
        }
        if raw.hasPrefix("Confirm-Free unsupported") {
            return "当前车型不支持「免确认」"
        }
        if raw.hasPrefix("Advanced EAP unavailable") {
            return "当前拓扑不支持高级 EAP"
        }
        if raw.hasPrefix("AP Pedal / Regen Profile requires") {
            return "该踏板/回充档位需要车型支持 0x334 报文"
        }
        if raw.hasPrefix("Legacy TSL9 route selector unavailable") {
            return "当前车型不支持旧版 TSL9 通道选择"
        }
        if raw.hasPrefix("banned car not supported") {
            return "当前车型不支持「封禁车辆」"
        }
        if raw.hasPrefix("invalid topology") || raw == "Invalid vehicle topology" || raw == "missing topology" {
            return "车型拓扑与当前车辆不匹配，请先在「设置 → 车型」确认识别结果"
        }
        if raw.hasPrefix("mixed-hw3-settings") || raw.hasPrefix("hw3-unsupported-profile") {
            return "HW3 相关设置与当前车型不匹配"
        }
        if raw.contains("must be") || raw.hasPrefix("invalid ") || raw.hasPrefix("missing ") {
            return "参数未通过设备校验：\(raw)"
        }
        if raw.contains("still active") || raw == "CSV export active" || raw == "capture busy or NVS write failed" {
            return "捕获或导出仍在进行，请等它结束再操作"
        }
        if raw.contains("still in progress") {
            return "上一步还没结束，请稍后重试"
        }
        if raw.contains("requires") {
            return "设备要求满足前置条件：\(raw)"
        }

        switch error.status {
        case 403:
            return "设备拒绝了该操作（HTTP 403）：\(raw)"
        case 409:
            return "设备当前状态不允许该操作（HTTP 409）：\(raw)"
        case 410:
            return "该功能在当前固件中已不可用（HTTP 410）：\(raw)"
        case 503:
            return "设备忙或正在重启（HTTP 503）：\(raw)"
        default:
            return error.message
        }
    }

    /// 高频固件错误常量的中文释义（与 `web_api.h` 的 `send(4xx, ...)` 对齐）。
    private static let deviceErrorText: [String: String] = [
        "ALREADY_ACTIVE": "上一次操作还没结束，请先停止或等它完成",
        "NO_FRAME": "还没收到整车对应报文：车辆需上电，相关总线在线",
        "SOURCE_MISMATCH": "触发入口与配置不一致：请到「蓝牙」页确认 S3XY 按键设置",
        "TURN_SIGNAL_ACTIVE": "转向灯注入进行中，请等转向结束再试",
        "SEND_FAILED": "CAN 发送失败，已停止并恢复",
        "CAN_EPOCH_CHANGED": "CAN 总线重启过，操作已停止；请重新触发",
        "STALKLESS_UNSUPPORTED": "当前车型为无拨杆版本，不支持拨杆注入",
        "NO_STOCK_TEMPLATE": "还没捕获到整车原始帧：先让车辆上报一次拨杆状态",
        "HOLD_DISABLED": "「按住拨杆爆闪」已关闭",
        "USER_STOP": "已手动停止",
        "COMPLETE": "已完成并恢复",
        "LAB disabled": "实验室功能未开启：请先在「实验室」页打开总开关",
        "lab-disabled": "实验室功能未开启：请先在「实验室」页打开总开关",
        "bluetooth disabled": "蓝牙已关闭：请先在「蓝牙」页打开总开关",
        "BLE shutdown still in progress": "蓝牙正在关闭，请稍后再开",
        "not available in setup mode": "设备处于 Setup 模式，该操作被禁用；请先完成配网",
        "CAN stopped for maintenance; reboot required": "CAN 已因维护停止，需要重启设备",
        "capture or CSV export still active": "捕获或 CSV 导出仍在进行，请等它结束",
        "CSV export active": "CSV 导出仍在进行，请等它结束",
        "capture busy or NVS write failed": "捕获正忙，或参数写入失败；请稍后重试",
        "confirm free unsupported": "当前车型不支持免确认",
        "empty name": "名称不能为空",
        "missing ssid": "请填写 Wi-Fi 名称",
        "already registered": "该设备已注册",
        "device not found": "设备未找到",
        "invalid action": "动作无效，请重新选择",
        "invalid confirm": "确认参数无效",
        "invalid gesture": "手势参数无效",
        "invalid mode": "模式参数无效",
        "invalid profile": "车型配置无效",
        "invalid timing": "时序参数无效",
        "invalid bus": "总线参数无效",
        "invalid enabled": "开关参数无效",
        "settings not supplied": "没有提交任何设置",
        "no setting supplied": "没有提交任何设置",
        "restore not allowed for current state/profile": "当前状态/车型不允许恢复",
        "CAN stop not confirmed; retry reboot": "CAN 停止未确认，请重试重启",
        "Mode H profiles retired; Mode H uses one engine": "Mode H 已改为单一引擎，旧的档位配置不再生效",
    ]
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return [] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
