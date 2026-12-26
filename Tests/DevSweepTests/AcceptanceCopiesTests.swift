import CryptoKit
import Foundation
import XCTest
@testable import DevSweep

final class AcceptanceCopiesTests: XCTestCase {
    private let fm = FileManager.default

    func testDMGRequiresMatchingOriginalAndChecksum() throws {
        let root = try workspace()
        defer { try? fm.removeItem(at: root) }
        let original = root.appendingPathComponent("release60/Product.dmg")
        let copy = root.appendingPathComponent("release60/public-verify.xyz/Product.dmg")
        try write("image", to: original)
        try write("image", to: copy)
        try checksum(original, contents: "image")
        XCTAssertEqual(AcceptanceCopies.match(copy, in: root)?.original?.path, original.path)
        XCTAssertTrue(AcceptanceCopies.discover(in: root).contains { $0.path.path == copy.path })
        try write("other", to: copy)
        XCTAssertNil(AcceptanceCopies.match(copy, in: root))
        try write("image", to: copy)
        try checksum(original, contents: "wrong")
        XCTAssertNil(AcceptanceCopies.match(copy, in: root))
        try checksum(original, contents: "image", name: "Other.dmg")
        XCTAssertNil(AcceptanceCopies.match(copy, in: root))
    }

    func testOnlyKnownPathsAndRegularSingleLinkFiles() throws {
        let root = try workspace()
        defer { try? fm.removeItem(at: root) }
        let original = root.appendingPathComponent("release1/A.dmg")
        let copy = root.appendingPathComponent("release1/remote-verify/A.dmg")
        try write("abc", to: original)
        try write("abc", to: copy)
        try checksum(original, contents: "abc")
        XCTAssertNotNil(AcceptanceCopies.match(copy, in: root))
        let unknown = root.appendingPathComponent("release1/unknown/A.dmg")
        try write("abc", to: unknown)
        XCTAssertNil(AcceptanceCopies.match(unknown, in: root))
        try fm.removeItem(at: copy)
        try fm.createSymbolicLink(at: copy, withDestinationURL: original)
        XCTAssertNil(AcceptanceCopies.match(copy, in: root))
        try fm.removeItem(at: copy)
        try fm.linkItem(at: original, to: copy)
        XCTAssertNil(AcceptanceCopies.match(copy, in: root))
    }

    func testStageComparisonRejectsContentPermissionsExtraFilesAndLinks() throws {
        let root = try workspace()
        defer { try? fm.removeItem(at: root) }
        let stage = root.appendingPathComponent("release60/dmg-stage/A.app")
        let build = root.appendingPathComponent("release60/source/build/darwin-universal/A.app")
        let stageFile = stage.appendingPathComponent("Contents/MacOS/A")
        let buildFile = build.appendingPathComponent("Contents/MacOS/A")
        try write("signed", to: stageFile)
        try write("signed", to: buildFile)
        XCTAssertEqual(AcceptanceCopies.match(stage, in: root)?.original?.path, build.path)
        try write("resigned", to: stageFile)
        XCTAssertNil(AcceptanceCopies.match(stage, in: root))
        try write("signed", to: stageFile)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stageFile.path)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: buildFile.path)
        XCTAssertNil(AcceptanceCopies.match(stage, in: root))
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: stageFile.path)
        let extra = stage.appendingPathComponent("Contents/extra")
        try write("extra", to: extra)
        XCTAssertNil(AcceptanceCopies.match(stage, in: root))
        try fm.removeItem(at: extra)
        try fm.createSymbolicLink(at: extra, withDestinationURL: stageFile)
        try fm.createSymbolicLink(at: build.appendingPathComponent("Contents/extra"), withDestinationURL: buildFile)
        XCTAssertNil(AcceptanceCopies.match(stage, in: root))
    }

    func testQAPrefersRetainedBuildOrDistinctStage() throws {
        let root = try workspace()
        defer { try? fm.removeItem(at: root) }
        let qa = root.appendingPathComponent("qa61/A.app")
        let stage = root.appendingPathComponent("release60/dmg-stage/A.app")
        let build = root.appendingPathComponent("release60/build/darwin-universal/A.app")
        for app in [qa, stage, build] { try write("same", to: app.appendingPathComponent("Contents/file")) }
        XCTAssertEqual(AcceptanceCopies.match(qa, in: root)?.original?.path, build.path)
        XCTAssertEqual(AcceptanceCopies.match(stage, in: root)?.original?.path, build.path)
        try write("different signature", to: build.appendingPathComponent("Contents/file"))
        XCTAssertNil(AcceptanceCopies.match(stage, in: root))
        XCTAssertEqual(AcceptanceCopies.match(qa, in: root)?.original?.path, stage.path)
        let found = AcceptanceCopies.discover(in: root)
        XCTAssertTrue(found.contains { $0.path.path == qa.path })
        XCTAssertFalse(found.contains { $0.path.path == stage.path })
        try write("also different", to: qa.appendingPathComponent("Contents/file"))
        XCTAssertNil(AcceptanceCopies.match(qa, in: root))
    }

    func testRechecksChangedOrRedirectedParents() throws {
        let root = try workspace()
        defer { try? fm.removeItem(at: root) }
        let original = root.appendingPathComponent("release1/A.dmg")
        let copy = root.appendingPathComponent("release1/draft-download/A.dmg")
        try write("a", to: original)
        try write("a", to: copy)
        try checksum(original, contents: "a")
        XCTAssertNotNil(AcceptanceCopies.match(copy, in: root))
        try fm.removeItem(at: original.appendingPathExtension("sha256"))
        XCTAssertNil(AcceptanceCopies.match(copy, in: root))
        let outside = root.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("release1/public-verify")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        try write("a", to: outside.appendingPathComponent("A.dmg"))
        try checksum(original, contents: "a")
        XCTAssertNil(AcceptanceCopies.match(link.appendingPathComponent("A.dmg"), in: root))
    }

    private func workspace() throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent("AcceptanceCopiesTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root.standardizedFileURL
    }

    private func write(_ value: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url)
    }

    private func checksum(_ original: URL, contents: String, name: String? = nil) throws {
        let hash = SHA256.hash(data: Data(contents.utf8)).map { String(format: "%02x", $0) }.joined()
        try write("\(hash)  \(name ?? original.lastPathComponent)\n", to: original.appendingPathExtension("sha256"))
    }
}
