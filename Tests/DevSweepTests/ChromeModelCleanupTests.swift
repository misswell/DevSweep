import Foundation
import XCTest
@testable import DevSweep

final class ChromeModelCleanupTests: XCTestCase {
    private let fm = FileManager.default

    private final class TrashSpy: TrashExecuting {
        let destination: URL?
        private(set) var paths: [URL] = []

        init(destination: URL? = nil) { self.destination = destination }

        func trash(_ url: URL) throws {
            paths.append(url.standardizedFileURL)
            if let destination {
                try FileManager.default.moveItem(at: url, to: destination)
            }
        }
    }

    private enum IdleError: Error { case busy }

    private func withModel(_ body: (URL, ChromeModelInventory.Version) throws -> Void) throws {
        let home = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ChromeModelCleanup-\(UUID())", isDirectory: true)
            .resolvingSymlinksInPath()
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let directory = ChromeModelInventory.root(home: home).appendingPathComponent("2025.8.8.0", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4096).write(to: directory.appendingPathComponent("weights.bin"))
        try Data("{\"version\":\"2025.8.8.0\"}".utf8).write(to: directory.appendingPathComponent("manifest.json"))
        let inventory = ChromeModelInventory.scan(home: home)
        XCTAssertNil(inventory.warning)
        let version = try XCTUnwrap(inventory.versions.first)
        XCTAssertEqual(inventory.versions.count, 1)
        try body(home, version)
    }

    private func context(home: URL, version: ChromeModelInventory.Version, whitelist: [URL] = []) -> DeletionContext {
        DeletionContext(whitelistedPaths: whitelist, projectRoots: [], home: home, allowedPaths: [version.path])
    }

    func testItemIsNotSelectedBatchSelectableOrQuickCleanEligible() throws {
        try withModel { home, version in
            var item = version.item
            XCTAssertFalse(item.isSelected)
            XCTAssertFalse(CleanupSelection.isBatchSelectable(item))
            item.isSelected = true
            XCTAssertTrue(CleanupSelection.selectedItems(from: [item]).isEmpty)
            XCTAssertNil(QuickCleanInspector.registrationKind(for: item, home: home))
        }
    }

    func testOrdinaryTrashAndTrashContentsCannotCleanModel() throws {
        try withModel { home, version in
            for kind in [CleanupKind.trash, .trashContents] {
                let item = CacheItem(category: "test", name: "model", path: version.path,
                                     size: version.bytes, risk: .safe, kind: kind,
                                     expectedFileIdentity: version.identity, isSelected: true)
                let executor = TrashSpy()
                let report = CacheCleaner.clean([item], context: context(home: home, version: version),
                                                trashExecutor: executor)
                XCTAssertTrue(report.removed.isEmpty, "\(kind)")
                XCTAssertEqual(report.failures.count, 1, "\(kind)")
                XCTAssertTrue(executor.paths.isEmpty, "\(kind)")
                XCTAssertTrue(fm.fileExists(atPath: version.path.path))
            }
        }
    }

    func testExplicitTrashMovesOnlyExactVersion() throws {
        try withModel { home, version in
            let destination = home.appendingPathComponent("moved-model")
            let executor = TrashSpy(destination: destination)
            var idleChecks = 0
            try ChromeModelCleanup.trash(version, context: context(home: home, version: version), executor: executor) {
                idleChecks += 1
            }
            XCTAssertGreaterThan(idleChecks, 0)
            XCTAssertEqual(executor.paths, [version.path.standardizedFileURL])
            XCTAssertFalse(fm.fileExists(atPath: version.path.path))
            XCTAssertTrue(fm.fileExists(atPath: destination.appendingPathComponent("weights.bin").path))
        }
    }

    func testTrashMustVerifyDirectoryDisappeared() throws {
        try withModel { home, version in
            let executor = TrashSpy()
            XCTAssertThrowsError(try ChromeModelCleanup.trash(
                version, context: context(home: home, version: version), executor: executor, checkIdle: {}
            ))
            XCTAssertEqual(executor.paths, [version.path.standardizedFileURL])
            XCTAssertTrue(fm.fileExists(atPath: version.path.path))
        }
    }

    func testWhitelistedChildPreventsTrash() throws {
        try withModel { home, version in
            let executor = TrashSpy()
            let protected = version.path.appendingPathComponent("weights.bin")
            XCTAssertThrowsError(try ChromeModelCleanup.trash(
                version, context: context(home: home, version: version, whitelist: [protected]),
                executor: executor, checkIdle: {}
            ))
            XCTAssertTrue(executor.paths.isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: protected.path))
        }
    }

    func testReplacedDirectoryIdentityPreventsTrash() throws {
        try withModel { home, version in
            let original = home.appendingPathComponent("original-model")
            try fm.moveItem(at: version.path, to: original)
            try fm.copyItem(at: original, to: version.path)
            XCTAssertNotEqual(FileIdentity.capture(version.path), version.identity)
            let executor = TrashSpy()
            XCTAssertThrowsError(try ChromeModelCleanup.trash(
                version, context: context(home: home, version: version), executor: executor, checkIdle: {}
            ))
            XCTAssertTrue(executor.paths.isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: version.path.path))
            XCTAssertTrue(fm.fileExists(atPath: original.path))
        }
    }

    func testUnknownFileAddedAfterScanPreventsTrash() throws {
        try withModel { home, version in
            let unknown = version.path.appendingPathComponent("unknown.bin")
            try Data([1]).write(to: unknown)
            let executor = TrashSpy()
            XCTAssertThrowsError(try ChromeModelCleanup.trash(
                version, context: context(home: home, version: version), executor: executor, checkIdle: {}
            ))
            XCTAssertTrue(executor.paths.isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: unknown.path))
        }
    }

    func testBusyCheckPreventsTrash() throws {
        try withModel { home, version in
            let executor = TrashSpy()
            XCTAssertThrowsError(try ChromeModelCleanup.trash(
                version, context: context(home: home, version: version), executor: executor,
                checkIdle: { throw IdleError.busy }
            ))
            XCTAssertTrue(executor.paths.isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: version.path.path))
        }
    }

    func testProcessValidationFailsClosed() throws {
        XCTAssertNoThrow(try ChromeModelCleanup.validateProcesses("  1 /sbin/launchd\n"))
        for output in ["", "   \n", "garbage", "abc /sbin/launchd", "1", "1 /sbin/launchd\ninvalid\n",
                       "1 /sbin/launchd\n42 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome\n"] {
            XCTAssertThrowsError(try ChromeModelCleanup.validateProcesses(output), "\(output)")
        }
    }
}
