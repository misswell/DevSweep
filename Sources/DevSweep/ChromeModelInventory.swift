import Darwin
import Foundation

struct ChromeModelInventory: Equatable, Sendable {
    struct Version: Equatable, Sendable {
        let path: URL
        let identity: FileIdentity
        let bytes: Int64
        fileprivate let snapshot: Snapshot
    }

    let versions: [Version]
    let warning: String?
    let inaccessible: Bool
    var bytes: Int64 { versions.reduce(0) { $0.addingReportingOverflow($1.bytes).overflow ? Int64.max : $0 + $1.bytes } }

    static func root(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Google/Chrome/OptGuideOnDeviceModel", isDirectory: true)
    }

    static func manifestRoot(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Google/Chrome/OptGuideManifestModel", isDirectory: true)
    }

    static func isVersionPath(_ path: URL, home: URL) -> Bool {
        guard path.isFileURL, home.isFileURL,
              !path.pathComponents.contains(".."), !path.pathComponents.contains(".") else { return false }
        let parts = path.standardizedFileURL.pathComponents
        let old = root(home: home).standardizedFileURL.pathComponents
        let manifest = manifestRoot(home: home).standardizedFileURL.pathComponents
        if parts.count == old.count + 1, Array(parts.prefix(old.count)) == old {
            return isVersion(parts[old.count])
        }
        if parts.count == manifest.count + 2, Array(parts.prefix(manifest.count)) == manifest {
            return isComponentID(parts[manifest.count]) && isVersion(parts[manifest.count + 1])
        }
        return false
    }

