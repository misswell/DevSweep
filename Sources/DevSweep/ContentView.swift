import AppKit
import SwiftUI

/// A single compatibility point for the macOS 26 glass redesign.
///
/// `glassEffect` is only available on macOS 26, while DevSweep still supports
/// macOS 13 and older toolchains. The API also only exists in the macOS 26 SDK,
/// so building with an older Xcode fails even inside `#available`; the
/// compile-time check keeps the project buildable there and both paths share
/// the same material fallback.
private struct DevSweepSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            content
                .glassEffect(
                    .regular,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
        } else {
            materialSurface(content)
        }
        #else
        materialSurface(content)
        #endif
    }

    @ViewBuilder
    private func materialSurface(_ content: Content) -> some View {
        content
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.primary.opacity(0.08))
            }
    }
}

private extension View {
    func devSweepSurface(cornerRadius: CGFloat = 12) -> some View {
        modifier(DevSweepSurfaceModifier(cornerRadius: cornerRadius))
    }
}

/// The translucent layer applied above a material background on macOS 26.
/// Older SDKs and older systems simply get the material background unchanged.
private struct DevSweepGlassLayerModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            content.glassEffect(.regular)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private extension View {
    func devSweepGlassLayer() -> some View {
        modifier(DevSweepGlassLayerModifier())
    }
}

struct MiniModeWindowPlacement {
    static func expandedFrame(
        from miniFrame: CGRect,
        normalFrame: CGRect?,
        visibleFrame: CGRect,
        fallbackSize: CGSize = CGSize(width: 1_040, height: 700)
    ) -> CGRect {
        let requestedSize = normalFrame?.size ?? fallbackSize
        let width = min(max(requestedSize.width, 1), max(visibleFrame.width, 1))
        let height = min(max(requestedSize.height, 1), max(visibleFrame.height, 1))

        // Keep the edge closest to the screen center fixed while expanding away
        // from the edge where the mini window currently lives.
        let isOnRightSide = miniFrame.midX >= visibleFrame.midX
        let proposedX = isOnRightSide ? miniFrame.maxX - width : miniFrame.minX
        let proposedY = miniFrame.maxY - height
        let minX = visibleFrame.minX
        let maxX = visibleFrame.maxX - width
        let minY = visibleFrame.minY
        let maxY = visibleFrame.maxY - height

        return CGRect(
            x: min(max(proposedX, minX), maxX),
            y: min(max(proposedY, minY), maxY),
            width: width,
            height: height
        )
    }
}

/// Sidebar 不再用一个 `selectedCategory: String` 承担全部导航。
enum SidebarDestination: Hashable {
    case all
    case projectArtifacts
    case quickClean
    case whitelist
    case backgroundProcesses
    case storageDiscovery
    /// Xcode 空间：按 Xcode 自己的存储语义（可重建 / 需确认 / 手动）分 13 类，
    /// 含模拟器 Runtime 与归档的逐项选择。
    case xcodeStorage
    case chromeModels
    case category(String)

    /// 侧栏页面决定清理范围：「全部项目」是全量，分类页只有该分类；
    /// 其它页面不展示缓存列表，因此没有清理范围。
    func items(from items: [CacheItem]) -> [CacheItem] {
        switch self {
        case .all: return items
        case .projectArtifacts: return items.filter { $0.projectRoot != nil }
        case .category(let category): return items.filter { $0.category == category }
        case .quickClean, .whitelist, .backgroundProcesses, .storageDiscovery, .xcodeStorage, .chromeModels: return []
        }
    }
}

/// 「只看大于」筛选的候选阈值，从 100 MB 到 1 GB。
private struct LargeThresholdOption: Identifiable {
    let label: String
    let megabytes: Int

    var id: Int { megabytes }
}

struct ContentView: View {
    @EnvironmentObject private var store: DevSweepStore
    @EnvironmentObject private var updater: DevSweepSoftwareUpdater
    @State private var destination: SidebarDestination = .all
    @StateObject private var backgroundProcesses = BackgroundProcessStore()
    @StateObject private var storageDiscovery = StorageDiscoveryStore()
    @StateObject private var xcodeRuntimeSource = XcodeRuntimeSource()
    @State private var onlySelected = false
    @State private var onlyQuickClean = false
    @State private var expandedProjectFolders: Set<String> = []
    @AppStorage("DevSweep.onlyLarge") private var onlyLarge = false
    @AppStorage("DevSweep.largeThresholdMB") private var largeThresholdMB = 1_024
    @AppStorage("DevSweep.categorySortOrder") private var categorySortOrderRaw = CategorySortOrder.cleanable.rawValue
    @State private var showingConfirmation = false
    @State private var showingQuickCleanHint = false
    @State private var showingHelp = false
    @State private var showingSettings = false
    @State private var showingScanDetails = false
    @State private var pendingCleanupItems: [CacheItem] = []
    @State private var smartRequest: SmartRuleRequest?
    @State private var pendingQuickCleanItems: [CacheItem] = []
    @State private var savedNormalWindowFrame: NSRect?
    @AppStorage("DevSweep.miniMode") private var miniMode = false
    @AppStorage("DevSweep.quickCleanHintAcknowledged") private var quickCleanHintAcknowledged = false

    private static let largeThresholdOptions: [LargeThresholdOption] = [
        .init(label: "100 MB", megabytes: 100),
        .init(label: "200 MB", megabytes: 200),
        .init(label: "300 MB", megabytes: 300),
        .init(label: "400 MB", megabytes: 400),
        .init(label: "500 MB", megabytes: 500),
        .init(label: "600 MB", megabytes: 600),
        .init(label: "700 MB", megabytes: 700),
        .init(label: "800 MB", megabytes: 800),
        .init(label: "900 MB", megabytes: 900),
        .init(label: "1 GB", megabytes: 1_024),
    ]

    private var largeThreshold: Int64 {
        Int64(largeThresholdMB) * 1_024 * 1_024
    }

    private var largeThresholdLabel: String {
        Self.largeThresholdOptions.first { $0.megabytes == largeThresholdMB }?.label
            ?? "\(largeThresholdMB) MB"
    }

    private var categorySortOrder: CategorySortOrder {
        CategorySortOrder(rawValue: categorySortOrderRaw) ?? .cleanable
    }

    private var sortedCategories: [String] {
        store.categories(orderedBy: categorySortOrder)
    }

    private var showsCacheList: Bool {
        switch destination {
        case .all, .projectArtifacts, .category: return true
        case .quickClean, .whitelist, .backgroundProcesses, .storageDiscovery, .xcodeStorage, .chromeModels: return false
        }
    }

    /// 当前侧栏页面的清理范围，与列表过滤器无关。
    private var scopedItems: [CacheItem] {
        destination.items(from: store.items)
    }

    /// 清理范围 = 当前侧栏页面里勾选的项目；切换分类即切换执行内容。
    private var scopedSelectedItems: [CacheItem] {
        CleanupSelection.selectedItems(from: scopedItems)
    }

    /// 其它分类里仍被勾选的项数，用于提醒「切走不等于取消勾选」。
    private var selectedOutsideScopeCount: Int {
        store.selectedCleanupItems.count - scopedSelectedItems.count
    }

    private var outsideScopeNotice: String? {
        guard selectedOutsideScopeCount > 0 else { return nil }
        return "其它分类还有 \(selectedOutsideScopeCount) 项保持勾选，切换分类或选「全部项目」再处理"
    }

    /// 当前清理范围的名称，用于在底部栏说明「这里清理的是哪一批」。
    private var scopeName: String {
        switch destination {
        case .all: return "全部项目"
        case .projectArtifacts: return "项目构建物"
        case .category(let category): return category
        case .quickClean, .whitelist, .backgroundProcesses, .storageDiscovery, .xcodeStorage, .chromeModels:
            return "当前页面"
        }
    }

    private var bottomBarNotice: String {
        let recoverability: String
        if selectedCleanupIncludesNonRecoverable {
            if scopedSelectedItems.contains(where: { $0.kind == .timeMachineSnapshot }) {
                recoverability = "包含 Time Machine 本地快照，删除后这个还原点无法恢复"
            } else {
                recoverability = "包含官方工具或设备清理，执行后不可从废纸篓恢复"
            }
        } else if scopedSelectedItems.contains(where: { $0.kind == .trashContents }) {
            // 清空内容：目录保留，但被清空的子项同样进入废纸篓，可以逐个恢复，
            // 数量可能很多，措辞要和「删一个目录」区分开。
            recoverability = "将清空所选目录的内容（目录本身保留），子项逐个移入废纸篓"
        } else {
            recoverability = "普通目录将移入废纸篓，可随时恢复"
        }
        guard let outsideScopeNotice else { return recoverability }
        return "\(recoverability)。\(outsideScopeNotice)"
    }

    /// 过滤器只决定「当前看到什么」，永远不影响清理范围。
    private var visibleItems: [CacheItem] {
        scopedItems.filter { item in
            (!onlySelected || item.isSelected)
                && (!onlyQuickClean || store.isQuickClean(item))
                && (!onlyLarge || item.size >= largeThreshold)
        }
    }

    private var selectedCleanupSize: SizeSummary {
        SizeSummary.of(scopedSelectedItems)
    }

    private var scopeTotalSize: SizeSummary {
        SizeSummary.of(scopedItems)
    }

    private var selectedCleanupIncludesNonRecoverable: Bool {
        scopedSelectedItems.contains { $0.kind.isNonRecoverable }
    }

