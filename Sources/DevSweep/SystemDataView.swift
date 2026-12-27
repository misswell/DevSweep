import AppKit
import SwiftUI

/// 独立于目录树和清理列表，只在用户点击检查后访问当前分组。
struct SystemDataView: View {
    @Environment(\.dismiss) private var dismiss
    @State var group: SystemDataGroup = .common
    @State private var results: [SystemDataLocation: StorageMeasurement] = [:]
    @State private var isChecking = false
    @State private var current: SystemDataLocation?
    private let home = FileManager.default.homeDirectoryForCurrentUser

    private var checkTitle: String {
        if isChecking { return "检查中…" }
        return group.locations.allSatisfy { results[$0] != nil } ? "重新检查本组" : "检查本组"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("系统数据排查", systemImage: "internaldrive")
                .font(.title2.bold())
            Text("只读检查当前分组，显示的占用不代表可清理空间。系统数据总量请在「系统设置 → 通用 → 储存空间」查看。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("排查范围", selection: $group) {
                ForEach(SystemDataGroup.allCases, id: \.self) { group in
                    Text(group.rawValue).tag(group)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .disabled(isChecking)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(group.locations, id: \.self) { location in
                        row(location)
                    }
                }
            }
            .id(group)
            Divider()
            HStack {
                Label("不会删除文件或重建索引", systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(checkTitle) {
                    for location in group.locations { results[location] = nil }
                    isChecking = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(isChecking)
            }
        }
        .padding(22)
        .frame(minWidth: 520, idealWidth: 660, minHeight: 390, idealHeight: 550)
        .task(id: isChecking) {
            guard isChecking else { return }
            for location in group.locations {
                guard !Task.isCancelled else { return }
                current = location
                let result = await Task.detached(priority: .utility) { [home] in
                    location.inspect(home: home)
                }.value
                // 关闭弹窗后丢弃进行中的结果，也不再访问后续位置。
                guard !Task.isCancelled else { return }
                results[location] = result
            }
            current = nil
            isChecking = false
        }
    }

    private func row(_ location: SystemDataLocation) -> some View {
        let info = location.presentation
        let url = location.url(home: home)
        let result = results[location]

        return GroupBox {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label(info.title, systemImage: info.icon).font(.headline)
                    Spacer()
                    if current == location {
                        ProgressView().controlSize(.small)
                    } else if let result {
                        if result.isComplete || result.allocatedBytes > 0 {
                            Text((result.isComplete ? "" : "≥ ") + result.allocatedBytes.devSweepFileSize)
                                .monospacedDigit().fontWeight(.semibold)
                        } else {
                            Text(result.warning ?? "无法统计").foregroundStyle(.secondary)
                        }
                        if result.state != .failed {
                            Button("在 Finder 中显示") {
                                guard location.canReveal(home: home) else {
                                    results[location] = StorageMeasurement(
                                        allocatedBytes: 0, state: .failed, failureReason: "路径已变化，请重新检查"
                                    )
                                    return
                                }
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                            .controlSize(.small)
                        }
                    } else {
                        Text(isChecking ? "等待检查" : "尚未检查").foregroundStyle(.secondary)
                    }
                }
                Text(url.devSweepDisplayPath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(url.path)
                Text(info.hint).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let result, result.allocatedBytes > 0, let warning = result.warning {
                    Text(warning).font(.caption).foregroundStyle(.orange)
                }
                if location == .spotlight {
                    Link("Apple 聚焦排查指南", destination: URL(string: "https://support.apple.com/zh-cn/102321")!)
                        .font(.caption)
                } else if location == .deviceBackups {
                    Link("Apple 备份管理指南", destination: URL(string: "https://support.apple.com/zh-cn/108809")!)
                        .font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }
}

private extension SystemDataLocation {
    var presentation: (title: String, icon: String, hint: String) {
        switch self {
        case .recordings:
            return ("录屏暂存", "video", "如果桌面上找不到录屏，请到这里查看，先把需要的视频另存一份。")
        case .pasteboardArchives:
            return ("通用剪贴板归档", "doc.on.clipboard", "只统计 archives。不同系统版本的路径可能不同，请勿删除整个剪贴板目录。")
        case .spotlight:
            return ("聚焦（Spotlight）索引", "magnifyingglass", "仅在搜索持续异常时考虑重建。重建期间，搜索结果可能不完整。")
        case .deviceBackups:
            return ("iPhone 和 iPad 本地备份", "externaldrive", "备份可能是恢复设备的唯一副本。请在 Finder 中选中设备，使用「管理备份」。")
        case .iPhoneUpdates:
            return ("iPhone 固件下载", "iphone", "统计整个更新目录。升级或恢复 iPhone 时可能需要其中的固件。")
        case .iPadUpdates:
            return ("iPad 固件下载", "ipad", "统计整个更新目录。升级或恢复 iPad 时可能需要其中的固件。")
        case .systemReports:
            return ("系统诊断报告", "doc.text", "崩溃和卡顿报告有助于排查故障，分享前请检查是否含有个人信息。")
        case .unifiedLogs:
            return ("系统统一日志", "list.bullet.rectangle", "由 macOS 管理的诊断记录。可在「控制台」中查看，请勿手动删除日志库。")
        case .virtualMemory:
            return ("虚拟内存文件", "memorychip", "交换文件的占用会随内存使用情况变化。可在「活动监视器 → 内存」查看内存压力。")
        case .aerialVideos:
            return ("个人航拍壁纸", "photo", "系统下载的航拍视频可能正在用作壁纸或屏幕保护程序。")
        case .sharedAerialVideos:
            return ("共享航拍壁纸", "photo.stack", "部分系统版本把视频存放在共享目录，其他用户也可能正在使用。")
        case .systemUpdates:
            return ("macOS 更新下载", "arrow.down.circle", "这里可能包含尚未安装的更新。请在「系统设置 → 通用 → 软件更新」查看进度。")
        }
    }
}
