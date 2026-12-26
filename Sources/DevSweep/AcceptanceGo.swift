import Foundation
import Darwin

// Only returns individual, reproducible artifacts. The caller validates the workspace
// before discovery and checks activity again before taking any cleanup action.
enum AcceptanceGo {
    static func discover(in workspace: URL) -> [AcceptanceArtifact] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: workspace.path) else { return [] }
        var result: [AcceptanceArtifact] = []
        for name in names {
            let path = workspace.appendingPathComponent(name)
            if let artifact = match(path, in: workspace) { result.append(artifact) }
            if name == "qa" || isDebugDirectory(name),
               AcceptanceArtifact.isOwned(path, in: workspace, directory: true),
               let children = try? FileManager.default.contentsOfDirectory(atPath: path.path) {
                for child in children {
                    if let artifact = match(path.appendingPathComponent(child), in: workspace) {
                        result.append(artifact)
                    }
                }
            }
        }
        return result
    }

    static func match(_ path: URL, in workspace: URL) -> AcceptanceArtifact? {
        let root = workspace.standardizedFileURL
        let candidate = path.standardizedFileURL
        let parent = candidate.deletingLastPathComponent()
        let name = candidate.lastPathComponent
        if parent.path == root.path, isCacheName(name), validCache(candidate, workspace: root) {
            return AcceptanceArtifact(path: candidate, kind: .goCache, original: nil)
        }
        let atRoot = parent.path == root.path
        let inDebug = parent.deletingLastPathComponent().path == root.path && isDebugDirectory(parent.lastPathComponent)
        let inQA = parent.deletingLastPathComponent().path == root.path && parent.lastPathComponent == "qa"
        guard atRoot || inDebug || inQA,
              name.hasSuffix(".test") || name == projectName(root) else { return nil }
        if !atRoot && !AcceptanceArtifact.isOwned(parent, in: root, directory: true) { return nil }
        guard AcceptanceArtifact.isOwned(candidate, in: root, directory: false),
              let binary = inspectGoBinary(candidate) else { return nil }
        if (atRoot || inDebug), name.hasSuffix(".test"), name.count > 5, binary.isTest,
           validTestEvidence(candidate, workspace: root) {
            return AcceptanceArtifact(path: candidate, kind: .goBinary, original: nil)
        }
        guard (atRoot || inQA), let project = projectName(root), name == project,
              validQAEvidence(candidate, workspace: root) else { return nil }
        return AcceptanceArtifact(path: candidate, kind: .goBinary, original: nil)
    }

    private static func isCacheName(_ name: String) -> Bool {
        if name == "go-cache" { return true }
        guard name.hasPrefix("go-cache-v") else { return false }
        let suffix = name.dropFirst("go-cache-v".count)
        return !suffix.isEmpty && suffix.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func isDebugDirectory(_ name: String) -> Bool {
        guard name.hasPrefix("debug") else { return false }
        let suffix = name.dropFirst(5)
        return !suffix.isEmpty && suffix.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func isHex(_ bytes: some Collection<UInt8>) -> Bool {
        bytes.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func metadata(_ path: String, directory: Bool, device: dev_t) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_dev == device, info.st_uid == getuid() else { return false }
        let type = info.st_mode & mode_t(S_IFMT)
        return directory ? type == mode_t(S_IFDIR) : type == mode_t(S_IFREG) && info.st_nlink == 1
    }

    private static func validCache(_ cache: URL, workspace: URL) -> Bool {
        guard AcceptanceArtifact.isOwned(cache, in: workspace, directory: true) else { return false }
        var info = stat()
        guard lstat(cache.path, &info) == 0,
              let names = try? FileManager.default.contentsOfDirectory(atPath: cache.path), names.count == 258 else { return false }
        var buckets = 0
        var readme = false
        var trim = false
        for name in names {
            let entry = cache.appendingPathComponent(name)
            if name == "README" || name == "trim.txt" {
                guard metadata(entry.path, directory: false, device: info.st_dev),
                      let data = boundedData(entry, limit: 4096),
                      let text = String(data: data, encoding: .utf8) else { return false }
                if name == "README" {
                    guard text.hasPrefix("This directory holds cached build artifacts from the Go build system.\n"),
                          text.contains("go clean -cache") else { return false }
                    readme = true
                } else {
                    let digits = text.trimmingCharacters(in: .whitespacesAndNewlines).utf8
                    guard !digits.isEmpty, digits.count <= 20, digits.allSatisfy({ (48...57).contains($0) }) else { return false }
                    trim = true
                }
                continue
            }
            let bytes = Array(name.utf8)
            guard bytes.count == 2, isHex(bytes), metadata(entry.path, directory: true, device: info.st_dev),
                  let contents = try? FileManager.default.contentsOfDirectory(atPath: entry.path) else { return false }
            buckets += 1
            for child in contents {
                let b = Array(child.utf8)
                guard b.count == 66, b[0] == bytes[0], b[1] == bytes[1],
                      isHex(b.prefix(64)), b[64] == 45, b[65] == 97 || b[65] == 100 else { return false }
                let childPath = entry.path + "/" + child
                if metadata(childPath, directory: false, device: info.st_dev) { continue }
                // Go PutExecutable stores exactly one executable in a <sha256>-d directory.
                guard b[65] == 100, metadata(childPath, directory: true, device: info.st_dev),
                      let files = try? FileManager.default.contentsOfDirectory(atPath: childPath),
                      files.count == 1, let name = files.first, !name.hasPrefix(".") else { return false }
                let executable = URL(fileURLWithPath: childPath).appendingPathComponent(name)
                var binary = stat()
                guard lstat(executable.path, &binary) == 0, binary.st_mode & 0o111 != 0,
                      AcceptanceCopies.hash(executable, workspace: workspace) == String(child.prefix(64))
                else { return false }
            }
        }
        return buckets == 256 && readme && trim
    }

    private static func boundedData(_ url: URL, limit: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    private struct BinaryEvidence { let isTest: Bool }

    private static func inspectGoBinary(_ url: URL) -> BinaryEvidence? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_size >= 4096, info.st_mode & 0o111 != 0,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 32), header.count >= 32 else { return nil }
        let h = [UInt8](header)
        let macho = Array(h[0..<4]) == [0xcf, 0xfa, 0xed, 0xfe] &&
                    (Array(h[4..<8]) == [7, 0, 0, 1] || Array(h[4..<8]) == [12, 0, 0, 1]) &&
                    Array(h[12..<16]) == [2, 0, 0, 0] && h[16..<20].contains(where: { $0 != 0 })
        let elf = Array(h[0..<4]) == [0x7f, 0x45, 0x4c, 0x46] && h[4] == 2 && h[5] == 1 && h[6] == 1 &&
                  (h[16] == 2 || h[16] == 3) && h[17] == 0 &&
                  ((h[18] == 62 && h[19] == 0) || (h[18] == 183 && h[19] == 0))
        guard macho || elf else { return nil }
        // Bound I/O even for large executables. Evidence outside this prefix is unknown.
        let limit = 16 * 1024 * 1024
        guard let rest = try? handle.read(upToCount: limit - header.count) else { return nil }
        var data = header
        data.append(rest)
        let idMarker = Data([0xff] + Array(" Go build ID: \"".utf8))
        var hasID = false
        if let range = data.range(of: idMarker) {
            let start = range.upperBound
            let end = min(data.count, start + 256)
            if start < end, let quote = data[start..<end].firstIndex(of: 34), quote - start >= 16 {
                hasID = data[start..<quote].allSatisfy { $0 >= 33 && $0 <= 126 }
            }
        }
        let buildInfo = Data([0xff] + Array(" Go buildinf:".utf8))
        var hasBuildInfo = false
        if let range = data.range(of: buildInfo), range.upperBound + 2 <= data.count {
            let pointerSize = data[range.upperBound]
            let flags = data[range.upperBound + 1]
            hasBuildInfo = (pointerSize == 4 || pointerSize == 8) && flags <= 3
        }
        guard hasID || hasBuildInfo else { return nil }
        let testFlags = data.range(of: Data("test.testlogfile".utf8)) != nil &&
                        (data.range(of: Data("test.v".utf8)) != nil || data.range(of: Data("test.run".utf8)) != nil)
        return BinaryEvidence(isTest: testFlags)
    }

    private static func evidenceText(_ path: URL, workspace: URL) -> String? {
        guard AcceptanceArtifact.isOwned(path, in: workspace, directory: false),
              let data = boundedData(path, limit: 1_048_576) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func validTestEvidence(_ binary: URL, workspace: URL) -> Bool {
        let parent = binary.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path) else { return false }
        if parent.path == workspace.path {
            return names.contains { name in
                guard name.hasPrefix("compile"), name.hasSuffix(".log") else { return false }
                let digits = name.dropFirst(7).dropLast(4).utf8
                return !digits.isEmpty && digits.allSatisfy { (48...57).contains($0) } &&
                    AcceptanceArtifact.isOwned(parent.appendingPathComponent(name), in: workspace, directory: false)
            }
        }
        guard validOverlay(parent, workspace: workspace) else { return false }
        return names.contains { $0.hasSuffix(".log") &&
            AcceptanceArtifact.isOwned(parent.appendingPathComponent($0), in: workspace, directory: false) }
    }

    private static func projectName(_ workspace: URL) -> String? {
        let name = workspace.lastPathComponent
        guard let range = name.range(of: "-accept."), range.lowerBound != name.startIndex,
              range.upperBound != name.endIndex else { return nil }
        return String(name[..<range.lowerBound])
    }

    private static func validOverlay(_ parent: URL, workspace: URL) -> Bool {
        guard let overlayText = evidenceText(parent.appendingPathComponent("overlay.json"), workspace: workspace),
              let overlayData = overlayText.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: overlayData)) as? [String: Any],
              let replacements = json["Replace"] as? [String: String], !replacements.isEmpty else { return false }
        return replacements.allSatisfy { source, target in
            source.hasPrefix("/") && source.hasSuffix(".go") && target.hasPrefix("/") && target.hasSuffix(".go") &&
                URL(fileURLWithPath: target).standardizedFileURL.deletingLastPathComponent().path == parent.standardizedFileURL.path
        }
    }

    private static func validQAEvidence(_ binary: URL, workspace: URL) -> Bool {
        let parent = binary.deletingLastPathComponent()
        return validOverlay(parent, workspace: workspace) &&
            AcceptanceArtifact.isOwned(parent.appendingPathComponent("build.log"), in: workspace, directory: false)
    }
}