    private var pendingCleanupIncludesNonRecoverable: Bool {
        pendingCleanupItems.contains { $0.kind.isNonRecoverable }
    }

    private var hasScanReport: Bool {
        store.lastReport != nil
    }

    private var headerTitle: String {
        switch destination {
        case .all: return "开发者垃圾清理"
        case .projectArtifacts: return "项目构建物"
        case .quickClean: return "常用清理"
        case .whitelist: return "白名单"
        case .backgroundProcesses: return "后台进程"
        case .xcodeStorage: return "Xcode 空间"
        case .chromeModels: return "Chrome 本地 AI"
        case .storageDiscovery: return "磁盘发现"
        case .category(let category): return category
        }
    }

    private var headerSubtitle: String {
        switch destination {
        case .chromeModels: return "管理 Google Chrome 稳定版下载的设备端生成式模型"
        case .backgroundProcesses: return backgroundProcesses.status
        case .xcodeStorage: return "按可重建性分类清理 Xcode 缓存、Runtime 与归档"
        case .storageDiscovery: return "浏览空间去向；仅明确识别的缓存可加入本次清理"
        default: return store.statusMessage
        }
    }

    private var isHeaderWorking: Bool {
        switch destination {
        case .chromeModels: return store.inspectingChrome || store.isScanning || store.isCleaning
        case .backgroundProcesses: return backgroundProcesses.isWorking
        case .xcodeStorage: return store.isScanning || store.isCleaning || xcodeRuntimeSource.isRefreshing
        case .storageDiscovery: return storageDiscovery.isScanning
        default: return store.isScanning || store.isCleaning
        }
    }

    var body: some View {
        Group {
            if miniMode {
                MiniModeView(
                    hasScanReport: hasScanReport,
                    onExit: exitMiniMode,
                    onCleanup: { items in
                        pendingCleanupItems = items
                        showingConfirmation = true
                    },
                    onAddToQuickClean: { requestAddToQuickClean([$0]) }
                )
            } else {
                NavigationSplitView {
                    sidebar
                        .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 360)
                } detail: {
                    dashboard
                }
                .frame(minWidth: 1_040, minHeight: 700)
            }
        }
        .overlay(alignment: .top) {
            if let notice = store.transientNotice {
                TransientNoticeView(notice: notice)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(notice.id)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.transientNotice)
        .confirmationDialog(
            pendingCleanupItems.count == 1 ? "确认清理「\(pendingCleanupItems[0].name)」？" : "确认清理选中的项目？",
            isPresented: $showingConfirmation,
            titleVisibility: .visible
        ) {
            Button(pendingCleanupIncludesNonRecoverable ? "执行清理" : "移入废纸篓", role: .destructive) {
                let ids = Set(pendingCleanupItems.map(\.id))
                pendingCleanupItems = []
                store.cleanSelected(ids: ids)
            }
            Button("取消", role: .cancel) {
                pendingCleanupItems = []
            }
        } message: {
            Text(verbatim: CleanupSelection.confirmation(for: pendingCleanupItems))
        }
        .sheet(item: $smartRequest) { request in
            SmartRuleSheet(request: request)
        }
        .alert("加入常用清理？", isPresented: $showingQuickCleanHint) {
            Button("加入常用清理") {
                store.addToQuickClean(pendingQuickCleanItems)
                pendingQuickCleanItems = []
            }
            Button("加入并不再提示") {
                quickCleanHintAcknowledged = true
                store.addToQuickClean(pendingQuickCleanItems)
                pendingQuickCleanItems = []
            }
            Button("取消", role: .cancel) {
                pendingQuickCleanItems = []
            }
        } message: {
            Text("普通缓存、可重建的测试缓存、已核实的验收产物、Rust 编译输出和更新安装包加入后，授权以后直接移入废纸篓；清理后同一路径重新生成仍可一键清理。定时清理也会处理这些项目。验收产物只按原路径核验，正在使用或占用不明时跳过。模拟器设备仅收藏，每次删除都需确认且不可恢复；系统级缓存仅收藏供手动处理。清理安装包前请确认相关应用未在更新。")
        }
        .task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            if case .idle = updater.state {
                await updater.checkForUpdates()
            }
        }
        .onChange(of: store.cleanupGeneration) { _ in
            // 清理会改变磁盘占用；发现页保留当前目录，重新测量后刷新图表和列表。
            if storageDiscovery.report != nil && !storageDiscovery.isScanning {
                storageDiscovery.rescan()
            }
        }
        .alert("部分项目未能清理", isPresented: Binding(
            get: { store.cleanupWarnings.message != nil },
            set: { if !$0 { store.clearError() } }
        ), presenting: store.cleanupWarnings) { warnings in
            Button("知道了") { store.clearError() }
                .keyboardShortcut(.defaultAction)
            if warnings.cleanup != nil {
                Button("下次不再提醒") {
                    store.setShowsCleanupWarnings(false)
                }
            }
            if warnings.trashEmptying != nil {
                Button(warnings.cleanup == nil ? "下次不再提醒" : "下次不再提醒废纸篓清理失败") {
                    store.setShowsTrashEmptyingWarnings(false)
                }
            }
        } message: { warnings in
            Text(warnings.message ?? "")
        }
        .sheet(isPresented: $showingHelp) {
            HelpView()
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
                .environmentObject(updater)
        }
        .sheet(isPresented: $showingScanDetails) {
            if let report = store.lastReport {
                ScanDetailsView(report: report)
            } else {
                Text("暂无扫描报告")
                    .frame(width: 520, height: 260)
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("DevSweep")
                        .font(.headline.weight(.semibold))
                    Text("开发者空间清理")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)

            List(selection: $destination) {
                Section("概览") {
                    SidebarRow(
                        title: "全部项目",
                        subtitle: "所有可发现的开发者缓存",
                        icon: "sparkles",
                        size: store.totalSize
                    )
                    .tag(SidebarDestination.all)
                    SidebarRow(
                        title: "项目构建物",
                        subtitle: "按项目和子目录选择",
                        icon: "folder.badge.gearshape",
                        size: nil
                    )
                    .tag(SidebarDestination.projectArtifacts)
                    SidebarRow(
                        title: "常用清理",
                        subtitle: "\(store.quickCleanEntries.count) 个常用项目 · 按类型清理",
                        icon: "bolt.fill",
                        size: store.quickCleanSize,
                        sizeIsLowerBound: store.quickCleanSizeIsLowerBound
                    )
                    .tag(SidebarDestination.quickClean)
                    SidebarRow(
                        title: "白名单",
                        subtitle: "\(store.whitelistedPaths.count) 个永久保护目录",
                        icon: "checkmark.shield",
                        size: nil
                    )
                    .tag(SidebarDestination.whitelist)
                    SidebarRow(
                        title: "后台进程",
                        subtitle: "关闭模拟器与遗留的 Agent 任务",
                        icon: "cpu",
                        size: nil
                    )
                    .tag(SidebarDestination.backgroundProcesses)
                    SidebarRow(
                        title: "Xcode 空间",
                        subtitle: "缓存分类、模拟器 Runtime 与归档",
                        icon: "hammer",
                        size: xcodeStorageBytes
                    )
                    .tag(SidebarDestination.xcodeStorage)
                    SidebarRow(
                        title: "Chrome 本地 AI",
                        subtitle: "查看模型与自动下载设置",
                        icon: "cpu.fill",
                        size: store.chromeModels.flatMap { $0.versions.isEmpty ? nil : $0.bytes },
                        sizeIsLowerBound: store.chromeModels?.warning != nil
                    )
                    .tag(SidebarDestination.chromeModels)
                    SidebarRow(
                        title: "磁盘发现",
                        subtitle: "只读发现大目录与文件分布",
                        icon: "externaldrive",
                        size: nil
                    )
                    .tag(SidebarDestination.storageDiscovery)
                }

                Section {
                    ForEach(sortedCategories, id: \.self) { category in
                        SidebarRow(
                            title: category,
                            subtitle: categorySubtitle(category),
                            icon: categoryIcon(category),
                            size: store.categoryCleanableSize(category)
                        )
                        .tag(SidebarDestination.category(category))
                        .help("右侧为可清理容量，手动处理项不计入")
                    }
                } header: {
                    HStack(spacing: 8) {
                        Text("分类")
                        Spacer(minLength: 0)
                        Menu {
                            Picker("分类排序", selection: $categorySortOrderRaw) {
                                ForEach(CategorySortOrder.allCases) { order in
                                    Text(order.title).tag(order.rawValue)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 10, weight: .semibold))
                                .imageScale(.small)
                                .symbolRenderingMode(.monochrome)
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 16)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .controlSize(.mini)
                        .fixedSize()
                        .help("切换分类排序：按可清理容量或默认顺序")
                        .accessibilityLabel("分类排序")
                    }
                }
            }
            .listStyle(.sidebar)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                HStack {
                    Circle()
                        .fill(.green)
                        .frame(width: 8, height: 8)
                    Text("普通清理移入废纸篓，可恢复")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("已配置 \(store.projectRoots.count) 个项目根目录")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text("常用清理 \(store.quickCleanEntries.count) 项 · 白名单 \(store.whitelistedPaths.count) 个目录")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(.regularMaterial)
        }
    }

