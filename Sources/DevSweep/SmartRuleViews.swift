import SwiftUI

struct SmartRuleRequest: Identifiable {
    enum Action {
        case add([CacheItem], ordinaryCount: Int)
        case upgrade(QuickCleanEntry)
    }

    let id = UUID()
    let rules: [SmartRule]
    let action: Action
}

struct SmartRuleSheet: View {
    @EnvironmentObject private var store: DevSweepStore
    @Environment(\.dismiss) private var dismiss
    let request: SmartRuleRequest

    @State private var smart = false
    @State private var previews: [String: [QuickCleanSnapshot]] = [:]

    private var upgrading: Bool {
        if case .upgrade = request.action { return true }
        return false
    }

    private var ready: Bool {
        request.rules.allSatisfy { previews[$0.id] != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(upgrading ? "升级为智能收藏" : "加入常用清理", systemImage: "bolt.fill")
                .font(.title2.weight(.semibold))
            switch request.action {
            case let .add(items, ordinaryCount):
                Picker("收藏范围", selection: $smart) {
                    Text("仅当前路径（\(items.count) 项）").tag(false)
                    Text("智能收藏（\(request.rules.count) 条规则）").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if ordinaryCount > 0 {
                    Text("其中 \(ordinaryCount) 项没有规则，仍按原方式处理。模拟器每次删除需确认，系统级缓存需手动处理。")
                        .font(.callout)
                }
            case let .upgrade(entry):
                Text("升级后将按下方模板匹配，同类固定收藏会合并。")
                RulePath(path: entry.path)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("普通收藏长期授权清理原路径重新生成的缓存。智能收藏还会包含现在和以后符合模板的其他路径。")
                Text("一键清理会将可清理项移入废纸篓。开启常用清理定时任务后，也会自动清理这些项目。白名单、相关程序运行中、近 30 分钟有改动或状态不明的智能匹配项会跳过。")
                if request.rules.contains(where: { $0.template.contains("{32 位标识}") }) {
                    Text("微信开发者工具会匹配同一目录下所有 32 位标识中的同类缓存，包括以后出现的新标识，范围可能跨账号。")
                        .foregroundStyle(.orange)
                }
                Text("智能规则会取代同类及冲突的父目录收藏。可展开排除单条路径，或移除整条规则。")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(request.rules) { rule in
                        RulePreviewCard(rule: rule, matches: previews[rule.id])
                    }
                }
                .padding(1)
            }
            .frame(height: 220)

            Divider()
            HStack {
                if upgrading {
                    Toggle("授权按此规则长期清理", isOn: $smart)
                        .toggleStyle(.checkbox)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(upgrading ? "确认升级" : (smart ? "授权智能收藏" : "仅加入当前路径")) {
                    switch request.action {
                    case let .add(items, _):
                        store.addToQuickClean(items, authorizedRules: smart ? Set(request.rules) : [])
                    case let .upgrade(entry):
                        store.upgradeToSmart(entry)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(store.isScanning || store.isCleaning || (upgrading && !smart) || (smart && !ready))
            }
        }
        .padding(22)
        .frame(width: 600)
        .task(id: request.id) { @MainActor in
            let preview = store.previewProvider()
            for rule in request.rules {
                guard !Task.isCancelled else { return }
                let matches = await Task.detached(priority: .userInitiated) {
                    preview(rule)
                }.value
                guard !Task.isCancelled else { return }
                previews[rule.id] = matches
            }
        }
    }
}

private struct RulePreviewCard: View {
    let rule: SmartRule
    let matches: [QuickCleanSnapshot]?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(rule.title).font(.headline)
            RulePath(path: rule.template)
            if let matches {
                DisclosureGroup(isExpanded: $expanded) {
                    RuleMatches(matches: matches)
                } label: {
                    Text("匹配 \(matches.count) 项 · \(ruleSize(matches))" + (matches.isEmpty ? " · 暂无缓存" : " · 查看明细"))
                        .font(.callout.monospacedDigit())
                }
                .disabled(matches.isEmpty)
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在检查匹配路径…").foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct SmartRuleRow: View {
    @EnvironmentObject private var store: DevSweepStore
    let rule: SmartRule
    let entry: QuickCleanEntry
    let snapshot: QuickCleanSnapshot?
    let onClean: () -> Void
    @State private var expanded = false

    private var exclusions: [String] { entry.exclusions ?? [] }

    private var matches: [QuickCleanSnapshot] {
        let excluded = Set(exclusions)
        return (snapshot?.matches ?? []).filter { !excluded.contains($0.entry.path) }
    }

    var body: some View {
        let current = matches
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    expanded.toggle()
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .frame(width: 16, height: 24)
                }
                .buttonStyle(.plain)
                .help(expanded ? "收起明细" : "展开匹配和排除路径")
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(rule.title).font(.subheadline.weight(.semibold))
                        Label("智能收藏", systemImage: "sparkles")
                            .font(.caption2)
                            .foregroundStyle(.tint)
                    }
                    RulePath(path: rule.template)
                    if let reason = snapshot?.protection ?? current.lazy.compactMap(\.protection).first {
                        Label(reason, systemImage: "lock.shield")
                            .font(.caption2).foregroundStyle(.orange)
                    } else if let note = snapshot?.note {
                        Text(note).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(snapshot == nil ? "检查中…" : (current.isEmpty ? "暂无缓存" : ruleSize(current)))
                        .font(.subheadline.monospacedDigit().weight(.medium))
                    Text("可清理 \(current.filter(\.canClean).count) / \(current.count) 项 · 排除 \(exclusions.count) 项")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Button("清理", action: onClean)
                    .buttonStyle(.bordered)
                    .disabled(store.isCleaning || snapshot?.canClean != true)
                Menu {
                    Button("移除规则", role: .destructive) {
                        store.removeFromQuickClean(entry)
                    }
                    .disabled(store.isScanning || store.isCleaning)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .help("操作")
            }
            if expanded {
                if !current.isEmpty {
                    RuleMatches(matches: current, entry: entry)
                }
                if !exclusions.isEmpty {
                    Divider()
                    Text("已排除 · 恢复后将重新参与一键和定时清理")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(exclusions, id: \.self) { path in
                        HStack {
                            RulePath(path: path)
                            Spacer()
                            Button("恢复") {
                                store.setExcluded(path, excluded: false, for: entry)
                            }
                            .disabled(store.isScanning || store.isCleaning)
                        }
                    }
                }
            }
        }
    }
}

private struct RuleMatches: View {
    @EnvironmentObject private var store: DevSweepStore
    let matches: [QuickCleanSnapshot]
    var entry: QuickCleanEntry? = nil

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(matches, id: \.entry.path) { match in
                Divider()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        RulePath(path: match.entry.path)
                        if let reason = match.protection {
                            Label(reason, systemImage: "lock.shield")
                                .font(.caption).foregroundStyle(.orange)
                        } else if let note = match.note ?? match.measurement.warning {
                            Text(note).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text(ruleSize([match])).font(.caption.monospacedDigit())
                    if let entry {
                        Button("排除") {
                            store.setExcluded(match.entry.path, excluded: true, for: entry)
                        }
                        .disabled(store.isScanning || store.isCleaning)
                        .help("仅排除此路径，不删除文件")
                    }
                }
            }
        }
    }
}

private struct RulePath: View {
    let path: String

    var body: some View {
        Text(verbatim: path)
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private func ruleSize(_ matches: [QuickCleanSnapshot]) -> String {
    let bytes = matches.reduce(Int64(0)) { $0 + $1.size }
    if matches.allSatisfy(\.isSizeComplete) { return bytes.devSweepFileSize }
    return bytes == 0 ? "大小未知" : "≥ " + bytes.devSweepFileSize
}
