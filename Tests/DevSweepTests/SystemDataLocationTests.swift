import Darwin
import Foundation
import XCTest
@testable import DevSweep

final class SystemDataLocationTests: XCTestCase {
    private let fileManager = FileManager.default
    private let additionalHomeLocations: [SystemDataLocation] = [
        .deviceBackups, .iPhoneUpdates, .iPadUpdates, .aerialVideos
    ]

    func testGroupsExposeExactDirectoryPathsAndCoverAllCases() {
        let missingHome = fileManager.temporaryDirectory
            .appendingPathComponent("DevSweepSystemData-Missing-\(UUID().uuidString)", isDirectory: true)
        XCTAssertFalse(fileManager.fileExists(atPath: missingHome.path))

        // 只验证纯路径，不触碰真实用户或系统目录。
        let expected: [(SystemDataGroup, [(SystemDataLocation, String)])] = [
            (.common, [
                (.recordings, "~/Library/Group Containers/group.com.apple.screencapture/ScreenRecordings"),
                (.pasteboardArchives, "~/Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/archives"),
                (.spotlight, "/System/Volumes/Data/.Spotlight-V100")
            ]),
            (.devices, [
                (.deviceBackups, "~/Library/Application Support/MobileSync/Backup"),
                (.iPhoneUpdates, "~/Library/iTunes/iPhone Software Updates"),
                (.iPadUpdates, "~/Library/iTunes/iPad Software Updates")
            ]),
            (.runtime, [
                (.systemReports, "/Library/Logs/DiagnosticReports"),
                (.unifiedLogs, "/private/var/db/diagnostics"),
                (.virtualMemory, "/private/var/vm")
            ]),
            (.downloads, [
                (.aerialVideos, "~/Library/Application Support/com.apple.wallpaper/aerials/videos"),
                (.sharedAerialVideos, "/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR240FPS"),
                (.systemUpdates, "/Library/Updates")
            ])
        ]

        XCTAssertEqual(SystemDataGroup.allCases, expected.map { $0.0 })
        var seen = Set<SystemDataLocation>()
        for (group, entries) in expected {
            XCTAssertEqual(group.locations, entries.map { $0.0 })
            for (location, expectedPath) in entries {
                XCTAssertTrue(seen.insert(location).inserted, "\(location) 重复")
                let resolved = expectedPath.hasPrefix("~/")
                    ? missingHome.path + String(expectedPath.dropFirst())
                    : expectedPath
                let url = location.url(home: missingHome)
                XCTAssertEqual(url.path, resolved)
                XCTAssertTrue(url.hasDirectoryPath)
            }
        }
        XCTAssertEqual(seen, Set(SystemDataLocation.allCases))
    }

    func testInspectMeasuresExistingDirectory() throws {
        let home = try makeHome()
        defer { try? fileManager.removeItem(at: home) }
        let target = try createTarget(.recordings, in: home)
        try Data(repeating: 0xA5, count: 1_200_000).write(to: target.appendingPathComponent("one.bin"))
        try Data(repeating: 0x5A, count: 2_400_000).write(to: target.appendingPathComponent("two.bin"))

        let measurement = SystemDataLocation.recordings.inspect(home: home)
        XCTAssertEqual(measurement.state, .complete)
        XCTAssertNil(measurement.failureReason)
        XCTAssertGreaterThan(measurement.allocatedBytes, 3_000_000)
        XCTAssertTrue(SystemDataLocation.recordings.canReveal(home: home))
    }

    func testInspectMeasuresNewHomeDirectoriesInTemporaryHome() throws {
        let home = try makeHome()
        defer { try? fileManager.removeItem(at: home) }
        for location in additionalHomeLocations {
            let target = try createTarget(location, in: home)
            try Data(repeating: 0xA5, count: 120_000)
                .write(to: target.appendingPathComponent("fixture.bin"))

            let measurement = location.inspect(home: home)
            XCTAssertEqual(measurement.state, .complete, "\(location)")
            XCTAssertNil(measurement.failureReason, "\(location)")
            XCTAssertGreaterThan(measurement.allocatedBytes, 100_000, "\(location)")
            XCTAssertTrue(location.canReveal(home: home), "\(location)")
        }
    }