    private var dashboard: some View {
        VStack(spacing: 0) {
            header
            if showsCacheList {
                Divider()
                if store.isScanning && hasScanReport {
                    rescanBanner
                    Divider()
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch destination {
                    case .all, .projectArtifacts, .category:
                        // 每帧只过滤一次：`visibleItems` 是计算属性，之前在同一个
                        // body 里被引用 8 次，等价于 8 趟全量过滤 + 8 次数组分配。
                        let items = visibleItems
                        overviewCard
                        projectScopeCard

                        if let report = store.lastReport, !store.isScanning {
                            scanSummaryCard(report)
                        }

                        if destination == .category("浏览器缓存") {
                            Button("管理 Chrome 设备端模型与自动下载…") { destination = .chromeModels }
                        }
                        toolbar(items: items)

                        if store.isScanning && !hasScanReport {
                            scanningState
                        } else if items.isEmpty {
                            EmptyStateView(
                                title: emptyStateTitle,
                                message: emptyStateMessage
                            )
                        } else if destination == .projectArtifacts {
                            LazyVStack(spacing: 10) {
                                ForEach(ProjectArtifactGroup.make(from: items)) { group in
                                    ProjectArtifactGroupView(
                                        group: group,
                                        expanded: $expandedProjectFolders,
                                        onClean: onCleanSingleItem,
                                        onAddToQuickClean: { requestAddToQuickClean([$0]) }
                                    )
                                }
                            }
                        } else {
                            LazyVStack(spacing: 10) {
                                ForEach(items) { item in
                                    CacheItemRow(item: item, onClean: onCleanSingleItem) { rowItem in
                                        requestAddToQuickClean([rowItem])
                                    }
                                }
                            }
                        }
                    case .quickClean:
                        QuickCleanPageView()
                    case .whitelist:
                        WhitelistPageView()
                    case .backgroundProcesses:
                        BackgroundProcessesView(store: backgroundProcesses)
                    case .xcodeStorage:
                        XcodeStorageView(
                            store: store,
                            runtimeSource: xcodeRuntimeSource,
                            onCleanItems: { items in
                                // Xcode 空间允许逐项选择 DeviceSupport/归档等 manual 条目；
                                // 这条显式入口不做批量勾选的 risk 过滤，删除前仍逐项复核。
                                store.cleanExplicitItems(ids: Set(items.map(\.id))) { report in
                                    xcodeRuntimeSource.record(report)
                                }
                            }
                        )
                    case .chromeModels:
                        ChromeModelView(store: store)
                    case .storageDiscovery:
                        StorageDiscoveryView(
                            store: storageDiscovery,
                            projectRoots: store.projectRoots,
                            appStore: store
                        )
                    }
                }
                .frame(maxWidth: destination == .storageDiscovery ? 1_260 : 980, alignment: .leading)
                .padding(.horizontal, 30)
                .padding(.top, 26)
                .padding(.bottom, 26)
                .frame(maxWidth: .infinity)
            }
            if showsCacheList {
                bottomBar
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background {
            Color.clear.devSweepGlassLayer()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text(headerSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isHeaderWorking {
                ProgressView()
                    .controlSize(.small)
            } else if destination == .chromeModels {
                Button("重新检测") { store.manageChrome(.refresh) }
            } else if destination == .storageDiscovery {
                Label("默认只读", systemImage: "lock.shield")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.quaternary.opacity(0.55))
                    .clipShape(Capsule())
            } else {
                Label("\(destination == .backgroundProcesses ? backgroundProcesses.items.count : scopedItems.count) 项", systemImage: "square.stack.3d.up")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.quaternary.opacity(0.55))
                    .clipShape(Capsule())
            }
            Button {
                enterMiniMode()
            } label: {
                Label("迷你", systemImage: "rectangle.compress.vertical")
            }
            .buttonStyle(.bordered)
            .help("切换到迷你模式")
            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.bordered)
            .help("设置和更新")
            Button {
                showingHelp = true
            } label: {
                Image(systemName: "questionmark.circle")
            }
            .buttonStyle(.bordered)
            .help("查看清理范围和安全说明")
            if destination != .storageDiscovery && destination != .chromeModels {
                Button {
                    if destination == .backgroundProcesses { backgroundProcesses.scan() }
                    else { store.scan() }
                } label: {
                    Label(
                        (destination == .backgroundProcesses ? backgroundProcesses.hasScanned : hasScanReport) ? "重新扫描" : "开始扫描",
                        systemImage: (destination == .backgroundProcesses ? backgroundProcesses.hasScanned : hasScanReport) ? "arrow.clockwise" : "play.fill"
                    )
                }
                .buttonStyle(.bordered)
                .disabled(destination == .backgroundProcesses ? backgroundProcesses.isWorking : (store.isScanning || store.isCleaning))
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 30)
        .padding(.vertical, 18)
    }

    /// 重新扫描期间保留旧列表，只在顶部显示进度；勾选和清理操作暂时禁用。
    private var rescanBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("重新扫描中…")
                    .font(.subheadline.weight(.semibold))
                Text("已检查 \(store.scanProgress.checkedPaths) 个路径 · 命中 \(store.scanProgress.matchedPaths) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("扫描完成前暂时禁用勾选与清理")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.08))
    }

    private var emptyStateTitle: String {
        guard hasScanReport else { return "准备开始扫描" }
        if case .category = destination { return "这个分类目前很干净" }
        return "没有发现符合条件的项目"
    }

    private var emptyStateMessage: String {
        guard hasScanReport else {
            return "点击右上角“开始扫描”，扫描完成后这里会显示可清理项目。"
        }
        return onlyLarge
            ? "当前筛选只显示大于 \(largeThresholdLabel) 的项目，可以关闭筛选查看较小缓存。"
            : "可以重新扫描，或添加一个项目根目录来查找嵌套生成物。"
    }

    private func onCleanSingleItem(_ item: CacheItem) {
        pendingCleanupItems = [item]
        showingConfirmation = true
    }

    private func requestAddToQuickClean(_ items: [CacheItem]) {
        // “不再提示”仅适用于普通收藏，不能替用户授权新规则。
        let suggestions = items.compactMap { store.suggestedRule(for: $0) }
        if !suggestions.isEmpty {
            smartRequest = SmartRuleRequest(
                rules: Set(suggestions).sorted { $0.id < $1.id },
                action: .add(items, ordinaryCount: items.count - suggestions.count)
            )
            return
        }
        if quickCleanHintAcknowledged {
            store.addToQuickClean(items)
            return
        }
        pendingQuickCleanItems = items
        showingQuickCleanHint = true
    }

    private func enterMiniMode() {
        if let window = activeDevSweepWindow() {
            savedNormalWindowFrame = window.frame
        }
        miniMode = true
    }

    private func exitMiniMode() {
        let window = activeDevSweepWindow()
        let miniFrame = window?.frame
        let normalFrame = savedNormalWindowFrame
        let fallbackSize = window.map {
            $0.frameRect(
                forContentRect: NSRect(
                    origin: .zero,
                    size: CGSize(width: 1_040, height: 700)
                )
            ).size
        } ?? CGSize(width: 1_040, height: 700)

        miniMode = false

        guard let window, let miniFrame else { return }

        // SwiftUI applies the full-mode content size on the next run loop. Apply
        // the placement after that update, and once more after its window resize
        // animation has settled so the window remains inside the visible frame.
        let applyPlacement = {
            guard let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
            let targetFrame = MiniModeWindowPlacement.expandedFrame(
                from: miniFrame,
                normalFrame: normalFrame,
                visibleFrame: visibleFrame,
                fallbackSize: fallbackSize
            )
            window.setFrame(targetFrame, display: true, animate: true)
        }

        DispatchQueue.main.async {
            applyPlacement()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                applyPlacement()
            }
        }
    }

    private func activeDevSweepWindow() -> NSWindow? {
        if let keyWindow = NSApp.keyWindow, keyWindow.isVisible {
            return keyWindow
        }
        return NSApp.windows.first { $0.isVisible && $0.contentView != nil }
    }

