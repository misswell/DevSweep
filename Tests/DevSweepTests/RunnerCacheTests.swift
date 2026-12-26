import Foundation
import XCTest
@testable import DevSweep

final class RunnerCacheTests: XCTestCase {
    private let fileManager = FileManager.default
    private let leaves = ["deps", "build", "incremental", ".fingerprint"]

    func testDeepScanFindsOnlyRunnerCargoCaches() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }
        let fixture = try makeRunnerFixture(home: home)

        let debug = fixture.target.appendingPathComponent("debug")
        let release = fixture.target.appendingPathComponent("x86_64-apple-darwin/release")
        try addProfile(debug, leaves: leaves)
        try addProfile(release, leaves: leaves)

        try createAllocatedCache(at: release.appendingPathComponent("bundle"))
        try createAllocatedFile(at: release.appendingPathComponent("Repo"))

        let unknownRepo = fixture.work.appendingPathComponent("Unknown/Unknown")
        try createRegularFile(at: unknownRepo.appendingPathComponent("target/debug/.cargo-lock"))
        try createAllocatedCache(at: unknownRepo.appendingPathComponent("target/debug/deps"))

        let redirectedTarget = home.appendingPathComponent("redirected-cache")
        try createAllocatedCache(at: redirectedTarget)
        let redirectedRepo = fixture.work.appendingPathComponent("Redirect/Redirect")
        try createCheckout(at: redirectedRepo)
        let redirectedProfile = redirectedRepo.appendingPathComponent("target/debug")
        try createRegularFile(at: redirectedProfile.appendingPathComponent(".cargo-lock"))
        try fileManager.createSymbolicLink(
            at: redirectedProfile.appendingPathComponent("deps"),
            withDestinationURL: redirectedTarget
        )

        let report = scan(home: home, deepScan: true)
        let expected = Set(
            ([debug, release]).flatMap { profile in
                leaves.map { profile.appendingPathComponent($0).standardizedFileURL }
            }
        )
        let repoItems = report.items.filter { isDescendant($0.path, of: fixture.repo) }
        XCTAssertEqual(Set(repoItems.map(\.path)), expected)
        XCTAssertEqual(repoItems.count, expected.count)

        for path in expected {
            let item = try XCTUnwrap(repoItems.first { $0.path == path }, path.path)
            XCTAssertEqual(item.risk, .review, path.path)
            XCTAssertFalse(item.isSelected, path.path)
        }

        for excluded in [unknownRepo, redirectedRepo, redirectedTarget] {
            XCTAssertFalse(hasItem(under: excluded, in: report), excluded.path)
        }

        let shallowReport = scan(home: home, deepScan: false)
        XCTAssertFalse(hasItem(under: fixture.work, in: shallowReport))
    }

    func testRunnerDiscoveryRequiresRegularRunnerFile() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }
        let runner = home.appendingPathComponent("actions-runner")
        let marker = runner.appendingPathComponent(".runner")
        let markerTarget = home.appendingPathComponent("runner-marker")
        try createRegularFile(at: markerTarget, contents: Data("{}\n".utf8))
        try fileManager.createDirectory(at: runner, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: marker, withDestinationURL: markerTarget)

        let target = runner.appendingPathComponent("_work/Repo/Repo/target")
        try createCheckout(at: target.deletingLastPathComponent())
        let profile = target.appendingPathComponent("debug")
        try addProfile(profile, leaves: ["deps"])
        let deps = profile.appendingPathComponent("deps").standardizedFileURL

        XCTAssertFalse(hasItem(under: runner, in: scan(home: home, deepScan: true)))

        try fileManager.removeItem(at: marker)
        try createRegularFile(at: marker)
        let report = scan(home: home, deepScan: true)
        let item = try XCTUnwrap(report.items.first { $0.path == deps })
        XCTAssertEqual(item.risk, .review)
        XCTAssertFalse(item.isSelected)
    }

    func testTrackedRunnerCacheIsManualAndUnselected() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }
        let fixture = try makeRunnerFixture(home: home)
        let debug = fixture.target.appendingPathComponent("debug")
        try addProfile(debug, leaves: ["deps", "build"])
        try runGit(
            ["add", "--force", "--", "target/debug/deps/cache.bin"],
            at: fixture.repo
        )

        let report = scan(home: home, deepScan: true)
        let trackedPath = debug.appendingPathComponent("deps").standardizedFileURL
        let tracked = try XCTUnwrap(report.items.first { $0.path == trackedPath })
        XCTAssertEqual(tracked.risk, .manual)
        XCTAssertFalse(tracked.isSelected)

        let untrackedPath = debug.appendingPathComponent("build").standardizedFileURL
        let untracked = try XCTUnwrap(report.items.first { $0.path == untrackedPath })
        XCTAssertEqual(untracked.risk, .review)
        XCTAssertFalse(untracked.isSelected)
    }

    func testDeletionRejectsRunnerCacheWhenBuildLockDisappears() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }
        let fixture = try makeRunnerFixture(home: home)
        let profile = fixture.target.appendingPathComponent("x86_64-apple-darwin/release")
        try addProfile(profile, leaves: ["deps"])
        let depsPath = profile.appendingPathComponent("deps").standardizedFileURL

        let report = scan(home: home, deepScan: true)
        let item = try XCTUnwrap(report.items.first { $0.path == depsPath })
        let context = DeletionContext(
            whitelistedPaths: [],
            projectRoots: [],
            home: home,
            allowedPaths: [item.path]
        )
        XCTAssertNoThrow(try DeletionValidator.validate(item: item, context: context))

        try fileManager.removeItem(at: profile.appendingPathComponent(".cargo-lock"))
        XCTAssertThrowsError(try DeletionValidator.validate(item: item, context: context))
    }

    private struct RunnerFixture {
        let work: URL
        let repo: URL
        let target: URL
    }

    private func scan(home: URL, deepScan: Bool) -> ScanReport {
        CacheScanner.scan(
            projectRoots: [],
            deepScan: deepScan,
            home: home,
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )
    }

    private func makeRunnerFixture(home: URL) throws -> RunnerFixture {
        let runner = home.appendingPathComponent("actions-runner")
        try createRegularFile(at: runner.appendingPathComponent(".runner"))
        let work = runner.appendingPathComponent("_work")
        let repo = work.appendingPathComponent("Repo/Repo")
        try createCheckout(at: repo)
        return RunnerFixture(work: work, repo: repo, target: repo.appendingPathComponent("target"))
    }

    private func createCheckout(at repo: URL) throws {
        try fileManager.createDirectory(at: repo, withIntermediateDirectories: true)
        try runGit(["init", "--quiet"], at: repo)
        try createRegularFile(
            at: repo.appendingPathComponent("Cargo.toml"),
            contents: Data("[package]\nname = \"runner-fixture\"\nversion = \"0.1.0\"\n".utf8)
        )
        try createRegularFile(
            at: repo.appendingPathComponent("target/.rustc_info.json"),
            contents: Data("{}\n".utf8)
        )
    }

    private func addProfile(_ profile: URL, leaves: [String]) throws {
        try createRegularFile(at: profile.appendingPathComponent(".cargo-lock"))
        for leaf in leaves {
            try createAllocatedCache(at: profile.appendingPathComponent(leaf))
        }
    }

    private func runGit(_ arguments: [String], at directory: URL) throws {
        let result = try XCTUnwrap(ProcessRunner.run(
            executable: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["-C", directory.path] + arguments
        ))
        XCTAssertEqual(result.status, 0, String(decoding: result.stderr, as: UTF8.self))
    }

    private func createRegularFile(at url: URL, contents: Data = Data()) throws {
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: url)
    }

    private func createAllocatedCache(at directory: URL) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try createAllocatedFile(at: directory.appendingPathComponent("cache.bin"))
    }

    private func createAllocatedFile(at url: URL) throws {
        try createRegularFile(at: url, contents: Data(repeating: 0xA5, count: 1_100_000))
    }

    private func hasItem(under root: URL, in report: ScanReport) -> Bool {
        report.items.contains { isDescendant($0.path, of: root) }
    }

    private func isDescendant(_ url: URL, of root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    private func temporaryDirectory() throws -> URL {
        let url = fileManager.temporaryDirectory
            .appendingPathComponent("DevSweepRunnerCacheTests-\(UUID().uuidString)")
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }
}
