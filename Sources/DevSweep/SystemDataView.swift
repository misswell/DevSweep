import AppKit
import SwiftUI

/// 独立于目录树和清理列表，只在用户点击检查后访问这三个位置。
struct SystemDataView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var results: [SystemDataLocation: StorageMeasurement] = [:]
    @State private var isChecking = false
    @State private var current: SystemDataLocation?
    private let home = FileManager.default.homeDirectoryForCurrentUser

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("系统数据排查", systemImage: "internaldrive")
                .font(.title2.bold())
            Text("这里只读检查三个常见位置，显示的占用不代表可清理空间。系统数据总量请在「系统设置 → 通用 → 储存空间」查看。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(SystemDataLocation.allCases, id: \.self) { location in
                        row(location)
                    }
                }
            }
            Divider()
            HStack {
                Label("不会删除文件或重建索引", systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isChecking ? "检查中…" : results.isEmpty ? "检查占用" : "重新检查") {
                    results.removeAll()
                    isChecking = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(isChecking)
            }
        }
        .padding(22)
        .frame(minWidth: 520, idealWidth: 660, minHeight: 390, idealHeight: 522)
        .task(id: isChecking) {
            guard isChecking else { return }
            for location in SystemDataLocation.allCases {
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
        }
    }
}