    private var overviewCard: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Label(destination == .all ? "可回收空间" : "本分类可回收空间", systemImage: "externaldrive.badge.minus")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(scopeTotalSize.text)
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                if let note = scopeTotalSize.note {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                Text(
                    !hasScanReport
                        ? "点击“开始扫描”查找可清理的开发者缓存和生成物"
                        : "扫描到 \(scopedItems.count) 个缓存或生成物，按占用从大到小排列"
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 20)
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1, height: 64)
            VStack(alignment: .trailing, spacing: 6) {
                Label("当前页面选择", systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(selectedCleanupSize.text)
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .foregroundStyle(.tint)
                Text("\(scopedSelectedItems.count) 项待清理")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let note = selectedCleanupSize.note {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.14), Color.accentColor.opacity(0.04)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.accentColor.opacity(0.15))
        }
    }

    private var projectScopeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "folder.badge.gearshape")
                    .font(.title3)
                    .foregroundStyle(.orange)
                    .frame(width: 32, height: 32)
                    .background(Color.orange.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("项目生成物扫描范围")
                        .font(.subheadline.weight(.semibold))
                    Text("自动识别 target、node_modules、.build、Pods、build、dist、.next 等目录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button {
                    store.chooseProjectRoots()
                } label: {
                    Label("添加目录", systemImage: "plus")
                }
                .buttonStyle(.bordered)
            }

            Divider()

            if store.projectRoots.isEmpty {
                Text("未配置项目根目录；仍会扫描 Home 下的固定开发者缓存")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 44)
            } else {
                ForEach(store.projectRoots, id: \.path) { root in
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                        Text(root.devSweepDisplayPath)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(root.path)
                        Spacer()
                        Button {
                            store.removeProjectRoot(root)
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("移除此项目根目录")
                    }
                    .padding(.leading, 44)
                }
            }

            HStack {
                Toggle("深度扫描项目目录", isOn: $store.deepScan)
                    .toggleStyle(.checkbox)
                Text(store.deepScan ? "会递归查找嵌套项目" : "只检查较浅层级，扫描更快")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认目录") {
                    store.restoreDefaultProjectRoots()
                }
                .buttonStyle(.borderless)
            }
            .padding(.leading, 44)
        }
        .padding(18)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08))
        }
    }

    private func scanSummaryCard(_ report: ScanReport) -> some View {
        let hasIssues = report.permissionFailures > 0 || report.incompleteMeasurements > 0
        return HStack(spacing: 12) {
            Image(systemName: hasIssues ? "exclamationmark.triangle" : "checkmark.seal")
                .font(.title3)
                .foregroundStyle(hasIssues ? .orange : .green)
                .frame(width: 32, height: 32)
                .background((hasIssues ? Color.orange : Color.green).opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("扫描范围已确认")
                    .font(.subheadline.weight(.semibold))
                Text("本次扫描检查 \(report.checkedPaths) 个路径，命中 \(report.items.count) 项，跳过 \(report.skippedPaths) 个路径")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if report.permissionFailures > 0 {
                    Text("有 \(report.permissionFailures) 个路径无法读取，点击右侧查看原因")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if report.incompleteMeasurements > 0 {
                    Text("有 \(report.incompleteMeasurements) 项占用统计不完整，列表中显示的是至少占用")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            Button {
                showingScanDetails = true
            } label: {
                Label("查看详情", systemImage: "chevron.right")
            }
            .buttonStyle(.borderless)
        }
        .padding(16)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08))
        }
    }

    private var scanningState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
                .frame(height: 32)
            Text(store.statusMessage)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: 760, minHeight: 24, maxHeight: 24)
            Text("已检查 \(store.scanProgress.checkedPaths) 个路径 · 命中 \(store.scanProgress.matchedPaths) 项 · 跳过 \(store.scanProgress.skippedPaths) 个路径")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: 760, minHeight: 18, maxHeight: 18)
            Text(store.scanProgress.currentPath.isEmpty ? " " : store.scanProgress.currentPath)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 760, minHeight: 34, maxHeight: 34)
                .opacity(store.scanProgress.currentPath.isEmpty ? 0 : 1)
                .help(Text(verbatim: store.scanProgress.currentPath))
        }
        .frame(maxWidth: .infinity, minHeight: 260, maxHeight: 260)
    }

    /// 列表头 checkbox：□ 全未选 / − 部分已选 / ✓ 全部已选。
    /// 接收已经过滤好的条目，避免再各跑一趟全量过滤。
    private func selectionStateIcon(for items: [CacheItem]) -> String {
        var sawSelectable = false
        var sawSelected = false
        var sawUnselected = false
        for item in items where CleanupSelection.isBatchSelectable(item) {
            sawSelectable = true
            if item.isSelected { sawSelected = true } else { sawUnselected = true }
            if sawSelected && sawUnselected { break }
        }
        guard sawSelectable else { return "square" }
        if !sawUnselected { return "checkmark.square.fill" }
        if sawSelected { return "minus.square" }
        return "square"
    }

    private func allSelected(in items: [CacheItem]) -> Bool {
        var sawSelectable = false
        for item in items where CleanupSelection.isBatchSelectable(item) {
            sawSelectable = true
            if !item.isSelected { return false }
        }
        return sawSelectable
    }

    private func toolbar(items: [CacheItem]) -> some View {
        HStack(spacing: 12) {
            Button {
                store.setVisibleSelected(items, selected: !allSelected(in: items))
            } label: {
                Image(systemName: selectionStateIcon(for: items))
                    .font(.body.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .disabled(items.isEmpty || store.isScanning || store.isCleaning)
            .help(allSelected(in: items) ? "取消当前显示选择" : "全选当前显示")

            Label("筛选", systemImage: "line.3.horizontal.decrease.circle")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Divider()
                .frame(height: 20)
            Toggle("只看已选", isOn: $onlySelected)
                .toggleStyle(.checkbox)
            Toggle("常用清理", isOn: $onlyQuickClean)
                .toggleStyle(.checkbox)
            Toggle("只看大于", isOn: $onlyLarge)
                .toggleStyle(.checkbox)
            Picker("大文件阈值", selection: $largeThresholdMB) {
                ForEach(Self.largeThresholdOptions) { option in
                    Text(verbatim: option.label).tag(option.megabytes)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .disabled(!onlyLarge)
            .help("选择“只看大于”的文件大小阈值")
            Spacer()
            let hidden = scopedSelectedItems.count - items.filter { $0.isSelected }.count
            Text("显示 \(items.count) 项 · 本页已选 \(scopedSelectedItems.count) 项" + (hidden > 0 ? "（含隐藏 \(hidden) 项）" : ""))
                .foregroundStyle(hidden > 0 ? Color.orange : Color.secondary)
                .font(.caption)
                .help(outsideScopeNotice ?? "清理范围＝当前侧栏页面勾选的项目，过滤器不改变它")
            Menu {
                Button("本页仅选可重建缓存") {
                    onlySelected = false
                    onlyQuickClean = false
                    onlyLarge = false
                    store.selectRecommended(in: scopedItems)
                }
                Divider()
                Button("全选当前显示") {
                    store.setVisibleSelected(items, selected: true)
                }
                Button("取消当前显示选择") {
                    store.setVisibleSelected(items, selected: false)
                }
                Divider()
                Button {
                    requestAddToQuickClean(scopedSelectedItems)
                } label: {
                    Label("加入常用清理", systemImage: "bolt.fill")
                }
                Button {
                    store.addToWhitelist(scopedSelectedItems)
                } label: {
                    Label("加入白名单", systemImage: "checkmark.shield")
                }
            } label: {
                Label("操作", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .disabled(store.isScanning || store.isCleaning)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .devSweepSurface(cornerRadius: 10)
    }

    private var bottomBar: some View {
        HStack {
            Image(systemName: "checkmark.shield")
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(scopedSelectedItems.isEmpty
                    ? "选择项目后开始清理"
                    : "「\(scopeName)」已选 \(scopedSelectedItems.count) 项 · \(selectedCleanupSize.text)")
                    .font(.subheadline.weight(.medium))
                Text(selectedCleanupSize.note.map { "\($0)；\(bottomBarNotice)" } ?? bottomBarNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                pendingCleanupItems = scopedSelectedItems
                showingConfirmation = true
            } label: {
                Label("清理 \(scopedSelectedItems.count) 项", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .disabled(scopedSelectedItems.isEmpty || store.isCleaning || store.isScanning)
            .help("只清理「\(scopeName)」里勾选的项目")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.regularMaterial)
        .background {
            Color.clear.devSweepGlassLayer()
        }
    }

    /// 侧栏「Xcode 空间」显示的合计：扫描得到的 Xcode/CoreSimulator/XCTest 条目。
    /// Runtime 条目已在扫描结果里，不重复加。
    private var xcodeStorageBytes: Int64 {
        store.categorySize("Xcode")
            + store.categorySize("CoreSimulator")
            + store.categorySize("XCTest")
            + store.categorySize("XcodeLogs")
            + store.categorySize("Xcode Logs")
            + store.categorySize("Simulator")
    }

    private func categorySubtitle(_ category: String) -> String {
        // 走 store 的缓存索引：之前每个分类都全量 filter 一次，36 个分类就是 36 趟。
        let count = store.categoryCount(category)
        let cleanableCount = store.categoryCleanableCount(category)
        guard cleanableCount != count else { return "\(count) 项" }
        return "\(count) 项 · 可清理 \(cleanableCount) 项"
    }

    private func categoryIcon(_ category: String) -> String {
        switch category {
        case "Xcode": return "hammer"
        case "CoreSimulator", "XCTest": return "iphone.gen3"
        case "Rust / Tauri 项目": return "shippingbox"
        case "项目生成物", "Apple 项目", "Swift 项目": return "folder.badge.gearshape"
        case "Node.js 项目": return "shippingbox.fill"
        case "Flutter 项目": return "wand.and.stars"
        case "Python 项目": return "chevron.left.forwardslash.chevron.right"
        case "测试产物": return "checkmark.seal"
        case "包管理器": return "shippingbox.fill"
        case "语言工具链": return "chevron.left.forwardslash.chevron.right"
        case "AI/ML": return "brain"
        case "AI Agent": return "sparkles"
        case "Docker": return "shippingbox"
        case "JVM": return "cup.and.saucer"
        case "IDE", "Android Studio": return "text.cursor"
        case "设计工具": return "paintbrush"
        default: return "externaldrive"
        }
    }
}

/// 顶部短暂提示（1.5～2 秒自动消失），与常驻 statusMessage 分开。
private struct TransientNoticeView: View {
    let notice: TransientNotice

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.icon)
                .foregroundStyle(notice.icon.hasPrefix("exclamation") ? Color.orange : Color.green)
            Text(notice.text)
                .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay {
            Capsule().stroke(Color.primary.opacity(0.08))
        }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
    }
}

/// 常用清理页面：独立展示长期授权目录，不要求先完整扫描。
private struct QuickCleanPageView: View {
    @EnvironmentObject private var store: DevSweepStore
    @State private var upgradeRequest: SmartRuleRequest?
    @State private var pendingSimulator: QuickCleanEntry?
    @State private var pendingIdentity: FileIdentity?
    @State private var showingSimulatorConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            QuickCleanHeaderCard(
                cleanableCount: store.cleanableQuickCleanSnapshots.count,
                sizeSummary: store.quickCleanSizeSummary,
                isCleaning: store.isCleaning,
                isRefreshing: store.isRefreshingQuickClean,
                sort: Binding(
                    get: { store.quickCleanSort },
                    set: { store.setQuickCleanSort($0) }
                ),
                onCleanAll: { store.cleanAllQuickClean() },
                onRefresh: { store.refreshQuickCleanSnapshots(force: true) }
            )

            if store.quickCleanEntries.isEmpty {
                QuickCleanEmptyView()
            } else {
                // 常用条目动辄上百个：必须懒加载，且不能要求先完成普通扫描。
                LazyVStack(spacing: 10) {
                    ForEach(store.quickCleanRows) { row in
                        QuickCleanEntryRow(
                            row: row,
                            onUpgrade: { rule in
                                upgradeRequest = SmartRuleRequest(rules: [rule], action: .upgrade(row.entry))
                            },
                            onClean: {
                                if row.entry.isSimulator {
                                    pendingSimulator = row.entry
                                    pendingIdentity = row.snapshot?.fileIdentity
                                    showingSimulatorConfirmation = pendingIdentity != nil
                                } else {
                                    store.cleanQuickClean([row.entry])
                                }
                            }
                        )
                    }
                }
            }
        }
        .sheet(item: $upgradeRequest) { request in
            SmartRuleSheet(request: request)
        }
        .onAppear {
            store.refreshQuickCleanSnapshots()
        }
        .confirmationDialog("确认永久删除此模拟器设备？", isPresented: $showingSimulatorConfirmation, titleVisibility: .visible) {
            Button("永久删除设备", role: .destructive) {
                if let entry = pendingSimulator, let identity = pendingIdentity {
                    store.deleteQuickCleanSimulator(entry, expectedIdentity: identity)
                }
                pendingSimulator = nil
                pendingIdentity = nil
            }
            Button("取消", role: .cancel) {
                pendingSimulator = nil
                pendingIdentity = nil
            }
        } message: {
            Text("\(pendingSimulator?.displayName ?? "模拟器")\nUDID：\(pendingSimulator?.identifier ?? "")\n设备中的 App、登录状态和测试数据将被永久删除，不能从废纸篓恢复。执行前会重新检查设备及构建/测试状态。")
        }
    }
}

private struct QuickCleanHeaderCard: View {
    let cleanableCount: Int
    let sizeSummary: CapacitySummary
    let isCleaning: Bool
    let isRefreshing: Bool
    @Binding var sort: QuickCleanSort
    let onCleanAll: () -> Void
    let onRefresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: "bolt.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("常用项目，按类型安全处理")
                        .font(.subheadline.weight(.semibold))
                    Text("一键清理仅处理缓存、Rust 编译输出和更新安装包，可从废纸篓恢复；更新安装包升级后会自动匹配同一更新目录的新版本。模拟器逐项确认删除；系统缓存手动处理。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("可一键清理")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(cleanableCount) 项 · \(sizeText)")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.tint)
                        .help(helpText)
                }
                Button {
                    onCleanAll()
                } label: {
                    Label("一键清理缓存", systemImage: "bolt.fill")
                }
                .buttonStyle(.borderedProminent)
                // 刷新只是核对磁盘占用；清理自己会重新核验，不必等刷新完。
                .disabled(cleanableCount == 0 || isCleaning)
                .help("仅清理长期授权的普通缓存、可重建的测试缓存、已核实的验收产物和更新安装包，不处理模拟器设备或手动项目")
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isRefreshing)
                .help("重新核对常用项目的磁盘占用和模拟器状态")
            }
            HStack(spacing: 8) {
                Picker("排序", selection: $sort) {
                    ForEach(QuickCleanSort.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在核对磁盘占用…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if incompleteCount > 0 {
                    Label(
                        sizeSummary.state == .unknown
                            ? "\(incompleteCount) 项无法统计，合计未知"
                            : "\(incompleteCount) 项占用未完整统计，合计为下限",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
                Spacer()
            }
        }
        .padding(16)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08))
        }
    }

    private var incompleteCount: Int { sizeSummary.partialCount + sizeSummary.unmeasuredCount }

    private var sizeText: String {
        switch sizeSummary.state {
        case .complete: return sizeSummary.knownBytes.devSweepFileSize
        case .lowerBound: return "≥ " + sizeSummary.knownBytes.devSweepFileSize
        case .unknown: return "占用未知"
        }
    }

    private var helpText: String {
        switch sizeSummary.state {
        case .complete: return "按已分配磁盘块统计"
        case .lowerBound:
            return "有 \(incompleteCount) 项占用未完整测量，合计只是下限"
        case .unknown:
            return "没有任何条目完成容量测量，无法给出可信合计"
        }
    }
}

