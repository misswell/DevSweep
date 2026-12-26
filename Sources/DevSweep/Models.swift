import Foundation
import SwiftUI

enum CleanupKind: String, Hashable {
    case trash
    case simulatorDevice
    /// 模拟器 Runtime（iOS/watchOS/tvOS/visionOS 系统镜像）。只能通过
    /// `xcrun simctl runtime delete` 删除，删除后要重新下载。
    case simulatorRuntime
    /// 「清空内容、保留目录本身」：用于 `~/Library/Caches`、`~/Library/Logs`、
    /// `~/.Trash`、`~/Downloads` 这类系统预期的根目录。直接丢进废纸篓会破坏
    /// 目录结构，因此逐个把子项移入废纸篓，目录本身保留。
    case trashContents
    /// Time Machine 本地快照：只能通过 `tmutil deletelocalsnapshots` 删除。
    /// 快照是备份数据，只做逐条手动确认，永不自动勾选。
    case timeMachineSnapshot
    case dockerPrune
    case toolCommand
    case requestLogTrim
    /// 仅限已核实的可重建 Xcode 缓存，允许批量及常用清理。
    case temporaryCache
    case temporaryArtifact
    case temporaryWorkspace
    case acceptanceArtifact

    /// 该类型的条目体积不可测量（或与「能不能删」无关），不参与 1 MB 门槛过滤。
    var isSizeAgnostic: Bool {
        switch self {
        case .timeMachineSnapshot, .acceptanceArtifact, .temporaryCache, .temporaryArtifact, .simulatorRuntime:
            return true
        case .trash, .trashContents, .simulatorDevice,
             .dockerPrune, .toolCommand, .requestLogTrim, .temporaryWorkspace:
            return false
        }
    }

    var isNonRecoverable: Bool {
        switch self {
        case .trash, .acceptanceArtifact, .temporaryCache, .temporaryArtifact, .temporaryWorkspace:
            return false
        case .simulatorDevice, .simulatorRuntime, .dockerPrune, .toolCommand,
             .requestLogTrim, .timeMachineSnapshot:
            return true
        case .trashContents:
            // 子项各自进废纸篓，仍可从废纸篓恢复。
            return false
        }
    }
}

enum ToolCleanupAction: String, Hashable {
    case githubCLI
    case pnpmStore
    case uvCache
    case condaCache
    case nixGarbageCollection

    var displayName: String {
        switch self {
        case .githubCLI: return "GitHub CLI"
        case .pnpmStore: return "pnpm"
        case .uvCache: return "uv"
        case .condaCache: return "Conda"
        case .nixGarbageCollection: return "Nix"
        }
    }
}

enum DockerCleanupTarget: String, CaseIterable, Equatable, Sendable {
    case images
    case containers
    case volumes
    case buildCache

    init?(dockerType: String) {
        switch dockerType {
        case "Images": self = .images
        case "Containers": self = .containers
        case "Local Volumes": self = .volumes
        case "Build Cache": self = .buildCache
        default: return nil
        }
    }

    var dockerType: String {
        switch self {
        case .images: return "Images"
        case .containers: return "Containers"
        case .volumes: return "Local Volumes"
        case .buildCache: return "Build Cache"
        }
    }

    var displayName: String {
        switch self {
        case .images: return "未使用镜像"
        case .containers: return "已停止容器"
        case .volumes: return "未使用卷"
        case .buildCache: return "Build Cache"
        }
    }

    var arguments: [String] {
        switch self {
        case .images: return ["image", "prune", "--all", "--force"]
        case .containers: return ["container", "prune", "--force"]
        case .volumes: return ["volume", "prune", "--all", "--force"]
        case .buildCache: return ["builder", "prune", "--all", "--force"]
        }
    }

    var note: String {
        switch self {
        case .images:
            return "通过 Docker 官方 CLI 删除未被容器使用的镜像；镜像需要时可重新拉取，不能从废纸篓恢复"
        case .containers:
            return "通过 Docker 官方 CLI 删除已停止容器及其可写层；不能从废纸篓恢复"
        case .volumes:
            return "未使用卷可能包含持久化开发数据；仅在确认内容后执行，不能从废纸篓恢复"
        case .buildCache:
            return "通过 Docker 官方 CLI 删除构建缓存；下次构建会重新执行，不能从废纸篓恢复"
        }
    }
}

