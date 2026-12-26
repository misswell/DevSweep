import AppKit
import Darwin
import Foundation

enum ChromeModelError: LocalizedError {
    case running, processUnknown, changed, restricted, writeFailed, recovery(URL), trashFailed
    var errorDescription: String? {
        switch self {
        case .running: return "请用 ⌘Q 完全退出 Google Chrome，等待后台进程退出后再试。"
        case .processUnknown: return "无法核实 Chrome 是否已退出，已停止操作。"
        case .changed: return "文件或设置已变化，请重新检测后再确认。"
        case .restricted: return "当前无法直接更改，请在 Chrome 中核对设备端 AI 设置。"
        case .writeFailed: return "无法验证写入，请重新检测并在 Chrome 中核对设置。"
        case .recovery(let url): return "原配置已保留在 \(url.path)，请勿启动 Chrome，先核对配置。"
        case .trashFailed: return "未能确认该版本已移入废纸篓，请重新检测。"
        }
    }
}

extension ChromeModelInventory {
    static func hasProtectedModel(home: URL, whitelist: [URL]) -> Bool {
        [root(home: home), manifestRoot(home: home)].contains {
            PathWhitelist.overlaps($0, protectedPaths: whitelist)
        }
    }
}

extension ChromeModelInventory.Version {
    var label: String {
        let parent = path.deletingLastPathComponent().lastPathComponent
        return parent == "OptGuideOnDeviceModel" ? path.lastPathComponent
            : "\(path.lastPathComponent) · \(parent.prefix(8))"
    }

    var item: CacheItem {
        CacheItem(category: "浏览器缓存", name: "Chrome 设备端 AI · \(label)",
                  path: path, size: bytes, details: path.devSweepDisplayPath, risk: .manual,
                  expectedFileIdentity: identity, note: "请到「Chrome 本地 AI」单独清理或更改自动下载设置。",
                  statusTitle: "单独管理", isSelected: false)
    }
}

enum ChromeModelCleanup {
    static func validateProcesses(_ output: String) throws {
        let lines = output.split(whereSeparator: \.isNewline)
        guard !lines.isEmpty else { throw ChromeModelError.processUnknown }
        for line in lines {
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard fields.count == 2, let pid = Int32(fields[0]), pid > 0 else {
                throw ChromeModelError.processUnknown
            }
            let command = String(fields[1]).trimmingCharacters(in: .whitespaces)
            let name = URL(fileURLWithPath: command).lastPathComponent
            if name == "Google Chrome" || name.hasPrefix("Google Chrome Helper")
                || command.contains("/Google Chrome.app/Contents/") {
                throw ChromeModelError.running
            }
        }
    }

    static func checkIdle(home: URL) throws {
        guard let result = ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/ps"),
                                            arguments: ["-x", "-o", "pid=,comm="], timeout: 5),
              !result.timedOut, result.status == 0,
              let output = String(data: result.stdout, encoding: .utf8) else { throw ChromeModelError.processUnknown }
        try validateProcesses(output)
        let lock = ChromeModelSettings.file(home: home).deletingLastPathComponent().appendingPathComponent("SingletonLock")
        var info = stat()
        if lstat(lock.path, &info) == 0 { throw ChromeModelError.running }
        guard errno == ENOENT else { throw ChromeModelError.processUnknown }
    }

    static func trash(_ version: ChromeModelInventory.Version, context: DeletionContext,
                      executor: TrashExecuting, checkIdle: () throws -> Void) throws {
        try checkIdle()
        guard ChromeModelInventory.scan(home: context.home).versions.contains(version) else {
            throw ChromeModelError.changed
        }
        try DeletionValidator.validateChromeModel(version, context: context)
        try checkIdle()
        guard ChromeModelInventory.scan(home: context.home).versions.contains(version) else {
            throw ChromeModelError.changed
        }
        try executor.trash(version.path)
        var info = stat()
        guard lstat(version.path.path, &info) != 0, errno == ENOENT else { throw ChromeModelError.trashFailed }
    }
}

enum ChromeModelAction: Equatable {
    case refresh
    case trash(ChromeModelInventory.Version)
    case setEnabled(Bool, expected: ChromeModelSettings)

    func perform(home: URL, whitelist: [URL], projects: [URL]) throws -> String? {
        let checkIdle = { try ChromeModelCleanup.checkIdle(home: home) }
        switch self {
        case .refresh: return nil
        case .trash(let version):
            guard !ChromeModelSettings.isManaged else { throw ChromeModelError.restricted }
            let context = DeletionContext(whitelistedPaths: whitelist, projectRoots: projects, home: home,
                                          allowedPaths: [version.path])
            try ChromeModelCleanup.trash(version, context: context, executor: FileManagerTrashExecutor(),
                                          checkIdle: checkIdle)
            return "已将 \(version.path.lastPathComponent) 移入废纸篓。下载设置未改变。"
        case .setEnabled(let enabled, let expected):
            try ChromeModelSettings.setEnabled(enabled, expected: expected, home: home, whitelist: whitelist,
                                               managed: { ChromeModelSettings.isManaged },
                                               supported: ChromeModelSettings.isSupported, checkIdle: checkIdle)
            return enabled ? "已写入允许下载的偏好。下次启动 Chrome 后可能重新下载。"
                : "已写入关闭偏好。请在下次启动 Chrome 后核对设备端 AI 设置和剩余模型。"
        }
    }
}
