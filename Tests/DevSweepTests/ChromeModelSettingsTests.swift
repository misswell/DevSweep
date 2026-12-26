import Foundation
import XCTest
@testable import DevSweep

final class ChromeModelSettingsTests: XCTestCase {
    private let key = "on_device_foundational_model_user_settings"

    func testDefaultCanBeDisabledAndRestoredWithoutLosingOtherData() throws {
        let fixture = try makeFixture("""
        {"optimization_guide":{"other":"keep"},"large":123456789012345678901234567890,"unrelated":{"value":42}}
        """)
        XCTAssertEqual(read(fixture), .defaultEnabled)
        try set(false, expected: .defaultEnabled, fixture: fixture)
        XCTAssertEqual(read(fixture), .disabled)
        var text = try String(contentsOf: fixture.state, encoding: .utf8)
        XCTAssertTrue(text.contains("123456789012345678901234567890"))
        var object = try json(fixture)
        XCTAssertEqual((object["optimization_guide"] as? [String: Any])?["other"] as? String, "keep")
        XCTAssertEqual((object["unrelated"] as? [String: Any])?["value"] as? Int, 42)
        try set(true, expected: .disabled, fixture: fixture)
        XCTAssertEqual(read(fixture), .enabled)
        text = try String(contentsOf: fixture.state, encoding: .utf8)
        XCTAssertTrue(text.contains("123456789012345678901234567890"))
        object = try json(fixture)
        XCTAssertEqual((object["optimization_guide"] as? [String: Any])?["other"] as? String, "keep")
        XCTAssertEqual((object["unrelated"] as? [String: Any])?["value"] as? Int, 42)
    }

    func testInvalidJSONAndNonBooleanValuesAreRejectedWithoutChanges() throws {
        for contents in ["{invalid", "{\"optimization_guide\":{\"\(key)\":0}}",
                         "{\"optimization_guide\":{\"\(key)\":1}}",
                         "{\"optimization_guide\":{\"\(key)\":\"true\"}}",
                         "{\"optimization_guide\":{\"\(key)\":null}}",
                         "{\"optimization_guide\":{\"\(key)\":[]}}"] {
            let fixture = try makeFixture(contents)
            XCTAssertEqual(read(fixture), .unavailable, contents)
            try assertRejectedUnchanged(fixture) {
                try self.set(false, expected: .defaultEnabled, fixture: fixture)
            }
        }
    }

    func testManagedAndUnsupportedSettingsCannotBeChanged() throws {
        let fixture = try makeFixture("{\"optimization_guide\":{\"\(key)\":true}}")
        XCTAssertEqual(ChromeModelSettings.read(home: fixture.home, managed: true, supported: true), .managed)
        XCTAssertEqual(ChromeModelSettings.read(home: fixture.home, managed: false, supported: false), .unsupported)
        try assertRejectedUnchanged(fixture) {
            try self.set(false, expected: .enabled, fixture: fixture, managed: { true })
        }
        try assertRejectedUnchanged(fixture) {
            try self.set(false, expected: .enabled, fixture: fixture, supported: false)
        }
    }

    func testWhitelistedFileAndAncestorAreProtected() throws {
        let fixture = try makeFixture("{\"optimization_guide\":{\"\(key)\":true}}")
        for protected in [fixture.state, fixture.state.deletingLastPathComponent()] {
            try assertRejectedUnchanged(fixture) {
                try self.set(false, expected: .enabled, fixture: fixture, whitelist: [protected])
            }
        }
    }

    func testRedirectedStateFileIsRejected() throws {
        let fixture = try makeFixture("{\"optimization_guide\":{\"\(key)\":true}}")
        let target = fixture.home.appendingPathComponent("redirected-state")
        try FileManager.default.moveItem(at: fixture.state, to: target)
        try FileManager.default.createSymbolicLink(at: fixture.state, withDestinationURL: target)
        let before = try Data(contentsOf: target)
        XCTAssertThrowsError(try set(false, expected: .enabled, fixture: fixture))
        XCTAssertEqual(try Data(contentsOf: target), before)
    }

