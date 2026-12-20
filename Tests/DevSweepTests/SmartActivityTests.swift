import Foundation
import XCTest
@testable import DevSweep

final class SmartActivityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000)
    private let target = URL(fileURLWithPath: "/tmp/orca-updater/pending/update.zip")

    private func activity(_ processes: [String]?, _ dates: [Date]?) -> SmartActivity {
        SmartActivity(snapshot: { processes }, dates: { _ in dates?.max() }, now: { self.now })
    }

    func testIdleAndRecentFiles() {
        let old = now.addingTimeInterval(-1801)
        XCTAssertNil(activity(["/usr/bin/other"], [old, old]).protection(for: target))
        XCTAssertNotNil(activity(["/usr/bin/other"], [old, now.addingTimeInterval(-1800)]).protection(for: target))
        XCTAssertNotNil(activity(["/usr/bin/other"], nil).protection(for: target))
    }

    func testUnknownStateAndUnknownApplicationAreProtected() {
        let old = [now.addingTimeInterval(-3600)]
        XCTAssertNotNil(activity(nil, old).protection(for: target))
        XCTAssertNotNil(activity([], old).protection(for: target))
        XCTAssertNotNil(activity(["/usr/bin/other"], old).protection(for: URL(fileURLWithPath: "/tmp/Sparkle/update.zip")))
    }

    func testRelevantExecutablesAreProtected() {
        let old = [now.addingTimeInterval(-3600)]
        for executable in ["/Applications/Orca.app/Contents/MacOS/Orca", "/tmp/ShipIt", "/tmp/Sparkle.framework/Versions/A/Autoupdate", "/usr/sbin/installer"] {
            XCTAssertNotNil(activity([executable], old).protection(for: target), executable)
        }
        XCTAssertNotNil(activity(["/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"], old).protection(for: URL(fileURLWithPath: "/tmp/EdgeUpdater/update.zip")))
        XCTAssertNotNil(activity(["/Applications/微信开发者工具.app/Contents/MacOS/微信开发者工具"], old).protection(for: URL(fileURLWithPath: "/tmp/微信开发者工具/cache")))
        XCTAssertNil(activity(["/usr/bin/orca-helper"], old).protection(for: target))
    }

    func testEachCheckTakesFreshSnapshot() {
        var calls = 0
        let checker = SmartActivity(snapshot: { calls += 1; return ["/usr/bin/other"] }, dates: { _ in Date(timeIntervalSince1970: 0) }, now: { self.now })
        XCTAssertNil(checker.protection(for: target))
        XCTAssertNil(checker.protection(for: target))
        XCTAssertEqual(calls, 2)
    }
    func testInternalLinksAreSkippedAndTargetAndAncestorLinksAreRejected() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let target = root.appendingPathComponent("EdgeUpdater/Microsoft Edge.app")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: target.appendingPathComponent("FrameworkLink"), withDestinationURL: URL(fileURLWithPath: "/missing"))
        let checker = SmartActivity(snapshot: { ["/usr/bin/other"] }, now: { Date.distantFuture })
        XCTAssertNil(checker.protection(for: target))
        let linkedTarget = root.appendingPathComponent("EdgeUpdater/link")
        try fm.createSymbolicLink(at: linkedTarget, withDestinationURL: target)
        XCTAssertNotNil(checker.protection(for: linkedTarget))
        try Data().write(to: target.appendingPathComponent("regular"))
        let linkedAncestor = root.appendingPathComponent("EdgeUpdater/alias")
        try fm.createSymbolicLink(at: linkedAncestor, withDestinationURL: target)
        XCTAssertNotNil(checker.protection(for: linkedAncestor.appendingPathComponent("regular")))
    }

}