private struct QuickCleanEntryRow: View {
    @EnvironmentObject private var store: DevSweepStore
    let row: QuickCleanRow
    let onUpgrade: (SmartRule) -> Void
    let onClean: () -> Void

    private var entry: QuickCleanEntry { row.entry }
    private var snapshot: QuickCleanSnapshot? { row.snapshot }

    private var pathURL: URL {
        URL(fileURLWithPath: entry.path)
    }

    var body: some View {
        Group {
            if let rule = entry.smartRule {
                SmartRuleRow(rule: rule, entry: entry, snapshot: snapshot, onClean: onClean)
            } else {
                ordinaryRow
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.07))
        }
    }

    private var ordinaryRow: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.isSimulator ? "iphone.gen3" : (entry.isManual ? "lock.shield" : (entry.isCargoBuildFile ? "hammer" : (entry.isUpdateArchive ? "archivebox" : "folder"))))
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(entry.displayName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(entry.modeTitle)
                        .font(.caption2)
                        .foregroundStyle(entry.isAutomatic ? Color.accentColor : (entry.isManual ? Color.red : Color.orange))
                }
                Text(pathURL.devSweepDisplayPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(Text(verbatim: entry.path))
                if let protection = snapshot?.protection {
                    Text(protection)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if let note = snapshot?.note {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if entry.isSimulator {
                    Text("按 UDID 收藏；删除设备及其中数据，不可从废纸篓恢复")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 4) {
                Text(statusText)
                    .font(.subheadline.monospacedDigit().weight(.medium))
                    .foregroundStyle(snapshot?.exists == true ? Color.primary : Color.secondary)
                Text(entry.dateAdded.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(minWidth: 110, alignment: .trailing)

            Button(entry.isManual ? "打开位置" : (entry.isSimulator ? "删除设备…" : "清理")) {
                if entry.isManual {
                    NSWorkspace.shared.activateFileViewerSelecting([pathURL])
                } else { onClean() }
            }
            .buttonStyle(.bordered)
            .disabled(entry.isManual ? (snapshot?.exists != true || store.isCleaning) : !canClean)
            .help(entry.isManual ? "在 Finder 中查看，需手动处理" : (entry.isSimulator ? "逐项确认后使用 simctl 删除，不可恢复" : "直接移入废纸篓"))

            Menu {
                if let rule = store.suggestedRule(for: entry) {
                    Button {
                        onUpgrade(rule)
                    } label: {
                        Label("升级为智能收藏…", systemImage: "sparkles")
                    }
                    .disabled(store.isScanning || store.isCleaning)
                }
                Button {
                    store.removeFromQuickClean(entry)
                } label: {
                    Label("移出常用清理", systemImage: "bolt.slash")
                }
                .disabled(store.isScanning || store.isCleaning)

                Divider()

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([pathURL])
                } label: {
                    Label("在 Finder 中显示", systemImage: "folder")
                }
                .disabled(snapshot?.exists != true)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.path, forType: .string)
                } label: {
                    Label("复制完整路径", systemImage: "doc.on.doc")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .help("操作")
        }
    }

    private var canClean: Bool {
        guard let snapshot, snapshot.canClean else { return false }
        // 只看是否真的正在删除；核对磁盘占用和普通扫描都不该锁住常用清理。
        return !store.isCleaning
    }

    private var statusText: String {
        guard let snapshot else { return "检查中…" }
        if entry.isSimulator && !snapshot.exists { return "设备已失效" }
        guard snapshot.exists else { return "当前无内容" }
        return (snapshot.isSizeComplete ? "" : "≥ ") + snapshot.size.devSweepFileSize
    }
}

private struct QuickCleanEmptyView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "bolt.slash")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text("还没有常用清理项目")
                .font(.headline)
            Text("在扫描结果中点 ⋯ 选择「加入常用清理」。普通缓存、可重建的测试缓存、已核实的验收产物和更新安装包支持一键清理；模拟器设备需逐次确认删除；系统级缓存仅收藏供手动处理。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 560)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .padding(.top, 20)
    }
}

/// 白名单页面：这些目录永远不会出现在清理结果中。
private struct WhitelistPageView: View {
    @EnvironmentObject private var store: DevSweepStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            DependencyProtectionRulesView()
            HStack(spacing: 14) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                    .frame(width: 34, height: 34)
                    .background(Color.green.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("这些目录不会出现在清理结果中")
                        .font(.subheadline.weight(.semibold))
                    Text("即使再次扫描也不会被清理；移出白名单后会立即恢复最近一次扫描结果。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Text("\(store.whitelistedPaths.count) 个目录")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .background(.background)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08))
            }

            if store.whitelistedPaths.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 42))
                        .foregroundStyle(.secondary)
                    Text("没有受保护的路径")
                        .font(.headline)
                    Text("在扫描结果的 ⋯ 菜单中选择「加入白名单」，被保护的目录会立即从清理结果中消失。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 560)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
                .padding(.top, 20)
            } else {
                VStack(spacing: 10) {
                    ForEach(store.whitelistedPaths, id: \.path) { path in
                        WhitelistRow(path: path) {
                            store.removeFromWhitelist(path)
                        }
                    }
                }
            }
        }
    }
}