    func testInspectKeepsGenuinelyEmptyDirectoryComplete() throws {
        let home = try makeHome()
        defer { try? fileManager.removeItem(at: home) }
        _ = try createTarget(.pasteboardArchives, in: home)

        let measurement = SystemDataLocation.pasteboardArchives.inspect(home: home)
        XCTAssertEqual(measurement.state, .complete)
        XCTAssertEqual(measurement.allocatedBytes, 0)
        XCTAssertNil(measurement.failureReason)
    }

    func testInspectReportsMissingDirectory() throws {
        let home = try makeHome()
        defer { try? fileManager.removeItem(at: home) }

        let measurement = SystemDataLocation.recordings.inspect(home: home)
        XCTAssertEqual(measurement.state, .failed)
        XCTAssertEqual(measurement.allocatedBytes, 0)
        XCTAssertEqual(measurement.failureReason, "目录不存在")
        XCTAssertFalse(SystemDataLocation.recordings.canReveal(home: home))
    }

    func testInspectReportsMissingNewHomeDirectories() throws {
        let home = try makeHome()
        defer { try? fileManager.removeItem(at: home) }
        for location in additionalHomeLocations {
            let measurement = location.inspect(home: home)
            XCTAssertEqual(measurement.state, .failed, "\(location)")
            XCTAssertEqual(measurement.allocatedBytes, 0, "\(location)")
            XCTAssertEqual(measurement.failureReason, "目录不存在", "\(location)")
            XCTAssertFalse(location.canReveal(home: home), "\(location)")
        }
    }

    func testInspectAndCanRevealRejectIntermediateSymlinkWithoutFollowing() throws {
        let home = try makeHome()
        let outside = try makeHome()
        defer {
            try? fileManager.removeItem(at: home)
            try? fileManager.removeItem(at: outside)
        }
        let realTarget = try createTarget(.recordings, in: outside)
        try Data(repeating: 0xA5, count: 120_000)
            .write(to: realTarget.appendingPathComponent("should-not-be-measured.bin"))
        try fileManager.createSymbolicLink(
            atPath: home.appendingPathComponent("Library", isDirectory: true).path,
            withDestinationPath: outside.appendingPathComponent("Library", isDirectory: true).path
        )

        let measurement = SystemDataLocation.recordings.inspect(home: home)
        XCTAssertEqual(measurement.state, .failed)
        XCTAssertEqual(measurement.allocatedBytes, 0)
        XCTAssertEqual(measurement.failureReason, "路径包含符号链接")
        XCTAssertFalse(SystemDataLocation.recordings.canReveal(home: home))
    }

    func testInspectAndCanRevealRejectNewLocationSymlinksWithoutFollowing() throws {
        let home = try makeHome()
        let outside = try makeHome()
        defer {
            try? fileManager.removeItem(at: home)
            try? fileManager.removeItem(at: outside)
        }
        let outsideTarget = try createTarget(.deviceBackups, in: outside)
        try Data(repeating: 0xA5, count: 120_000)
            .write(to: outsideTarget.appendingPathComponent("should-not-be-measured.bin"))

        for location in additionalHomeLocations {
            let target = location.url(home: home)
            try fileManager.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fileManager.createSymbolicLink(atPath: target.path, withDestinationPath: outsideTarget.path)

            let measurement = location.inspect(home: home)
            XCTAssertEqual(measurement.state, .failed, "\(location)")
            XCTAssertEqual(measurement.allocatedBytes, 0, "\(location)")
            XCTAssertEqual(measurement.failureReason, "路径包含符号链接", "\(location)")
            XCTAssertFalse(location.canReveal(home: home), "\(location)")
        }
    }

