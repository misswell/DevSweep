import Darwin
import Foundation

/// An exact child in a private acceptance workspace. Never represents the workspace itself.
struct AcceptanceArtifact: Hashable {
    enum Kind: String {
        case duplicateDMG, duplicateApp, goCache, goBinary

        var isFile: Bool { self == .duplicateDMG || self == .goBinary }

        var title: String {
            switch self {
            case .duplicateDMG: return "重复的验收安装包"
            case .duplicateApp: return "重复的验收 App"
            case .goCache: return "Go 编译缓存"
            case .goBinary: return "Go 测试程序"
            }
        }
    }

    let path: URL
    let kind: Kind
    let original: URL?

    var note: String {
        if let original {
            return "仅移走副本，清理前重新比对。保留原件 " + original.devSweepDisplayPath
        }
        return kind == .goCache
            ? "可重新生成，下次编译会变慢。Go 任务运行中或工作区仍在使用时跳过"
            : "仅移走可重新编译的测试程序，保留源码、日志和验收记录"
    }

    static func isOwned(_ path: URL, in workspace: URL, directory: Bool) -> Bool {
        let url = path.standardizedFileURL
        guard PathWhitelist.contains(url, in: [workspace]), DependencyFile.hasUnredirectedPath(url) else { return false }
        var root = stat()
        var target = stat()
        guard lstat(workspace.path, &root) == 0, lstat(url.path, &target) == 0,
              target.st_dev == root.st_dev, target.st_uid == getuid() else { return false }
        if directory { return target.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) }
        return target.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) && target.st_nlink == 1
    }

    static func workspace(for url: URL, within root: URL = TemporaryWorkspace.systemRoot) -> URL? {
        guard url.path.contains("-accept.") else { return nil }
        let root = root.standardizedFileURL
        let path = url.standardizedFileURL
        guard PathWhitelist.contains(path, in: [root]),
              let name = path.pathComponents.dropFirst(root.pathComponents.count).first,
              name.contains("-accept.") else { return nil }
        let workspace = root.appendingPathComponent(name, isDirectory: true)
        return TemporaryWorkspace.isAcceptanceWorkspace(workspace) ? workspace : nil
    }

    // Neither an ignored build output nor an untracked file inside a worktree is a cleanup grant.
    private func outsideWorktrees(in workspace: URL) -> Bool {
        let root = workspace.standardizedFileURL
        var dir = kind.isFile ? path.deletingLastPathComponent() : path
        dir = dir.standardizedFileURL
        guard dir.path == root.path || dir.path.hasPrefix(root.path + "/") else { return false }
        while true {
            var marker = stat()
            guard lstat(dir.appendingPathComponent(".git").path, &marker) != 0, errno == ENOENT,
                  Self.isOwned(dir, in: root, directory: true) else { return false }
            if dir.path == root.path { return true }
            dir.deleteLastPathComponent()
        }
    }

    static func discover(in workspace: URL) -> [Self] {
        guard TemporaryWorkspace.isAcceptanceWorkspace(workspace) else { return [] }
        return (AcceptanceGo.discover(in: workspace) + AcceptanceCopies.discover(in: workspace))
            .filter { $0.outsideWorktrees(in: workspace) }
    }

    static func match(_ url: URL, identifier: String?, within root: URL = TemporaryWorkspace.systemRoot) -> Self? {
        guard let identifier, let kind = Kind(rawValue: identifier),
              let workspace = workspace(for: url, within: root) else { return nil }
        let path = url.standardizedFileURL
        let candidate: Self?
        switch kind {
        case .goCache, .goBinary: candidate = AcceptanceGo.match(path, in: workspace)
        case .duplicateDMG, .duplicateApp: candidate = AcceptanceCopies.match(path, in: workspace)
        }
        guard let candidate, candidate.kind == kind, candidate.path.standardizedFileURL.path == path.path,
              candidate.outsideWorktrees(in: workspace) else { return nil }
        return candidate
    }

    /// Each cleanup gets a new activity snapshot, even when a prior scan found the target idle.
    static func validate(_ item: CacheItem, within root: URL, runner: ProcessRunning) throws {
        guard let workspace = workspace(for: item.path, within: root),
              let artifact = item.acceptanceArtifact,
              artifact.path.standardizedFileURL.path == item.path.standardizedFileURL.path,
              artifact.kind.rawValue == item.identifier,
              let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []),
              !volumes.contains(where: { PathWhitelist.contains($0, in: [item.path]) }) else {
            throw DeletionValidationError.unsupportedTarget
        }
        if let protection = AcceptanceActivity(runner: runner).protection(for: artifact, in: workspace) {
            throw protection
        }
        // lsof and the mounted-image query can block. Check the current contents *after*
        // those calls, including the original that must survive a duplicate cleanup.
        guard let current = match(item.path, identifier: item.identifier, within: root),
              current.original?.standardizedFileURL.path == artifact.original?.standardizedFileURL.path else {
            throw DeletionValidationError.unsupportedTarget
        }
    }
}