private struct WhitelistRow: View {
    @EnvironmentObject private var store: DevSweepStore
    let path: URL
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
            Text(path.devSweepDisplayPath)
                .font(.caption.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(Text(verbatim: path.path))
            Spacer(minLength: 8)
            Button("移出") {
                onRemove()
            }
            .buttonStyle(.bordered)
            .disabled(store.isScanning || store.isCleaning)
            .help("移出白名单后立即恢复最近一次扫描结果")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.07))
        }
    }
}

private struct MiniModeView: View {
    @EnvironmentObject private var store: DevSweepStore

    let hasScanReport: Bool
    let onExit: () -> Void
    let onCleanup: ([CacheItem]) -> Void
    let onAddToQuickClean: (CacheItem) -> Void

    /// Mini 模式没有侧栏分类，清理范围是所有分类里勾选的项目。
    private var cleanupItems: [CacheItem] {
        store.selectedCleanupItems
    }

    private var cleanupSize: SizeSummary {
        SizeSummary.of(cleanupItems)
    }

    private var cleanupIncludesNonRecoverable: Bool {
        cleanupItems.contains { $0.kind.isNonRecoverable }
    }

    var body: some View {
        VStack(spacing: 0) {
            miniHeader
            Divider()
            mainContent
            miniBottomBar
        }
        .frame(width: 360, height: 640)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var miniHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("DevSweep")
                        .font(.headline.weight(.semibold))
                    Text("迷你模式")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button {
                    onExit()
                } label: {
                    Image(systemName: "rectangle.expand.vertical")
                }
                .buttonStyle(.borderless)
                .help("返回完整模式")
            }

            HStack(spacing: 8) {
                Label(
                    hasScanReport ? "\(store.items.count) 项" : "尚未扫描",
                    systemImage: "square.stack.3d.up"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                Spacer(minLength: 8)
                if store.isScanning || store.isCleaning {
                    ProgressView()
                        .controlSize(.small)
                    Text(store.statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("\(cleanupItems.count) 项待清理")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var mainContent: some View {
        Group {
            if store.isScanning && !hasScanReport {
                scanningState
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    summary
                    HStack(spacing: 8) {
                        Text("缓存项目")
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 8)
                        Text("\(store.items.count) 项")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if store.items.isEmpty {
                        emptyState
                    } else {
                        itemList
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.badge.minus")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 42, height: 42)
                    .background(Color.accentColor.opacity(0.13))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("可回收空间")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(store.totalSize.devSweepFileSize)
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
                Spacer(minLength: 8)
            }

            Divider()
                .opacity(0.65)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("待清理")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(cleanupItems.count) 项")
                        .font(.subheadline.weight(.semibold))
                }
                Spacer(minLength: 8)
                Text(cleanupSize.text)
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .help(cleanupSize.note ?? "")
            }

            if !hasScanReport {
                Text("点击下方“扫描”查找开发者缓存和生成物")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(16)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.16), Color.accentColor.opacity(0.05)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.accentColor.opacity(0.15))
        }
    }

    private var itemList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(store.items) { item in
                    MiniItemRow(item: item, onAddToQuickClean: onAddToQuickClean, onCleanup: onCleanup)
                }
            }
            .padding(.bottom, 2)
        }
        .scrollIndicators(.automatic)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scanningState: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            Image(systemName: "magnifyingglass.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.tint)
            ProgressView()
                .controlSize(.large)
            Text(store.statusMessage)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text("已检查 \(store.scanProgress.checkedPaths) 个路径 · 命中 \(store.scanProgress.matchedPaths) 项 · 跳过 \(store.scanProgress.skippedPaths) 个")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            if !store.scanProgress.currentPath.isEmpty {
                Text(store.scanProgress.currentPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .help(Text(verbatim: store.scanProgress.currentPath))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            Image(systemName: hasScanReport ? "checkmark.circle" : "sparkles")
                .font(.system(size: 34))
                .foregroundStyle(.green)
            Text(hasScanReport ? "没有可清理项目" : "准备开始扫描")
                .font(.headline)
            Text(hasScanReport ? "当前扫描范围内没有符合条件的项目" : "点击下方“扫描”查找开发者缓存和生成物")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var miniBottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    Button("全选当前显示") {
                        store.setVisibleSelected(store.items, selected: true)
                    }
                    Button("取消当前显示选择") {
                        store.setVisibleSelected(store.items, selected: false)
                    }
                } label: {
                    Label("选择", systemImage: "checkmark.circle")
                }
                .menuStyle(.borderlessButton)
                .help("选择项目")
                .disabled(store.items.isEmpty || store.isScanning || store.isCleaning)

                Spacer(minLength: 8)

                Text(cleanupItems.isEmpty ? "未选择项目" : "已选 \(cleanupItems.count) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                Button {
                    store.scan()
                } label: {
                    Label(
                        hasScanReport ? "重新扫描" : "扫描",
                        systemImage: hasScanReport ? "arrow.clockwise" : "play.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(store.isScanning || store.isCleaning)

                Button {
                    onCleanup(cleanupItems)
                } label: {
                    Label("清理", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(cleanupItems.isEmpty || store.isScanning || store.isCleaning)
            }

            Text(
                cleanupItems.isEmpty
                    ? "扫描后选择项目即可清理"
                    : cleanupIncludesNonRecoverable
                        ? "官方工具或设备资源清理后不可恢复"
                        : "普通目录会优先移入废纸篓"
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .controlSize(.regular)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }
}

private struct MiniItemRow: View {
    @EnvironmentObject private var store: DevSweepStore
    let item: CacheItem
    let onAddToQuickClean: (CacheItem) -> Void
    let onCleanup: ([CacheItem]) -> Void

    private var isQuickClean: Bool {
        store.isQuickClean(item)
    }

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(
                get: { item.isSelected },
                set: { store.setSelected(item.id, selected: $0) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(!CleanupSelection.isBatchSelectable(item) || store.isScanning || store.isCleaning)

            Circle()
                .fill(item.risk.color)
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(item.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if isQuickClean {
                        Image(systemName: "bolt.fill")
                            .font(.caption2)
                            .foregroundStyle(.tint)
                            .help("已加入常用清理")
                    }
                }
                Text(item.details)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(Text(verbatim: item.path.path))
            }
            Spacer(minLength: 8)
            HStack(spacing: 3) {
                if let warning = item.sizeWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .help(Text(verbatim: warning))
                }
                Text(item.sizeText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let repository = item.dependencyRepository {
                DependencyCacheButton(repository: repository)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .contextMenu {
            if isQuickClean {
                Button {
                    store.removeFromQuickClean(paths: [item.path])
                } label: {
                    Label("移出常用清理", systemImage: "bolt.slash")
                }
            } else {
                Button {
                    onAddToQuickClean(item)
                } label: {
                    Label("加入常用清理", systemImage: "bolt.fill")
                }
                .disabled(QuickCleanInspector.registrationKind(for: item) == nil)
            }
            Button {
                store.addToWhitelist([item])
            } label: {
                Label("加入白名单", systemImage: "checkmark.shield")
            }
            Divider()
            Button {
                NSWorkspace.shared.open(item.path)
            } label: {
                Label("打开文件夹", systemImage: "folder")
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path.path, forType: .string)
            } label: {
                Label("复制路径", systemImage: "doc.on.doc")
            }
            if item.kind == .acceptanceArtifact || item.kind == .temporaryCache || item.kind == .temporaryArtifact || ((item.kind == .simulatorDevice || item.kind == .simulatorRuntime) && item.canChooseInXcode) {
                Divider()
                Button(role: .destructive) {
                    onCleanup([item])
                } label: {
                    Label("清理这一项", systemImage: "trash")
                }
                .disabled(store.isScanning || store.isCleaning)
            }
        }
    }
}

private struct SidebarRow: View {
    let title: String
    let subtitle: String
    let icon: String
    let size: Int64?
    var sizeIsLowerBound: Bool = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .frame(width: 20)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let size {
                Text((sizeIsLowerBound ? "≥ " : "") + size.devSweepFileSize)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct ProjectArtifactGroupView: View {
    @EnvironmentObject private var store: DevSweepStore
    let group: ProjectArtifactGroup
    @Binding var expanded: Set<String>
    let onClean: (CacheItem) -> Void
    let onAddToQuickClean: (CacheItem) -> Void

    private var isExpanded: Bool { expanded.contains(group.id) }
    private var isFullySelected: Bool {
        !group.selectableIDs.isEmpty && group.selectedCount == group.selectableIDs.count
    }

    private var selectionIcon: String {
        if isFullySelected { return "checkmark.square.fill" }
        return group.selectedCount > 0 ? "minus.square" : "square"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    if isExpanded {
                        expanded.remove(group.id)
                    } else {
                        expanded.insert(group.id)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .frame(width: 16, height: 22)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(isExpanded ? "折叠目录" : "展开目录")
                Button {
                    store.setSelected(ids: group.selectableIDs, selected: !isFullySelected)
                } label: {
                    Image(systemName: selectionIcon)
                        .frame(width: 20, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(group.selectableIDs.isEmpty || store.isScanning || store.isCleaning)
                .accessibilityLabel("选择 \(group.path.lastPathComponent) 的构建物")
                .accessibilityValue("已选 \(group.selectedCount) 项，共 \(group.selectableIDs.count) 项可选")
                Label(group.path.lastPathComponent, systemImage: "folder")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .help(group.path.devSweepDisplayPath)
                Spacer()
                Text(group.size.text)
                    .font(.subheadline.monospacedDigit())
            }
            .padding(10)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))

            if isExpanded {
                VStack(spacing: 8) {
                    ForEach(group.children) { child in
                        ProjectArtifactGroupView(
                            group: child, expanded: $expanded,
                            onClean: onClean, onAddToQuickClean: onAddToQuickClean
                        )
                    }
                    ForEach(group.directItems) { item in
                        CacheItemRow(item: item, onClean: onClean, onAddToQuickClean: onAddToQuickClean)
                    }
                }
                .padding(.leading, 20)
            }
        }
    }
}

private struct CacheItemRow: View {
    @EnvironmentObject private var store: DevSweepStore
    let item: CacheItem
    let onClean: (CacheItem) -> Void
    let onAddToQuickClean: (CacheItem) -> Void

    private var isQuickClean: Bool {
        store.isQuickClean(item)
    }

    private var actionsDisabled: Bool {
        store.isScanning || store.isCleaning
    }

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { item.isSelected },
                set: { store.setSelected(item.id, selected: $0) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(!CleanupSelection.isBatchSelectable(item) || actionsDisabled)

            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(item.risk.color)
                .frame(width: 32, height: 32)
                .background(item.risk.color.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    // Badge 顺序：风险 → 常用清理。XCTest clone 等动态状态项
                    // 用自己的状态文字（可安全清理 / 正在测试 / 无法确认状态）。
                    RiskBadge(title: item.statusTitle ?? item.risk.title, color: item.risk.color)
                    if isQuickClean {
                        QuickCleanBadge()
                    }
                }
                Text(item.details)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(Text(verbatim: item.path.path))
                if !item.note.isEmpty {
                    Text(item.note)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 3) {
                    if let warning = item.sizeWarning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .help(Text(verbatim: warning))
                    }
                    Text(item.sizeText)
                        .font(.subheadline.monospacedDigit().weight(.medium))
                }
                Text(itemKindTitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(minWidth: 92, alignment: .trailing)
            if let repository = item.dependencyRepository {
                DependencyCacheButton(repository: repository)
            }
            Menu {
                if isQuickClean {
                    Button {
                        store.removeFromQuickClean(paths: [item.path])
                    } label: {
                        Label("移出常用清理", systemImage: "bolt.slash")
                    }
                    .disabled(actionsDisabled)
                } else {
                    Button {
                        onAddToQuickClean(item)
                    } label: {
                        Label("加入常用清理", systemImage: "bolt.fill")
                    }
                    .disabled(QuickCleanInspector.registrationKind(for: item) == nil || actionsDisabled)
                }

                Button {
                    store.addToWhitelist([item])
                } label: {
                    Label("加入白名单", systemImage: "checkmark.shield")
                }
                .disabled(actionsDisabled)

                Divider()

                Button {
                    NSWorkspace.shared.open(item.path)
                } label: {
                    Label("打开文件夹", systemImage: "folder")
                }
                .disabled(item.kind == .dockerPrune || actionsDisabled)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.path.path, forType: .string)
                } label: {
                    Label("复制完整路径", systemImage: "doc.on.doc")
                }
                .disabled(actionsDisabled)

                Divider()

                Button(role: .destructive) {
                    onClean(item)
                } label: {
                    Label("清理这一项", systemImage: "trash")
                }
                .disabled(item.risk == .manual || actionsDisabled)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .help("操作")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.07))
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var icon: String {
        switch item.kind {
        case .simulatorDevice: return "iphone.gen3"
        case .simulatorRuntime: return "shippingbox.and.arrow.backward"
        case .dockerPrune: return "shippingbox"
        case .toolCommand: return "wrench.and.screwdriver"
        case .requestLogTrim: return "cylinder.split.1x2"
        case .timeMachineSnapshot: return "clock.arrow.circlepath"
        case .trashContents: return "trash"
        case .acceptanceArtifact, .temporaryCache, .temporaryArtifact: return "hammer"
        case .temporaryWorkspace: return "folder"
        case .trash:
            if item.category.contains("Xcode") || item.category == "XCTest" { return "hammer" }
            if item.category.contains("项目") { return "folder.badge.gearshape" }
            if item.category == "AI Agent" { return "sparkles" }
            return "archivebox"
        }
    }

    private var itemKindTitle: String {
        if item.dependencyRepository != nil { return "依赖缓存" }
        switch item.kind {
        case .simulatorDevice: return "模拟器设备"
        case .simulatorRuntime: return "模拟器 Runtime"
        case .dockerPrune: return "Docker 资源"
        case .toolCommand: return "官方清理命令"
        case .requestLogTrim: return "就地裁剪日志"
        case .timeMachineSnapshot: return "Time Machine 本地快照"
        case .trashContents: return "清空目录内容"
        case .acceptanceArtifact: return "已核实的验收产物"
        case .temporaryCache: return "可重建的测试缓存"
        case .temporaryArtifact: return "请从菜单逐项确认"
        case .temporaryWorkspace: return "开发临时工作区"
        case .trash: return item.expectedFileIdentity?.kind == .regular ? "缓存文件" : "缓存目录"
        }
    }
}

/// 常用清理标识：扁平、小尺寸、accent tint；不再使用已被大量占用的 sparkles。
private struct QuickCleanBadge: View {
    var body: some View {
        Label("常用清理", systemImage: "bolt.fill")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.11))
            .clipShape(Capsule())
    }
}

private struct RiskBadge: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(color.opacity(0.11))
            .clipShape(Capsule())
    }
}

private struct EmptyStateView: View {
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 42))
                .foregroundStyle(.green)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}

