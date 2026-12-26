import Foundation
import XCTest
@testable import DevSweep

final class ChromeModelInventoryTests: XCTestCase {
    private let fm = FileManager.default

    private func withHome(_ body: (URL) throws -> Void) throws {
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        try body(home)
    }

    @discardableResult
    private func makeVersion(_ name: String, home: URL, manifestVersion: String? = nil,
                             parent: URL? = nil, weights: String = "weights.bin") throws -> URL {
        let dir = (parent ?? ChromeModelInventory.root(home: home)).appendingPathComponent(name)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 42, count: 8192).write(to: dir.appendingPathComponent(weights))
        let manifest = try JSONSerialization.data(withJSONObject: ["version": manifestVersion ?? name])
        try manifest.write(to: dir.appendingPathComponent("manifest.json"))
        return dir
    }

    func testMissingDirectoryIsEmpty() throws {
        try withHome { home in
            let inventory = ChromeModelInventory.scan(home: home)
            XCTAssertEqual(inventory.versions, [])
            XCTAssertEqual(inventory.bytes, 0)
            XCTAssertNil(inventory.warning)
        }
    }

    func testKnownFilesAndNumericVersionOrdering() throws {
        try withHome { home in
            let later = try makeVersion("2025.8.10.0", home: home)
            _ = try makeVersion("2025.8.8.0", home: home)
            for name in ["on_device_model_execution_config.pb", "cache.bin", "encoder_cache.bin",
                         "adapter_cache.bin", "program_cache.bin", "mtp_drafter_cache.bin", "mtp_drafter_program_cache.bin"] {
                try Data([1]).write(to: later.appendingPathComponent(name))
            }
            let metadata = later.appendingPathComponent("_metadata")
            try fm.createDirectory(at: metadata, withIntermediateDirectories: false)
            for name in ["verified_contents.json", "computed_hashes.json"] {
                try Data([1]).write(to: metadata.appendingPathComponent(name))
            }
            let inventory = ChromeModelInventory.scan(home: home)
            XCTAssertEqual(inventory.versions.map { $0.path.lastPathComponent }, ["2025.8.8.0", "2025.8.10.0"])
            XCTAssertNil(inventory.warning)
            XCTAssertGreaterThan(inventory.bytes, 0)
            XCTAssertEqual(inventory.bytes, inventory.versions.reduce(0) { $0 + $1.bytes })
            XCTAssertEqual(inventory.versions.last?.identity, FileIdentity.capture(later))
            XCTAssertEqual(inventory.versions.last?.bytes, StorageMeasurementService.measureByEnumeration(later).allocatedBytes)
        }
    }

    func testUnknownContentSkipsOnlyAffectedVersion() throws {
        try withHome { home in
            let bad = try makeVersion("1.0", home: home)
            _ = try makeVersion("2.0", home: home)
            try Data([1]).write(to: bad.appendingPathComponent("unknown.bin"))
            let inventory = ChromeModelInventory.scan(home: home)
            XCTAssertEqual(inventory.versions.map { $0.path.lastPathComponent }, ["2.0"])
            XCTAssertNotNil(inventory.warning)
        }
    }

    func testUnknownMetadataAndNestedDirectoriesAreRejected() throws {
        try withHome { home in
            let first = try makeVersion("1.0", home: home)
            let metadata = first.appendingPathComponent("_metadata")
            try fm.createDirectory(at: metadata, withIntermediateDirectories: false)
            try Data([1]).write(to: metadata.appendingPathComponent("unknown.json"))
            let second = try makeVersion("2.0", home: home)
            try fm.createDirectory(at: second.appendingPathComponent("cache.bin"), withIntermediateDirectories: false)
            let inventory = ChromeModelInventory.scan(home: home)
            XCTAssertTrue(inventory.versions.isEmpty)
            XCTAssertNotNil(inventory.warning)
        }
    }

    func testMissingEmptyAndInvalidFilesAreRejected() throws {
        try withHome { home in
            let missing = try makeVersion("1.0", home: home)
            try fm.removeItem(at: missing.appendingPathComponent("manifest.json"))
            let empty = try makeVersion("2.0", home: home)
            try Data().write(to: empty.appendingPathComponent("weights.bin"))
            _ = try makeVersion("3.0", home: home, manifestVersion: "3.1")
            let malformed = try makeVersion("4.0", home: home)
            try Data("not json".utf8).write(to: malformed.appendingPathComponent("manifest.json"))
            let inventory = ChromeModelInventory.scan(home: home)
            XCTAssertTrue(inventory.versions.isEmpty)
            XCTAssertNotNil(inventory.warning)
        }
    }

    func testSymlinksAndNonVersionEntriesAreRejected() throws {
        try withHome { home in
            let target = try makeVersion("1.0", home: home)
            let root = ChromeModelInventory.root(home: home)
            try fm.createSymbolicLink(at: root.appendingPathComponent("2.0"), withDestinationURL: target)
            let third = try makeVersion("3.0", home: home)
            try fm.removeItem(at: third.appendingPathComponent("weights.bin"))
            try fm.createSymbolicLink(at: third.appendingPathComponent("weights.bin"), withDestinationURL: target.appendingPathComponent("weights.bin"))
            try fm.createDirectory(at: root.appendingPathComponent("other"), withIntermediateDirectories: false)
            let inventory = ChromeModelInventory.scan(home: home)
            XCTAssertEqual(inventory.versions.map { $0.path.lastPathComponent }, ["1.0"])
            XCTAssertNotNil(inventory.warning)
        }
    }

    func testRedirectedRootIsRejected() throws {
        try withHome { home in
            let chrome = ChromeModelInventory.root(home: home).deletingLastPathComponent()
            try fm.createDirectory(at: chrome, withIntermediateDirectories: true)
            let target = home.appendingPathComponent("elsewhere")
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: ChromeModelInventory.root(home: home), withDestinationURL: target)
            let inventory = ChromeModelInventory.scan(home: home)
            XCTAssertTrue(inventory.versions.isEmpty)
            XCTAssertNotNil(inventory.warning)
        }
    }

    func testVersionPathAcceptsOnlyExactLayouts() throws {
        try withHome { home in
            let old = ChromeModelInventory.root(home: home)
            let root = ChromeModelInventory.manifestRoot(home: home)
            let component = root.appendingPathComponent(String(repeating: "aB", count: 32))
            XCTAssertTrue(ChromeModelInventory.isVersionPath(old.appendingPathComponent("1.2.3"), home: home))
            XCTAssertTrue(ChromeModelInventory.isVersionPath(component.appendingPathComponent("1.2"), home: home))
            for path in [old, old.appendingPathComponent("1"), old.appendingPathComponent("1.2/3.4"),
                         root.appendingPathComponent("1.2"), root.appendingPathComponent("abc/1.2"),
                         root.appendingPathComponent(String(repeating: "g", count: 64) + "/1.2"),
                         component.appendingPathComponent("1.2/3.4"),
                         home.appendingPathComponent("elsewhere/1.2"),
                         URL(fileURLWithPath: old.path + "-other/1.2")] {
                XCTAssertFalse(ChromeModelInventory.isVersionPath(path, home: home), path.path)
            }
        }
    }

    func testBothLayoutsAndAdaptationWeightsHaveStableOrdering() throws {
        try withHome { home in
            let componentA = ChromeModelInventory.manifestRoot(home: home).appendingPathComponent(String(repeating: "a", count: 64))
            let componentB = ChromeModelInventory.manifestRoot(home: home).appendingPathComponent(String(repeating: "b", count: 64))
            let old = try makeVersion("1.2", home: home)
            let first = try makeVersion("1.2", home: home, parent: componentA, weights: "adaptation_weights.bin")
            let second = try makeVersion("1.2", home: home, parent: componentB, weights: "adaptation_weights.bin")
            let later = try makeVersion("1.10", home: home, parent: componentA)
            let inventory = ChromeModelInventory.scan(home: home)
            let tied = [old, first, second].map { $0.standardizedFileURL }.sorted { $0.path < $1.path }
            XCTAssertEqual(inventory.versions.map(\.path), tied + [later.standardizedFileURL])
            XCTAssertNil(inventory.warning)
            XCTAssertEqual(inventory, ChromeModelInventory.scan(home: home))
        }
    }

    func testInvalidManifestComponentsAndVersionsDoNotBlockOtherDirectories() throws {
        try withHome { home in
            let root = ChromeModelInventory.manifestRoot(home: home)
            let good = root.appendingPathComponent(String(repeating: "a", count: 64))
            let bad = root.appendingPathComponent(String(repeating: "b", count: 64))
            let valid = try makeVersion("1.0", home: home, parent: good, weights: "adaptation_weights.bin")
            let empty = try makeVersion("2.0", home: home, parent: good, weights: "adaptation_weights.bin")
            try Data().write(to: empty.appendingPathComponent("adaptation_weights.bin"))
            _ = try makeVersion("3.0", home: home, manifestVersion: "3.1", parent: good, weights: "adaptation_weights.bin")
            let unknown = try makeVersion("4.0", home: home, parent: bad, weights: "adaptation_weights.bin")
            try Data([1]).write(to: unknown.appendingPathComponent("unknown"))
            try fm.createDirectory(at: root.appendingPathComponent("invalid-id"), withIntermediateDirectories: true)
            let old = try makeVersion("5.0", home: home)
            let inventory = ChromeModelInventory.scan(home: home)
            XCTAssertEqual(inventory.versions.map(\.path), [valid.standardizedFileURL, old.standardizedFileURL])
            XCTAssertNotNil(inventory.warning)
        }
    }

    func testRedirectedComponentAndRootDoNotBlockOtherRoot() throws {
        try withHome { home in
            let root = ChromeModelInventory.manifestRoot(home: home)
            let component = root.appendingPathComponent(String(repeating: "a", count: 64))
            let target = home.appendingPathComponent("outside")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: component, withDestinationURL: target)
            let old = try makeVersion("1.0", home: home)
            var inventory = ChromeModelInventory.scan(home: home)
            XCTAssertEqual(inventory.versions.map(\.path), [old.standardizedFileURL])
            XCTAssertNotNil(inventory.warning)
            try fm.removeItem(at: root)
            try fm.createSymbolicLink(at: root, withDestinationURL: target)
            inventory = ChromeModelInventory.scan(home: home)
            XCTAssertEqual(inventory.versions.map(\.path), [old.standardizedFileURL])
            XCTAssertNotNil(inventory.warning)
        }
    }

    func testReplacingVersionFileChangesVersionEquality() throws {
        try withHome { home in
            let component = ChromeModelInventory.manifestRoot(home: home).appendingPathComponent(String(repeating: "a", count: 64))
            let directory = try makeVersion("1.0", home: home, parent: component, weights: "adaptation_weights.bin")
            let before = try XCTUnwrap(ChromeModelInventory.scan(home: home).versions.first)
            let replacement = home.appendingPathComponent("replacement")
            try Data(repeating: 42, count: 8192).write(to: replacement)
            let weights = directory.appendingPathComponent("adaptation_weights.bin")
            try fm.removeItem(at: weights)
            try fm.moveItem(at: replacement, to: weights)
            let after = try XCTUnwrap(ChromeModelInventory.scan(home: home).versions.first)
            XCTAssertEqual(before.identity, after.identity)
            XCTAssertNotEqual(before, after)
        }
    }
}
