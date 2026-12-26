import Foundation

/// Positive lists only. Do not read or import another cleaner's settings or scan history.
enum AppResidue {
    private static let wechat = "Library/Containers/com.tencent.xinWeChat/Data"
    private static let music = "Library/Containers/com.netease.163music/Data"
    private static let accounts = wechat + "/Documents/xwechat_files"
    private static let codex = "Library/Logs/com.openai.codex"
    private static let caches: [String: String] = [
        wechat + "/Library/Caches/com.tencent.xinWeChat": "微信 · 网络缓存",
        music + "/Caches/online_play_cache": "网易云音乐 · 在线播放缓存",
        music + "/Library/Caches/online_play_cache": "网易云音乐 · 在线播放缓存",
        music + "/Caches/orpheus_path": "网易云音乐 · 歌曲图片缓存",
        music + "/Library/Caches/orpheus_path": "网易云音乐 · 歌曲图片缓存",
        "Library/Caches/com.yetone.magpie/com.apple.e5rt.e5bundlecache": "magpie · 模型编译缓存",
        "Library/Caches/com.tencent.aegis/WebKit/NetworkCache": "腾讯电脑管家 · 网页缓存",
        "Library/Caches/com.tencent.workbuddy.mac/WebKit/NetworkCache": "WorkBuddy · 网页缓存",
        "Library/Caches/com.verysync.macosx.verysync/WebKit/NetworkCache": "微力同步 · 网页缓存"
    ]
    // Only treat the whole URLCache directory as one unit when it contains
    // nothing else. In particular do not remove a live SQLite WAL separately.
    private static let networkStores = [
        "Library/Caches/com.tencent.aegis.monitor": "腾讯电脑管家监控",
        "Library/Caches/com.citrolabs.EgoUpdater": "ego lite 更新器",
        "Library/Caches/com.misswell.macpilot": "MacPilot",
        "Library/Caches/cn.trae.app": "TRAE CN"
    ]
    private static let logRoots = [
        "Library/Logs/aegis": "腾讯电脑管家",
        wechat + "/Documents/app_data/log": "微信",
        "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/log": "QQ",
        "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/global/nt_data/Log/log": "QQ",
        music + "/Documents/storage/Logs": "网易云音乐",
        "Library/Logs/com.netease.163music": "网易云音乐"
    ]

    private static func directory(_ url: URL) -> Bool {
        DependencyFile.isDirectory(url) && DependencyFile.hasUnredirectedPath(url)
    }

