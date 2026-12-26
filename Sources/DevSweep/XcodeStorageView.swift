import AppKit
import SwiftUI

// 「Xcode 空间」页：把 XcodeCacheCleaner 的菜单栏体验移植成 DevSweep 的一个侧栏页。
//
// 边界：
// - 本文件只做 UI 与其派生数据；删除动作全部交回调用方（store / Lead 接好的执行器），
//   页面本身不直接调用 CacheCleaner，也不直接删目录。
// - Runtime 列表来自 `simctl runtime list`，但 Runtime 条目本身已经是扫描结果里的
//   `CacheItem(kind: .simulatorRuntime)`，所以「Runtime 行」的子项从 store.items 过滤，
//   不在这里另造条目。
// - 危险操作（Runtime / 归档 / 模拟器设备数据 / DeviceSupport）都需要用户显式勾选，
//   定时清理永远只覆盖可重建缓存。

// MARK: - Runtime 数据源

/// 使用扫描器已过滤的清单，设备及运行时选择只在当次检查中有效。
@MainActor
final class XcodeRuntimeSource: ObservableObject {
    static let selectionDefaultsKey = "DevSweep.xcodeRuntimeSelection"

    @Published private(set) var runtimes: [SimulatorRuntimeInfo] = []
    @Published private(set) var error: String?
    @Published private(set) var activity: XcodeActivity = .unknown
    @Published private(set) var selectedRuntimeIdentifiers: Set<String> = []
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastOutcome: SimulatorRuntimeCleanupOutcome?
    private(set) var blockedReasons: [String: String] = [:]
    private(set) var retentionWarnings: [String: String] = [:]
    private(set) var runtimeSummaries: [SimulatorRuntimeSummary] = []
    private(set) var selectableRuntimeIdentifiers: Set<String> = []
    private let runner: any ProcessRunning & Sendable

    init(defaults: UserDefaults = .standard,
         runner: any ProcessRunning & Sendable = ProcessRunner.shared) {
        self.runner = runner
        // Old versions persisted even automatically selected images. Never restore consent.
    }

    var removableIdentifiers: [String] {
        runtimes.map(\.identifier).filter { selectableRuntimeIdentifiers.contains($0) }
    }

    /// Use the same filtered scan as the rest of the app, including its whitelist and
    /// dependency decisions. A separate runtime list could reintroduce hidden targets.
    func synchronize(items: [CacheItem], error: String?) {
        let entries = items.filter { $0.kind == .simulatorRuntime }
        let reasons = Dictionary(entries.compactMap { item -> (String, String)? in
            guard let id = item.identifier, !item.canChooseInXcode else { return nil }
            return (id, item.note)
        }, uniquingKeysWith: { first, _ in first })
        install(entries.compactMap(\.runtimeInfo), reasons: reasons, error: error)
    }

    private func install(_ list: [SimulatorRuntimeInfo], reasons: [String: String], error: String?) {
        let policy = SimulatorRuntimeCleaner.removableIdentifiers(list)
        let blocked = Dictionary(policy.blocked.map { ($0.runtime.identifier, $0.reason) },
                                 uniquingKeysWith: { first, _ in first })
        blockedReasons = blocked.merging(reasons) { _, detail in detail }
        retentionWarnings = Dictionary(policy.kept.map { ($0.identifier, "保留本平台最新运行时") },
                                       uniquingKeysWith: { first, _ in first })
        selectableRuntimeIdentifiers = error == nil
            ? Set(policy.removableIdentifiers).subtracting(blockedReasons.keys) : []
        runtimeSummaries = list.map {
            SimulatorRuntimeSummary(identifier: $0.identifier,
                platform: SimulatorRuntimeCleaner.platformTitle($0.platformIdentifier),
                version: $0.displayVersion, sizeBytes: max($0.sizeBytes ?? 0, 0),
                deletable: selectableRuntimeIdentifiers.contains($0.identifier))
        }
        selectedRuntimeIdentifiers.formIntersection(selectableRuntimeIdentifiers)
        self.error = error
        runtimes = list
    }

    /// 按平台分组的 Runtime，平台内版本从新到旧。
    var runtimeGroups: [XcodeRuntimeGroup] {
        let grouped = Dictionary(grouping: runtimes) {
            SimulatorRuntimeCleaner.platformTitle($0.platformIdentifier)
        }
        return grouped.keys.sorted().map { platform in
            let entries = (grouped[platform] ?? []).sorted { lhs, rhs in
                let left = RuntimeVersion(lhs.displayVersion)
                let right = RuntimeVersion(rhs.displayVersion)
                if let left, let right, left != right { return left > right }
                if (left == nil) != (right == nil) { return left != nil }
                return lhs.identifier < rhs.identifier
            }
            return XcodeRuntimeGroup(platform: platform, runtimes: entries)
        }
    }

    var activityLike: XcodeActivityLike {
        Self.activityLike(activity)
    }

    func installForTesting(_ runtimes: [SimulatorRuntimeInfo]) {
        install(runtimes, reasons: [:], error: nil)
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let runner = self.runner
        Task {
            activity = await Task.detached(priority: .utility) {
                XcodeActivityInspector.runningActivity(runner: runner)
            }.value
            lastCheckedAt = Date()
            isRefreshing = false
        }
    }

    func setRuntimeSelected(_ identifier: String, selected: Bool) {
        if selected {
            guard selectableRuntimeIdentifiers.contains(identifier) else { return }
            selectedRuntimeIdentifiers.insert(identifier)
        } else {
            selectedRuntimeIdentifiers.remove(identifier)
        }
    }

    func setAllRuntimesSelected(_ selected: Bool) {
        selectedRuntimeIdentifiers = selected ? selectableRuntimeIdentifiers : []
    }

    func selectOnlyRuntime(_ identifier: String) {
        guard selectableRuntimeIdentifiers.contains(identifier) else { return }
        selectedRuntimeIdentifiers = [identifier]
    }

    func takeDeletionIdentifiers() -> [String] {
        removableIdentifiers.filter { selectedRuntimeIdentifiers.contains($0) }
    }

    func record(_ report: CleanupReport) {
        let removed = report.removed.filter { $0.kind == .simulatorRuntime }.compactMap(\.identifier)
        let failures = report.failures.compactMap { item, message -> (id: String, message: String)? in
            guard item.kind == .simulatorRuntime, let id = item.identifier else { return nil }
            return (id, message)
        }
        guard !removed.isEmpty || !failures.isEmpty else { return }
        lastOutcome = SimulatorRuntimeCleanupOutcome(removed: removed, failures: failures, remaining: [])
    }

    func clearOutcome() { lastOutcome = nil }

    func fallbackCommandText() -> String {
        // Never offer a delete command that could bypass dependency protection.
        "xcrun simctl runtime list\nxcrun simctl list devices"
    }