private struct ScanDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    let report: ScanReport

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "waveform.path.ecg")
                    .font(.title)
                    .foregroundStyle(.tint)
                Text("扫描详情")
                    .font(.title2.weight(.bold))
                Spacer()
                Button("完成") { dismiss() }
            }
            Divider()
            Text("实际扫描的项目根目录")
                .font(.headline)
            if report.scannedRoots.isEmpty {
                Text("未配置项目根目录；本次只扫描固定开发者缓存。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(report.scannedRoots, id: \.path) { root in
                    Label(root.devSweepDisplayPath, systemImage: "folder")
                        .font(.caption.monospaced())
                        .help(Text(verbatim: root.path))
                }
            }
            Text("扫描统计")
                .font(.headline)
            Text("检查 \(report.checkedPaths) 个路径 · 命中 \(report.items.count) 项 · 跳过 \(report.skippedPaths) 个路径 · 耗时 \(String(format: "%.1f", report.duration)) 秒")
                .foregroundStyle(.secondary)
            if report.incompleteMeasurements > 0 {
                Text("其中 \(report.incompleteMeasurements) 项存在无法读取的子树，占用显示为至少值")
                    .foregroundStyle(.orange)
            }
            Divider()
            Text(report.diagnostics.isEmpty ? "没有发现权限或工具问题。" : "跳过/异常路径")
                .font(.headline)
            if report.diagnostics.isEmpty {
                Label("扫描范围完整", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        ForEach(report.diagnostics) { diagnostic in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(diagnostic.kind.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(diagnostic.kind == .inaccessible ? .orange : .secondary)
                                    Text(diagnostic.path.devSweepDisplayPath)
                                        .font(.caption.monospaced())
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(Text(verbatim: diagnostic.path.path))
                                }
                                Text(diagnostic.reason)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(width: 700, height: 560)
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "checkmark.shield.fill")
                    .font(.title)
                    .foregroundStyle(.green)
                Text("DevSweep 安全说明")
                    .font(.title2.weight(.bold))
                Spacer()
                Button("完成") { dismiss() }
            }
            Divider()
            Text("为什么能扫到更多")
                .font(.headline)
            Text("DevSweep 同时扫描 Xcode 的 ModuleCache、SourcePackages、Preview、源码控制缓存，逐个识别 XCTest 克隆设备和 CoreSimulator 设备，并递归检查你配置的多个项目根目录。目录大小用 du 校准，扫描报告会显示真正检查过的范围和权限异常。")
                .foregroundStyle(.secondary)
            Text("扫描范围")
                .font(.headline)
            Text("只扫描白名单开发者路径，以及你主动添加的项目目录。项目目录只匹配生成物名称，不会把源码、照片、文档或 Docker 虚拟磁盘当作缓存。")
                .foregroundStyle(.secondary)
            Text("四种状态")
                .font(.headline)
            Text("已选择：本次准备清理。常用清理：收藏常用项目，普通缓存、可重建的测试缓存、已核实的验收产物和更新安装包长期授权一键清理，模拟器设备逐项确认，系统缓存手动处理。白名单：永远忽略，不允许清理。白名单保护优先于一切清理授权。")
                .foregroundStyle(.secondary)
            Text("清理方式")
                .font(.headline)
            Text("普通缓存和 XCTest 克隆设备移入 macOS 废纸篓；常用清理中的普通缓存、可重建的测试缓存、已核实的验收产物和更新安装包不再二次确认。CoreSimulator 设备逐项确认后使用 simctl 删除，执行前重新核验设备及构建/测试状态，不可从废纸篓恢复；系统级缓存仅供查看和手动处理。Docker 资源使用官方 CLI 清理且不可恢复。红色项目不会自动删除，橙色项目默认不勾选。")
                .foregroundStyle(.secondary)
            Text("开源参考")
                .font(.headline)
            Link("macOS-dev-cache-cleaner", destination: URL(string: "https://github.com/k-angama/macOS-dev-cache-cleaner")!)
            Link("CleanMyMac CLI", destination: URL(string: "https://github.com/MacPaw/cleanmymac-cli")!)
            Spacer()
        }
        .padding(24)
        .frame(width: 620, height: 680)
    }
}

