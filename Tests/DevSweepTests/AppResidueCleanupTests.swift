import Foundation
import XCTest
@testable import DevSweep

final class AppResidueCleanupTests: XCTestCase {
    private final class Activity: ProcessRunning {
        let path: String?
        var calls = 0

        init(_ path: String?) { self.path = path }

        func run(executable: URL, arguments: [String], environment: [String: String]?,
                 timeout: TimeInterval) -> ProcessResult? {
            calls += 1
            guard let path else { return nil }
            return ProcessResult(status: 0, stdout: Data("p123\0\nn\(path)\0\n".utf8),
                                 stderr: Data(), timedOut: false)
        }
    }

    private final class Recorder: TrashExecuting, @unchecked Sendable {
        var paths: [String] = []
        func trash(_ url: URL) throws { paths.append(url.path) }
    }

    func testRevalidatesEachTargetAndRejectsUnknownOrActiveFiles() throws {
        let manager = FileManager.default
        let home = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        defer { try? manager.removeItem(at: home) }
        let day = home.appendingPathComponent("Library/Logs/com.openai.codex/2025/11/10")
        let network = home.appendingPathComponent("Library/Caches/com.misswell.macpilot")
        let log = home.appendingPathComponent("Library/Logs/aegis/old.log")
        let desktopLog = day.appendingPathComponent("codex-desktop-test.log")
        for file in [desktopLog, log, network.appendingPathComponent("Cache.db")] {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: file)
            try manager.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -172800)], ofItemAtPath: file.path)
        }

        let paths = [day, network, log]
        let items = paths.map { url in
            CacheItem(category: "应用缓存", name: url.lastPathComponent, path: url, size: 1,
                      risk: .review, kind: .trash, expectedFileIdentity: FileIdentity.capture(url),
                      note: "", isSelected: false)
        }
        let context = DeletionContext(whitelistedPaths: [], projectRoots: [], home: home, allowedPaths: paths)
        let recorder = Recorder()
        func clean(_ openPath: String?) -> CleanupReport {
            let runner = Activity(openPath)
            let report = CacheCleaner.clean(items, context: context, trashExecutor: recorder,
                                            temporaryWorkspaceProcessRunner: runner)
            XCTAssertEqual(runner.calls, 1)
            return report
        }
        XCTAssertEqual(clean(nil).failures.count, 3)
        XCTAssertTrue(recorder.paths.isEmpty)
        XCTAssertEqual(clean(desktopLog.path).failures.count, 1)
        XCTAssertEqual(recorder.paths, [network.path, log.path])
        recorder.paths = []
        try Data([1]).write(to: day.appendingPathComponent("release.zip"))
        try Data([1]).write(to: network.appendingPathComponent("personal.db"))
        try manager.setAttributes([.modificationDate: Date()], ofItemAtPath: log.path)
        XCTAssertEqual(clean("/dev/null").failures.count, 3)
        XCTAssertTrue(recorder.paths.isEmpty)
    }
}