    static func scan(home: URL) -> Self {
        var versions: [Version] = []
        var hasWarning = false
        var inaccessible = false
        for (rootURL, hasComponents) in [(root(home: home), false), (manifestRoot(home: home), true)] {
            var current = home.standardizedFileURL
            var accessible = true
            for component in ["Library", "Application Support", "Google", "Chrome", rootURL.lastPathComponent] {
                current.appendPathComponent(component, isDirectory: true)
                var info = stat()
                if lstat(current.path, &info) != 0 {
                    if errno != ENOENT { inaccessible = true }
                    accessible = false
                    break
                }
                guard DependencyFile.hasUnredirectedPath(current), reliableIdentity(current, kind: .directory) != nil else {
                    hasWarning = true
                    accessible = false
                    break
                }
            }
            guard accessible else { continue }
            let rootURL = rootURL.standardizedFileURL
            guard let rootIdentity = reliableIdentity(rootURL, kind: .directory),
                  let children = try? FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) else {
                inaccessible = true
                continue
            }
            var groups: [(URL, FileIdentity, [URL])] = []
            if hasComponents {
                for component in children {
                    guard isComponentID(component.lastPathComponent), DependencyFile.hasUnredirectedPath(component),
                          let identity = reliableIdentity(component, kind: .directory),
                          let entries = try? FileManager.default.contentsOfDirectory(at: component, includingPropertiesForKeys: nil) else {
                        hasWarning = true
                        continue
                    }
                    groups.append((component, identity, entries))
                }
            } else {
                groups.append((rootURL, rootIdentity, children))
            }
            for (parent, parentIdentity, entries) in groups {
                for child in entries {
                    let name = child.lastPathComponent
                    guard isVersionPath(child, home: home), let before = snapshot(child, version: name) else {
                        hasWarning = true
                        continue
                    }
                    let measurement = StorageMeasurementService.measureByEnumeration(child)
                    guard measurement.isComplete, measurement.allocatedBytes >= 0,
                          let after = snapshot(child, version: name), before == after,
                          DependencyFile.hasUnredirectedPath(parent),
                          reliableIdentity(parent, kind: .directory) == parentIdentity,
                          reliableIdentity(rootURL, kind: .directory) == rootIdentity else {
                        hasWarning = true
                        continue
                    }
                    versions.append(Version(path: child.standardizedFileURL, identity: before.identity,
                                            bytes: measurement.allocatedBytes, snapshot: before))
                }
            }
        }
        versions.sort {
            let lhs = $0.path.lastPathComponent, rhs = $1.path.lastPathComponent
            return lhs == rhs ? $0.path.path < $1.path.path : versionLess(lhs, rhs)
        }
        let warning = inaccessible ? "无法读取一个或多个 Chrome 模型目录"
            : (hasWarning ? "部分模型内容无法识别或读取，已跳过" : nil)
        return Self(versions: versions, warning: warning, inaccessible: inaccessible)
    }

    fileprivate struct Stamp: Equatable, Sendable {
        let identity: FileIdentity
        let size: UInt64
        let modified: Date
    }
    fileprivate struct Snapshot: Equatable, Sendable {
        let identity: FileIdentity
        let entries: [String: Stamp]
    }

    private static let files: Set<String> = [
        "weights.bin", "adaptation_weights.bin", "manifest.json", "on_device_model_execution_config.pb", "cache.bin",
        "encoder_cache.bin", "adapter_cache.bin", "program_cache.bin",
        "mtp_drafter_cache.bin", "mtp_drafter_program_cache.bin"
    ]
    private static let metadataFiles: Set<String> = ["verified_contents.json", "computed_hashes.json"]

    private static func snapshot(_ directory: URL, version: String) -> Snapshot? {
        guard DependencyFile.hasUnredirectedPath(directory),
              let identity = reliableIdentity(directory, kind: .directory),
              let children = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return nil }
        var entries: [String: Stamp] = [:]
        for child in children {
            let name = child.lastPathComponent
            if name == "_metadata" {
                guard let directoryStamp = stamp(child, kind: .directory),
                      let nested = try? FileManager.default.contentsOfDirectory(at: child, includingPropertiesForKeys: nil) else { return nil }
                entries[name] = directoryStamp
                for file in nested {
                    guard metadataFiles.contains(file.lastPathComponent), let value = stamp(file, kind: .regular) else { return nil }
                    entries["_metadata/" + file.lastPathComponent] = value
                }
            } else {
                guard files.contains(name), let value = stamp(child, kind: .regular) else { return nil }
                entries[name] = value
            }
        }
        guard (entries["weights.bin"]?.size ?? 0) > 0 || (entries["adaptation_weights.bin"]?.size ?? 0) > 0 else { return nil }
        guard let manifest = entries["manifest.json"], manifest.size > 0,
              let data = DependencyFile.readSmallFile(directory.appendingPathComponent("manifest.json"), limit: 1_048_576),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let manifestVersion = object["version"] as? String, manifestVersion == version else { return nil }
        return Snapshot(identity: identity, entries: entries)
    }

    private static func reliableIdentity(_ url: URL, kind: FileIdentity.Kind) -> FileIdentity? {
        guard let identity = FileIdentity.capture(url), identity.kind == kind,
              identity.device != 0, identity.inode != 0 else { return nil }
        return identity
    }

    private static func stamp(_ url: URL, kind: FileIdentity.Kind) -> Stamp? {
        guard DependencyFile.hasUnredirectedPath(url), let identity = reliableIdentity(url, kind: kind),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return Stamp(identity: identity, size: size, modified: modified)
    }

    private static func isVersion(_ name: String) -> Bool {
        name.range(of: #"\A[0-9]+(?:\.[0-9]+)+\z"#, options: .regularExpression) != nil
    }

    private static func isComponentID(_ name: String) -> Bool {
        name.range(of: #"\A[0-9a-fA-F]{64}\z"#, options: .regularExpression) != nil
    }

    private static func versionLess(_ left: String, _ right: String) -> Bool {
        let lhs = left.split(separator: "."), rhs = right.split(separator: ".")
        for (a, b) in zip(lhs, rhs) {
            let x = a.drop(while: { $0 == "0" }), y = b.drop(while: { $0 == "0" })
            if x.count != y.count { return x.count < y.count }
            if x != y { return x.lexicographicallyPrecedes(y) }
        }
        if lhs.count != rhs.count { return lhs.count < rhs.count }
        return left < right
    }
}