struct SettingsView: View {
    /// 由 AppKit 设置窗口注入；sheet 里为 nil，继续用 SwiftUI 的 dismiss。
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var showingEmptyTrashConfirmation = false
    @EnvironmentObject private var store: DevSweepStore
    @EnvironmentObject private var updater: DevSweepSoftwareUpdater
    @EnvironmentObject private var scheduler: AutoCleanupScheduler
    @EnvironmentObject private var presentation: AppPresentationController
    @EnvironmentObject private var launchAtLogin: LaunchAtLoginController

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "gearshape.fill")
                    .font(.title)
                    .foregroundStyle(.tint)
                Text("设置")
                    .font(.title2.weight(.bold))
                Spacer()
                Button("完成") {
                    if let onClose { onClose() } else { dismiss() }
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    displayCard
                    launchAtLoginCard
                    autoCleanupCard
                    SoftwareUpdateView(updater: updater)
                }
            }
        }
        .padding(24)
        .frame(width: 620, height: 720)
        .onAppear { scheduler.start() }
    }

    private var displayCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("显示")
                .font(.headline)
            Toggle("在 Dock 中显示图标", isOn: Binding(
                get: { presentation.showDockIcon },
                set: { presentation.setShowDockIcon($0) }
            ))
            .toggleStyle(.switch)
            Toggle("在菜单栏显示图标", isOn: Binding(
                get: { presentation.showMenuBarIcon },
                set: { presentation.setShowMenuBarIcon($0) }
            ))
            .toggleStyle(.switch)
            .disabled(!presentation.showDockIcon)
            Text("隐藏 Dock 图标后，DevSweep 会继续在菜单栏运行，可从菜单栏图标打开窗口、立即扫描、清理常用项或退出。为避免找不到应用，隐藏 Dock 图标时菜单栏图标必须保留。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var launchAtLoginCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("启动")
                .font(.headline)
            Toggle("开机启动", isOn: Binding(
                get: { launchAtLogin.isEnabled },
                set: { launchAtLogin.setEnabled($0) }
            ))
            .toggleStyle(.switch)
            Text("开启后，DevSweep 会在登录 macOS 时静默启动并驻留菜单栏，不自动打开主窗口；手动启动仍会正常显示窗口。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if launchAtLogin.requiresApproval {
                HStack(spacing: 8) {
                    Label("还需要在系统设置的「登录项」中允许 DevSweep。", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Button("打开登录项设置") {
                        launchAtLogin.openSystemSettings()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            if launchAtLogin.loginItemNotFound {
                Label("系统没有找到 DevSweep 的登录项。请先把应用移到「应用程序」文件夹，再重新开启。", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let error = launchAtLogin.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var autoCleanupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("定期自动清理")
                .font(.headline)
            Toggle("启用定期扫描与自动清理", isOn: Binding(
                get: { scheduler.isEnabled },
                set: { scheduler.setEnabled($0) }
            ))
            .toggleStyle(.switch)

            Picker("执行方式", selection: Binding(
                get: { scheduler.mode },
                set: { scheduler.setMode($0) }
            )) {
                ForEach(AutoCleanupMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!scheduler.isEnabled)

            if scheduler.mode == .interval {
                Picker("间隔", selection: Binding(
                    get: { scheduler.intervalHours },
                    set: { scheduler.setIntervalHours($0) }
                )) {
                    ForEach(AutoCleanupScheduler.intervalOptions, id: \.self) { hours in
                        Text("每 \(hours) 小时").tag(hours)
                    }
                }
                .pickerStyle(.menu)
                .disabled(!scheduler.isEnabled)
            } else {
                DatePicker("每天执行时间", selection: Binding(
                    get: { scheduler.dailyTime },
                    set: { scheduler.setDailyTime($0) }
                ), displayedComponents: .hourAndMinute)
                .disabled(!scheduler.isEnabled)
            }

            Toggle("扫描后清理常用项", isOn: Binding(
                get: { scheduler.autoCleanQuickClean },
                set: { scheduler.setAutoCleanQuickClean($0) }
            ))
            .toggleStyle(.checkbox)
            .disabled(!scheduler.isEnabled)

            Toggle("每次执行后清空废纸篓（不可恢复）", isOn: Binding(
                get: { scheduler.autoEmptyTrash },
                set: { newValue in
                    if newValue {
                        showingEmptyTrashConfirmation = true
                    } else {
                        scheduler.setAutoEmptyTrash(false)
                    }
                }
            ))
            .toggleStyle(.checkbox)
            .disabled(!scheduler.isEnabled)
            .alert("清空废纸篓不可恢复", isPresented: $showingEmptyTrashConfirmation) {
                Button("取消", role: .cancel) {
                    scheduler.setAutoEmptyTrash(false)
                }
                Button("开启", role: .destructive) {
                    scheduler.setAutoEmptyTrash(true)
                }
            } message: {
                Text("开启后，每次执行（包括「立即运行一次」）都会按所选时机永久删除废纸篓里的全部项目，包括你用 Finder 手动删除的文件；这些项目不能从废纸篓恢复，也不会出现在 DevSweep 的扫描结果里。")
            }
            Toggle("显示废纸篓清理失败提醒", isOn: Binding(
                get: { store.showsTrashEmptyingWarnings },
                set: { store.setShowsTrashEmptyingWarnings($0) }
            ))
            .toggleStyle(.checkbox)
            Toggle("显示项目清理失败提醒", isOn: Binding(
                get: { store.showsCleanupWarnings },
                set: { store.setShowsCleanupWarnings($0) }
            ))
            .toggleStyle(.checkbox)
            if scheduler.autoEmptyTrash {
                Picker("清空时机", selection: Binding(
                    get: { scheduler.autoEmptyTrashTiming },
                    set: { scheduler.setAutoEmptyTrashTiming($0) }
                )) {
                    ForEach(AutoTrashEmptyTiming.allCases) { timing in
                        Text(timing.title).tag(timing)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!scheduler.isEnabled)
                Label(
                    "废纸篓会连同外接磁盘上属于你的废纸篓一起清空；开启期间请确认没有仍想保留的文件。",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            HStack(spacing: 10) {
                if scheduler.isRunning {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在扫描并清理…")
                        .foregroundStyle(.secondary)
                } else {
                    Button("立即运行一次") { scheduler.runNow() }
                        .disabled(store.isScanning || store.isCleaning)
                }
                Spacer()
                if let next = scheduler.nextRunAt, scheduler.isEnabled {
                    Text("下次 \(devSweepShortTimestamp(next))")
                        .foregroundStyle(.secondary)
                }
                if let last = scheduler.lastRunAt {
                    Text("上次 \(devSweepShortTimestamp(last))")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)

            if let result = scheduler.lastResult {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Text("自动执行需要 DevSweep 保持运行。清理只处理常用清理中已长期授权的普通缓存、可重建的测试缓存、已核实的验收产物、Rust 编译输出和更新安装包；模拟器、手动项目和白名单路径永远不会被自动清理。开启「清空废纸篓」后，会在扫描前或清理完成后（按上方选择）永久删除废纸篓全部内容。错过的计划会在下次启动后补跑。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct SoftwareUpdateView: View {
    @ObservedObject var updater: DevSweepSoftwareUpdater

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("在线更新")
                .font(.headline)
            Text("从 GitHub Releases 检查经过签名和 Apple 公证的 DevSweep 版本。")
                .foregroundStyle(.secondary)
            Text("当前版本：\(updater.currentVersion)")
                .font(.caption)
                .foregroundStyle(.tertiary)

            switch updater.state {
            case .idle:
                checkButton
            case .checking:
                progress("正在检查更新…")
            case .upToDate:
                Label("已是最新版本", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                checkButton
            case .available(let release):
                Label("发现新版本 \(release.version.description)", systemImage: "arrow.down.circle.fill")
                    .foregroundStyle(.tint)
                if !release.releaseNotes.isEmpty {
                    Text("更新说明")
                        .font(.subheadline.weight(.semibold))
                    Text(release.releaseNotes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Text("安装后 DevSweep 会自动重启。仅接受经过 SHA-256、Developer ID 和 Gatekeeper 校验的安装包。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("下载并安装") {
                    Task { await updater.downloadAndInstall() }
                }
                .buttonStyle(.borderedProminent)
            case .downloading:
                progress("正在下载更新…")
            case .installing:
                progress("正在验证并准备安装…")
            case .failed(let failure):
                Label(failure.displayText, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                checkButton
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var checkButton: some View {
        Button("检查更新") {
            Task { await updater.checkForUpdates() }
        }
        .disabled(updater.state.isBusy)
    }

    private func progress(_ message: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(message)
                .foregroundStyle(.secondary)
        }
    }
}
