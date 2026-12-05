import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?

    /// 全局共享的应用状态（连接状态、轮询、命令执行）。
    private let environment = AppEnvironment()

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = RootTabBarController(environment: environment)
        window.overrideUserInterfaceStyle = environment.appearance.userInterfaceStyle
        window.makeKeyAndVisible()
        self.window = window

        // 设置 → 外观：SwiftUI 与 UIKit 页面都跟随窗口样式，避免只改一半。
        environment.onAppearanceChange = { [weak self] in
            self?.window?.overrideUserInterfaceStyle = self?.environment.appearance.userInterfaceStyle ?? .unspecified
        }

        #if targetEnvironment(macCatalyst)
        // Mac 窗口尺寸约束：单列信息流最舒服的宽度区间，避免被拉成超宽横条。
        if let restrictions = windowScene.sizeRestrictions {
            restrictions.minimumSize = CGSize(width: 460, height: 640)
            restrictions.maximumSize = CGSize(width: 1180, height: 1600)
        }
        windowScene.title = "P4管家"
        #endif

        environment.start()
        #if DEBUG
        // 本地联调：P4CAN_LA_TEST=1 直接起一个假数据的实时活动（不依赖设备连接）。
        environment.startDebugLiveActivityIfRequested()
        #endif
    }

    /// 回前台：立即刷新一次并恢复轮询，停止后台保活。
    func sceneDidBecomeActive(_ scene: UIScene) {
        endBackgroundTask()
        environment.enterForeground()
        UpdatePrompt.checkIfDue(from: window)
    }

    /// 被系统遮挡（控制中心、来电横幅）：没有开实时活动时停掉轮询，省电也避免和设备抢连接；
    /// 开着实时活动时继续轮询，锁屏与灵动岛保持更新。
    func sceneWillResignActive(_ scene: UIScene) {
        if !environment.liveActivityEnabled { environment.stop() }
    }

    /// 进入后台：开着实时活动时用静音音频保活继续轮询，锁屏与灵动岛持续更新；
    /// 没开实时活动就停止轮询。
    ///
    /// 以前只靠 `beginBackgroundTask` 撑约 30 秒，之后 App 被挂起，锁屏一直停在旧数据，
    /// 5 分钟后整张卡变成「数据已过期」。
    func sceneDidEnterBackground(_ scene: UIScene) {
        endBackgroundTask()
        // 保活音频启动前的这几百毫秒用后台任务兜住。
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "LiveActivityStart") { [weak self] in
            self?.endBackgroundTask()
        }
        environment.enterBackground()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.endBackgroundTask()
        }
    }

    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
