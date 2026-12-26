import Foundation

/// A closed set of layouts. Never execute a template or a glob from preferences.
/// Derive the rule again from the original path before every enumeration.
struct SmartRule: Codable, Hashable, Identifiable {
    private enum Layout: Codable, Hashable {
        case edge(app: String, bundle: String)
        case wechat(leaf: String)
        case archive(prefix: String, suffix: String)
    }

    private let root: String
    private let layout: Layout

    var id: String { "smart:" + template }
    var title: String {
        switch layout {
        case .edge(let app, _): return String(app.dropLast(4)) + " · 软件更新缓存"
        case .wechat(let leaf): return "微信开发者工具 · " + leaf
        case .archive(let prefix, let suffix): return prefix + "{版本号}" + suffix
        }
    }

    var template: String {
        switch layout {
        case .edge(let app, _): return root + "/{版本号}/" + app
        case .wechat(let leaf): return root + "/{32 位标识}/WeappCache/" + leaf
        case .archive: return root + "/" + title
        }
    }

    fileprivate var kind: QuickCleanEntry.TargetKind {
        if case .archive = layout { return .updateArchive }
        return .directory
    }

    private static let edgeChannels = [
        "msedge-stable": ("Microsoft Edge.app", "com.microsoft.edgemac"),
        "msedge-beta": ("Microsoft Edge Beta.app", "com.microsoft.edgemac.Beta"),
        "msedge-dev": ("Microsoft Edge Dev.app", "com.microsoft.edgemac.Dev"),
        "msedge-canary": ("Microsoft Edge Canary.app", "com.microsoft.edgemac.Canary")
    ]

