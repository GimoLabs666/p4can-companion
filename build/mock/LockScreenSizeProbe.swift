// 测量锁屏实时活动卡片的布局高度（系统上限 160 pt，超出部分在真机上被裁掉）。
// 构建（在仓库根目录）：
// xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios17.0-simulator -parse-as-library P4CANWidget/CanActivityAttributes.swift P4CANWidget/CanActivityWidget.swift build/mock/LockScreenSizeProbe.swift -o .derived/lockscreen-size-probe
// 运行：xcrun simctl spawn booted "$PWD/.derived/lockscreen-size-probe"
import SwiftUI
import UIKit

@main
struct LockScreenSizeProbe {
    @MainActor
    static func main() {
        let full = [
            CanBusActivityState(name: "CAN 1 · BODY", online: true, detail: "RUNNING", shortName: "BODY", rxPerSecond: 1200),
            CanBusActivityState(name: "CAN 2 · CHASSIS", online: true, detail: "RUNNING", shortName: "CHASSIS", rxPerSecond: 960),
            CanBusActivityState(name: "CAN 3 · PARTY", online: false, detail: "OFF", shortName: "PARTY", rxPerSecond: nil),
        ]
        var failures = 0
        for language in ["zh", "zh-Hant", "en"] {
            for (label, buses, soc) in [("full", full, 62.0 as Double?), ("no-battery", full, nil), ("waiting", [], nil)] {
                let state = CanActivityAttributes.ContentState(
                    buses: buses, nagEnabled: true, blinkEnabled: false, tlsscEnabled: true,
                    gear: "D", vehicleModel: "Model Y Performance (Juniper)", updatedAt: Date(),
                    vehicleArtwork: nil, apActive: true, noaActive: false, torque: 1.3,
                    batterySoc: soc, rangeKm: soc == nil ? nil : 312, language: language, vehicleVariant: nil)
                for width in [343.0, 370.0] {
                    for size in [DynamicTypeSize.large, .xxxLarge] {
                        let view = LockScreenView(state: state, deviceName: "192.168.4.1", isStale: false)
                            .environment(\.dynamicTypeSize, size)
                        let host = UIHostingController(rootView: view)
                        let height = host.sizeThatFits(in: CGSize(width: width, height: 1000)).height
                        let ok = height <= 160
                        if !ok { failures += 1 }
                        print("\(ok ? "✅" : "❌") \(language) \(label) w=\(Int(width)) \(size) h=\(String(format: "%.1f", height))")
                    }
                }
            }
        }
        print(failures == 0 ? "ALL FIT" : "\(failures) OVER 160pt")
        exit(failures == 0 ? 0 : 1)
    }
}
