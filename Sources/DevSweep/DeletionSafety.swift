import Foundation

struct FileIdentity: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case regular
        case directory
        case other
    }

    let device: UInt64
    let inode: UInt64
    let kind: Kind

    static func capture(_ url: URL) -> FileIdentity? {
        let fileManager = FileManager.default
        let standardized = url.standardizedFileURL
        guard standardized.isFileURL,
              fileManager.fileExists(atPath: standardized.path),
              let values = try? standardized.resourceValues(forKeys: [.isSymbolicLinkKey]),
              values.isSymbolicLink != true,
              let attributes = try? fileManager.attributesOfItem(atPath: standardized.path)
        else {
            return nil
        }

        let kind: Kind
        switch attributes[.type] as? FileAttributeType {
        case .some(.typeRegular): kind = .regular
        case .some(.typeDirectory): kind = .directory
        default: kind = .other
        }

        let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value ?? 0
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return FileIdentity(device: device, inode: inode, kind: kind)
    }
}

struct DeletionContext {
    let home: URL
    let whitelistedPaths: [URL]
    let projectRoots: [URL]
    let allowedRoots: [URL]
    let allowedPaths: [URL]
    let protectedPaths: [URL]
    let dependencyRepositories: [DependencyRepository]

    init(
        whitelistedPaths: [URL],
        projectRoots: [URL],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        allowedRoots: [URL] = [],
        allowedPaths: [URL] = [],
        protectedPaths: [URL]? = nil,
        dependencyRepositories: [DependencyRepository] = []
    ) {
        self.home = home.standardizedFileURL
        self.whitelistedPaths = PathWhitelist.normalized(
            whitelistedPaths + whitelistedPaths.map { $0.resolvingSymlinksInPath() }
        )
        self.projectRoots = Self.normalized(projectRoots)
        self.allowedRoots = Self.normalized(allowedRoots)
        self.allowedPaths = Self.normalized(allowedPaths)
        self.dependencyRepositories = Array(Set(dependencyRepositories + DependencyRepository.configured(
            home: home, environment: ProcessInfo.processInfo.environment
        )))
        // 保护路径必须逐个保留：`PathWhitelist.normalized` 会做父子归并，
        // 而这份名单里第一个就是 "/"，归并后只剩它自己，`~/Documents`、
        // `~/Library/Caches` 等全部丢失，精确匹配的保护形同虚设。
        self.protectedPaths = Self.uniqueStandardized(
            protectedPaths ?? DeletionValidator.defaultProtectedPaths(home: home)
        )
    }

    private static func normalized(_ paths: [URL]) -> [URL] {
        paths.map(\.standardizedFileURL)
    }

    /// 去重但**不做**父子归并：保护名单要保留每一条精确路径。
    private static func uniqueStandardized(_ paths: [URL]) -> [URL] {
        var seen = Set<String>()
        return paths.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
    }
}

enum DeletionValidationError: LocalizedError, Equatable {
    case pathMissing
    case symbolicLink
    case protectedPath
    case whitelisted
    case outsideAllowedScope
    case pathChanged
    case unsupportedTarget
    case dependencyRepository
    case gitTracked
    case gitStatusUnavailable
    case mixedLogDirectory

    var errorDescription: String? {
        switch self {
        case .pathMissing:
            return "目标已经不存在"
        case .symbolicLink:
            return "目标或其父路径包含符号链接，已拒绝清理"
        case .protectedPath:
            return "目标是受保护的系统、用户或扫描根目录"
        case .whitelisted:
            return "目标已加入白名单"
        case .outsideAllowedScope:
            return "目标已经超出本次扫描授权范围"
        case .pathChanged:
            return "目标在扫描后发生变化，已拒绝清理"
        case .unsupportedTarget:
            return "目标类型不支持自动清理"
        case .dependencyRepository:
            return "目标涉及 Yarn 或 Maven 仓库，请使用「按包清理」"
        case .gitTracked:
            return "目标包含 Git 跟踪的文件或仓库元数据，已跳过"
        case .gitStatusUnavailable:
            return "无法确认目标的 Git 跟踪状态，已跳过"
        case .mixedLogDirectory:
            return "日志目录含其他文件、链接或不可读内容，已阻止整体清空。请逐项处理日志。"
        }
    }
}

struct DeletionValidator {
    private static let fileManager = FileManager.default