enum DockerReclaimableSize {
    static func bytes(from value: String) -> Int64? {
        let sizeText = value.split(separator: "(", maxSplits: 1, omittingEmptySubsequences: true).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !sizeText.isEmpty else { return nil }

        let numberEnd = sizeText.firstIndex { character in
            !character.isNumber && character != "." && character != ","
        } ?? sizeText.endIndex
        let numberText = String(sizeText[..<numberEnd]).replacingOccurrences(of: ",", with: "")
        guard let number = Double(numberText) else { return nil }

        let unit = String(sizeText[numberEnd...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let multiplier: Double
        switch unit {
        case "b": multiplier = 1
        case "kb": multiplier = 1_000
        case "mb": multiplier = 1_000_000
        case "gb": multiplier = 1_000_000_000
        case "tb": multiplier = 1_000_000_000_000
        case "kib": multiplier = 1_024
        case "mib": multiplier = 1_048_576
        case "gib": multiplier = 1_073_741_824
        case "tib": multiplier = 1_099_511_627_776
        default: return nil
        }
        guard number >= 0,
              number <= Double(Int64.max) / multiplier else { return nil }
        return Int64(number * multiplier)
    }
}

enum RiskLevel: String, CaseIterable {
    case safe
    case review
    case manual

    var title: String {
        switch self {
        case .safe: return "可直接清理"
        case .review: return "建议确认"
        case .manual: return "手动处理"
        }
    }

    var color: Color {
        switch self {
        case .safe: return .green
        case .review: return .orange
        case .manual: return .red
        }
    }
}

struct CacheItem: Identifiable, Hashable {
    let id: UUID
    let category: String
    let name: String
    let path: URL
    let size: Int64
    /// 非空表示目录里有无法统计的内容，`size` 只是下限。
    let sizeWarning: String?
    let details: String
    var risk: RiskLevel
    let kind: CleanupKind
    let identifier: String?
    let toolAction: ToolCleanupAction?
    let dependencyRepository: DependencyRepository?
    let expectedFileIdentity: FileIdentity?
    var note: String
    /// 风险徽章文字覆盖：XCTest clone 等动态状态项需要显示
    /// 「可安全清理 / 正在测试 / 无法确认状态」，而不是通用风险标题。
    var statusTitle: String?
    var simulatorAdvice: SimulatorAdvice?
    var runtimeInfo: SimulatorRuntimeInfo?
    var projectRoot: URL? = nil
    var acceptanceArtifact: AcceptanceArtifact?
    var isSelected: Bool
    let recommendedAtScan: Bool

    init(
        category: String,
        name: String,
        path: URL,
        size: Int64,
        sizeWarning: String? = nil,
        details: String = "",
        risk: RiskLevel = .safe,
        kind: CleanupKind = .trash,
        identifier: String? = nil,
        toolAction: ToolCleanupAction? = nil,
        expectedFileIdentity: FileIdentity? = nil,
        note: String = "",
        statusTitle: String? = nil,
        isSelected: Bool? = nil,
        dependencyRepository: DependencyRepository? = nil
    ) {
        self.id = UUID()
        self.category = category
        self.name = name
        self.path = path
        self.size = size
        self.sizeWarning = sizeWarning
        self.details = details
        self.risk = risk
        self.kind = kind
        self.identifier = identifier
        self.toolAction = toolAction
        self.dependencyRepository = dependencyRepository
        self.expectedFileIdentity = expectedFileIdentity ?? FileIdentity.capture(path)
        self.note = note
        self.statusTitle = statusTitle
        self.isSelected = isSelected ?? (risk == .safe && kind == .trash)
        self.recommendedAtScan = self.isSelected
    }

    var sizeText: String {
        sizeWarning == nil ? size.devSweepFileSize : "≥ " + size.devSweepFileSize
    }
}

struct CleanupSelection {
    /// 清理候选计算入口：只由勾选状态决定。调用方决定送进来的集合
    /// （普通模式是当前侧栏分类，Mini 模式是全部项目），列表过滤器永远不参与。
    static func selectedItems(from items: [CacheItem]) -> [CacheItem] {
        // 再次校验可批量选择：勾选状态可能来自历史记忆（路径没变、类型变了），
        // 不能因为 isSelected 为 true 就让 .toolCommand / .trashContents 之类
        // 特殊操作混进批量清理。
        items.filter { $0.isSelected && $0.risk != .manual && isBatchSelectable($0) }
    }

    static func confirmation(for items: [CacheItem]) -> String {
        let size = SizeSummary.of(items)
        var lines = ["将处理 \(items.count) 项，共 \(size.text)" + (size.note.map { "（\($0)）" } ?? "")]
        if items.count == 1, let first = items.first {
            lines.append(first.details)
            lines.append(first.note)
        }
        let review = items.filter { $0.risk != .safe }
        if items.count > 1 && !review.isEmpty {
            lines.append("需确认 \(review.count) 项，包括 " + review.prefix(4).map(\.name).joined(separator: "、"))
        }
        if items.contains(where: { $0.kind.isNonRecoverable }) {
            lines.append("此操作不会进入废纸篓，无法撤销。")
        } else if items.contains(where: { $0.kind == .trashContents }) {
            lines.append("目录会保留，其中所有子项将移入废纸篓。")
        } else {
            lines.append("所选文件将移入废纸篓，清空废纸篓后才会释放空间。")
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static func remainingItems(from items: [CacheItem], removing removedItems: [CacheItem]) -> [CacheItem] {
        let removedIDs = Set(removedItems.map(\.id))
        return items.filter { !removedIDs.contains($0.id) }
    }

    /// 「全选」只覆盖可以批量处理的缓存；Docker 资源、官方清理命令和就地裁剪日志
    /// 都会直接改变开发环境状态，必须由用户逐项确认。
    static func isBatchSelectable(_ item: CacheItem) -> Bool {
        guard item.risk != .manual else { return false }
        switch item.kind {
        case .trash, .temporaryCache, .acceptanceArtifact:
            return true
        case .simulatorDevice, .simulatorRuntime, .trashContents:
            return false
        case .dockerPrune, .toolCommand, .requestLogTrim, .timeMachineSnapshot, .temporaryArtifact, .temporaryWorkspace:
            return false
        }
    }
}

struct SelectionMemory {
    static func key(for path: URL) -> String {
        path.standardizedFileURL.path
    }

    static func restore(_ items: [CacheItem], from states: [String: Bool]) -> [CacheItem] {
        items.map { item in
            guard let savedSelection = states[key(for: item.path)] else { return item }
            // 手动项与不可批量选择的特殊操作都不恢复历史勾选：
            // 同一路径以前可能是普通缓存（当时勾过），现在变成了 toolCommand /
            // trashContents / 快照，旧记忆不能替用户做这个决定。
            guard item.risk != .manual, CleanupSelection.isBatchSelectable(item) else {
                var deselected = item
                deselected.isSelected = false
                return deselected
            }
            var restoredItem = item
            restoredItem.isSelected = savedSelection
            return restoredItem
        }
    }
}

struct PathWhitelist {
    static func protectionKey(_ path: URL) -> String {
        path.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func overlaps(_ target: URL, protectedPaths: [URL]) -> Bool {
        let targetKey = protectionKey(target)
        return protectedPaths.contains { path in
            let protectedKey = protectionKey(path)
            return isInside(targetKey, of: protectedKey) || isInside(protectedKey, of: targetKey)
        }
    }

    private static func isInside(_ path: String, of root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? root : root + "/")
    }

    static func normalized(_ paths: [URL]) -> [URL] {
        let candidates = paths
            .map(\.standardizedFileURL)
            .sorted { $0.path.count < $1.path.count }

        var result: [URL] = []
        for candidate in candidates {
            let candidatePath = candidate.path
            guard !result.contains(where: { parent in
                let parentPath = parent.path
                return candidatePath == parentPath || candidatePath.hasPrefix(parentPath + "/")
            }) else { continue }
            result.append(candidate)
        }
        return result
    }

    static func contains(_ path: URL, in paths: [URL]) -> Bool {
        let candidatePath = path.standardizedFileURL.path
        return paths.contains { allowedPath in
            let allowed = allowedPath.standardizedFileURL.path
            return candidatePath == allowed || candidatePath.hasPrefix(allowed + "/")
        }
    }
}

/// 只读发现页的分类。分类只说明识别依据，不构成清理授权。
enum DiscoveryClassification: String, Hashable, CaseIterable {
    case knownCache
    case generatedArtifact
    case developmentEnvironment
    case aiModel
    case systemManaged
    case unknown

    var title: String {
        switch self {
        case .knownCache: return "已知缓存"
        case .generatedArtifact: return "项目生成物"
        case .developmentEnvironment: return "开发环境"
        case .aiModel: return "AI 模型"
        case .systemManaged: return "系统管理"
        case .unknown: return "未识别"
        }
    }

    var color: Color {
        switch self {
        case .knownCache: return .green
        case .generatedArtifact: return .orange
        case .developmentEnvironment: return .blue
        case .aiModel: return .purple
        case .systemManaged: return .red
        case .unknown: return .secondary
        }
    }

    var symbolName: String {
        switch self {
        case .knownCache: return "shippingbox"
        case .generatedArtifact: return "hammer"
        case .developmentEnvironment: return "terminal"
        case .aiModel: return "brain"
        case .systemManaged: return "lock.shield"
        case .unknown: return "questionmark.folder"
        }
    }
}

/// 识别依据的可信程度；`unknown` 表示完全没有证据。
enum CleanupConfidence: String, Hashable {
    case verified
    case inferred
    case unknown

    var title: String {
        switch self {
        case .verified: return "识别明确"
        case .inferred: return "推断"
        case .unknown: return "未知"
        }
    }
}

/// 只读发现的单个条目。它没有勾选或清理入口，只能查看、定位和继续下钻。
struct DiscoveryNode: Identifiable, Hashable {
    let path: URL
    let name: String
    let measurement: StorageMeasurement
    let classification: DiscoveryClassification
    let confidence: CleanupConfidence
    let evidence: [String]
    let isDirectory: Bool
    let isHidden: Bool
    let modifiedAt: Date?
    let logicalBytes: Int64?
    /// 仅在内置缓存规则或项目生成物规则明确命中时存在；不等于自动清理授权。
    let cleanupCandidate: DiscoveryCleanupCandidate?

    var id: String { path.standardizedFileURL.path }

    var canNavigate: Bool { isDirectory }

    var fileType: FileTypeCategory {
        FileTypeCategory.classify(url: path, isDirectory: isDirectory)
    }

    var sizeText: String {
        switch measurement.state {
        case .complete:
            return measurement.allocatedBytes.devSweepFileSize
        case .failed:
            return "无法统计"
        case .partial, .timedOut:
            if measurement.allocatedBytes == 0 { return "无法统计" }
            return "≥ " + measurement.allocatedBytes.devSweepFileSize
        }
    }
}

/// 发现页的扫描根目录。根目录总是显示，即使当前不存在。
struct DiscoveryRoot: Identifiable, Hashable {
    let path: URL
    let exists: Bool
    let isDirectory: Bool

    var id: String { path.standardizedFileURL.path }
    var name: String { path.lastPathComponent.isEmpty ? path.path : path.lastPathComponent }
}

/// 聚合大小。存在统计不完整的条目时只能显示下限，不能当成已确认可回收空间。
struct SizeSummary: Equatable {
    let bytes: Int64
    let partialCount: Int

    var text: String {
        partialCount > 0 ? "≥ " + bytes.devSweepFileSize : bytes.devSweepFileSize
    }

    var note: String? {
        partialCount > 0 ? "含 \(partialCount) 项统计不完整，实际可能更多" : nil
    }

    static func of(_ items: [CacheItem]) -> SizeSummary {
        SizeSummary(
            bytes: items.reduce(0) { $0 + $1.size },
            partialCount: items.filter { $0.sizeWarning != nil }.count
        )
    }
}

/// 长期保存的用户清理授权。不保存 `CacheItem.id`（UUID 每次扫描都会变化），
/// 稳定身份是 normalized path；目标被清理后重新生成，Entry 仍然保留。
struct QuickCleanEntry: Codable, Hashable, Identifiable {
    enum TargetKind: String, Codable {
        case directory
        case updateArchive
        case cargoBuildFile
        case temporaryCache
        case acceptanceArtifact
        case simulatorDevice
        case manual
    }

    let path: String
    let displayName: String
    let category: String
    let dateAdded: Date
    // 旧配置没有此字段，继续按目录处理，避免扩大已有授权。
    var targetKind: TargetKind? = nil
    var identifier: String? = nil

    var smartRule: SmartRule? = nil
    var exclusions: [String]? = nil
    // nil retains legacy single-file rebinding. New fixed entries never rebind.
    var exactPath: Bool? = nil

    var isUpdateArchive: Bool { targetKind == .updateArchive }
    var isCargoBuildFile: Bool { targetKind == .cargoBuildFile }
    var acceptanceKind: AcceptanceArtifact.Kind? {
        guard targetKind == .acceptanceArtifact, exactPath == true, let identifier else { return nil }
        return AcceptanceArtifact.Kind(rawValue: identifier)
    }
    var allowsRegularFile: Bool { isUpdateArchive || isCargoBuildFile || acceptanceKind?.isFile == true }
    var isSimulator: Bool { targetKind == .simulatorDevice }
    var isManual: Bool { targetKind == .manual }
    var isAutomatic: Bool { !isSimulator && !isManual }

    var modeTitle: String {
        if smartRule != nil { return "智能规则" }
        if isSimulator { return "需确认删除" }
        if isManual { return "手动处理" }
        return "一键清理"
    }

    var id: String {
        smartRule?.id ?? URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

/// 某一时刻磁盘上的实际状态，与长期保存的 `QuickCleanEntry` 分开维护。
struct QuickCleanSnapshot: Identifiable, Equatable {
    let entry: QuickCleanEntry
    let exists: Bool
    /// 完整的测量结果；`size` 只是它的便捷视图，容量可信度始终以这里的状态为准。
    let measurement: StorageMeasurement
    let fileIdentity: FileIdentity?
    var protection: String? = nil
    /// 版本匹配过程中的提示，例如同一更新目录出现多个新版本安装包。
    /// 容量是否只是下限必须看 `measurement.state`，不能从 `note` 推断。
    var note: String? = nil

    var size: Int64 { measurement.allocatedBytes }

    var id: String { entry.id }
    var matches: [QuickCleanSnapshot] = []
    var canClean: Bool {
        if entry.smartRule != nil { return matches.contains(where: \.canClean) }
        return exists && fileIdentity != nil && protection == nil && !entry.isManual
    }
    var isSizeComplete: Bool { measurement.isComplete }
}

/// 一组容量数字的汇总状态，避免把「未知」和「精确的 0 B」混为一谈。
enum CapacityState: Equatable {
    case complete
    case lowerBound
    case unknown
}

struct CapacitySummary: Equatable {
    let knownBytes: Int64
    let totalCount: Int
    let completeCount: Int
    let partialCount: Int
    let unmeasuredCount: Int

    static let empty = CapacitySummary(
        knownBytes: 0, totalCount: 0, completeCount: 0, partialCount: 0, unmeasuredCount: 0
    )

    var state: CapacityState {
        if totalCount == 0 { return .complete }
        if partialCount == 0 && unmeasuredCount == 0 { return .complete }
        if knownBytes == 0 && completeCount == 0 { return .unknown }
        return .lowerBound
    }

    var isLowerBound: Bool { state == .lowerBound }
    var isUnknown: Bool { state == .unknown }
}

/// 常用清理列表的排序方式。
enum QuickCleanSort: String, CaseIterable, Codable, Identifiable {
    case size
    case dateAdded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .size: return "按占用大小"
        case .dateAdded: return "按加入时间"
        }
    }
}

/// 侧栏分类的排序方式。默认按可清理容量，把真正能腾出空间的分类排在前面。
enum CategorySortOrder: String, CaseIterable, Identifiable {
    case cleanable
    case standard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cleanable: return "按可清理容量"
        case .standard: return "默认顺序"
        }
    }
}

/// 一行常用清理：长期授权条目加上它当前的磁盘状态；状态为空表示还没量过。
struct QuickCleanRow: Identifiable, Equatable {
    let entry: QuickCleanEntry
    let snapshot: QuickCleanSnapshot?

    var id: String { entry.id }
}

enum QuickCleanRegistry {
    static func key(for path: URL) -> String {
        path.standardizedFileURL.path
    }

    static func contains(_ path: URL, in entries: [QuickCleanEntry]) -> Bool {
        entries.contains { $0.id == key(for: path) }
    }

    /// 去掉父子路径重复：父目录已登记时不再保留子目录，避免一键清理时
    /// 先删父目录、再删子目录时报告 pathMissing。
    static func normalized(_ entries: [QuickCleanEntry]) -> [QuickCleanEntry] {
        var result: [QuickCleanEntry] = []
        for entry in entries.sorted(by: { $0.id.count < $1.id.count }) {
            guard !result.contains(where: { parent in
                entry.id == parent.id || entry.id.hasPrefix(parent.id + "/")
            }) else { continue }
            result.append(entry)
        }
        return result
    }
}

/// 短暂的即时操作反馈（toast），与常驻的 `statusMessage` 分开维护。
struct TransientNotice: Equatable, Identifiable {
    let id = UUID()
    let text: String
    let icon: String

    init(_ text: String, icon: String = "checkmark.circle.fill") {
        self.text = text
        self.icon = icon
    }
}

struct CleanupReport {
    let removed: [CacheItem]
    let failures: [(CacheItem, String)]
    var skipped: [(CacheItem, String)] = []

    var skipNotice: String {
        guard let first = skipped.first else { return "" }
        return "，跳过 \(skipped.count) 项（\(first.1)）"
    }
}

enum ScanIssueKind: String, Hashable {
    case inaccessible
    case unavailable
    case skipped

    var title: String {
        switch self {
        case .inaccessible: return "无法读取"
        case .unavailable: return "工具不可用"
        case .skipped: return "已跳过"
        }
    }
}

struct ScanDiagnostic: Identifiable, Hashable {
    let id = UUID()
    let path: URL
    let reason: String
    let kind: ScanIssueKind
}

struct ScanProgress {
    let phase: String
    let currentPath: String
    let checkedPaths: Int
    let matchedPaths: Int
    let skippedPaths: Int
    let permissionFailures: Int

    init(
        phase: String = "准备扫描",
        currentPath: String = "",
        checkedPaths: Int = 0,
        matchedPaths: Int = 0,
        skippedPaths: Int = 0,
        permissionFailures: Int = 0
    ) {
        self.phase = phase
        self.currentPath = currentPath
        self.checkedPaths = checkedPaths
        self.matchedPaths = matchedPaths
        self.skippedPaths = skippedPaths
        self.permissionFailures = permissionFailures
    }
}

struct ScanReport {
    let scannedRoots: [URL]
    let items: [CacheItem]
    let checkedPaths: Int
    let matchedPaths: Int
    let skippedPaths: Int
    let permissionFailures: Int
    /// 命中项里有多少个占用只是下限（存在无法统计的子树）。
    let incompleteMeasurements: Int
    let diagnostics: [ScanDiagnostic]
    let duration: TimeInterval
    var chromeModels: ChromeModelInventory? = nil
}

extension Int64 {
    var devSweepFileSize: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}

extension URL {
    var devSweepDisplayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