    private static func children(_ root: URL) -> [URL] {
        guard directory(root) else { return [] }
        return (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        )) ?? []
    }

    private static func onlyNetworkCache(_ root: URL) -> Bool {
        let entries = children(root)
        return entries.contains { $0.lastPathComponent == "Cache.db" } && entries.allSatisfy {
            switch $0.lastPathComponent {
            case "Cache.db", "Cache.db-shm", "Cache.db-wal", "Cache.db-journal": return DependencyFile.isRegular($0)
            case "fsCachedData": return directory($0)
            default: return false
            }
        }
    }

    private static func oldLog(_ url: URL, before cutoff: Date) -> Bool {
        guard DependencyFile.isRegular(url),
              let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return false }
        return date < cutoff
    }

    static func locations(home: URL, now: Date = Date(), target: URL? = nil) -> [KnownCacheLocation] {
        // At cleanup, visit only the branch leading to this target. Always
        // re-read the entire day directory / SQLite family before moving it.
        let selected = target?.standardizedFileURL.path
        func relevant(_ url: URL) -> Bool {
            guard let selected else { return true }
            let path = url.standardizedFileURL.path
            return path == selected || selected.hasPrefix(path + "/")
        }
        func branch(_ url: URL) -> [URL] {
            relevant(url) ? children(url).filter(relevant) : []
        }
        let cutoff = now.addingTimeInterval(-86400)
        var result: [KnownCacheLocation] = []
        func add(_ url: URL, _ name: String, log: Bool = false) {
            result.append(KnownCacheLocation(
                url: url, category: log ? "项目日志" : "应用缓存", name: name, risk: .review,
                note: log ? "仅列出超过 24 小时未修改的日志。确认无需排查历史问题后再清理。"
                          : "请退出应用后再清理。缓存需要重新下载或生成，离线时可能暂时不可用。"
            ))
        }
        for (relative, name) in caches {
            let url = home.appendingPathComponent(relative)
            if relevant(url), directory(url) { add(url, name) }
        }
        for (relative, name) in networkStores {
            let url = home.appendingPathComponent(relative)
            if relevant(url), onlyNetworkCache(url) { add(url, name + " · 网络缓存") }
        }
        for account in branch(home.appendingPathComponent(accounts))
            where matches(account, #"\Awxid_[a-zA-Z0-9_-]+\z"#) && directory(account) {
            for month in branch(account.appendingPathComponent("cache"))
                where matches(month, #"\A20[0-9]{2}-(?:0[1-9]|1[0-2])\z"#) && directory(month) {
                add(month, "微信 · 月度缓存 · \(month.lastPathComponent)")
            }
        }
        for (relative, app) in logRoots {
            for file in branch(home.appendingPathComponent(relative)) {
                let eligible = app == "微信"
                    ? matches(file, #"\A[A-Za-z0-9_-]+_[0-9]{8}\.xlog\z"#)
                    : file.pathExtension == "log"
                guard eligible, oldLog(file, before: cutoff) else { continue }
                add(file, "\(app) · \(file.lastPathComponent)", log: true)
            }
        }
        for year in branch(home.appendingPathComponent(codex)) where matches(year, #"\A20\d\d\z"#) {
            for month in branch(year) where matches(month, #"\A(?:0[1-9]|1[0-2])\z"#) {
                for day in branch(month) where matches(day, #"\A(?:0[1-9]|[12]\d|3[01])\z"#) {
                    let logs = children(day)
                    guard !logs.isEmpty, logs.allSatisfy({
                        $0.lastPathComponent.hasPrefix("codex-desktop-") && $0.pathExtension == "log"
                            && oldLog($0, before: cutoff)
                    }) else { continue }
                    let date = [year, month, day].map(\.lastPathComponent).joined(separator: "-")
                    add(day, "Codex · 桌面日志 · \(date)", log: true)
                }
            }
        }
        return result
    }

    private static func matches(_ url: URL, _ pattern: String) -> Bool {
        url.lastPathComponent.range(of: pattern, options: .regularExpression) != nil
    }

    static func manages(_ url: URL, home: URL) -> Bool {
        let prefix = home.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(prefix) else { return false }
        let relative = String(path.dropFirst(prefix.count))
        if caches[relative] != nil || networkStores[relative] != nil { return true }
        return [accounts, codex].contains { relative == $0 || relative.hasPrefix($0 + "/") }
            || logRoots.keys.contains { relative == $0 || relative.hasPrefix($0 + "/") }
    }

    static func validate(_ url: URL, home: URL, snapshot: OpenFileSnapshot?) throws {
        guard let snapshot else {
            throw NSError(domain: "DevSweep", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "无法确认应用缓存或日志是否正在使用，已跳过"
            ])
        }
        guard !snapshot.includes(url) else {
            throw NSError(domain: "DevSweep", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "应用缓存或日志正在使用，请退出相关应用后重试"
            ])
        }
        guard locations(home: home, target: url).contains(where: {
            $0.url.standardizedFileURL.path == url.standardizedFileURL.path
        }) else { throw DeletionValidationError.pathChanged }
    }

    /// An app may put an entire release workspace in ~/Library/Logs. Require proof
    /// for every child before moving the first one. Never follow links or packages.
    static func containsOnlyLogs(_ root: URL) -> Bool {
        guard directory(root) else { return false }
        var failed = false
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .isVolumeKey]
        guard let entries = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [],
            errorHandler: { _, _ in failed = true; return false }
        ) else { return false }
        let allowed: Set<String> = ["log", "xlog", "ips", "diag", "crash", "spin", "hang"]
        for case let entry as URL in entries {
            guard let flags = try? entry.resourceValues(forKeys: keys), flags.isSymbolicLink == false,
                  flags.isVolume != true else { return false }
            if flags.isDirectory == true {
                guard flags.isPackage != true else { return false }
            } else if flags.isRegularFile != true || !allowed.contains(entry.pathExtension.lowercased()) {
                return false
            }
        }
        return !failed
    }
}