    /// 允许「保留目录、清空内容」的目录白名单（精确匹配）。
    ///
    /// 只包含系统预期目录：`~/Library/Caches`、`~/Library/Logs`、`~/.Trash`、`~/Downloads`。
    /// 加新目录必须显式改这里——这比「home 下任意目录都允许清空」安全得多，
    /// 否则一个错误候选项就能清空 `~/Documents`。
    static func contentsClearableRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [
            home.appendingPathComponent("Library/Caches"),
            home.appendingPathComponent("Library/Logs"),
            home.appendingPathComponent(".Trash"),
            home.appendingPathComponent("Downloads")
        ].map(\.standardizedFileURL)
    }

    static func defaultProtectedPaths(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        [
            URL(fileURLWithPath: "/"),
            URL(fileURLWithPath: "/System"),
            URL(fileURLWithPath: "/Library"),
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Users"),
            URL(fileURLWithPath: "/private"),
            URL(fileURLWithPath: "/Volumes"),
            home,
            home.appendingPathComponent("Library"),
            home.appendingPathComponent("Desktop"),
            home.appendingPathComponent("Documents"),
            home.appendingPathComponent("Downloads"),
            home.appendingPathComponent("Pictures"),
            home.appendingPathComponent("Movies"),
            home.appendingPathComponent("Music"),
            home.appendingPathComponent("Public"),
            home.appendingPathComponent(".Trash"),
            home.appendingPathComponent("Library/Caches"),
            home.appendingPathComponent("Library/Developer"),
            home.appendingPathComponent("Library/Logs")
        ]
    }

    static func validate(
        item: CacheItem,
        context: DeletionContext
    ) throws {
        try validate(item: item, context: context, repository: nil)
    }

    static func validateDependencyPackage(item: CacheItem, repository: DependencyRepository,
                                          context: DeletionContext) throws {
        guard item.kind == .trash, item.path.path != repository.root.path,
              PathWhitelist.contains(item.path, in: [repository.root]) else {
            throw DeletionValidationError.outsideAllowedScope
        }
        try validate(item: item, context: context, repository: repository)
    }

    static func validateChromeModel(_ version: ChromeModelInventory.Version, context: DeletionContext) throws {
        guard ChromeModelInventory.isVersionPath(version.path, home: context.home),
              version.identity.kind == .directory else { throw DeletionValidationError.unsupportedTarget }
        try validate(item: version.item, context: context, repository: nil, chromeModel: true)
    }

    private static func validate(item: CacheItem, context: DeletionContext,
                                 repository: DependencyRepository?, chromeModel: Bool = false) throws {
        // `.trashContents` 校验的是「要被清空的目录」：它必须是真实目录、不在白名单/
        // 保护路径里、身份未变；真正删除的是它的子项（由 CacheCleaner 逐个移入废纸篓）。
        guard item.kind == .trash
            || item.kind == .trashContents
            || item.kind == .acceptanceArtifact
            || item.kind == .temporaryCache
            || item.kind == .temporaryArtifact
            || item.kind == .toolCommand
            || item.kind == .simulatorDevice
            || item.kind == .timeMachineSnapshot else {
            throw DeletionValidationError.unsupportedTarget
        }

        // Time Machine 快照不是文件系统目标：它没有单独的目录/文件路径可删，
        // 删除只经 `tmutil deletelocalsnapshots <date>`。这里直接放行，
        // 由 TimeMachineSnapshotDeletingExecutor 校验 token、重新列举确认。
        if item.kind == .timeMachineSnapshot {
            guard let token = item.identifier,
                  TimeMachineSnapshotCleaner.isValidToken(token) else {
                throw DeletionValidationError.unsupportedTarget
            }
            guard !PathWhitelist.contains(item.path, in: context.whitelistedPaths) else {
                throw DeletionValidationError.whitelisted
            }
            return
        }

        let standardized = item.path.standardizedFileURL
        guard standardized.isFileURL,
              fileManager.fileExists(atPath: standardized.path)
        else {
            throw DeletionValidationError.pathMissing
        }

        guard let values = try? standardized.resourceValues(forKeys: [.isSymbolicLinkKey]),
              values.isSymbolicLink != true
        else {
            throw DeletionValidationError.symbolicLink
        }

        let physical = standardized.resolvingSymlinksInPath().standardizedFileURL
        guard physical.path == standardized.path else {
            throw DeletionValidationError.symbolicLink
        }

        // `.trashContents` 是「保留目录、只清空内容」，因此它要清空的目录本身
        // 一定出现在保护名单里（~/Library/Caches、~/Downloads…）。这里改用一份
        // 独立的精确白名单授权：只有明确批准的那几个目录才允许被清空内容，
        // 其余（含 ~/Documents、~/Library 本身）一律拒绝。
        if item.kind == .trashContents {
            guard Self.contentsClearableRoots(home: context.home)
                .contains(where: { $0.standardizedFileURL.path == standardized.path }) else {
                throw DeletionValidationError.unsupportedTarget
            }
            guard !containsExact(standardized, in: context.projectRoots + context.allowedRoots) else {
                throw DeletionValidationError.protectedPath
            }
            if standardized.path == context.home.appendingPathComponent("Library/Logs").path,
               !AppResidue.containsOnlyLogs(standardized) {
                throw DeletionValidationError.mixedLogDirectory
            }
        } else {
            let exactProtectedPaths = context.protectedPaths
                + context.projectRoots
                + context.allowedRoots
            guard !containsExact(standardized, in: exactProtectedPaths) else {
                throw DeletionValidationError.protectedPath
            }
        }

        if item.kind != .simulatorDevice, !chromeModel,
           QuickCleanInspector.isReservedPath(standardized, home: context.home) {
            throw DeletionValidationError.unsupportedTarget
        }

        guard !PathWhitelist.overlaps(standardized, protectedPaths: context.whitelistedPaths),
              !PathWhitelist.overlaps(physical, protectedPaths: context.whitelistedPaths)
        else {
            throw DeletionValidationError.whitelisted
        }

        if item.kind != .simulatorDevice,
           DependencyRepository.conflicts(with: standardized, repositories: context.dependencyRepositories,
                                          permitting: repository) {
            throw DeletionValidationError.dependencyRepository
        }

        guard isWithinAuthorizedScope(
            standardized: standardized,
            physical: physical,
            context: context
        ) else {
            throw DeletionValidationError.outsideAllowedScope
        }

        guard let expectedIdentity = item.expectedFileIdentity,
              let currentIdentity = FileIdentity.capture(standardized),
              expectedIdentity == currentIdentity,
              currentIdentity.kind == .regular || currentIdentity.kind == .directory
        else {
            throw DeletionValidationError.pathChanged
        }
        if item.kind == .simulatorDevice, currentIdentity.kind != .directory {
            throw DeletionValidationError.unsupportedTarget
        }
        if item.kind == .trash, AcceptanceArtifact.workspace(for: standardized) != nil {
            throw DeletionValidationError.unsupportedTarget
        }
        if [.trash, .temporaryCache, .temporaryArtifact, .acceptanceArtifact].contains(item.kind), repository == nil {
            if standardized.path == CacheScanner.t3CodexCache(home: context.home).path,
               !CacheScanner.hasNpmContent(in: standardized) {
                throw DeletionValidationError.unsupportedTarget
            }
            try RunnerCargoCache.validate(standardized, home: context.home)
            try validateGitTracking(at: standardized)
        }
    }

    /// 「加入常用清理」前的资格检查：默认只允许目录，安装包可显式允许普通文件，
    /// 且不能是受保护路径。真正的删除仍然走 `validate(item:context:)`，
    /// 这里不放宽任何现有保护。
    static func validateQuickCleanRegistration(path: URL, allowRegularFile: Bool = false) throws {
        let standardized = path.standardizedFileURL
        let home = fileManager.homeDirectoryForCurrentUser
        guard !DependencyRepository.conflicts(with: standardized, repositories: DependencyRepository.configured(
            home: home, environment: ProcessInfo.processInfo.environment
        )) else { throw DeletionValidationError.dependencyRepository }
        guard !QuickCleanInspector.isReservedPath(
            standardized, home: home
        ) else { throw DeletionValidationError.unsupportedTarget }
        guard fileManager.fileExists(atPath: standardized.path) else {
            throw DeletionValidationError.pathMissing
        }

        guard let values = try? standardized.resourceValues(forKeys: [.isSymbolicLinkKey]),
              values.isSymbolicLink != true
        else {
            throw DeletionValidationError.symbolicLink
        }

        let physical = standardized.resolvingSymlinksInPath().standardizedFileURL
        guard physical.path == standardized.path else {
            throw DeletionValidationError.symbolicLink
        }

        guard let identity = FileIdentity.capture(standardized),
              identity.kind == .directory || (allowRegularFile && identity.kind == .regular)
        else {
            throw DeletionValidationError.unsupportedTarget
        }

        // 用未归并的原始保护列表做精确匹配：PathWhitelist.normalized 会把
        // home 的子目录当作冗余剔除，那样 ~/Documents 等路径会漏检。
        let protectedPaths = defaultProtectedPaths()
        guard !containsExact(standardized, in: protectedPaths),
              !containsExact(physical, in: protectedPaths)
        else {
            throw DeletionValidationError.protectedPath
        }
        try validateGitTracking(at: standardized)
    }

    private static func validateGitTracking(at path: URL) throws {
        guard let root = GitCacheProtection.workTree(containing: path) else { return }
        switch GitCacheProtection.currentStatus(for: path, in: root) {
        case .untracked: break
        case .tracked: throw DeletionValidationError.gitTracked
        case .unknown: throw DeletionValidationError.gitStatusUnavailable
        }
    }

    private static func isWithinAuthorizedScope(
        standardized: URL,
        physical: URL,
        context: DeletionContext
    ) -> Bool {
        let roots = (context.projectRoots + context.allowedRoots).filter {
            !containsExact($0, in: context.protectedPaths)
        }
        let isAuthorizedByRoot = roots.contains { root in
            isEqualOrDescendant(standardized, of: root)
                && isEqualOrDescendant(physical, of: root.resolvingSymlinksInPath())
        }
        let isAuthorizedByExactPath = context.allowedPaths.contains { path in
            path.path == standardized.path
        }
        return isAuthorizedByRoot || isAuthorizedByExactPath
    }

    private static func containsExact(_ path: URL, in paths: [URL]) -> Bool {
        paths.contains { $0.standardizedFileURL.path == path.standardizedFileURL.path }
    }

    private static func isEqualOrDescendant(_ path: URL, of root: URL) -> Bool {
        let pathString = path.standardizedFileURL.path
        let rootString = root.standardizedFileURL.path
        return pathString == rootString || pathString.hasPrefix(rootString + "/")
    }
}