/// A scan may share these read-only observations across all rows. Only the affected
/// build or verification directory is busy when another job is using the workspace.
final class AcceptanceActivity {
    private let runner: ProcessRunning
    init(runner: ProcessRunning = ProcessRunner.shared) { self.runner = runner }
    private lazy var files = OpenFileSnapshot.capture(using: runner)
    private lazy var goRunning: Bool? = {
        guard let result = runner.run(executable: URL(fileURLWithPath: "/bin/ps"),
                                      arguments: ["-ax", "-o", "comm="], environment: nil, timeout: 5),
              !result.timedOut, result.status == 0, let output = String(data: result.stdout, encoding: .utf8)
        else { return nil }
        let lines = output.split(whereSeparator: \.isNewline)
        guard !lines.isEmpty else { return nil }
        return lines.contains {
            let name = URL(fileURLWithPath: String($0).trimmingCharacters(in: .whitespaces)).lastPathComponent
            return name == "go" || name.hasPrefix("go1.") || name == "gofuzz"
        }
    }()

    private lazy var mountedImages: Set<FileIdentity>? = {
        guard let result = runner.run(executable: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                                      arguments: ["info", "-plist"], environment: nil, timeout: 10),
              !result.timedOut, result.status == 0,
              let info = try? PropertyListSerialization.propertyList(from: result.stdout, format: nil) as? [String: Any],
              let images = info["images"] as? [[String: Any]] else { return nil }
        var mounted = Set<FileIdentity>()
        for image in images {
            guard let path = image["image-path"] as? String, path.hasPrefix("/") else { return nil }
            if let id = FileIdentity.capture(URL(fileURLWithPath: path).resolvingSymlinksInPath()) {
                mounted.insert(id)
            }
        }
        return mounted
    }()

    func protection(for artifact: AcceptanceArtifact, in workspace: URL) -> TemporaryWorkspaceCleanupError? {
        guard let files else { return .activityUnavailable }
        let parent = artifact.path.deletingLastPathComponent().standardizedFileURL
        let scope = parent.path == workspace.standardizedFileURL.path ? artifact.path : parent
        if files.includes(scope) { return .inUse }
        switch artifact.kind {
        case .goCache:
            // Between compiler invocations there may be no open file in the cache.
            if files.includes(workspace) { return .inUse }
            guard let goRunning else { return .activityUnavailable }
            if goRunning { return .inUse }
        case .duplicateDMG:
            guard let mountedImages, let id = FileIdentity.capture(artifact.path) else { return .activityUnavailable }
            if mountedImages.contains(id) { return .inUse }
        case .duplicateApp, .goBinary: break
        }
        if let original = artifact.original, files.includes(original) { return .inUse }
        return nil
    }
}
