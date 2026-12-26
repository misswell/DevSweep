import CryptoKit
import Foundation
import XCTest
@testable import DevSweep

final class AcceptanceCleanupTests: XCTestCase {
    private let fm = FileManager.default
    private let data = Data(repeating: 0xa5, count: 1_100_000)

    private func makeWorkspace(in root: URL) throws -> URL {
        let workspace = root.appendingPathComponent("demo-accept." + UUID().uuidString.prefix(8), isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        for dir in ["upstream/.git", "release1/dmg-stage", "release1/public-verify", "release1/remote-verify"] {
            try fm.createDirectory(at: workspace.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        for parent in ["release1", "release1/public-verify", "release1/remote-verify"] {
            try data.write(to: workspace.appendingPathComponent(parent + "/demo.dmg"))
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try Data((digest + "  demo.dmg\n").utf8).write(to: workspace.appendingPathComponent("release1/demo.dmg.sha256"))
        try data.write(to: workspace.appendingPathComponent("upstream/source.go"))
        return workspace.standardizedFileURL
    }

    func testOnlyVerifiedChildrenAreSelectableAndBusyEntriesAreSkippedIndependently() throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let workspace = try makeWorkspace(in: root)
        var collector = ScanCollector()
        let items = CacheScanner.temporaryWorkspaceItems(at: root, collector: &collector, progress: { _ in })
        let parent = try XCTUnwrap(items.first { $0.kind == .temporaryWorkspace })
        XCTAssertEqual(parent.risk, .manual)
        XCTAssertNil(QuickCleanInspector.registrationKind(for: parent))
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items.reduce(0) { $0 + $1.size }, StorageMeasurementService.measure(workspace).allocatedBytes)
        let targets = items.filter { $0.kind == .acceptanceArtifact }
        XCTAssertEqual(targets.count, 2)
        XCTAssertTrue(targets.allSatisfy { !$0.isSelected && $0.risk == .review && CleanupSelection.isBatchSelectable($0) })
        let busy = try XCTUnwrap(targets.first { $0.path.path.contains("public-verify") })
        let idle = try XCTUnwrap(targets.first { $0.id != busy.id })
        let trash = RecordingTrash()
        func clean(_ runner: ActivityRunner, whitelist: [URL] = []) -> CleanupReport {
            CacheCleaner.clean([busy, idle],
                context: DeletionContext(whitelistedPaths: whitelist, projectRoots: [], allowedPaths: targets.map(\.path)),
                trashExecutor: trash, temporaryWorkspaceRoot: root, temporaryWorkspaceProcessRunner: runner)
        }
        let unknown = clean(ActivityRunner(open: nil))
        XCTAssertEqual(unknown.skipped.count, 2)
        XCTAssertTrue(unknown.failures.isEmpty)
        XCTAssertTrue(trash.paths.isEmpty)
        let mounted = clean(ActivityRunner(mounted: [busy.path.path]), whitelist: [idle.path])
        XCTAssertEqual(mounted.skipped.map { $0.0.id }, [busy.id])
        XCTAssertEqual(mounted.failures.map { $0.0.id }, [idle.id])
        XCTAssertTrue(trash.paths.isEmpty)
        let mixed = clean(ActivityRunner(open: busy.path.path))
        XCTAssertEqual(mixed.skipped.map { $0.0.id }, [busy.id])
        XCTAssertEqual(mixed.removed.map(\.id), [idle.id])
        XCTAssertEqual(trash.paths.map(\.path), [idle.path.path])
        try fm.removeItem(at: workspace.appendingPathComponent("release1/demo.dmg"))
        XCTAssertEqual(clean(ActivityRunner()).failures.count, 2)
        XCTAssertEqual(trash.paths.count, 1)
    }

    @MainActor
    func testQuickCleanRetainsOnlyExactChildAndRevalidatesAfterRestart() throws {
        let workspace = try makeWorkspace(in: TemporaryWorkspace.systemRoot)
        defer { try? fm.removeItem(at: workspace) }
        let artifact = try XCTUnwrap(AcceptanceArtifact.discover(in: workspace).first)
        var item = CacheItem(category: "测试产物", name: "副本", path: artifact.path, size: Int64(data.count),
                             risk: .review, kind: .acceptanceArtifact, identifier: artifact.kind.rawValue)
        item.acceptanceArtifact = artifact
        let suite = "DevSweepAcceptance-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DevSweepStore(defaults: defaults)
        XCTAssertEqual(store.addToQuickClean([item]).added, 1)
        let restarted = DevSweepStore(defaults: defaults)
        let entry = try XCTUnwrap(restarted.quickCleanEntries.first)
        XCTAssertEqual(entry.acceptanceKind, .duplicateDMG)
        XCTAssertTrue(entry.allowsRegularFile)
        func plan(_ entry: QuickCleanEntry) -> [CacheItem] {
            QuickCleanPlan(entries: [entry], home: fm.homeDirectoryForCurrentUser, whitelist: []).items
        }
        XCTAssertEqual(plan(entry).map(\.kind), [.acceptanceArtifact])
        var invalid = entry
        invalid.identifier = AcceptanceArtifact.Kind.goBinary.rawValue
        XCTAssertTrue(plan(invalid).isEmpty)
        let ordinary = QuickCleanEntry(path: workspace.path, displayName: "目录", category: item.category,
                                       dateAdded: Date(), targetKind: .directory)
        XCTAssertTrue(plan(ordinary).isEmpty)
        let planned = try XCTUnwrap(plan(entry).first)
        let trash = RecordingTrash()
        func run() -> CleanupReport {
            CacheCleaner.clean([planned], context: DeletionContext(whitelistedPaths: [], projectRoots: [],
                allowedPaths: [item.path]), trashExecutor: trash, temporaryWorkspaceProcessRunner: ActivityRunner())
        }
        XCTAssertEqual(run().removed.count, 1)
        XCTAssertEqual(trash.paths.map(\.path), [item.path.path])
        trash.paths.removeAll()
        try fm.moveItem(at: item.path, to: workspace.appendingPathComponent("old"))
        try data.write(to: item.path)
        XCTAssertEqual(run().failures.count, 1)
        XCTAssertTrue(trash.paths.isEmpty)
        XCTAssertEqual(plan(entry).count, 1)
        try Data("changed".utf8).write(to: item.path)
        XCTAssertTrue(plan(entry).isEmpty)
        try data.write(to: item.path)
        try Data("gitdir: elsewhere".utf8).write(to: item.path.deletingLastPathComponent().appendingPathComponent(".git"))
        XCTAssertTrue(plan(entry).isEmpty)
    }

    func testGoActivityAndUnknownStateBlockCacheOnly() {
        let root = URL(fileURLWithPath: "/private/tmp/demo-accept.abc123")
        let cache = AcceptanceArtifact(path: root.appendingPathComponent("go-cache"), kind: .goCache, original: nil)
        let binary = AcceptanceArtifact(path: root.appendingPathComponent("debug1/x.test"), kind: .goBinary, original: nil)
        let busy = AcceptanceActivity(runner: ActivityRunner(open: "/tmp/demo-accept.abc123/full.log"))
        XCTAssertEqual(busy.protection(for: cache, in: root), .inUse)
        XCTAssertNil(busy.protection(for: binary, in: root))
        XCTAssertEqual(AcceptanceActivity(runner: ActivityRunner(command: "/usr/bin/go")).protection(for: cache, in: root), .inUse)
        XCTAssertEqual(AcceptanceActivity(runner: ActivityRunner(open: nil)).protection(for: cache, in: root), .activityUnavailable)
        XCTAssertNil(AcceptanceActivity(runner: ActivityRunner()).protection(for: cache, in: root))
    }

    // Optional read-only inspection. It never calls CacheCleaner or changes the supplied workspace.
    func testReadOnlyAcceptanceInventoryWhenRequested() throws {
        guard let path = ProcessInfo.processInfo.environment["DEVSWEEP_INSPECT_ACCEPTANCE"] else { return }
        let workspace = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        XCTAssertEqual(AcceptanceArtifact.workspace(for: workspace)?.path, workspace.path)
        let artifacts = AcceptanceArtifact.discover(in: workspace)
        let activity = AcceptanceActivity()
        for artifact in artifacts {
            let state = activity.protection(for: artifact, in: workspace) == nil ? "idle" : "protected"
            print("Inventory", artifact.kind.rawValue, artifact.path.path.dropFirst(workspace.path.count), state)
            XCTAssertNotNil(AcceptanceArtifact.match(artifact.path, identifier: artifact.kind.rawValue))
        }
        XCTAssertFalse(artifacts.isEmpty)
    }
}

private struct ActivityRunner: ProcessRunning {
    var open: String? = "/System"
    var mounted: [String] = []
    var command = "/sbin/launchd"
    func run(executable: URL, arguments: [String], environment: [String: String]?, timeout: TimeInterval) -> ProcessResult? {
        guard let open else { return nil }
        let output: Data
        switch executable.lastPathComponent {
        case "lsof": output = Data("p123\0n\(open)\0\n".utf8)
        case "ps": output = Data(command.utf8)
        case "hdiutil":
            guard let plist = try? PropertyListSerialization.data(
                fromPropertyList: ["images": mounted.map { ["image-path": $0] }], format: .xml, options: 0
            ) else { return nil }
            output = plist
        default: return nil
        }
        return ProcessResult(status: 0, stdout: output, stderr: Data(), timedOut: false)
    }
}

private final class RecordingTrash: TrashExecuting {
    var paths: [URL] = []
    func trash(_ url: URL) throws { paths.append(url) }
}