    nonisolated static func activityLike(_ activity: XcodeActivity) -> XcodeActivityLike {
        switch activity {
        case .idle: return .idle
        case .xcodeRunning(let detail): return .xcodeRunning(detail)
        case .buildOrTestRunning(let detail): return .buildOrTestRunning(detail)
        case .unknown: return .unknown
        }
    }

}

/// 一个平台的 Runtime 分组；平台内按版本从新到旧。
struct XcodeRuntimeGroup: Identifiable, Equatable {
    let platform: String
    let runtimes: [SimulatorRuntimeInfo]

    var id: String { platform }

    var sizeBytes: Int64 {
        runtimes.reduce(0) { $0 + max($1.sizeBytes ?? 0, 0) }
    }
}

// MARK: - 磁盘容量

/// 支持卡右上角的磁盘用量。取不到就返回 `nil`，界面不显示右侧，而不是显示 0。
struct XcodeDiskSnapshot: Equatable {
    let totalBytes: Int64
    let availableBytes: Int64
    /// APFS 可清除空间（purgeable）。系统在需要时会自动回收，
    /// 因此它既不是「可用」，也不该被当成「已用」来吓人。
    let purgeableBytes: Int64

    var usedBytes: Int64 { max(0, totalBytes - availableBytes) }

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(usedBytes) / Double(totalBytes) * 100
    }

    /// `磁盘：53.1 GB 可用 | 已用 95%`，有可清除空间时追加 `| 可清除 158.6 GB`。
    var headline: String {
        var text = "磁盘：" + availableBytes.devSweepFileSize + " 可用 | 已用 "
            + XcodeStorageMetrics.formatPercent(usedPercent)
        if purgeableBytes > 0 {
            text += " | 可清除 " + purgeableBytes.devSweepFileSize
        }
        return text
    }
}

struct XcodeDiskInspector {
    static let defaultPath = "/"

    func snapshot() -> XcodeDiskSnapshot? {
        Self.read(path: Self.defaultPath)
    }

    static func read(
        path: String = defaultPath,
        fileManager: FileManager = .default
    ) -> XcodeDiskSnapshot? {
        guard let attributes = try? fileManager.attributesOfFileSystem(forPath: path),
              let total = attributes[.systemSize] as? NSNumber,
              let available = attributes[.systemFreeSize] as? NSNumber,
              total.int64Value > 0,
              available.int64Value >= 0
        else { return nil }

        // APFS 可清除空间 = volumeAvailableCapacityForImportantUsage 与
        // volumeAvailableCapacity 的差额（前者把系统愿意立刻回收的空间也算进来）。
        // 拿不到就按 0 处理，绝不编造数字。
        let url = URL(fileURLWithPath: path)
        var purgeable: Int64 = 0
        if let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]),
           let immediate = values.volumeAvailableCapacity,
           let important = values.volumeAvailableCapacityForImportantUsage,
           important > immediate {
            purgeable = Int64(important) - Int64(immediate)
        }

        let availableBytes = min(available.int64Value, total.int64Value)
        return XcodeDiskSnapshot(
            totalBytes: total.int64Value,
            availableBytes: availableBytes,
            purgeableBytes: max(0, min(purgeable, total.int64Value - availableBytes))
        )
    }
}

// MARK: - 选择模型

/// 分类开关 + 逐项勾选的持久化状态。
///
/// 两个 key 前缀分开存：分类开关用 "DevSweep.xcodeCategories."，逐项勾选用
/// "DevSweep.xcodeItemSelection"（按标准化路径保存，与 SelectionMemory 同语义）。
struct XcodeStorageSelection: Equatable {
    static let categoryKeyPrefix = "DevSweep.xcodeCategories."
    static let itemSelectionKey = "DevSweep.xcodeItemSelection"

    /// 打开的分类。
    private(set) var enabledCategories: Set<XcodeStorageCategory>
    /// 逐项勾选（只用于「展开后额外取消」的条目）。
    private(set) var excludedItemPaths: Set<String>
    private var chosenDevices: Set<String> = []

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var enabled = Set<XcodeStorageCategory>()
        for category in XcodeStorageCategory.allCases where !category.requiresIndividualChoice {
            let key = Self.categoryKeyPrefix + category.rawValue
            if let saved = defaults.object(forKey: key) as? Bool {
                if saved { enabled.insert(category) }
            } else if category.defaultSwitchOn {
                enabled.insert(category)
            }
        }
        self.enabledCategories = enabled
        self.excludedItemPaths = Set(defaults.stringArray(forKey: Self.itemSelectionKey) ?? [])
    }

    func isCategoryEnabled(_ category: XcodeStorageCategory) -> Bool {
        enabledCategories.contains(category)
    }

    /// 分类开关的三态，与子项复选框、清理计划共用 `isItemSelected(_:in:)` 这一条判定。
    ///
    /// 之前的写法在这里埋了两处错位：
    /// - Runtime 分类在「可勾选数 == 0」时回落到持久化的分类开关，于是出现
    ///   「开关是开、子项一个都没勾」（每平台最新版本被保留时必然如此）；
    /// - 文件分类只数逐项取消记录，不看分类开关，于是「开关关掉过、子项仍算已勾」，
    ///   开关看起来是开、计划里却没有它。
    func categoryState(
        _ category: XcodeStorageCategory,
        row: XcodeStorageRow,
        itemsByID: [UUID: CacheItem],
        runtimeSelectedCount: Int,
        runtimeSelectableCount: Int
    ) -> XcodeCategorySelectionState {
        if category == .runtimes {
            // 只看真正可勾选的 Runtime：被保留策略挡下的条目既不可勾也不能撑住「开」。
            guard runtimeSelectableCount > 0 else { return .off }
            if runtimeSelectedCount == 0 { return .off }
            if runtimeSelectedCount >= runtimeSelectableCount { return .on }
            return .mixed
        }
        let resolved = row.itemIDs.compactMap { itemsByID[$0] }.filter(\.canChooseInXcode)
        guard !resolved.isEmpty else { return .off }
        let chosen = resolved.filter {
            isItemSelected(SelectionMemory.key(for: $0.path), in: category)
        }.count
        if chosen == 0 { return .off }
        if chosen == resolved.count { return .on }
        return .mixed
    }

    mutating func setCategory(
        _ category: XcodeStorageCategory,
        enabled: Bool
    ) {
        if enabled {
            enabledCategories.insert(category)
        } else {
            enabledCategories.remove(category)
        }
        if !category.requiresIndividualChoice {
            defaults.set(enabled, forKey: Self.categoryKeyPrefix + category.rawValue)
        }
    }

    /// 整行取消/恢复：文件分类只动逐项记录，Runtime 分类由 RuntimeSource 处理。
    mutating func setAllItems(
        in categories: Set<XcodeStorageCategory>,
        included: Bool,
        rows: [XcodeStorageRow],
        itemsByID: [UUID: CacheItem]
    ) {
        for row in rows {
            guard let category = XcodeStorageCategory.allCases.first(where: {
                XcodeStorageClassifier.rowID(for: $0) == row.id
            }), categories.contains(category), category != .runtimes else { continue }
            for id in row.itemIDs {
                guard let item = itemsByID[id] else { continue }
                let key = SelectionMemory.key(for: item.path)
                if included {
                    excludedItemPaths.remove(key)
                } else {
                    excludedItemPaths.insert(key)
                }
            }
        }
        persistExcluded()
    }

    mutating func resetIndividualChoices() {
        chosenDevices.removeAll()
        enabledCategories = enabledCategories.filter { !$0.requiresIndividualChoice }
    }

    /// Replace this scan's choices without modifying the user's category preferences.
    mutating func selectRecommended(_ items: [CacheItem]) {
        enabledCategories.removeAll()
        chosenDevices.removeAll()
        for item in items where XcodeStorageRisk.isXcodeStorageItem(item) {
            let category = XcodeStorageClassifier.category(for: item)
            let key = SelectionMemory.key(for: item.path)
            if item.isRecommendedCache && category.isRebuildable && item.canChooseInXcode {
                enabledCategories.insert(category)
                excludedItemPaths.remove(key)
            } else {
                excludedItemPaths.insert(key)
            }
        }
    }

    /// 逐项勾选记录本身（不含分类开关）。
    func isItemIncluded(path: String) -> Bool {
        !excludedItemPaths.contains(path)
    }

    /// 真正会进入清理计划的判定：分类开关打开 **且** 该项没有被逐项取消。
    ///
    /// 分类开关、子项复选框、`XcodeCleanupPlan` 三处都只认这一个函数，
    /// 才不会出现「开关/复选框是勾着的，但计划里算 0 字节」。
    func isItemSelected(_ path: String, in category: XcodeStorageCategory) -> Bool {
        guard isCategoryEnabled(category) else { return false }
        if category == .simulatorDevices || category == .unavailableSimulators {
            return chosenDevices.contains(path)
        }
        return isItemIncluded(path: path)
    }

    /// 勾/取消单个子项，并同步分类开关。
    ///
    /// - 勾选时若分类开关原本是关的：先打开分类，再把同分类其它子项记为取消。
    ///   否则「只勾这一项」会因为开关打开而把所有兄弟项一起变成勾选。
    /// - 取消时若同分类已经没有勾选项：把分类开关关掉。否则开关会停在「开」，
    ///   而计划里其实什么都没有。
    mutating func setItemSelected(
        _ selected: Bool,
        path: String,
        in category: XcodeStorageCategory,
        siblings: [String]
    ) {
        if category == .simulatorDevices || category == .unavailableSimulators {
            if selected { chosenDevices.insert(path) } else { chosenDevices.remove(path) }
            setCategory(category, enabled: selected || siblings.contains(where: chosenDevices.contains))
            return
        }
        if selected {
            if !enabledCategories.contains(category) {
                setCategory(category, enabled: true)
                for sibling in siblings where sibling != path {
                    excludedItemPaths.insert(sibling)
                }
            }
            excludedItemPaths.remove(path)
        } else {
            excludedItemPaths.insert(path)
            let anyLeft = siblings.contains { $0 != path && !excludedItemPaths.contains($0) }
            if !anyLeft {
                setCategory(category, enabled: false)
            }
        }
        persistExcluded()
    }

    private mutating func persistExcluded() {
        defaults.set(Array(excludedItemPaths).sorted(), forKey: Self.itemSelectionKey)
    }
}