    func testStaleExpectedStateIsRejected() throws {
        let fixture = try makeFixture("{\"optimization_guide\":{\"\(key)\":false}}")
        XCTAssertEqual(read(fixture), .disabled)
        try assertRejectedUnchanged(fixture) {
            try self.set(false, expected: .enabled, fixture: fixture)
        }
    }

    func testIdleCheckFailurePreservesOriginalBytes() throws {
        let fixture = try makeFixture("{ \"optimization_guide\": { \"\(key)\": true } }\n")
        enum ChromeRunning: Error { case running }
        var checked = false
        try assertRejectedUnchanged(fixture) {
            try self.set(false, expected: .enabled, fixture: fixture, checkIdle: {
                checked = true
                throw ChromeRunning.running
            })
        }
        XCTAssertTrue(checked)
    }

    func testRecheckKeepsConcurrentEditAndDiscardsStagingFile() throws {
        let fixture = try makeFixture(#"{"optimization_guide":{}}"#)
        let updated = Data(#"{"optimization_guide":{},"new":"unrelated change"}"#.utf8)
        var checks = 0
        XCTAssertThrowsError(try set(false, expected: .defaultEnabled, fixture: fixture, checkIdle: {
            checks += 1
            if checks == 2 { try updated.write(to: fixture.state, options: .atomic) }
        }))
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(try Data(contentsOf: fixture.state), updated)
        let files = try FileManager.default.contentsOfDirectory(atPath: fixture.state.deletingLastPathComponent().path)
        XCTAssertEqual(files, ["Local State"])
    }

    func testDisablingCannotRemoveWhitelistedModelsThroughChrome() throws {
        let fixture = try makeFixture(#"{"optimization_guide":{}}"#)
        for root in [ChromeModelInventory.root(home: fixture.home), ChromeModelInventory.manifestRoot(home: fixture.home)] {
            try assertRejectedUnchanged(fixture) {
                try self.set(false, expected: .defaultEnabled, fixture: fixture,
                             whitelist: [root.appendingPathComponent("1.2/weights.bin")])
            }
        }
    }

    func testUnrelatedNestedFieldAndAmbiguousPreferenceAreNotEdited() throws {
        let fixture = try makeFixture("""
        {"optimization_guide":{"\(key)":true},"other":{"\(key)":false}}
        """)
        try assertRejectedUnchanged(fixture) {
            try self.set(false, expected: .enabled, fixture: fixture)
        }
    }

    private struct Fixture {
        let home: URL
        let state: URL
    }

    private func makeFixture(_ contents: String) throws -> Fixture {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("DevSweepChromeSettings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let state = home.appendingPathComponent("Library/Application Support/Google/Chrome/Local State")
        try FileManager.default.createDirectory(at: state.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: state.path, contents: Data(contents.utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return Fixture(home: home, state: state)
    }

    private func read(_ fixture: Fixture) -> ChromeModelSettings {
        ChromeModelSettings.read(home: fixture.home, managed: false, supported: true)
    }

    private func set(_ enabled: Bool, expected: ChromeModelSettings, fixture: Fixture,
                     whitelist: [URL] = [], managed: () -> Bool = { false }, supported: Bool = true,
                     checkIdle: () throws -> Void = {}) throws {
        try ChromeModelSettings.setEnabled(enabled, expected: expected, home: fixture.home,
                                           whitelist: whitelist, managed: managed, supported: supported,
                                           checkIdle: checkIdle)
    }

    private func assertRejectedUnchanged(_ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line,
                                         operation: () throws -> Void) throws {
        let before = try Data(contentsOf: fixture.state)
        XCTAssertThrowsError(try operation(), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: fixture.state), before, file: file, line: line)
    }

    private func json(_ fixture: Fixture) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.state)) as? [String: Any])
    }
}
