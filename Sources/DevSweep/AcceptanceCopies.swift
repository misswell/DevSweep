import CryptoKit
import Foundation

/// Conservative, bounded recognition of copies in a previously validated workspace.
enum AcceptanceCopies {
    private static let fm = FileManager.default
    private static let buildLocations = ["mygo-build/darwin-universal", "build/darwin-universal", "source/build/darwin-universal"]
    private static let maxEntries = 20_000
    private static let maxDepth = 32
    private static let maxBytes: UInt64 = 8 * 1024 * 1024 * 1024

    static func discover(in workspace: URL) -> [AcceptanceArtifact] {
        guard let roots = children(workspace, workspace: workspace) else { return [] }
        var results: [AcceptanceArtifact] = []
        for root in roots {
            let name = root.lastPathComponent
            if number(name, prefix: "release") != nil {
                guard let directories = children(root, workspace: workspace) else { continue }
                for directory in directories where isVerify(directory.lastPathComponent) || directory.lastPathComponent == "dmg-stage" {
                    guard let entries = children(directory, workspace: workspace) else { continue }
                    for entry in entries {
                        if let artifact = match(entry, in: workspace) { results.append(artifact) }
                    }
                }
            } else if number(name, prefix: "qa") != nil {
                guard let entries = children(root, workspace: workspace) else { continue }
                for entry in entries where entry.pathExtension == "app" {
                    if let artifact = match(entry, in: workspace) { results.append(artifact) }
                }
            }
        }
        return results.sorted { $0.path.path < $1.path.path }
    }

    static func match(_ path: URL, in workspace: URL) -> AcceptanceArtifact? {
        let base = workspace.standardizedFileURL
        let target = path.standardizedFileURL
        let baseParts = base.pathComponents
        let parts = target.pathComponents
        guard parts.count > baseParts.count, Array(parts.prefix(baseParts.count)) == baseParts else { return nil }
        let relative = Array(parts.dropFirst(baseParts.count))
        if relative.count == 3, number(relative[0], prefix: "release") != nil {
            let release = base.appendingPathComponent(relative[0], isDirectory: true)
            if isVerify(relative[1]), target.pathExtension == "dmg" {
                let original = release.appendingPathComponent(relative[2])
                guard validFile(target, workspace: base), validFile(original, workspace: base),
                      checksumMatches(original, copy: target, workspace: base) else { return nil }
                return AcceptanceArtifact(path: target, kind: .duplicateDMG, original: original)
            }
            if relative[1] == "dmg-stage", target.pathExtension == "app" {
                for original in builds(release: release, name: relative[2]) {
                    if equalApps(target, original, workspace: base) {
                        return AcceptanceArtifact(path: target, kind: .duplicateApp, original: original)
                    }
                }
            }
        }
        if relative.count == 2, let qa = number(relative[0], prefix: "qa"), qa > 0,
           target.pathExtension == "app" {
            let release = base.appendingPathComponent("release\(qa - 1)", isDirectory: true)
            for original in builds(release: release, name: relative[1]) {
                if equalApps(target, original, workspace: base) {
                    return AcceptanceArtifact(path: target, kind: .duplicateApp, original: original)
                }
            }
            let stage = release.appendingPathComponent("dmg-stage", isDirectory: true).appendingPathComponent(relative[1])
            // A stage that this same policy could select must never be the retained original.
            if match(stage, in: base) == nil, equalApps(target, stage, workspace: base) {
                return AcceptanceArtifact(path: target, kind: .duplicateApp, original: stage)
            }
        }
        return nil
    }

    private static func number(_ name: String, prefix: String) -> Int? {
        guard name.hasPrefix(prefix) else { return nil }
        let digits = name.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              digits.first != "0" || digits.count == 1 else { return nil }
        return Int(digits)
    }