/// 一行分类开关的三态。
enum XcodeCategorySelectionState {
    case on
    case off
    case mixed
}

// MARK: - 清理计划

/// 一次「立即清理」要做的两件事：文件条目 + Runtime。
struct XcodeCleanupPlan: Equatable {
    var items: [CacheItem]
    var runtimeIdentifiers: [String]
    /// 勾选 Runtime 的大小合计（Runtime 的 CacheItem 体积可能缺失，单独记）。
    var runtimeBytes: Int64

    var isEmpty: Bool { items.isEmpty && runtimeIdentifiers.isEmpty }

    var totalBytes: Int64 {
        items.reduce(0) { $0 + max(0, $1.size) } + runtimeBytes
    }

    var summaryText: String {
        var parts: [String] = []
        let devices = items.filter { $0.kind == .simulatorDevice }.count
        if items.count > devices { parts.append("\(items.count - devices) 个文件项目") }
        if devices > 0 { parts.append("\(devices) 台模拟器") }
        if !runtimeIdentifiers.isEmpty { parts.append("\(runtimeIdentifiers.count) 个 Runtime") }
        return parts.isEmpty ? "没有可清理的项目" : parts.joined(separator: "、")
    }

    static func make(
        items: [CacheItem],
        selection: XcodeStorageSelection,
        rows: [XcodeStorageRow],
        selectedRuntimeIdentifiers: Set<String>,
        runtimeBytesByIdentifier: [String: Int64]
    ) -> XcodeCleanupPlan {
        var chosen: [CacheItem] = []
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for row in rows {
            guard let category = XcodeStorageCategory.allCases.first(where: {
                XcodeStorageClassifier.rowID(for: $0) == row.id
            }), category != .runtimes, selection.isCategoryEnabled(category) else { continue }
            for id in row.itemIDs {
                guard let item = byID[id], item.canChooseInXcode,
                      selection.isItemSelected(SelectionMemory.key(for: item.path), in: category)
                else { continue }
                chosen.append(item)
            }
        }
        let allowed = Set(items.filter { $0.kind == .simulatorRuntime && $0.canChooseInXcode }.compactMap(\.identifier))
        let runtimeRow = rows.first {
            $0.id == XcodeStorageClassifier.rowID(for: .runtimes)
        }
        let runtimeCategoryEnabled = selection.isCategoryEnabled(.runtimes)
        let runtimeIDs = runtimeCategoryEnabled
            ? (runtimeRow?.runtimeIdentifiers ?? []).filter { selectedRuntimeIdentifiers.contains($0) && allowed.contains($0) }
            : []
        let runtimeBytes = runtimeIDs.reduce(Int64(0)) {
            $0 + max(0, runtimeBytesByIdentifier[$1] ?? 0)
        }
        return XcodeCleanupPlan(
            items: chosen,
            runtimeIdentifiers: runtimeIDs,
            runtimeBytes: runtimeBytes
        )
    }
}

// MARK: - 定时清理策略

enum XcodeCleanSchedule: String, CaseIterable, Identifiable, Hashable {
    case off
    case every1Hour
    case every4Hours
    case every12Hours
    case every24Hours

    static let storageKey = "DevSweep.xcodeCleanSchedule"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .every1Hour: return "每 1 小时"
        case .every4Hours: return "每 4 小时"
        case .every12Hours: return "每 12 小时"
        case .every24Hours: return "每 24 小时"
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .off: return nil
        case .every1Hour: return 3_600
        case .every4Hours: return 4 * 3_600
        case .every12Hours: return 12 * 3_600
        case .every24Hours: return 24 * 3_600
        }
    }

    static let note = "定时清理只处理可重建缓存，不会删除 Runtime、归档、DeviceSupport 或模拟器数据"
}

