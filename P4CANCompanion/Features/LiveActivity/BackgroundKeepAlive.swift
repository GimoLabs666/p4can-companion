import Foundation
#if canImport(AVFoundation) && !targetEnvironment(macCatalyst)
import AVFoundation

/// 开着实时活动时让 App 在后台继续轮询设备。
///
/// iOS 在后台约 30 秒后挂起 App，挂起后轮询停止，锁屏与灵动岛就停在最后一帧，
/// 5 分钟后变成「数据已过期」。实时活动的内容只能由 App 进程（或 APNs 推送）更新，
/// 这台设备在局域网里，没有服务器可推，只能保持进程存活。
///
/// 做法：后台音频模式 + 循环播放一段静音 PCM。
/// - 会话类别 `.playback` + `.mixWithOthers`：不打断音乐、导航语音，不出现在「正在播放」。
/// - 音量为 0，不会有任何声音。
/// - 只在「实时活动开着 + App 在后台」时运行，回到前台或关闭实时活动立即停止。
/// - 被电话等中断后自动恢复。
@MainActor
final class BackgroundKeepAlive {

    static let shared = BackgroundKeepAlive()

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var observers: [NSObjectProtocol] = []

    private(set) var isRunning = false

    func start() {
        guard !isRunning else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            #if DEBUG
            NSLog("[P4LA] keepalive session failed %@", String(describing: error))
            #endif
            return
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000) else {
            #if DEBUG
            NSLog("[P4LA] keepalive buffer failed")
            #endif
            return
        }
        buffer.frameLength = buffer.frameCapacity   // 1 秒静音（缓冲区默认全 0）

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0
        do {
            try engine.start()
        } catch {
            #if DEBUG
            NSLog("[P4LA] keepalive engine failed %@", String(describing: error))
            #endif
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()

        self.engine = engine
        self.player = player
        isRunning = true
        #if DEBUG
        NSLog("[P4LA] keepalive started")
        #endif
        observeInterruptions()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func observeInterruptions() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.ended.rawValue else { return }
            MainActor.assumeIsolated { self?.restart() }
        })
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        })
    }

    private func restart() {
        guard isRunning else { return }
        stop()
        start()
    }
}

#else

@MainActor
final class BackgroundKeepAlive {
    static let shared = BackgroundKeepAlive()
    private(set) var isRunning = false
    func start() {}
    func stop() {}
}

#endif