    private static func isVerify(_ name: String) -> Bool {
        if name == "public-verify" || name == "remote-verify" || name == "draft-download" { return true }
        let prefix = "public-verify."
        guard name.hasPrefix(prefix) else { return false }
        let suffix = name.dropFirst(prefix.count)
        return !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static func builds(release: URL, name: String) -> [URL] {
        buildLocations.map { release.appendingPathComponent($0, isDirectory: true).appendingPathComponent(name, isDirectory: true) }
    }

    private static func owned(_ path: URL, workspace: URL, directory: Bool) -> Bool {
        // Check every ancestor explicitly; no directory redirect can be traversed.
        let base = workspace.standardizedFileURL
        let parts = path.standardizedFileURL.pathComponents
        let root = base.pathComponents
        guard parts.count >= root.count, Array(parts.prefix(root.count)) == root else { return false }
        var current = base
        if parts.count > root.count {
            for (index, component) in parts.dropFirst(root.count).enumerated() {
                current.appendPathComponent(component)
                let isLast = index == parts.count - root.count - 1
                guard AcceptanceArtifact.isOwned(current, in: base, directory: isLast ? directory : true) else { return false }
            }
        } else {
            return AcceptanceArtifact.isOwned(current, in: base, directory: directory)
        }
        return true
    }

    private static func validFile(_ path: URL, workspace: URL) -> Bool {
        owned(path, workspace: workspace, directory: false)
    }

    private static func children(_ dir: URL, workspace: URL) -> [URL]? {
        guard owned(dir, workspace: workspace, directory: true),
              let contents = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
              contents.count <= maxEntries else { return nil }
        return contents
    }

    private static func checksumMatches(_ original: URL, copy: URL, workspace: URL) -> Bool {
        let checksum = original.appendingPathExtension("sha256")
        guard validFile(checksum, workspace: workspace),
              let attrs = try? fm.attributesOfItem(atPath: checksum.path),
              let size = attrs[.size] as? NSNumber, size.uint64Value <= 4096,
              let handle = try? FileHandle(forReadingFrom: checksum) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4097), data.count == size.intValue,
              validFile(checksum, workspace: workspace),
              let line = String(data: data, encoding: .utf8) else { return false }
        let expected = line.trimmingCharacters(in: .newlines)
        guard expected.count == 66 + original.lastPathComponent.count,
              expected.hasSuffix("  " + original.lastPathComponent) else { return false }
        let digest = String(expected.prefix(64)).lowercased()
        guard digest.count == 64, digest.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let first = hash(original, workspace: workspace), first == digest,
              let second = hash(copy, workspace: workspace), second == first else { return false }
        return true
    }

    static func hash(_ file: URL, workspace: URL) -> String? {
        guard validFile(file, workspace: workspace),
              let attrs = try? fm.attributesOfItem(atPath: file.path),
              let size = attrs[.size] as? NSNumber, size.uint64Value <= maxBytes,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var read: UInt64 = 0
        do {
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                read += UInt64(data.count)
                guard read <= maxBytes else { return nil }
                hasher.update(data: data)
            }
        } catch { return nil }
        guard read == size.uint64Value, validFile(file, workspace: workspace),
              let after = try? fm.attributesOfItem(atPath: file.path),
              attrs[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber,
              attrs[.modificationDate] as? Date == after[.modificationDate] as? Date else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func equalApps(_ lhs: URL, _ rhs: URL, workspace: URL) -> Bool {
        guard lhs != rhs, lhs.pathExtension == "app", rhs.pathExtension == "app",
              owned(lhs.appendingPathComponent("Contents"), workspace: workspace, directory: true),
              owned(rhs.appendingPathComponent("Contents"), workspace: workspace, directory: true) else { return false }
        var remaining = maxEntries
        var bytes: UInt64 = 0
        func compare(_ a: URL, _ b: URL, depth: Int) -> Bool {
            guard depth <= maxDepth, remaining > 0 else { return false }
            remaining -= 1
            guard let aa = try? fm.attributesOfItem(atPath: a.path), let ba = try? fm.attributesOfItem(atPath: b.path),
                  let type = aa[.type] as? FileAttributeType, type == ba[.type] as? FileAttributeType,
                  let permissions = aa[.posixPermissions] as? NSNumber,
                  permissions == ba[.posixPermissions] as? NSNumber else { return false }
            if type == .typeDirectory {
                guard let ac = children(a, workspace: workspace), let bc = children(b, workspace: workspace),
                      ac.count == bc.count else { return false }
                let names = Set(ac.map(\.lastPathComponent))
                guard !names.contains(".git"), names == Set(bc.map(\.lastPathComponent)) else { return false }
                for name in names.sorted() {
                    guard compare(a.appendingPathComponent(name), b.appendingPathComponent(name), depth: depth + 1) else { return false }
                }
                return true
            }
            guard type == .typeRegular, validFile(a, workspace: workspace), validFile(b, workspace: workspace),
                  let asize = aa[.size] as? NSNumber, let bsize = ba[.size] as? NSNumber,
                  asize.uint64Value == bsize.uint64Value, asize.uint64Value <= maxBytes - bytes else { return false }
            bytes += asize.uint64Value
            guard let ah = hash(a, workspace: workspace), let bh = hash(b, workspace: workspace) else { return false }
            return ah == bh
        }
        return compare(lhs, rhs, depth: 0)
    }
}