// MARK: - 页面

/// 快照缓存键：只包含会影响派生结果的输入，避免每次 body 都重新分类全部条目。
///
/// `itemsRevision` 是必需的：`CacheItem.id` 每次扫描都会重新生成，
/// 「条目数 + 总字节」相同但条目已经换了一轮时（清理后立刻重扫很常见），
/// 只有这两个字段会觉得什么都没变，于是 rows / itemsByID 继续指向旧 UUID，
/// 展开分类看不到子项，开关点下去也改不到真正的条目。
struct XcodeSnapshotKey: Equatable {
    let itemsRevision: Int
    let itemCount: Int
    let itemBytes: Int64
    let runtimeIdentifiers: [String]
    let diskTotalBytes: Int64?
    let diskAvailableBytes: Int64?
}

struct XcodeStorageView: View {
    private struct DirectCleanup {
        let title: String
        let plan: XcodeCleanupPlan
        let verdict: PreflightVerdict
    }

    @ObservedObject private var store: DevSweepStore
    @ObservedObject private var runtimeSource: XcodeRuntimeSource
    private let onCleanItems: ([CacheItem]) -> Void

    @State private var selection: XcodeStorageSelection
    @State private var expanded: Set<String> = []
    @State private var devicesFirst = false
    @State private var disk: XcodeDiskSnapshot?
    @State private var pendingVerdict: PreflightVerdict?
    @State private var showingPreflight = false
    @State private var directCleanup: DirectCleanup?
    @State private var lastCheckedAt: Date?
    @AppStorage(XcodeCleanSchedule.storageKey) private var scheduleRaw = XcodeCleanSchedule.off.rawValue

