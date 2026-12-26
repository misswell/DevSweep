import SwiftUI

struct ChromeModelView: View {
    @ObservedObject var store: DevSweepStore
    @State private var pending: ChromeModelAction?
    @State private var copied = false

    private var busy: Bool { store.inspectingChrome || store.isScanning || store.isCleaning }
    private var running: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: ChromeModelSettings.bundleID).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let error = store.chromeError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .textSelection(.enabled)
            } else if let message = store.chromeMessage {
                Label(message, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            if running {
                Label("Chrome 正在运行。请用 ⌘Q 完全退出后再清理或修改偏好。", systemImage: "info.circle")
                    .font(.callout)
            }
            models
            settings
            nativeSettings
        }
        .onAppear { store.manageChrome(.refresh) }
        .onChange(of: store.isScanning) { scanning in
            if scanning { pending = nil } else { store.manageChrome(.refresh) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !busy && pending == nil { store.manageChrome(.refresh) }
        }
        .confirmationDialog(title, isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { action in
            Button(buttonTitle(action), role: .destructive) {
                pending = nil
                store.manageChrome(action)
            }
            Button("取消", role: .cancel) { pending = nil }
        } message: { action in
            Text(confirmation(action))
        }
    }

    private var models: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                if let inventory = store.chromeModels {
                    if let warning = inventory.warning {
                        Label(warning + "。未核实的内容不计入已识别占用。", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    if !inventory.versions.isEmpty {
                        Text("已识别 \(inventory.versions.count) 个版本，共 \(inventory.bytes.devSweepFileSize)")
                            .font(.title3.bold())
                        ForEach(inventory.versions, id: \.path) { version in
                            Divider()
                            versionRow(version)
                        }
                    } else if inventory.warning == nil {
                        Text("未发现可识别的本地模型").font(.headline)
                    } else {
                        Text("占用未核实").font(.headline)
                    }
                } else {
                    ProgressView("正在检查模型目录…").controlSize(.small)
                }
                Text("单次清理只把所选版本移入废纸篓。保留设备端 AI 时，Chrome 可能重新下载。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        } label: { Label("本机模型", systemImage: "internaldrive") }
    }

    private func versionRow(_ version: ChromeModelInventory.Version) -> some View {
        let protected = PathWhitelist.overlaps(version.path, protectedPaths: store.whitelistedPaths)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("模型 \(version.label)").font(.headline)
                Text(version.path.devSweepDisplayPath)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(version.path.path).textSelection(.enabled)
            }
            Spacer()
            Text(version.bytes.devSweepFileSize).monospacedDigit()
            Button(protected ? "白名单已保护" : "仅清理一次…") { pending = .trash(version) }
                .disabled(protected || busy || running || store.chromeSetting == .managed)
        }
    }

    private var settings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if let setting = store.chromeSetting {
                    HStack {
                        Text(setting.title).font(.headline)
                        Spacer()
                        if setting.canChange {
                            Toggle("禁止重新下载", isOn: Binding(
                                get: { setting == .disabled },
                                set: { pending = .setEnabled(!$0, expected: setting) }
                            ))
                            .toggleStyle(.switch)
                            .disabled(busy || running || store.chromeSettingProtected)
                        }
                    }
                    if store.chromeSettingProtected {
                        Label("白名单已保护 Chrome 设置或模型。", systemImage: "lock.shield")
                    }
                } else {
                    Text("等待核实 Chrome 偏好…")
                }
                Text("禁止重新下载会关闭设备端生成式 AI，影响本机此 Chrome 安装下的所有个人资料。再次允许后，Chrome 可按需下载模型。")
                Text("这里显示磁盘上的用户偏好。Chrome 启动后如何执行，以浏览器设置和组织政策为准。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        } label: { Label("设备端 AI 与自动下载", systemImage: "arrow.down.circle") }
    }

    private var nativeSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("在 Chrome 中管理", systemImage: "globe").font(.headline)
            Text("在地址栏打开下方地址，找到「设备端 AI」。关闭后由 Chrome 移除模型并停止下载，重新打开即可恢复。")
            HStack {
                Text(ChromeModelSettings.settingsAddress).font(.body.monospaced()).textSelection(.enabled)
                Button(copied ? "已复制" : "复制地址") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(ChromeModelSettings.settingsAddress, forType: .string)
                }
                Link("Google 官方说明", destination: URL(string: "https://support.google.com/chrome/answer/16961953")!)
            }
            if store.chromeModels?.inaccessible == true || store.chromeSetting == .unavailable {
                Text("如因 macOS 权限无法读取，可直接使用上面的 Chrome 设置，也可在系统设置中检查 DevSweep 的完全磁盘访问权限。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("查看完全磁盘访问权限") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .padding(14)
    }

    private var title: String {
        guard let pending else { return "确认操作？" }
        return buttonTitle(pending) + "？"
    }

    private func buttonTitle(_ action: ChromeModelAction) -> String {
        switch action {
        case .trash: return "将此模型移入废纸篓"
        case .setEnabled(let enabled, _): return enabled ? "恢复设备端 AI 和下载" : "关闭设备端 AI 并禁止重新下载"
        case .refresh: return "重新检测"
        }
    }

    private func confirmation(_ action: ChromeModelAction) -> String {
        switch action {
        case .trash(let version):
            return "仅处理 \(version.label)（\(version.bytes.devSweepFileSize)）。清空废纸篓后才会释放空间。此操作不会更改下载偏好。\n\n\(version.path.devSweepDisplayPath)"
        case .setEnabled(let enabled, _):
            let effect = enabled ? "Chrome 下次启动后可以重新下载模型，可能占用数 GB 空间。"
                : "Chrome 下次启动后可能移除已下载的模型，依赖这些模型的功能将停用。"
            return effect + "\n\nDevSweep 将直接修改 Chrome Local State 中的设备端 AI 偏好。这是非官方方式，版本更新可能改变其效果。也可取消后在 Chrome 设置中操作。"
        case .refresh: return ""
        }
    }
}

private extension ChromeModelSettings {
    var title: String {
        switch self {
        case .defaultEnabled: return "遵循浏览器默认值（允许下载）"
        case .enabled: return "已允许下载"
        case .disabled: return "偏好已设为禁止下载"
        case .managed: return "由组织政策管理，无法直接修改"
        case .unsupported: return "未找到支持直接修改的 Chrome 版本"
        case .unavailable: return "无法核实下载偏好"
        }
    }
}