    func testInspectReportsPermissionDeniedOnTargetDirectory() throws {
        try XCTSkipIf(getuid() == 0, "root 会绕过目录权限，无法复现读取失败")
        let home = try makeHome()
        let target = try createTarget(.recordings, in: home)
        defer {
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            try? fileManager.removeItem(at: home)
        }
        try Data(repeating: 0xA5, count: 1_100_000).write(to: target.appendingPathComponent("data.bin"))
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: target.path)

        let measurement = SystemDataLocation.recordings.inspect(home: home)
        XCTAssertEqual(measurement.state, .failed)
        XCTAssertEqual(measurement.allocatedBytes, 0)
        XCTAssertEqual(measurement.failureReason, "权限不足")
    }

    func testInspectPreservesReadableLowerBoundWhenDuPartiallyLacksPermission() throws {
        try XCTSkipIf(getuid() == 0, "root 会绕过目录权限，无法复现读取失败")
        let home = try makeHome()
        let target = try createTarget(.pasteboardArchives, in: home)
        let locked = target.appendingPathComponent("locked", isDirectory: true)
        try fileManager.createDirectory(at: locked, withIntermediateDirectories: true)
        defer {
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? fileManager.removeItem(at: home)
        }
        try Data(repeating: 0xA5, count: 1_400_000)
            .write(to: target.appendingPathComponent("visible.bin"))
        try Data(repeating: 0x5A, count: 2_200_000)
            .write(to: locked.appendingPathComponent("hidden.bin"))
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        let measurement = SystemDataLocation.pasteboardArchives.inspect(home: home)
        XCTAssertEqual(measurement.state, .partial)
        XCTAssertGreaterThan(measurement.allocatedBytes, 1_000_000)
        XCTAssertGreaterThan(measurement.skippedCount, 0)
        XCTAssertNotNil(measurement.warning)
    }

    func testUnreadableContentsAreNotReportedAsEmpty() throws {
        try XCTSkipIf(getuid() == 0, "root 会绕过目录权限，无法复现读取失败")
        let home = try makeHome()
        let target = try createTarget(.recordings, in: home)
        let locked = target.appendingPathComponent("locked", isDirectory: true)
        try fileManager.createDirectory(at: locked, withIntermediateDirectories: true)
        defer {
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? fileManager.removeItem(at: home)
        }
        try Data(repeating: 0xA5, count: 1_100_000)
            .write(to: locked.appendingPathComponent("hidden.bin"))
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        let measurement = SystemDataLocation.recordings.inspect(home: home)
        XCTAssertNotEqual(measurement.state, .complete)
        XCTAssertNotNil(measurement.failureReason)
        if measurement.state == .partial {
            XCTAssertGreaterThan(measurement.allocatedBytes, 0)
        } else {
            XCTAssertEqual(measurement.state, .failed)
        }
    }

    func testCanRevealRevalidatesCurrentPathState() throws {
        let home = try makeHome()
        let external = try makeHome()
        defer {
            try? fileManager.removeItem(at: home)
            try? fileManager.removeItem(at: external)
        }
        let target = try createTarget(.recordings, in: home)
        XCTAssertTrue(SystemDataLocation.recordings.canReveal(home: home))

        try fileManager.removeItem(at: target)
        XCTAssertFalse(SystemDataLocation.recordings.canReveal(home: home))

        try Data().write(to: URL(fileURLWithPath: target.path, isDirectory: false))
        XCTAssertFalse(SystemDataLocation.recordings.canReveal(home: home))
        XCTAssertEqual(SystemDataLocation.recordings.inspect(home: home).failureReason, "不是目录")

        try fileManager.removeItem(at: target)
        try fileManager.createSymbolicLink(atPath: target.path, withDestinationPath: external.path)
        XCTAssertEqual(SystemDataLocation.recordings.inspect(home: home).failureReason, "路径包含符号链接")
        XCTAssertFalse(SystemDataLocation.recordings.canReveal(home: home))
    }

    private func makeHome() throws -> URL {
        let home = fileManager.temporaryDirectory
            .appendingPathComponent("DevSweepSystemData-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func createTarget(_ location: SystemDataLocation, in home: URL) throws -> URL {
        let target = location.url(home: home)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }
}