    init(
        store: DevSweepStore,
        runtimeSource: XcodeRuntimeSource,
        onCleanItems: @escaping ([CacheItem]) -> Void
    ) {
        _store = ObservedObject(wrappedValue: store)
        _runtimeSource = ObservedObject(wrappedValue: runtimeSource)
        _selection = State(initialValue: XcodeStorageSelection())
        // 首帧就准备好快照：否则第一次渲染拿到空快照，13 行会闪一下。
        let initialSnapshot = XcodeStorageSnapshot.build(
            items: store.items,
            runtimeItems: runtimeSource.runtimeSummaries,
            diskTotalBytes: nil,
            diskAvailableBytes: nil
        )
        _snapshot = State(initialValue: initialSnapshot)
        _snapshotKey = State(initialValue: XcodeSnapshotKey(
            itemsRevision: store.itemsRevision,
            itemCount: store.items.count,
            itemBytes: store.items.reduce(0) { $0 + $1.size },
            runtimeIdentifiers: runtimeSource.runtimes.map(\.identifier),
            diskTotalBytes: nil,
            diskAvailableBytes: nil
        ))
        self.onCleanItems = onCleanItems
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            headerCard
            simulatorGuide
            if let error = runtimeSource.error {
                degradationCard(error)
            }
            if let outcome = runtimeSource.lastOutcome {
                outcomeCard(outcome)
            }
            categorySection
            actionBar
        }
        .onAppear {
            runtimeSource.setAllRuntimesSelected(false)
            synchronizeScan()
            markCheckedIfNeeded()
            refreshSnapshotIfNeeded()
        }
        .onChange(of: store.itemsRevision) { _ in synchronizeScan() }
        .onChange(of: inputKey) { _ in refreshSnapshotIfNeeded() }
        .onChange(of: store.isScanning) { isScanning in
            if !isScanning {
                markCheckedIfNeeded()
                refreshSnapshotIfNeeded()
            }
            if isScanning {
                selection.resetIndividualChoices()
                runtimeSource.setAllRuntimesSelected(false)
                directCleanup = nil
            }
        }
        .onChange(of: runtimeSource.lastCheckedAt) { value in
            if let value { lastCheckedAt = value }
        }
        .alert("本次清理已被阻止", isPresented: $showingPreflight) {
            Button("知道了") { pendingVerdict = nil }
        } message: {
            Text(pendingVerdict?.text ?? "")
        }
        .confirmationDialog(
            directCleanup?.title ?? "确认清理？",
            isPresented: Binding(
                get: { directCleanup != nil },
                set: { if !$0 { directCleanup = nil } }
            ),
            titleVisibility: .visible,
            presenting: directCleanup
        ) { request in
            Button("继续清理", role: .destructive) {
                execute(request.plan)
                directCleanup = nil
            }
            Button("取消", role: .cancel) { directCleanup = nil }
        } message: { request in
            Text(verbatim: directMessage(request))
        }
    }

    // MARK: 派生（全部读缓存，body 里不再重算）

    /// 缓存一次快照：分类、汇总、13 行、id 映射只在该变的东西变时重算。
    ///
    /// 之前这些是计算属性，body 每次求值都会重新分类全部条目（13 × N 次判定），
    /// 勾一个复选框、悬停一行都会触发，5000 条目时明显卡顿。
    @State private var snapshot: XcodeStorageSnapshot = .empty()
    /// 快照对应的输入指纹：条目数 + 总大小 + Runtime 清单 + 磁盘信息。
    @State private var snapshotKey: XcodeSnapshotKey?

    private var rows: [XcodeStorageRow] {
        guard devicesFirst else { return snapshot.rows }
        let priority = [XcodeStorageCategory.unavailableSimulators, .simulatorDevices, .runtimes]
            .map { XcodeStorageClassifier.rowID(for: $0) }
        return priority.compactMap { id in snapshot.rows.first { $0.id == id && !$0.isEmpty } }
            + snapshot.rows.filter { $0.isEmpty || !priority.contains($0.id) }
    }
    private var summary: XcodeStorageSummary { snapshot.summary }

    private var inputKey: XcodeSnapshotKey {
        XcodeSnapshotKey(
            itemsRevision: store.itemsRevision,
            itemCount: store.items.count,
            itemBytes: store.items.reduce(0) { $0 + $1.size },
            runtimeIdentifiers: runtimeSource.runtimes.map(\.identifier),
            diskTotalBytes: disk?.totalBytes,
            diskAvailableBytes: disk?.availableBytes
        )
    }

    private func synchronizeScan() {
        let failure = store.lastReport?.diagnostics.first {
            $0.reason.contains("无法读取模拟器 Runtime")
        }?.reason
        runtimeSource.synchronize(items: store.items, error: failure)
        snapshotKey = nil
        refreshSnapshotIfNeeded()
    }

    private func refreshSnapshotIfNeeded() {
        let key = inputKey
        guard key != snapshotKey else { return }
        snapshot = XcodeStorageSnapshot.build(
            items: store.items,
            runtimeItems: runtimeSource.runtimeSummaries,
            diskTotalBytes: disk?.totalBytes,
            diskAvailableBytes: disk?.availableBytes
        )
        snapshotKey = key
    }

    private var runtimeItemsByIdentifier: [String: CacheItem] {
        var result: [String: CacheItem] = [:]
        for item in store.items where item.kind == .simulatorRuntime {
            guard let identifier = item.identifier else { continue }
            result[identifier] = item
        }
        return result
    }

    /// 分类三态判定要用的 id → 条目映射，随快照一起算好。
    private var itemsByID: [UUID: CacheItem] { snapshot.itemsByID }

    private func selectableRuntimeCount(selected: Bool) -> Int {
        let selectable = runtimeSource.selectableRuntimeIdentifiers
        guard selected else { return selectable.count }
        return selectable.intersection(runtimeSource.selectedRuntimeIdentifiers).count
    }

    /// 分类开关是否可点：忙时、空分类、以及「没有可勾选 Runtime」时都不能点。
    private func isCategoryToggleEnabled(
        _ category: XcodeStorageCategory,
        row: XcodeStorageRow
    ) -> Bool {
        guard !isBusy, !category.requiresIndividualChoice else { return false }
        return items(for: row).contains(where: \.canChooseInXcode)
    }

    /// 勾/取消单条 Runtime，并同步「模拟器 Runtime」分类开关，语义与文件子项一致。
    private func setRuntimeSelected(_ identifier: String, selected: Bool) {
        if selected {
            if selection.isCategoryEnabled(.runtimes) {
                runtimeSource.setRuntimeSelected(identifier, selected: true)
            } else {
                // 开关原本是关的：只勾这一条，避免记忆里的其它勾选被一起带出来。
                selection.setCategory(.runtimes, enabled: true)
                runtimeSource.selectOnlyRuntime(identifier)
            }
            return
        }
        runtimeSource.setRuntimeSelected(identifier, selected: false)
        // 一条都不剩时把开关也关掉，避免开关停在「开」但计划为空。
        if runtimeSource.selectedRuntimeIdentifiers.isEmpty {
            selection.setCategory(.runtimes, enabled: false)
        }
    }

    private var runtimeBytesByIdentifier: [String: Int64] {
        var result: [String: Int64] = [:]
        for runtime in runtimeSource.runtimes {
            result[runtime.identifier] = max(runtime.sizeBytes ?? 0, 0)
        }
        for (identifier, item) in runtimeItemsByIdentifier {
            if result[identifier] == nil { result[identifier] = max(item.size, 0) }
        }
        return result
    }

    private var plan: XcodeCleanupPlan {
        XcodeCleanupPlan.make(
            items: store.items,
            selection: selection,
            rows: rows,
            selectedRuntimeIdentifiers: runtimeSource.selectedRuntimeIdentifiers,
            runtimeBytesByIdentifier: runtimeBytesByIdentifier
        )
    }

    private var schedule: XcodeCleanSchedule {
        XcodeCleanSchedule(rawValue: scheduleRaw) ?? .off
    }

    private var isBusy: Bool {
        store.isScanning || store.isCleaning || runtimeSource.isRefreshing
    }

    // MARK: 顶部摘要卡

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: "hammer.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(XcodeStorageMetrics.headline(
                        label: "Xcode 总占用",
                        bytes: summary.totalBytes,
                        diskTotalBytes: summary.diskTotalBytes
                    ))
                    .font(.title3.weight(.semibold).monospacedDigit())
                    Text("可重建 \(summary.rebuildableBytes.devSweepFileSize) · 需确认 \(summary.reviewBytes.devSweepFileSize) · 手动 \(summary.manualBytes.devSweepFileSize) · 运行时 \(summary.runtimeBytes.devSweepFileSize)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if let disk {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(disk.headline)
                            .font(.subheadline.monospacedDigit().weight(.medium))
                        Text("总量 " + disk.totalBytes.devSweepFileSize)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            HStack(spacing: 10) {
                Text("检测于 " + checkedText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if isBusy {
                    ProgressView().controlSize(.small)
                    Text(store.isScanning ? "检测中…" : (store.isCleaning ? "正在清理…" : "正在检查构建状态…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if store.isScanning {
                    Text(store.scanProgress.phase)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Button {
                    disk = XcodeDiskInspector().snapshot()
                    lastCheckedAt = Date()
                    store.scan()
                } label: {
                    Label("重新检测", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)
                .help("重新扫描 Xcode 缓存大小，并重新读取模拟器 Runtime 与 Xcode 活动状态")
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

    @ViewBuilder
    private var simulatorGuide: some View {
        let devices = snapshot.classified.byCategory[.simulatorDevices] ?? []
        let unavailable = snapshot.classified.byCategory[.unavailableSimulators] ?? []
        let review = (devices + unavailable).filter { $0.simulatorAdvice?.worthReviewing == true }
        let bytes = review.reduce(Int64(0)) { $0 + $1.size }
        if !devices.isEmpty || !unavailable.isEmpty || !runtimeSource.runtimes.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("模拟器清理建议", systemImage: "iphone.gen3")
                        .font(.headline)
                    Spacer()
                    Button("仅选可重建缓存") {
                        selection.selectRecommended(store.items)
                        runtimeSource.setAllRuntimesSelected(false)
                    }
                    .disabled(isBusy)
                    Button(devicesFirst ? "恢复分类顺序" : "查看设备") {
                        devicesFirst.toggle()
                        guard devicesFirst else { return }
                        for category in [XcodeStorageCategory.simulatorDevices, .unavailableSimulators] {
                            expanded.insert(XcodeStorageClassifier.rowID(for: category))
                        }
                    }.disabled(devices.isEmpty && unavailable.isEmpty)
                }
                Text(review.isEmpty
                     ? "没有闲置满 30 天或已不可用的可核实设备。建议先清日志与缓存。"
                     : "\(review.count) 台设备值得核对，共 \(bytes.devSweepFileSize)。闲置满 30 天或不可用，仍可能有项目数据。")
                    .font(.callout)
                ForEach(review.prefix(3)) { item in
                    Text("\(item.name) · \(item.statusTitle ?? "") · \(item.sizeText)")
                        .font(.caption.monospacedDigit()).lineLimit(1)
                }
                Text("仅选缓存会替换本页勾选。设备含 App 和登录数据，运行时由多台设备共享，两者均需单独确认。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var checkedText: String {
        guard let date = lastCheckedAt ?? runtimeSource.lastCheckedAt else { return "尚未检测" }
        return date.formatted(date: .omitted, time: .shortened)
    }

    // MARK: 降级提示

    private func degradationCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("无法读取模拟器 Runtime，已降级为只处理文件缓存", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text("其余 12 个分类不受影响；恢复 simctl 后点「重新检测」即可。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: 删除结果

    private func outcomeCard(_ outcome: SimulatorRuntimeCleanupOutcome) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(outcome.summary, systemImage: outcome.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(outcome.isSuccess ? Color.green : Color.orange)
                Spacer()
                if !outcome.isSuccess {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(runtimeSource.fallbackCommandText(), forType: .string)
                    } label: {
                        Label("复制检查命令", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    runtimeSource.clearOutcome()
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .help("关闭本次结果")
            }
            if !outcome.removed.isEmpty {
                Text("已删除 Runtime " + outcome.removed.joined(separator: "、"))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if !outcome.remaining.isEmpty {
                Text("Runtime 仍未消失：" + outcome.remaining.joined(separator: "、"))
                    .font(.caption.monospaced())
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
            ForEach(Array(outcome.failures.enumerated()), id: \.offset) { _, failure in
                Text(failure.id + "：" + failure.message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
            Text("运行时和设备分别核验。请先查看依赖关系，再决定是否移除设备。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: 分类列表

    private var categorySection: some View {
        let currentPlan = plan
        let selectedIDs = Set(currentPlan.items.map(\.id))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Xcode 空间分类")
                    .font(.headline)
                Text("\(XcodeStorageCategory.allCases.count) 个分类")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("已选 " + currentPlan.summaryText + " · " + currentPlan.totalBytes.devSweepFileSize)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if store.isScanning && store.items.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在检测 Xcode 缓存…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
            }

            LazyVStack(spacing: 10) {
                ForEach(rows) { row in
                    if let category = XcodeStorageCategory.allCases.first(where: {
                        XcodeStorageClassifier.rowID(for: $0) == row.id
                    }) {
                        XcodeStorageCategoryRow(
                            row: row,
                            category: category,
                            state: selection.categoryState(
                                category,
                                row: row,
                                itemsByID: itemsByID,
                                runtimeSelectedCount: selectableRuntimeCount(selected: true),
                                runtimeSelectableCount: selectableRuntimeCount(selected: false)
                            ),
                            isExpanded: expanded.contains(row.id),
                            items: items(for: row),
                            emptyHint: emptyHint(for: category),
                            runtimeSource: runtimeSource,
                            isBusy: isBusy,
                            isToggleEnabled: isCategoryToggleEnabled(category, row: row),
                            canCleanCategory: category == .runtimes
                                ? !currentPlan.runtimeIdentifiers.isEmpty
                                : row.itemIDs.contains(where: selectedIDs.contains),
                            onToggleCategory: { enabled in
                                // 打开 = 该分类整组参与清理；关闭 = 整组退出，并撤销逐项取消记录。
                                selection.setCategory(category, enabled: enabled)
                                selection.setAllItems(
                                    in: [category], included: enabled, rows: rows, itemsByID: itemsByID
                                )
                                if category == .runtimes {
                                    runtimeSource.setAllRuntimesSelected(enabled)
                                }
                            },
                            onCleanCategory: {
                                requestCategoryCleanup(row: row, category: category)
                            },
                            onToggleExpanded: {
                                if expanded.contains(row.id) {
                                    expanded.remove(row.id)
                                } else {
                                    expanded.insert(row.id)
                                }
                            },
                            isItemSelected: { path in
                                selection.isItemSelected(path, in: category)
                            },
                            onToggleItem: { path, selected in
                                selection.setItemSelected(
                                    selected,
                                    path: path,
                                    in: category,
                                    siblings: items(for: row).filter(\.canChooseInXcode).map {
                                        SelectionMemory.key(for: $0.path)
                                    }
                                )
                            },
                            onCleanItem: { item in
                                requestDirectItemCleanup(item)
                            },
                            isRuntimeSelected: { identifier in
                                // Runtime 的勾选同样要过分类开关：开关关掉后即使
                                // identifier 还在记忆里，也不该显示成已勾。
                                selection.isCategoryEnabled(.runtimes)
                                    && runtimeSource.selectedRuntimeIdentifiers.contains(identifier)
                            },
                            onToggleRuntime: { identifier, selected in
                                setRuntimeSelected(identifier, selected: selected)
                            },
                            onDeleteRuntime: { runtime in
                                requestRuntimeCleanup(runtime)
                            }
                        )
                    }
                }
            }
        }
    }

    private func items(for row: XcodeStorageRow) -> [CacheItem] {
        let list = row.itemIDs.compactMap { itemsByID[$0] }
        guard list.first?.kind == .simulatorDevice else { return list }
        return list.sorted {
            let left = $0.simulatorAdvice?.worthReviewing == true
            let right = $1.simulatorAdvice?.worthReviewing == true
            return left == right ? $0.size > $1.size : left
        }
    }

    private func emptyHint(for category: XcodeStorageCategory) -> String {
        if category == .runtimes {
            return runtimeSource.error == nil ? "没有检测到可删除的模拟器 Runtime" : "读取 Runtime 列表失败"
        }
        return "没有检测到可清理的内容"
    }

    // MARK: 底部动作区

    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    requestCleanup()
                } label: {
                    Label("立即清理", systemImage: "trash")
                }
                .buttonStyle(.borderedProminent)
                .disabled(plan.isEmpty || isBusy)
                .help("先检查 Xcode / 构建 / 测试状态，再清理选中项")

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(plan.summaryText + " · " + plan.totalBytes.devSweepFileSize, forType: .string)
                } label: {
                    Label("复制清理清单", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .disabled(plan.isEmpty)

                Menu {
                    ForEach(XcodeCleanSchedule.allCases) { option in
                        Button {
                            scheduleRaw = option.rawValue
                        } label: {
                            if option == schedule {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                } label: {
                    Label("定时清理：" + schedule.title, systemImage: "clock")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(XcodeCleanSchedule.note)

                Spacer(minLength: 12)
                Text("已选 " + plan.totalBytes.devSweepFileSize)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(XcodeCleanSchedule.note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("Runtime、归档、DeviceSupport、模拟器设备数据和「不可用模拟器」需逐项勾选；标注「不可从废纸篓恢复」的项目删除后无法还原。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if preflightPreview.isBlocked {
                    Label(preflightPreview.text, systemImage: "exclamationmark.octagon.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                } else if case .warn = preflightPreview {
                    Label(preflightPreview.text, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08))
        }
    }

    /// 底部常驻提示：用当前选择算一次预检，让用户在点按钮之前就看到会被阻止。
    private var preflightPreview: PreflightVerdict {
        XcodeLaunchPreflight.preflight(
            activity: runtimeSource.activityLike,
            targets: plan.items, extraCategories: plan.runtimeIdentifiers.isEmpty ? [] : [.runtimes]
        )
    }

    // MARK: 动作

    private func markCheckedIfNeeded() {
        disk = XcodeDiskInspector().snapshot()
        if !store.items.isEmpty || lastCheckedAt == nil {
            lastCheckedAt = Date()
        }
        if !runtimeSource.isRefreshing { runtimeSource.refresh() }
    }

    private func requestCleanup() {
        let selected = plan
        requestDirectCleanup(title: "确认清理所选项目？", plan: selected,
                             extraCategories: selected.runtimeIdentifiers.isEmpty ? [] : [.runtimes])
    }

    /// 任何入口都冻结本次确认的项目，拒绝在弹窗后替换目标。
    private func requestDirectCleanup(
        title: String,
        plan: XcodeCleanupPlan,
        extraCategories: Set<XcodeStorageCategory> = []
    ) {
        guard !plan.isEmpty else { return }
        let verdict = XcodeLaunchPreflight.preflight(
            activity: runtimeSource.activityLike,
            targets: plan.items,
            extraCategories: extraCategories
        )
        guard !verdict.isBlocked else {
            pendingVerdict = verdict
            showingPreflight = true
            return
        }
        directCleanup = DirectCleanup(title: title, plan: plan, verdict: verdict)
    }

    private func requestCategoryCleanup(row: XcodeStorageRow, category: XcodeStorageCategory) {
        if category == .runtimes {
            let identifiers = plan.runtimeIdentifiers
            guard !identifiers.isEmpty else { return }
            let bytes = identifiers.reduce(Int64(0)) { total, identifier in
                total + max(runtimeSource.runtimes.first { $0.identifier == identifier }?.sizeBytes ?? 0, 0)
            }
            requestDirectCleanup(
                title: "确认清理「\(row.title)」？",
                plan: XcodeCleanupPlan(
                    items: [], runtimeIdentifiers: identifiers, runtimeBytes: bytes
                ),
                extraCategories: [.runtimes]
            )
            return
        }
        let ids = Set(row.itemIDs)
        let targets = plan.items.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        requestDirectCleanup(
            title: "确认清理「\(row.title)」？",
            plan: XcodeCleanupPlan(items: targets, runtimeIdentifiers: [], runtimeBytes: 0),
            extraCategories: [category]
        )
    }

    private func requestDirectItemCleanup(_ item: CacheItem) {
        guard item.canChooseInXcode else { return }
        requestDirectCleanup(
            title: "确认清理「\(item.name)」？",
            plan: XcodeCleanupPlan(items: [item], runtimeIdentifiers: [], runtimeBytes: 0)
        )
    }

    private func requestRuntimeCleanup(_ runtime: SimulatorRuntimeInfo) {
        guard runtimeSource.removableIdentifiers.contains(runtime.identifier) else { return }
        requestDirectCleanup(
            title: "确认删除「\(runtime.displayName)」？",
            plan: XcodeCleanupPlan(
                items: [],
                runtimeIdentifiers: [runtime.identifier],
                runtimeBytes: max(runtime.sizeBytes ?? 0, 0)
            ),
            extraCategories: [.runtimes]
        )
    }

    private func execute(_ plan: XcodeCleanupPlan) {
        let images = runtimeItemsByIdentifier
        let runtimes = plan.runtimeIdentifiers.compactMap { images[$0] }
        let targets = plan.items + runtimes
        guard !isBusy, !targets.isEmpty, runtimes.count == plan.runtimeIdentifiers.count,
              targets.allSatisfy({ $0.canChooseInXcode && itemsByID[$0.id] != nil }) else {
            pendingVerdict = .block("扫描结果已变化，请重新核对选择。")
            showingPreflight = true
            return
        }
        onCleanItems(targets)
    }

    private func directMessage(_ request: DirectCleanup) -> String {
        var lines = [request.verdict.text]
        let devices = request.plan.items.filter { $0.kind == .simulatorDevice }
        if !devices.isEmpty {
            lines.append("会永久删除以下模拟器及其中的 App、登录状态和数据，无法撤销。删除设备本身不会移除运行时。")
            lines += devices.map { "\($0.name) · \($0.details)" }
        }
        let images = runtimeItemsByIdentifier
        lines += request.plan.runtimeIdentifiers.compactMap { images[$0]?.name }
        if !request.plan.items.isEmpty {
            let size = request.plan.items.reduce(Int64(0)) { $0 + max(0, $1.size) }
            lines.append("将清理 \(request.plan.items.count) 项，合计 \(size.devSweepFileSize)。")
            if !devices.isEmpty {
                if devices.count < request.plan.items.count { lines.append("其余文件移入废纸篓。") }
            } else if request.plan.items.contains(where: { $0.kind.isNonRecoverable }) {
                lines.append("包含不可从废纸篓恢复的项目。")
            } else {
                lines.append("普通目录会移入废纸篓，可恢复。")
            }
        }
        if !request.plan.runtimeIdentifiers.isEmpty {
            lines.append("将删除 \(request.plan.runtimeIdentifiers.count) 个模拟器 Runtime，"
                + "合计 \(request.plan.runtimeBytes.devSweepFileSize)，删除后需重新下载，不能从废纸篓恢复。")
        }
        return lines.joined(separator: "\n\n")
    }
}

// MARK: - 分类行

private struct XcodeStorageCategoryRow: View {
    let row: XcodeStorageRow
    let category: XcodeStorageCategory
    let state: XcodeCategorySelectionState
    let isExpanded: Bool
    let items: [CacheItem]
    let emptyHint: String
    @ObservedObject var runtimeSource: XcodeRuntimeSource
    let isBusy: Bool
    /// 开关能否点：空分类、没有可勾选 Runtime、正在忙时为 false。
    let isToggleEnabled: Bool
    /// 分类行「清理这一项」是否可用：Runtime 只对可实际删除的版本开放。
    let canCleanCategory: Bool
    let onToggleCategory: (Bool) -> Void
    let onCleanCategory: () -> Void
    let onToggleExpanded: () -> Void
    let isItemSelected: (String) -> Bool
    let onToggleItem: (String, Bool) -> Void
    let onCleanItem: (CacheItem) -> Void
    let isRuntimeSelected: (String) -> Bool
    let onToggleRuntime: (String, Bool) -> Void
    let onDeleteRuntime: (SimulatorRuntimeInfo) -> Void

    private var isRuntimeRow: Bool { category == .runtimes }

    private var childCount: Int {
        if isRuntimeRow {
            return runtimeSource.runtimes.count
        }
        return items.count
    }

    private var canExpand: Bool { childCount > 0 }

    private var toggleHelp: String {
        guard isToggleEnabled else {
            if isBusy { return "正在扫描或清理，稍后再调整" }
            if category.requiresIndividualChoice { return "请展开后逐项选择" }
            return "该分类当前没有内容"
        }
        return "打开后在「立即清理」时处理这一分类"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if category.requiresIndividualChoice {
                    Button(action: onToggleExpanded) {
                        Image(systemName: state == .off ? "list.bullet" : "checklist")
                            .frame(width: 32)
                    }
                    .buttonStyle(.borderless).disabled(!canExpand)
                    .help("展开后逐项选择")
                } else {
                Toggle("", isOn: Binding(
                    get: { state != .off },
                    set: { onToggleCategory($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!isToggleEnabled)
                .help(toggleHelp)
                }

                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(row.risk.color)
                    .frame(width: 32, height: 32)
                    .background(row.risk.color.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(row.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        XcodeRiskBadge(title: row.risk.title, color: row.risk.color)
                        if state == .mixed {
                            XcodeRiskBadge(title: "部分选中", color: .orange)
                        }
                        if !row.allowsAutomaticClean {
                            XcodeRiskBadge(title: "需逐项确认", color: .secondary)
                        }
                        if requiresManualRecovery {
                            XcodeRiskBadge(title: "不可从废纸篓恢复", color: .red)
                        }
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 12)

                Text(row.sizeBytes.devSweepFileSize)
                    .font(.subheadline.monospacedDigit().weight(.medium))
                    .foregroundStyle(row.isEmpty ? Color.secondary : Color.primary)
                    .frame(minWidth: 84, alignment: .trailing)

                Menu {
                    Button(role: .destructive, action: onCleanCategory) {
                        Label("清理此分类已选项", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(!canCleanCategory || isBusy)
                .help(canCleanCategory
                    ? "清理「\(row.title)」中已勾选的项目（会再次确认）"
                    : (isBusy ? "正在扫描或清理，稍后再试" : "请先选择要清理的项目"))
                .accessibilityLabel("清理 \(row.title)")

                Button(action: onToggleExpanded) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(canExpand ? Color.secondary : Color.secondary.opacity(0.3))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .disabled(!canExpand)
                .help(canExpand ? "展开或收起子项" : emptyHint)
            }

            if isExpanded && canExpand {
                Divider()
                children
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(row.risk == .safe ? 0.07 : 0.12))
        }
    }

    @ViewBuilder
    private var children: some View {
        if isRuntimeRow {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(runtimeSource.runtimeGroups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.platform + " · " + String(group.runtimes.count) + " 个版本 · "
                            + group.sizeBytes.devSweepFileSize)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(group.runtimes, id: \.identifier) { runtime in
                            XcodeRuntimeRow(
                                runtime: runtime,
                                blockReason: runtimeSource.blockedReasons[runtime.identifier],
                                retentionWarning: runtimeSource.retentionWarnings[runtime.identifier],
                                isSelected: Binding(
                                    get: { isRuntimeSelected(runtime.identifier) },
                                    set: { onToggleRuntime(runtime.identifier, $0) }
                                ),
                                isBusy: isBusy,
                                onDelete: { onDeleteRuntime(runtime) }
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { item in
                    XcodeStorageItemRow(
                        item: item,
                        included: Binding(
                            get: { item.canChooseInXcode && isItemSelected(SelectionMemory.key(for: item.path)) },
                            set: { onToggleItem(SelectionMemory.key(for: item.path), $0) }
                        ),
                        isBusy: isBusy,
                        onClean: { onCleanItem(item) }
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var subtitle: String {
        if isRuntimeRow, state == .mixed, category == .runtimes {
            return row.subtitle + "（部分版本已勾选）"
        }
        return row.subtitle
    }

    private var requiresManualRecovery: Bool {
        switch category {
        case .runtimes, .simulatorDevices, .unavailableSimulators:
            return true
        default:
            return false
        }
    }

    private var icon: String {
        switch category {
        case .derivedData: return "hammer"
        case .xcodeCaches: return "shippingbox"
        case .simulatorLogsCaches: return "doc.text"
        case .swiftUIPreviews: return "rectangle.on.rectangle"
        case .simulatorDevices: return "iphone.gen3"
        case .unavailableSimulators: return "iphone.slash"
        case .deviceSupport: return "cable.connector"
        case .deviceLogs: return "doc.badge.gearshape"
        case .xcodeProducts: return "shippingbox.and.arrow.backward"
        case .archives: return "archivebox"
        case .xcodeLogs: return "list.bullet.rectangle"
        case .swiftPM: return "swift"
        case .runtimes: return "cube.transparent"
        }
    }
}

// MARK: - 子项行

private struct XcodeRuntimeRow: View {
    let runtime: SimulatorRuntimeInfo
    let blockReason: String?
    /// 每平台最新版本不允许勾选。
    let retentionWarning: String?
    @Binding var isSelected: Bool
    let isBusy: Bool
    let onDelete: () -> Void

    private var sizeText: String {
        if let size = runtime.sizeBytes, size > 0 { return size.devSweepFileSize }
        return "体积未知"
    }

    private var canDelete: Bool {
        blockReason == nil && retentionWarning == nil
    }

    private var deleteHelp: String {
        if let blockReason { return blockReason }
        if retentionWarning != nil { return "该平台最新版本会保留，无法直接删除" }
        return "删除这个 Runtime（会再次确认，不能从废纸篓恢复）"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: $isSelected)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(!canDelete || isBusy)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(runtime.displayName)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if let build = runtime.build, !build.isEmpty {
                        Text("build \(build)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                    if runtime.deletable == false {
                        XcodeRiskBadge(title: "不可移除", color: .red)
                    }
                }
                Text(runtime.identifier)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if let blockReason {
                    Text(blockReason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("未关联设备。删除后需重新安装，无法从废纸篓恢复")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                if let retentionWarning, blockReason == nil {
                    Text(retentionWarning)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                if let mount = runtime.mountPath, !mount.isEmpty {
                    Text(URL(fileURLWithPath: mount).devSweepDisplayPath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(Text(verbatim: mount))
                }
            }
            Spacer(minLength: 12)
            Text(sizeText)
                .font(.callout.monospacedDigit().weight(.medium))
                .foregroundStyle(runtime.sizeBytes == nil ? Color.secondary : Color.primary)
                .frame(minWidth: 92, alignment: .trailing)
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(!canDelete || isBusy)
            .help(deleteHelp)
            .accessibilityLabel("删除 \(runtime.displayName)")
        }
        .padding(.vertical, 4)
    }
}

private struct XcodeStorageItemRow: View {
    let item: CacheItem
    @Binding var included: Bool
    let isBusy: Bool
    let onClean: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // 手动项（DeviceSupport / 归档 / 模拟器设备数据等）也必须能勾选：
            // 它们只是不能「批量/自动」清理，不代表用户不能明确选择。真正执行时
            // 仍由各自的专用删除路径处理（模拟器设备走 simctl、其余走废纸篓）。
            Toggle("", isOn: $included)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(isBusy || !item.canChooseInXcode)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(item.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    XcodeRiskBadge(title: item.statusTitle ?? item.risk.title, color: item.risk.color)
                    if item.kind.isNonRecoverable {
                        XcodeRiskBadge(title: "不可从废纸篓恢复", color: .red)
                    }
                }
                Text(item.kind == .simulatorDevice ? item.details : item.path.devSweepDisplayPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(item.kind == .simulatorDevice ? 2 : 1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(Text(verbatim: item.path.path))
                if !item.note.isEmpty {
                    Text(item.note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Text(item.sizeText)
                .font(.callout.monospacedDigit().weight(.medium))
                .frame(minWidth: 92, alignment: .trailing)
            Button(role: .destructive, action: onClean) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(isBusy || !item.canChooseInXcode)
            .help("直接清理这一项（会再次确认）")
            .accessibilityLabel("清理 \(item.name)")
        }
        .padding(.vertical, 4)
    }
}

/// 本页自有徽章：与 ContentView 的 RiskBadge 视觉一致，但那个是 private，不能跨文件用。
private struct XcodeRiskBadge: View {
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
