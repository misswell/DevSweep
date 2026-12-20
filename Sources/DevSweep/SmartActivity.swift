import Foundation

/// 每个目标在清理前重新检查；无法判断时返回拒绝原因。
struct SmartActivity {
    typealias Snapshot = () -> [String]?
    typealias Dates = (URL) -> Date?

    private let snapshot: Snapshot
    private let dates: Dates
    private let now: () -> Date

    init(snapshot: @escaping Snapshot = SmartActivity.processSnapshot,
         dates: @escaping Dates = SmartActivity.fileDates,
         now: @escaping () -> Date = Date.init) {
        self.snapshot = snapshot
        self.dates = dates
        self.now = now
    }

    func protection(for url: URL) -> String? {
        guard url.isFileURL, let identity = Self.identity(for: url) else {
            return "无法识别更新所属应用，已跳过。"
        }
        guard let latest = dates(url) else {
            return "无法确认文件时间，已跳过。"
        }
        let cutoff = now().addingTimeInterval(-30 * 60)
        if latest >= cutoff {
            return "文件最近有写入或创建，已跳过。"
        }
        guard let processes = snapshot(), !processes.isEmpty else {
            return "无法确认进程状态，已跳过。"
        }
        if processes.contains(where: { Self.matches($0, identity: identity) }) {
            return "相关应用或更新程序正在运行，已跳过。"
        }
        return nil
    }

    private enum Identity {
        case edge, wechat, application(String)
    }

    private static func identity(for url: URL) -> Identity? {
        let components = url.standardizedFileURL.deletingLastPathComponent().pathComponents.map { $0.lowercased() }
        if components.contains(where: { $0.contains("edgeupdater") || $0.contains("microsoft edge") }) { return .edge }
        if components.contains(where: { $0.contains("微信开发者工具") || $0.contains("wechatwebdevtools") || $0.contains("wechat devtools") }) { return .wechat }
        for component in components {
            guard component.hasSuffix("-updater") else { continue }
            let name = String(component.dropLast("-updater".count))
            guard name.count >= 2, name.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
            return .application(name)
        }
        return nil
    }

    private static func matches(_ process: String, identity: Identity) -> Bool {
        let path = process.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let components = path.split(separator: "/").map(String.init)
        guard let executable = components.last, !executable.isEmpty else { return true }
        // Match executable names or bundle names, never command-line arguments.
        let generic: Set<String> = ["updater", "sparkle", "shipit", "installer", "autoupdate"]
        if generic.contains(executable) || components.contains(where: {
            $0 == "sparkle.framework" || $0 == "shipit.app" || $0 == "updater.app"
        }) { return true }
        switch identity {
        case .edge:
            return components.contains { $0.contains("edgeupdater") || $0.contains("microsoft edge") }
        case .wechat:
            return components.contains { $0.contains("微信开发者工具") || $0.contains("wechatwebdevtools") || $0.contains("wechat devtools") }
        case .application(let name):
            return components.contains { component in
                let normalized = component.filter { $0.isLetter || $0.isNumber }
                let app = name.filter { $0.isLetter || $0.isNumber }
                return normalized == app || normalized == app + "app" || normalized.hasPrefix(app + "updater")
            }
        }
    }

    private static func processSnapshot() -> [String]? {
        guard let result = ProcessRunner.shared.run(executable: URL(fileURLWithPath: "/bin/ps"),
            arguments: ["-axww", "-o", "comm="], environment: nil, timeout: 5),
            !result.timedOut, result.status == 0,
            let output = String(data: result.stdout, encoding: .utf8) else { return nil }
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        return lines.isEmpty ? nil : lines
    }

    /// 目标及祖先不能是链接；目录内链接不跟随，普通条目只保留最新时间。
    private static func fileDates(_ url: URL) -> Date? {
        guard !url.pathComponents.contains("..") else { return nil }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().path else { return nil }

        var latest = Date.distantPast
        func record(_ values: URLResourceValues) -> Bool {
            guard let modified = values.contentModificationDate,
                  let created = values.creationDate else { return false }
            latest = max(latest, modified, created)
            return true
        }
        guard let target = try? url.resourceValues(forKeys: keys),
              target.isSymbolicLink == false, let isDirectory = target.isDirectory,
              record(target) else { return nil }
        if isDirectory {
            var failed = false
            guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [], errorHandler: { _, _ in failed = true; return false }) else { return nil }
            for case let child as URL in enumerator {
                guard let isLink = try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink else { return nil }
                if isLink {
                    enumerator.skipDescendants()
                    continue
                }
                guard let values = try? child.resourceValues(forKeys: keys), record(values) else { return nil }
            }
            if failed { return nil }
        }
        return latest
    }
}
