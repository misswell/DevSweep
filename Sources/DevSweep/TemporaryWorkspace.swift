import Darwin
import Foundation

enum TemporaryWorkspace {
    static let systemRoot = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
    private static let fileManager = FileManager.default
    private static let derivedDataCaches: Set<String> = [
        "Index.noindex", "ModuleCache.noindex", "CompilationCache.noindex",
        "SDKStatCaches.noindex", "SDKExplicitPrecompiledModules"
    ]

    struct XcodeArtifact {
        let path: URL
        let name: String
        let note: String
        var kind: CleanupKind = .temporaryArtifact
    }

    static func standaloneXcodeArtifacts(at directory: URL) -> [XcodeArtifact] {
        xcodeArtifacts(at: directory, cachesOnly: false)
    }

    // Build scripts can keep DerivedData alongside release evidence in Library/Logs.
    // Only inspect private, timestamped build directories one level below Logs.
    static func buildLogCaches(in workspace: URL) -> [XcodeArtifact] {
        guard workspace.lastPathComponent.range(
            of: #"\A.+-build[0-9]+-[0-9]{8}-[0-9]{6}-[A-Za-z0-9]{6,12}\z"#, options: .regularExpression
        ) != nil, isPrivateWorkspace(workspace) else { return [] }
        return children(of: workspace).filter {
            $0.lastPathComponent.range(of: #"\ADerivedData(?:-[A-Za-z0-9_]+)?\z"#, options: .regularExpression) != nil
        }.flatMap { xcodeArtifacts(at: $0, cachesOnly: true) }
    }

    private static func hasXcodeWorkspace(_ directory: URL) -> Bool {
        guard let workspace = readPlist(in: directory, named: "info.plist")?["WorkspacePath"] as? String,
              workspace.hasPrefix("/") else { return false }
        return ["xcodeproj", "xcworkspace"].contains(URL(fileURLWithPath: workspace).pathExtension.lowercased())
    }

    private static func xcodeArtifacts(at directory: URL, cachesOnly: Bool) -> [XcodeArtifact] {
        guard isOwnedDirectory(directory, onVolumeOf: directory.deletingLastPathComponent()) else { return [] }
        if directory.pathExtension.lowercased() == "xcresult" {
            return testResult(at: directory).map { [$0] } ?? []
        }
        guard hasXcodeWorkspace(directory) else { return [] }

        let label = cachesOnly
            ? "\(directory.deletingLastPathComponent().lastPathComponent) · \(directory.lastPathComponent)"
            : directory.lastPathComponent
        let caches = children(of: directory).filter {
            derivedDataCaches.contains($0.lastPathComponent) && isOwnedDirectory($0, onVolumeOf: directory)
        }
        let build = directory.appendingPathComponent("Build")
        let intermediates = build.appendingPathComponent("Intermediates.noindex")
        let disposable = caches + (isOwnedDirectory(intermediates, onVolumeOf: directory) ? [intermediates] : [])
        var artifacts = disposable.map { cache in
            XcodeArtifact(path: cache, name: "\(label) · \(cache.lastPathComponent)",
                          note: "Xcode 可重新生成，清理后首次构建会变慢。请先退出 Xcode 并结束构建和测试",
                          kind: .temporaryCache)
        }
        if cachesOnly { return artifacts }
        let products = build.appendingPathComponent("Products")
        for configuration in children(of: products) where isOwnedDirectory(configuration, onVolumeOf: directory) {
            let name = configuration.lastPathComponent
            let note = name.lowercased().hasPrefix("release")
                ? "Release 编译输出；请单独确认没有需要保留的发布或签名产物"
                : "编译输出；请确认不再需要当前 App 或构建产物"
            artifacts.append(XcodeArtifact(path: configuration, name: "\(label) · \(name)", note: note))
        }
        return artifacts
    }

    private static func testResult(at directory: URL) -> XcodeArtifact? {
        let data = directory.appendingPathComponent("Data")
        guard isOwnedDirectory(data, onVolumeOf: directory) else { return nil }
        let version = readPlist(in: directory, named: "Info.plist")?["version"] as? [String: Any]
        if (version?["major"] as? Int ?? 0) > 0 {
            return XcodeArtifact(
                path: directory, name: "Xcode 测试结果 · \(directory.lastPathComponent)",
                note: "测试结果、日志及覆盖率报告；请确认不再需要作为验收或排查证据"
            )
        }

        // Xcode can leave a content-addressed Data store before finalizing Info.plist.
        // Require its exact layout and at least one matching payload/reference pair.
        guard children(of: directory).map(\.lastPathComponent) == ["Data"],
              let blobs = try? fileManager.contentsOfDirectory(
                at: data, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
              ),
              blobs.allSatisfy({ blob in
                  guard blob.lastPathComponent.range(
                    of: #"\A(?:data|refs)\.0~[A-Za-z0-9_-]{86}==\z"#, options: .regularExpression
                  ) != nil,
                  let values = try? blob.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                  else { return false }
                  return values.isRegularFile == true && values.isSymbolicLink != true
              })
        else { return nil }
        let names = Set(blobs.map(\.lastPathComponent))
        guard names.contains(where: { $0.hasPrefix("data.") && names.contains("refs.\($0.dropFirst(5))") })
        else { return nil }
        return XcodeArtifact(
            path: directory, name: "未完成的 Xcode 测试结果 · \(directory.lastPathComponent)",
            note: "测试结果包尚未写完；如需排查中断的测试，请先保留"
        )
    }

    private static func readPlist(in directory: URL, named name: String) -> [String: Any]? {
        let plist = directory.appendingPathComponent(name)
        guard DependencyFile.isRegular(plist), DependencyFile.hasUnredirectedPath(plist),
              let data = DependencyFile.readSmallFile(plist, limit: 32 * 1024)
        else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private static func isPrivateWorkspace(_ workspace: URL) -> Bool {
        guard isOwnedDirectory(workspace, onVolumeOf: workspace.deletingLastPathComponent()),
              let attributes = try? fileManager.attributesOfItem(atPath: workspace.path),
              let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue else { return false }
        return permissions & 0o077 == 0
    }

    static func isAcceptanceWorkspace(_ workspace: URL) -> Bool {
        guard workspace.lastPathComponent.range(of: #"-accept\.[0-9a-zA-Z]{6,12}\z"#, options: .regularExpression) != nil,
              isPrivateWorkspace(workspace),
              isOwnedDirectory(workspace.appendingPathComponent("upstream/.git"), onVolumeOf: workspace)
        else { return false }
        return children(of: workspace).contains {
            $0.lastPathComponent.range(of: #"\Arelease[0-9]+\z"#, options: .regularExpression) != nil
                && isOwnedDirectory($0.appendingPathComponent("dmg-stage"), onVolumeOf: workspace)
        }
    }

    static func isDeveloperWorkspace(_ workspace: URL) -> Bool {
        guard !workspace.lastPathComponent.hasPrefix("."),
              workspace.lastPathComponent.range(of: #"\.[0-9a-zA-Z]{6,12}$"#, options: .regularExpression) != nil,
              isPrivateWorkspace(workspace)
        else { return false }

        let entries = children(of: workspace)
        let sourceControl = workspace.appendingPathComponent("source/.git")
        if DependencyFile.isDirectory(workspace.appendingPathComponent("evidence")),
           DependencyFile.hasUnredirectedPath(sourceControl),
           DependencyFile.isDirectory(sourceControl) || DependencyFile.isRegular(sourceControl) {
            return true
        }
        let hasTestOutput = entries.contains { entry in
            let name = entry.lastPathComponent.lowercased()
            return (["source", "swiftpm-build", "build"].contains(name)
                    || name.hasPrefix("bench-") || name.hasPrefix("perf-") || name.hasSuffix("deriveddata"))
                && DependencyFile.isDirectory(entry)
        }
        return hasTestOutput && entries.contains { entry in
            let name = entry.lastPathComponent.lowercased()
            return name.hasSuffix(".log")
                && ["test", "bench", "perf", "build", "regression"].contains(where: { name.contains($0) })
                && DependencyFile.isRegular(entry)
        }
    }

    static func artifacts(in workspace: URL) -> [URL] {
        let entries = children(of: workspace)
        let benchmarks = completedBenchmarkPaths(in: entries)
        return entries.flatMap { entry -> [URL] in
            guard isOwnedDirectory(entry, onVolumeOf: workspace) else { return [] }
            let name = entry.lastPathComponent
            if (name == "build" || name == "swiftpm-build"),
               CacheScanner.hasValidCacheDirectoryTag(entry),
               DependencyFile.isRegular(entry.appendingPathComponent("workspace-state.json")) {
                return [entry]
            }
            if name.lowercased().hasSuffix("deriveddata"), hasXcodeWorkspace(entry) {
                let caches = children(of: entry).filter {
                    (derivedDataCaches.contains($0.lastPathComponent) || $0.lastPathComponent == "Build")
                        && isOwnedDirectory($0, onVolumeOf: entry)
                }
                return caches
            }
            if (name.hasPrefix("bench-") || name.hasPrefix("perf-")),
               benchmarks.contains(systemTemporaryPath(entry.standardizedFileURL.path)),
               isBenchmarkFixture(entry) {
                return [entry]
            }
            return []
        }
    }

    // 仅用于 artifacts(in:) 已核验的子项。整个 Build 可能含签名成品，保留逐项确认。
    static func workspaceArtifactKind(_ path: URL) -> CleanupKind {
        derivedDataCaches.contains(path.lastPathComponent) ? .temporaryCache : .temporaryArtifact
    }

    // 收藏只记录路径和类型。刷新及清理都要重新匹配扫描规则，不能仅凭目录名授权。
    static func isQuickCleanCache(_ path: URL, home: URL) -> Bool {
        artifactMatch(path, within: systemRoot, home: home)?.kind == .temporaryCache
    }

    private static func artifactMatch(
        _ path: URL, within root: URL, home: URL
    ) -> (workspace: URL, kind: CleanupKind, requiresXcodeIdle: Bool)? {
        let standardized = path.standardizedFileURL
        let logs = home.appendingPathComponent("Library/Logs").standardizedFileURL
        let inLogs = PathWhitelist.contains(standardized, in: [logs])
        let root = inLogs ? logs : root.standardizedFileURL
        let relative = standardized.pathComponents.dropFirst(root.pathComponents.count)
        guard PathWhitelist.contains(standardized, in: [root]), let name = relative.first else {
            return nil
        }
        let workspace = root.appendingPathComponent(name)
        guard inLogs || !isAcceptanceWorkspace(workspace) else { return nil }
        if !inLogs, isDeveloperWorkspace(workspace),
           artifacts(in: workspace).contains(where: { $0.standardizedFileURL.path == standardized.path }) {
            let kind = workspaceArtifactKind(standardized)
            return (workspace, kind, kind == .temporaryCache)
        }
        let candidates = inLogs ? buildLogCaches(in: workspace) : standaloneXcodeArtifacts(at: workspace)
        guard let match = candidates.first(where: { $0.path.standardizedFileURL.path == standardized.path })
        else { return nil }
        return (workspace, match.kind, true)
    }

    static func validateArtifact(
        _ path: URL,
        within root: URL = systemRoot,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        cacheOnly: Bool = false,
        processRunner: ProcessRunning = ProcessRunner.shared,
        xcodeActivity: () -> XcodeActivity = { XcodeActivityInspector.runningActivity(runner: ProcessRunner.shared) }
    ) throws {
        let standardized = path.standardizedFileURL
        guard let match = artifactMatch(standardized, within: root, home: home),
              !cacheOnly || match.kind == .temporaryCache
        else { throw DeletionValidationError.unsupportedTarget }
        if match.requiresXcodeIdle {
            switch xcodeActivity() {
            case .idle: break
            case .unknown: throw TemporaryWorkspaceCleanupError.activityUnavailable
            case .xcodeRunning, .buildOrTestRunning: throw TemporaryWorkspaceCleanupError.inUse
            }
        }
        guard let volumes = fileManager.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []),
              !volumes.contains(where: { $0.standardizedFileURL.path.hasPrefix(standardized.path + "/") })
        else { throw DeletionValidationError.unsupportedTarget }

        guard let snapshot = OpenFileSnapshot.capture(using: processRunner) else {
            throw TemporaryWorkspaceCleanupError.activityUnavailable
        }
        if snapshot.includes(match.workspace) { throw TemporaryWorkspaceCleanupError.inUse }
    }

    private static func children(of directory: URL) -> [URL] {
        (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    private static func parentDevice(_ parent: URL) -> UInt64? {
        // Foundation can standardize /private/tmp to /tmp. FileIdentity correctly
        // rejects the latter symlink. Read only this known parent by physical path.
        guard parent.path == "/tmp" || parent.path == "/private/tmp" else {
            return FileIdentity.capture(parent)?.device
        }
        guard let link = try? fileManager.destinationOfSymbolicLink(atPath: "/tmp"),
              link == "private/tmp" || link == "/private/tmp",
              let attributes = try? fileManager.attributesOfItem(atPath: "/private/tmp"),
              attributes[.type] as? FileAttributeType == .typeDirectory
        else { return nil }
        return (attributes[.systemNumber] as? NSNumber)?.uint64Value
    }

    private static func isOwnedDirectory(_ path: URL, onVolumeOf parent: URL) -> Bool {
        guard DependencyFile.hasUnredirectedPath(path),
              let identity = FileIdentity.capture(path), identity.kind == .directory,
              identity.device == parentDevice(parent),
              let attributes = try? fileManager.attributesOfItem(atPath: path.path)
        else { return false }
        return (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    }

    private static func completedBenchmarkPaths(in entries: [URL]) -> Set<String> {
        var paths = Set<String>()
        let prefix = "V3PERF_WORKROOT "
        for log in entries where log.pathExtension == "log" {
            guard let data = DependencyFile.readSmallFile(log, limit: 128 * 1024) else { continue }
            let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            guard lines.contains(where: { $0.hasPrefix("V3PERF_RESULT {") }) else { continue }
            for line in lines where line.hasPrefix(prefix) {
                paths.insert(systemTemporaryPath(String(line.dropFirst(prefix.count))))
            }
        }
        return paths
    }

    private static func systemTemporaryPath(_ path: String) -> String {
        if path == "/tmp" || path.hasPrefix("/tmp/") { return "/private" + path }
        return path
    }

    private static func isBenchmarkFixture(_ directory: URL) -> Bool {
        let required: Set<String> = ["source", "appdata", "cloud"]
        let entries = children(of: directory)
        let names = Set(entries.map(\.lastPathComponent))
        guard required.isSubset(of: names), names.isSubset(of: required.union(["restored"])),
              entries.allSatisfy({ isOwnedDirectory($0, onVolumeOf: directory) }),
              DependencyFile.isRegular(directory.appendingPathComponent("appdata/codetime.sqlite"))
        else { return false }

        let fixture = children(of: directory.appendingPathComponent("source"))
        return !fixture.isEmpty && fixture.allSatisfy { entry in
            let name = entry.lastPathComponent
            if name == "large.bin" || name.range(of: #"^f[0-9]+\.bin$"#, options: .regularExpression) != nil {
                return DependencyFile.isRegular(entry)
            }
            return name.range(of: #"^d[0-9]+$"#, options: .regularExpression) != nil
                && DependencyFile.isDirectory(entry)
        }
    }
}

enum TemporaryWorkspaceCleanupError: LocalizedError {
    case inUse
    case activityUnavailable

    var errorDescription: String? {
        switch self {
        case .inUse: return "仍有进程使用这个临时工作区，已跳过"
        case .activityUnavailable: return "无法确认临时工作区的进程占用，已跳过"
        }
    }
}

/// One current-user lsof query per application cleanup batch. A failed query
/// must never be interpreted as an empty list of open files.
struct OpenFileSnapshot {
    private let paths: [String]

    static func capture(using processRunner: ProcessRunning) -> Self? {
        guard let result = processRunner.run(
            executable: URL(fileURLWithPath: "/usr/sbin/lsof"),
            arguments: ["-nP", "-w", "-F0pn", "-a", "-u", String(getuid())],
            environment: nil, timeout: 15
        ), !result.timedOut, result.status == 0,
           let output = String(data: result.stdout, encoding: .utf8)
        else { return nil }

        let fields = output.split(separator: "\0").map { $0.drop(while: { $0 == "\n" }) }
        guard fields.contains(where: { $0.first == "p" }), fields.contains(where: { $0.first == "n" })
        else { return nil }
        let paths = fields.compactMap { field -> String? in
            guard field.hasPrefix("n/") else { return nil }
            return normalize(String(field.dropFirst()))
        }
        return paths.isEmpty ? nil : Self(paths: paths)
    }

    private static func normalize(_ path: String) -> String {
        let path = path.lowercased()
        if path == "/tmp" || path.hasPrefix("/tmp/") || path == "/var" || path.hasPrefix("/var/") {
            return "/private" + path
        }
        return path
    }

    func includes(_ url: URL) -> Bool {
        let target = Self.normalize(url.standardizedFileURL.path)
        let prefix = target + "/"
        return paths.contains { $0 == target || $0.hasPrefix(prefix) }
    }
}
