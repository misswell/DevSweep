import Darwin
import Foundation

enum SystemDataLocation: CaseIterable, Hashable, Sendable {
    case recordings
    case pasteboardArchives
    case spotlight

    private var relativePath: String {
        switch self {
        case .recordings:
            return "Library/Group Containers/group.com.apple.screencapture/ScreenRecordings"
        case .pasteboardArchives:
            return "Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/archives"
        case .spotlight:
            return "System/Volumes/Data/.Spotlight-V100"
        }
    }

    private func base(home: URL) -> URL {
        self == .spotlight ? URL(fileURLWithPath: "/", isDirectory: true) : home
    }

    /// 目录树分类和初次展示只拼接路径，不探测受保护目录。
    func url(home: URL) -> URL {
        base(home: home).appendingPathComponent(relativePath, isDirectory: true)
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
        var current = base(home: home)
        for component in relativePath.split(separator: "/") {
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
