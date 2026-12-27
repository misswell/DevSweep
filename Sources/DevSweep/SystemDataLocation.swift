import Darwin
import Foundation

enum SystemDataGroup: String, CaseIterable {
    case common = "常用位置"
    case devices = "备份与固件"
    case runtime = "系统运行"
    case downloads = "壁纸与更新"

    var locations: [SystemDataLocation] {
        switch self {
        case .common: return [.recordings, .pasteboardArchives, .spotlight]
        case .devices: return [.deviceBackups, .iPhoneUpdates, .iPadUpdates]
        case .runtime: return [.systemReports, .unifiedLogs, .virtualMemory]
        case .downloads: return [.aerialVideos, .sharedAerialVideos, .systemUpdates]
        }
    }
}

/// 绝对路径从卷根目录开始，其余位置均以当前用户的个人目录为起点。
enum SystemDataLocation: String, CaseIterable, Sendable {
    case recordings = "Library/Group Containers/group.com.apple.screencapture/ScreenRecordings"
    case pasteboardArchives = "Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/archives"
    case spotlight = "/System/Volumes/Data/.Spotlight-V100"
    case deviceBackups = "Library/Application Support/MobileSync/Backup"
    case iPhoneUpdates = "Library/iTunes/iPhone Software Updates"
    case iPadUpdates = "Library/iTunes/iPad Software Updates"
    case systemReports = "/Library/Logs/DiagnosticReports"
    case unifiedLogs = "/private/var/db/diagnostics"
    case virtualMemory = "/private/var/vm"
    case aerialVideos = "Library/Application Support/com.apple.wallpaper/aerials/videos"
    case sharedAerialVideos = "/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR240FPS"
    case systemUpdates = "/Library/Updates"

    private var isAbsolute: Bool { rawValue.hasPrefix("/") }

    /// 目录树分类和初次展示只拼接路径，不探测受保护目录。
    func url(home: URL) -> URL {
        isAbsolute ? URL(fileURLWithPath: rawValue, isDirectory: true)
                   : home.appendingPathComponent(rawValue, isDirectory: true)
    }

    /// 补充发现页系统前缀未覆盖的路径，不探测目录是否存在。
    static func additionalManagedPaths(home: URL) -> [String] {
        allCases.compactMap { location in
            // standardizedFileURL 可能将存在的 /private/var 路径缩写为 /var。
            // 只保护对应子树，避免把 /var/folders 下的临时工作区也算进来。
            if location.rawValue.hasPrefix("/private/var/") {
                return String(location.rawValue.dropFirst("/private".count))
            }
            guard !location.isAbsolute else { return nil }
            // 剪贴板只测量 archives，但保护整个共享目录。
            let target = location.url(home: home)
            return location == .pasteboardArchives ? target.deletingLastPathComponent().path : target.path
        }
    }

    func inspect(home: URL) -> StorageMeasurement {
        if let problem = pathFailure(home: home) {
            return StorageMeasurement(allocatedBytes: 0, state: .failed, failureReason: problem)
        }
        let measurement = StorageMeasurementService.measure(url(home: home))
        if measurement.state == .partial && measurement.allocatedBytes == 0 {
            return StorageMeasurement(allocatedBytes: 0, state: .failed, failureReason: "部分内容无法读取，无法统计")
        }
        return measurement
    }

    func canReveal(home: URL) -> Bool {
        pathFailure(home: home) == nil
    }

    /// 逐级检查，防止中间目录是指向其他位置的符号链接。
    private func pathFailure(home: URL) -> String? {
        var current = isAbsolute ? URL(fileURLWithPath: "/", isDirectory: true) : home
        for component in rawValue.split(separator: "/") {
            current.appendPathComponent(String(component), isDirectory: true)
            var info = stat()
            guard lstat(current.path, &info) == 0 else {
                switch errno {
                case ENOENT: return "目录不存在"
                case ENOTDIR: return "不是目录"
                case EACCES, EPERM: return "权限不足"
                default: return "无法访问目录"
                }
            }
            let type = info.st_mode & S_IFMT
            if type == S_IFLNK { return "路径包含符号链接" }
            if type != S_IFDIR { return "不是目录" }
        }
        return access(current.path, R_OK | X_OK) == 0 ? nil : "权限不足"
    }
}
