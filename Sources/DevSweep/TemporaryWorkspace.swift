import Darwin
import Foundation

enum TemporaryWorkspace {
    static let systemRoot = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
    private static let fileManager = FileManager.default
    private static let derivedDataCaches: Set<String> = [
        "Build", "ModuleCache.noindex", "CompilationCache.noindex",
        "SDKStatCaches.noindex", "SDKExplicitPrecompiledModules"
    ]

    static func isDeveloperWorkspace(_ workspace: URL) -> Bool {
        guard !workspace.lastPathComponent.hasPrefix("."),
              workspace.lastPathComponent.range(of: #"\.[0-9a-zA-Z]{6,12}$"#, options: .regularExpression) != nil,
              isOwnedDirectory(workspace, onVolumeOf: workspace.deletingLastPathComponent()),
              let attributes = try? fileManager.attributesOfItem(atPath: workspace.path),
              let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue,
              permissions & 0o077 == 0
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
            if name.lowercased().hasSuffix("deriveddata"),
               let data = DependencyFile.readSmallFile(entry.appendingPathComponent("info.plist"), limit: 32 * 1024),
               let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
               let project = info["WorkspacePath"] as? String, project.hasPrefix("/") {
                let caches = children(of: entry).filter {
                    derivedDataCaches.contains($0.lastPathComponent) && isOwnedDirectory($0, onVolumeOf: entry)
                }
                return caches
            }
            if (name.hasPrefix("bench-") || name.hasPrefix("perf-")),
               benchmarks.contains(entry.standardizedFileURL.path),
               isBenchmarkFixture(entry) {
                return [entry]
            }
            return []
        }
    }

    static func validateArtifact(
        _ path: URL,
        within root: URL = systemRoot,
        processRunner: ProcessRunning = ProcessRunner.shared
    ) throws {
        let standardized = path.standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        let parent = standardized.deletingLastPathComponent()
        let workspace = parent.deletingLastPathComponent().path == rootPath ? parent : parent.deletingLastPathComponent()
        guard workspace.deletingLastPathComponent().path == rootPath,
              isDeveloperWorkspace(workspace),
              artifacts(in: workspace).contains(where: { $0.standardizedFileURL.path == standardized.path })
        else { throw DeletionValidationError.unsupportedTarget }
        guard let volumes = fileManager.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []),
              !volumes.contains(where: { $0.standardizedFileURL.path.hasPrefix(standardized.path + "/") })
        else { throw DeletionValidationError.unsupportedTarget }

        guard let result = processRunner.run(
            executable: URL(fileURLWithPath: "/usr/sbin/lsof"),
            arguments: ["-nP", "-w", "-F0pn", "-a", "-u", String(getuid())],
            environment: nil, timeout: 15
        ), !result.timedOut, result.status == 0,
           let output = String(data: result.stdout, encoding: .utf8)
        else { throw TemporaryWorkspaceCleanupError.activityUnavailable }

        let fields = output.split(separator: "\0").map { $0.drop(while: { $0 == "\n" }) }
        guard fields.contains(where: { $0.first == "p" }), fields.contains(where: { $0.first == "n" })
        else { throw TemporaryWorkspaceCleanupError.activityUnavailable }
        let workspacePath = workspace.path.lowercased()
        if fields.contains(where: { field in
            guard field.first == "n" else { return false }
            let path = systemTemporaryPath(String(field.dropFirst())).lowercased()
            return path == workspacePath || path.hasPrefix(workspacePath + "/")
        }) {
            throw TemporaryWorkspaceCleanupError.inUse
        }
    }

    private static func children(of directory: URL) -> [URL] {
        (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    private static func isOwnedDirectory(_ path: URL, onVolumeOf parent: URL) -> Bool {
        guard DependencyFile.hasUnredirectedPath(path),
              let identity = FileIdentity.capture(path), identity.kind == .directory,
              let parentIdentity = FileIdentity.capture(parent), identity.device == parentIdentity.device,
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