    static func infer(_ path: URL, home: URL) -> SmartRule? {
        let url = path.standardizedFileURL
        let support = home.appendingPathComponent("Library/Application Support").standardizedFileURL
        let parent = url.deletingLastPathComponent()
        let base = parent.deletingLastPathComponent()
        let leaf = url.lastPathComponent
        if base.deletingLastPathComponent().path == support.path + "/Microsoft/EdgeUpdater/apps",
           let (app, bundle) = edgeChannels[base.lastPathComponent], leaf == app,
           parent.lastPathComponent.range(of: #"\A[0-9]{1,6}(?:\.[0-9]{1,6}){3}\z"#, options: .regularExpression) != nil {
            return SmartRule(root: base.path, layout: .edge(app: app, bundle: bundle))
        }
        let profiles = support.path + "/微信开发者工具"
        if base.deletingLastPathComponent().path == profiles,
           base.lastPathComponent.range(of: #"\A[0-9a-fA-F]{32}\z"#, options: .regularExpression) != nil,
           parent.lastPathComponent == "WeappCache",
           ["WeappApplication", "WeappCompileCache", "requireCache"].contains(leaf) {
            return SmartRule(root: profiles, layout: .wechat(leaf: leaf))
        }

        // Only direct children of a named updater or its pending directory.
        // Require a delimited version. In particular x86_64 is part of the architecture.
        let updater = parent.lastPathComponent == "pending" ? base : parent
        guard [home.standardizedFileURL.path + "/Library/Caches", support.path].contains(updater.deletingLastPathComponent().path),
              updater.lastPathComponent.range(of: #"\A[\p{L}0-9][\p{L}0-9 ._-]*-updater\z"#, options: [.regularExpression, .caseInsensitive]) != nil,
              ["zip", "dmg", "pkg", "mar", "tar", "gz", "bz2", "xz"].contains(url.pathExtension.lowercased()),
              CacheScanner.softwareUpdateResidueName(for: url, isDirectory: false) != nil,
              let version = leaf.range(of: #"(?<=[ _-])v?[0-9]+(?:\.[0-9]+){1,5}(?=[ _-]|\.[a-zA-Z])"#, options: .regularExpression)
        else { return nil }
        let prefix = String(leaf[..<version.lowerBound]) + (leaf[version].first == "v" ? "v" : "")
        guard prefix.contains(where: \.isLetter) else { return nil }
        return SmartRule(root: parent.path, layout: .archive(prefix: prefix, suffix: String(leaf[version.upperBound...])))
    }

    func accepts(_ url: URL, home: URL) -> Bool {
        Self.infer(url, home: home) == self
    }

    // A second authorization for the parent would also delete excluded versions.
    // Keep other cache leaves in the same profile independently selectable.
    func conflictsWithFixedPath(_ url: URL) -> Bool {
        let folder = URL(fileURLWithPath: root)
        let path = PathWhitelist.protectionKey(url)
        let base = PathWhitelist.protectionKey(folder)
        if base == path || base.hasPrefix(path + "/") { return true }
        guard path.hasPrefix(base + "/") else { return false }
        let components = url.standardizedFileURL.pathComponents.dropFirst(folder.pathComponents.count)
        switch layout {
        case .edge(let app, _):
            return components.count == 1 || components.dropFirst().first?.lowercased() == app.lowercased()
        case .wechat(let leaf):
            let tail = components.dropFirst().map { $0.lowercased() }
            return tail.isEmpty || (tail.first == "weappcache" && (tail.count == 1 || tail[1] == leaf.lowercased()))
        case .archive:
            return false
        }
    }

    func validates(_ url: URL, home: URL, whitelist: [URL]) -> Bool {
        guard accepts(url, home: home),
              !PathWhitelist.overlaps(url, protectedPaths: whitelist),
              FileIdentity.capture(url)?.kind == (kind == .directory ? .directory : .regular),
              (try? DeletionValidator.validateQuickCleanRegistration(path: url, allowRegularFile: kind == .updateArchive)) != nil
        else { return false }
        if case .edge(_, let bundle) = layout {
            let plist = url.appendingPathComponent("Contents/Info.plist").standardizedFileURL
            guard plist.resolvingSymlinksInPath().path == plist.path,
                  FileIdentity.capture(plist)?.kind == .regular,
                  let data = try? Data(contentsOf: plist),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  info["CFBundleIdentifier"] as? String == bundle,
                  info["CFBundleShortVersionString"] as? String == url.deletingLastPathComponent().lastPathComponent
            else { return false }
        }
        return true
    }

    func members(home: URL, whitelist: [URL], excluding: [String] = []) -> [QuickCleanEntry] {
        let directory = URL(fileURLWithPath: root)
        guard directory.resolvingSymlinksInPath().path == root,
              !PathWhitelist.contains(directory, in: whitelist),
              let children = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        let excluded = Set(excluding.map { PathWhitelist.protectionKey(URL(fileURLWithPath: $0)) })
        return children.compactMap { child -> QuickCleanEntry? in
            let url: URL
            let child = child.standardizedFileURL
            switch layout {
            case .edge(let app, _): url = child.appendingPathComponent(app)
            case .wechat(let leaf): url = child.appendingPathComponent("WeappCache/" + leaf)
            case .archive: url = child
            }
            guard !excluded.contains(PathWhitelist.protectionKey(url)), validates(url, home: home, whitelist: whitelist) else { return nil }
            return QuickCleanEntry(path: url.path, displayName: title, category: "应用缓存",
                                   dateAdded: .distantPast, targetKind: kind, exactPath: true)
        }.sorted { $0.path < $1.path }
    }

    func preview(home: URL, whitelist: [URL], excluding: [String] = [],
                 isCancelled: () -> Bool = { false }) -> [QuickCleanSnapshot] {
        let candidates = members(home: home, whitelist: whitelist, excluding: excluding)
        return QuickCleanInspector.snapshots(for: candidates, home: home, isCancelled: isCancelled).map { snapshot in
            var result = snapshot
            result.protection = SmartActivity().protection(for: URL(fileURLWithPath: snapshot.entry.path))
            return result
        }
    }
}

extension QuickCleanEntry {
    func proposedRule(home: URL) -> SmartRule? {
        guard category == "应用缓存", isAutomatic, !isCargoBuildFile,
              let rule = SmartRule.infer(URL(fileURLWithPath: path), home: home),
              rule.kind == (targetKind ?? .directory) else { return nil }
        return rule
    }

    func upgraded(to rule: SmartRule) -> QuickCleanEntry {
        QuickCleanEntry(path: path, displayName: rule.title, category: category,
                        dateAdded: dateAdded, targetKind: targetKind, smartRule: rule)
    }
}

/// The original path of a rule is evidence, never an executable fallback.
/// Interactive cleaning is further restricted to the exact objects shown in the list.
struct QuickCleanPlan {
    let items: [CacheItem]
    let rulesByPath: [String: SmartRule]

    init(entries: [QuickCleanEntry], home: URL, whitelist: [URL], displayed: [String: FileIdentity]? = nil) {
        let families = Set(entries.compactMap(\.smartRule))
        var concrete = entries.filter { entry in
            guard entry.smartRule == nil else { return false }
            let url = URL(fileURLWithPath: entry.path)
            guard !PathWhitelist.overlaps(url, protectedPaths: whitelist) else { return false }
            return !families.contains { $0.accepts(url, home: home) || $0.conflictsWithFixedPath(url) }
        }
        var rules: [String: SmartRule] = [:]
        for entry in entries {
            guard let rule = entry.smartRule, entry.proposedRule(home: home) == rule else { continue }
            for member in rule.members(home: home, whitelist: whitelist, excluding: entry.exclusions ?? []) {
                rules[member.path] = rule
                concrete.append(member)
            }
        }
        let dynamicPaths = Set(rules.keys)
        for fixed in concrete where !dynamicPaths.contains(fixed.path) {
            if let rule = fixed.proposedRule(home: home) { rules[fixed.path] = rule }
        }
        items = QuickCleanInspector.executableItems(for: QuickCleanRegistry.normalized(concrete), home: home).filter { item in
            guard dynamicPaths.contains(item.path.path), let displayed else { return true }
            guard let expected = displayed[item.path.path] else { return false }
            return expected == item.expectedFileIdentity
        }
        rulesByPath = rules
    }
}
