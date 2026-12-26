import Foundation
import XCTest
@testable import DevSweep

final class AppResidueTests: XCTestCase {
    private let fileManager = FileManager.default
    private let payload = Data(repeating: 0xA5, count: 1_100_000)

    func testAppCacheDirectoriesAreReviewAndExclusionsStayUntouched() throws {
        let home = try makeHome()
        defer { try? fileManager.removeItem(at: home) }
        let wechat = "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files"
        let music = "Library/Containers/com.netease.163music/Data"

        let expected = [
            try makeDirectory("\(wechat)/wxid_demo_1234/cache/2025-11", in: home),
            try makeDirectory("\(music)/Caches/online_play_cache", in: home),
            try makeDirectory("Library/Caches/com.yetone.magpie/com.apple.e5rt.e5bundlecache", in: home),
            try makeDirectory("Library/Caches/com.tencent.aegis/WebKit/NetworkCache", in: home)
        ]
        var excluded: [URL] = []
        for relative in [
            "\(wechat)/wxid_demo_1234/msg/file",
            "\(wechat)/wxid_demo_1234/cache/2025-13",
            "\(wechat)/account_demo_1234/cache/2025-10",
            "\(music)/Documents/Download",
            "Library/Caches/com.tencent.aegis/WebKit/CacheStorage"
        ] {
            excluded.append(try makeDirectory(relative, in: home))
        }
        let redirectTarget = try makeDirectory("\(wechat)/wxid_demo_1234/redirected-target", in: home)
        let redirect = home.appendingPathComponent("\(wechat)/wxid_demo_1234/cache/2025-12")
        try fileManager.createSymbolicLink(at: redirect, withDestinationURL: redirectTarget)
        excluded.append(redirect)

        let items = scan(home)
        assertReviewUnselected(expected, in: items)
        for url in excluded {
            XCTAssertNil(items[url.standardizedFileURL.path], "不应命中 \(url.path)")
        }
    }

    func testOldLogsAreReviewWhileRecentLogsAndZippedCodexDaysAreExcluded() throws {
        let home = try makeHome()
        defer { try? fileManager.removeItem(at: home) }
        let oldDate = Date().addingTimeInterval(-25 * 3600)
        let recentDate = Date().addingTimeInterval(-23 * 3600)
        let codex = "Library/Logs/com.openai.codex"
        let wechatLog = "Library/Containers/com.tencent.xinWeChat/Data/Documents/app_data/log"

        let oldCodexLog = try makeFile("\(codex)/2025/11/10/codex-desktop-example.log",
                                       in: home, modified: oldDate)
        let oldCodexDay = oldCodexLog.deletingLastPathComponent().standardizedFileURL
        let oldAegis = try makeFile("Library/Logs/aegis/AEAgentMonitor.log",
                                    in: home, modified: oldDate)
        let oldWechat = try makeFile("\(wechatLog)/mm_20251110.xlog",
                                     in: home, modified: oldDate)

        let recentCodexLog = try makeFile("\(codex)/2025/11/12/codex-desktop-example.log",
                                          in: home, modified: recentDate)
        let recentCodexDay = recentCodexLog.deletingLastPathComponent().standardizedFileURL
        let recentAegis = try makeFile("Library/Logs/aegis/AEAgentMonitor-recent.log",
                                       in: home, modified: recentDate)
        let recentWechat = try makeFile("\(wechatLog)/mm_20251111.xlog",
                                        in: home, modified: recentDate)
        let zippedLog = try makeFile("\(codex)/2025/11/11/codex-desktop-example.log",
                                     in: home, modified: oldDate)
        let zippedDay = zippedLog.deletingLastPathComponent().standardizedFileURL
        let zip = try makeFile("\(codex)/2025/11/11/bundle.zip",
                               in: home, modified: oldDate)

        let items = scan(home)
        assertReviewUnselected([oldCodexDay, oldAegis, oldWechat], in: items)
        for url in [oldCodexLog, recentCodexDay, recentCodexLog, recentAegis,
                    recentWechat, zippedDay, zippedLog, zip] {
            XCTAssertNil(items[url.standardizedFileURL.path], "不应命中 \(url.path)")
        }
    }

    private func makeHome() throws -> URL {
        let home = fileManager.temporaryDirectory
            .appendingPathComponent("DevSweepAppResidue-\(UUID().uuidString)")
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func makeDirectory(_ relative: String, in home: URL) throws -> URL {
        let url = home.appendingPathComponent(relative).standardizedFileURL
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        try payload.write(to: url.appendingPathComponent("payload.bin"))
        return url
    }

    private func makeFile(_ relative: String, in home: URL, modified: Date) throws -> URL {
        let url = home.appendingPathComponent(relative).standardizedFileURL
        try fileManager.createDirectory(at: url.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
        try payload.write(to: url)
        try fileManager.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    private func scan(_ home: URL) -> [String: CacheItem] {
        let report = CacheScanner.scan(
            projectRoots: [], deepScan: false, home: home, includeSystemCaches: false,
            simulatorRuntimeLister: EmptySimulatorRuntimeListing(),
            progress: { _ in }, environment: [:]
        )
        return Dictionary(uniqueKeysWithValues: report.items.map {
            ($0.path.standardizedFileURL.path, $0)
        })
    }

    private func assertReviewUnselected(_ urls: [URL], in items: [String: CacheItem]) {
        for url in urls {
            let item = items[url.standardizedFileURL.path]
            XCTAssertNotNil(item, "缺少 \(url.path)")
            XCTAssertEqual(item?.risk, .review, url.path)
            XCTAssertFalse(item?.isSelected ?? true, url.path)
        }
    }
}
