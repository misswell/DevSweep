import XCTest
@testable import DevSweep

final class SmartRuleTests: XCTestCase {
    private let fm = FileManager.default
    private let home = FileManager.default.temporaryDirectory.standardizedFileURL
        .appendingPathComponent("DevSweepSmart-\(UUID().uuidString)")

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: home.path) { try fm.removeItem(at: home) }
    }

    private func edge(_ version: String, beta: Bool = false, bundle: String? = nil) throws -> URL {
        let channel = beta ? "msedge-beta" : "msedge-stable"
        let app = beta ? "Microsoft Edge Beta.app" : "Microsoft Edge.app"
        let url = home.appendingPathComponent("Library/Application Support/Microsoft/EdgeUpdater/apps/\(channel)/\(version)/\(app)")
        try fm.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": bundle ?? (beta ? "com.microsoft.edgemac.Beta" : "com.microsoft.edgemac"),
                    "CFBundleShortVersionString": version]
        try PropertyListEncoder().encode(info).write(to: url.appendingPathComponent("Contents/Info.plist"))
        return url
    }

    private func archive(_ name: String) throws -> URL {
        let url = home.appendingPathComponent("Library/Caches/orca-updater/pending/" + name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: url)
        return url
    }

    func testEdgeChecksChannelBundleWhitelistVersionAndSymlinks() throws {
        let first = try edge("159.0.4402.55")
        let second = try edge("159.0.4402.72")
        let beta = try edge("160.0.4443.21", beta: true)
        _ = try edge("160.1.2.3", bundle: "other")
        _ = try edge("160.1.2.4-backup")
        let root = first.deletingLastPathComponent().deletingLastPathComponent()
        try fm.createSymbolicLink(at: root.appendingPathComponent("161.0.0.1"),
                                  withDestinationURL: first.deletingLastPathComponent())
        let rule = try XCTUnwrap(SmartRule.infer(first, home: home))
        XCTAssertNotEqual(rule, SmartRule.infer(beta, home: home))
        XCTAssertEqual(rule.members(home: home, whitelist: []).map(\.path), [first.path, second.path])
        XCTAssertEqual(rule.members(home: home, whitelist: [first.appendingPathComponent("Contents")]).map(\.path), [second.path])
        XCTAssertTrue(rule.members(home: home, whitelist: [root]).isEmpty)
        XCTAssertTrue(rule.members(home: home, whitelist: [second], excluding: [first.path]).isEmpty)
        XCTAssertNil(SmartRule.infer(home.appendingPathComponent("Downloads/1.2.3.4/Microsoft Edge.app"), home: home))
    }

    func testWechatOnlyKnownLeafAcrossValidProfiles() throws {
        let base = home.appendingPathComponent("Library/Application Support/微信开发者工具")
        for id in [String(repeating: "a", count: 32), String(repeating: "1", count: 32), "wrong"] {
            for leaf in ["WeappApplication", "WeappCompileCache", "Local Storage"] {
                try fm.createDirectory(at: base.appendingPathComponent("\(id)/WeappCache/\(leaf)"), withIntermediateDirectories: true)
            }
        }
        let profile = base.appendingPathComponent(String(repeating: "a", count: 32) + "/WeappCache")
        let rule = try XCTUnwrap(SmartRule.infer(profile.appendingPathComponent("WeappApplication"), home: home))
        let members = rule.members(home: home, whitelist: [])
        XCTAssertEqual(members.count, 2)
        XCTAssertTrue(members.allSatisfy { $0.path.hasSuffix("/WeappApplication") })
        XCTAssertNil(SmartRule.infer(profile.appendingPathComponent("Local Storage"), home: home))
    }

    func testArchiveExactModeAndFamilyIsolation() throws {
        let old = try archive("Orca-1.4.230-x86_64-mac.zip")
        let rule = try XCTUnwrap(SmartRule.infer(old, home: home))
        let fixed = QuickCleanEntry(path: old.path, displayName: "软件更新安装包", category: "应用缓存",
                                    dateAdded: Date(), targetKind: .updateArchive, exactPath: true)
        try fm.removeItem(at: old)
        let new = try archive("Orca-1.4.240-x86_64-mac.zip")
        XCTAssertEqual(QuickCleanInspector.resolveVersionedEntries([fixed]).entries, [fixed])
        _ = try archive("Orca-1.4.240-x86_32-mac.zip")
        _ = try archive("Orca-1.4.240-x86_64-mac.dmg")
        _ = try archive("Other-1.4.240-x86_64-mac.zip")
        XCTAssertEqual(rule.members(home: home, whitelist: []).map(\.path), [new.path])
        XCTAssertNil(SmartRule.infer(home.appendingPathComponent("Library/Application Support/Documents/Orca-1.4.240.zip"), home: home))
        let smart = fixed.upgraded(to: rule)
        XCTAssertTrue(QuickCleanInspector.executableItems(for: [smart]).isEmpty)
        XCTAssertTrue(QuickCleanPlan(entries: [smart], home: home, whitelist: [], displayed: [:]).items.isEmpty)
        let shown = [new.path: try XCTUnwrap(FileIdentity.capture(new))]
        let later = try archive("Orca-1.4.250-x86_64-mac.zip")
        XCTAssertEqual(QuickCleanPlan(entries: [smart], home: home, whitelist: [], displayed: shown).items.map(\.path.path), [new.path])
        XCTAssertEqual(QuickCleanPlan(entries: [smart], home: home, whitelist: []).items.count, 2)
        try fm.moveItem(at: new, to: new.appendingPathExtension("backup"))
        try fm.copyItem(at: later, to: new)
        XCTAssertTrue(QuickCleanPlan(entries: [smart], home: home, whitelist: [], displayed: shown).items.isEmpty)
    }

    @MainActor
    func testExplicitUpgradeMergesAndPersistsExclusionsAndEmptyRules() throws {
        let suite = "DevSweepSmart-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DevSweepStore(defaults: defaults, home: home)
        let urls = try [edge("1.0.0.1"), edge("1.0.0.2")]
        let items = urls.map { CacheItem(category: "应用缓存", name: "暂存的软件更新", path: $0, size: 10, risk: .review, kind: .trash) }
        XCTAssertEqual(store.addToQuickClean(items).added, 2)
        XCTAssertNil(store.quickCleanEntries.first?.smartRule)
        store.upgradeToSmart(try XCTUnwrap(store.quickCleanEntries.first))
        XCTAssertEqual(store.quickCleanEntries.count, 1)
        store.removeFromQuickClean(paths: [urls[0]])
        XCTAssertFalse(store.isQuickClean(items[0]))
        XCTAssertTrue(store.isQuickClean(items[1]))
        let restored = DevSweepStore(defaults: defaults, home: home)
        let entry = try XCTUnwrap(restored.quickCleanEntries.first)
        XCTAssertEqual(entry.exclusions, [urls[0].path])
        let snapshot = try XCTUnwrap(QuickCleanInspector.snapshots(for: [entry], home: home).first)
        XCTAssertEqual(snapshot.matches.map(\.entry.path), [urls[1].path])
        XCTAssertFalse(snapshot.canClean)
        restored.setExcluded(urls[0].path, excluded: false, for: entry)
        XCTAssertTrue(restored.isQuickClean(items[0]))
        for url in urls { try fm.removeItem(at: url) }
        let entries = restored.quickCleanEntries
        XCTAssertFalse(try XCTUnwrap(QuickCleanInspector.snapshots(for: entries, home: home).first).exists)
        let next = try edge("1.0.0.3")
        XCTAssertEqual(QuickCleanPlan(entries: entries, home: home, whitelist: []).items.map(\.path.path), [next.path])
        restored.removeFromQuickClean(try XCTUnwrap(entries.first))
        XCTAssertTrue(restored.quickCleanEntries.isEmpty)
    }

    @MainActor
    func testBatchOnlyExpandsApprovedFamiliesAndNeverCleansExcludedParent() throws {
        let suite = "DevSweepSmart-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DevSweepStore(defaults: defaults, home: home)
        let first = try edge("1.0.0.1")
        let second = try edge("1.0.0.2")
        let beta = try edge("1.0.0.1", beta: true)
        let items = [first, second, beta].map {
            CacheItem(category: "应用缓存", name: "暂存的软件更新", path: $0, size: 10, risk: .review, kind: .trash)
        }
        let rule = try XCTUnwrap(store.suggestedRule(for: items[0]))
        XCTAssertEqual(store.addToQuickClean(items, authorizedRules: [rule]).added, 2)
        let entry = try XCTUnwrap(store.quickCleanEntries.first { $0.smartRule != nil })
        XCTAssertEqual(store.quickCleanEntries.first { $0.smartRule == nil }?.path, beta.path)
        let parent = first.deletingLastPathComponent().deletingLastPathComponent()
        let broad = CacheItem(category: "应用缓存", name: "父目录", path: parent, size: 10, risk: .review, kind: .trash)
        XCTAssertEqual(store.addToQuickClean([broad]).added, 0)
        store.setExcluded(first.path, excluded: true, for: entry)
        let plan = QuickCleanPlan(entries: store.quickCleanEntries, home: home, whitelist: [beta])
        XCTAssertEqual(plan.items.map(\.path.path), [second.path])
        XCTAssertTrue(QuickCleanPlan(entries: [entry.upgraded(to: try XCTUnwrap(SmartRule.infer(beta, home: home)))],
                                     home: home, whitelist: []).items.isEmpty)
    }

    private final class Spy: TrashExecuting {
        var paths: [String] = []
        func trash(_ url: URL) throws { paths.append(url.path) }
    }

    func testFinalGuardRechecksActivityAndIdentityWithoutRealTrash() throws {
        let file = try archive("Orca-1.2.3.zip")
        let rule = try XCTUnwrap(SmartRule.infer(file, home: home))
        let entry = try XCTUnwrap(rule.members(home: home, whitelist: []).first).upgraded(to: rule)
        let plan = QuickCleanPlan(entries: [entry], home: home, whitelist: [])
        let context = DeletionContext(whitelistedPaths: [], projectRoots: [], home: home, allowedPaths: [file])
        let spy = Spy()
        func clean(_ processes: [String]?) -> CleanupReport {
            CacheCleaner.clean(plan.items, context: context, trashExecutor: spy, smartRules: plan.rulesByPath,
                               smartActivity: SmartActivity(snapshot: { processes }, dates: { _ in .distantPast }))
        }
        XCTAssertEqual(clean(nil).failures.count, 1)
        XCTAssertEqual(clean(["/Applications/Orca.app/Contents/MacOS/Orca"]).failures.count, 1)
        XCTAssertTrue(spy.paths.isEmpty)
        XCTAssertEqual(clean(["/usr/bin/other"]).removed.count, 1)
        try fm.moveItem(at: file, to: file.appendingPathExtension("old"))
        try Data().write(to: file)
        XCTAssertEqual(clean(["/usr/bin/other"]).failures.count, 1)
        XCTAssertEqual(spy.paths, [file.path])
    }
}
