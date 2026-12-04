import SwiftUI

/// TSL9 蓝牙模块：连接、密码、模块信息、车辆状态（只读）。
///
/// 协议是社区逆向整理的，不是官方文档；这里只做读取，不做车控写入。
/// 模拟器没有蓝牙，用「虚拟设备」看界面。
struct TSL9View: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var password = ""
    @State private var showPassword = false

    private var device: TSL9Device { environment.tsl9 }

    var body: some View {
        List {
            connectionSection
            if device.info != nil || device.isReady {
                moduleSection
                if device.auth != .accepted { authSection }
            }
            if let status = device.status { vehicleSection(status) }
            #if DEBUG
            virtualSection
            #endif
            footer
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle("TSL9")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            #if DEBUG
            // 模拟器没有蓝牙：SIMCTL_CHILD_P4CAN_TSL9_VIRTUAL=1 直接载入虚拟数据看界面。
            if ProcessInfo.processInfo.environment["P4CAN_TSL9_VIRTUAL"] == "1" {
                device.loadVirtualDevice()
            }
            #endif
            device.prepare()
            device.startPolling()
        }
        .onDisappear { device.stopPolling() }
    }

    // MARK: - 连接

    private var connectionSection: some View {
        Section {
            switch device.link {
            case .unsupported:
                Label(L10n.t("这个环境没有蓝牙（模拟器不支持），请用真机", "Bluetooth is unavailable here (the simulator has none); use a real device"),
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Color.p4Warn)
            case .unauthorized:
                Label(L10n.t("没有蓝牙权限：设置 → P4管家 → 蓝牙", "No Bluetooth permission: Settings → P4管家 → Bluetooth"),
                      systemImage: "lock")
                    .font(.footnote)
                    .foregroundStyle(Color.p4Err)
            case .poweredOff:
                Label(L10n.t("蓝牙已关闭", "Bluetooth is off"), systemImage: "bolt.slash")
                    .font(.footnote)
                    .foregroundStyle(Color.p4Warn)
            case .ready:
                let fw = device.info?.fwVersion ?? ""
                LabeledContent(L10n.t("已连接", "Connected"),
                               value: fw.isEmpty ? "" : L10n.t("固件 ", "fw ") + fw)
                Button(L10n.t("断开", "Disconnect"), role: .destructive) { device.disconnect() }
            case .connecting, .discovering:
                HStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.t("连接中…", "Connecting…"))
                    Spacer()
                }
            case .scanning:
                HStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.t("搜索中…", "Scanning…"))
                    Spacer()
                    Button(L10n.t("停止", "Stop")) { device.stopScan() }
                }
            case .failed(let reason):
                Label(L10n.t("连接失败：\\(reason)", "Failed: \\(reason)"), systemImage: "xmark.octagon")
                    .font(.footnote)
                    .foregroundStyle(Color.p4Err)
            case .idle:
                EmptyView()
            }

            if !device.isReady {
                if device.found.isEmpty {
                    Button {
                        device.scan()
                    } label: {
                        Label(L10n.t("搜索 TSL9 设备", "Scan for TSL9 devices"), systemImage: "dot.radiowaves.left.and.right")
                    }
                    .disabled(device.link.isBusy)
                } else {
                    ForEach(device.found) { item in
                        Button {
                            device.connect(item)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).foregroundStyle(.primary)
                                    Text(item.id.uuidString.prefix(8)).font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(item.rssi) dBm").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        } header: {
            Text(L10n.t("蓝牙连接", "Bluetooth"))
        } footer: {
            Text(L10n.t("连接前先在车机旁通电。搜索只列出名字含 TSL 或广播 FFF0 服务的设备。",
                        "Power the module near the car first. Only devices whose name contains TSL or that advertise FFF0 are listed."))
        }
    }

    // MARK: - 模块信息

    private var moduleSection: some View {
        Section(L10n.t("模块", "Module")) {
            if let info = device.info {
                LabeledContent(L10n.t("蓝牙版本", "Bluetooth"), value: info.btVersion)
                LabeledContent(L10n.t("固件版本", "Firmware"), value: info.fwVersion)
                LabeledContent(L10n.t("允许读车辆状态", "Vehicle reads"),
                               value: info.vehicleReadsAllowed ? L10n.t("是", "Yes") : L10n.t("否", "No"))
            } else {
                Text(L10n.t("等待模块回复…", "Waiting for the module…"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            LabeledContent(L10n.t("收到帧数", "Frames"), value: "\(device.rxFrames)")
        }
    }

    // MARK: - 密码

    private var authSection: some View {
        Section {
            HStack {
                SecureField(L10n.t("模块密码", "Module password"), text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .onSubmit { submit() }
                Button(L10n.t("验证", "Verify")) { submit() }
                    .buttonStyle(.bordered)
                    .disabled(password.isEmpty)
            }
            if device.auth == .rejected {
                Label(L10n.t("密码不对，已拒绝", "Rejected"), systemImage: "xmark.circle")
                    .font(.footnote)
                    .foregroundStyle(Color.p4Err)
            }
            TSL9PasswordStoreView()
        } header: {
            Text(L10n.t("密码验证", "Password"))
        } footer: {
            Text(L10n.t("密码只存在本机钥匙串，用来向模块证明是你本人。验证通过前不读车辆状态。",
                        "The password is stored in the local keychain and proves it is you. Vehicle status is not read before it passes."))
        }
    }

    private func submit() {
        device.submitPassword(password)
        password = ""
    }

    // MARK: - 车辆状态

    private func vehicleSection(_ status: TSL9VehicleStatus) -> some View {
        Section {
            LabeledContent(L10n.t("车速", "Speed"), value: status.speedKph.map { String(format: "%.0f km/h", $0) } ?? "—")
            LabeledContent(L10n.t("挡位", "Gear"), value: status.gear ?? "—")
            LabeledContent(L10n.t("电量", "Battery"), value: status.socPct.map { String(format: "%.0f%%", $0) } ?? "—")
            if let odometer = status.odometerKm {
                LabeledContent(L10n.t("里程", "Odometer"), value: String(format: "%.1f km", odometer))
            }
            if let cabin = status.cabinC {
                LabeledContent(L10n.t("车内温度", "Cabin"), value: String(format: "%.1f °C", cabin))
            }
            if let outside = status.outsideC {
                LabeledContent(L10n.t("车外温度", "Outside"), value: String(format: "%.1f °C", outside))
            }
            LabeledContent(L10n.t("前 / 后备箱", "Frunk / trunk"),
                           value: "\(status.frunkOpen == true ? L10n.t("开", "Open") : L10n.t("关", "Closed")) / \(status.trunkOpen == true ? L10n.t("开", "Open") : L10n.t("关", "Closed"))")
            Text(L10n.t("更新于 ", "Updated ") + status.receivedAt.formatted(date: .omitted, time: .standard))
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text(L10n.t("车辆状态（只读）", "Vehicle status (read-only)"))
        } footer: {
            Text(L10n.t("数据由模块每秒上报一次。字段来自社区逆向记录，未在实车逐项核对。",
                        "Reported about once a second. Field layout comes from community reverse engineering and is not verified item by item on a real car."))
        }
    }

    // MARK: - 调试

    #if DEBUG
    private var virtualSection: some View {
        Section {
            Button(L10n.t("载入虚拟设备数据", "Load virtual device data")) {
                device.loadVirtualDevice()
            }
            Text(L10n.t("仅调试版：模拟器没有蓝牙，用它看界面和仪表台效果。", "Debug builds only: the simulator has no Bluetooth."))
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text(L10n.t("调试", "Debug"))
        }
    }
    #endif

    private var footer: some View {
        Section {
            Text(L10n.t("只读功能：读取模块信息与车辆状态。门锁、座椅、灯光等写入功能未包含在这一版。",
                        "Read-only for now: module info and vehicle status. Lock, seat and lighting writes are not included in this version."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// 已保存密码的状态与清除。
private struct TSL9PasswordStoreView: View {
    @State private var hasSaved = TSL9PasswordStore.load() != nil

    var body: some View {
        if hasSaved {
            Button(L10n.t("清除已保存的密码", "Forget saved password"), role: .destructive) {
                TSL9PasswordStore.clear()
                hasSaved = false
            }
        }
    }
}
