import Foundation

/// One registration snapshot for device recommendations and Runtime dependencies.
/// Keep every registration, including tiny, hidden and whitelisted devices.
struct SimulatorInventory: Decodable {
    struct Device: Decodable {
        let udid: String
        let name: String
        let state: String
        let isAvailable: Bool?
        let dataPath: String?
        let dataPathSize: Int64?
        let lastUsedAt: String?
        let lastBootedAt: String?

        var lastUse: Date? {
            guard let value = lastUsedAt ?? lastBootedAt else { return nil }
            let parser = ISO8601DateFormatter()
            if let date = parser.date(from: value) { return date }
            parser.formatOptions.insert(.withFractionalSeconds)
            return parser.date(from: value)
        }
    }

    let devices: [String: [Device]]

    static func decode(_ data: Data) -> Self? {
        guard let value = try? JSONDecoder().decode(Self.self, from: data),
              value.devices.keys.allSatisfy({ !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) }) else { return nil }
        var ids = Set<UUID>()
        for device in value.devices.values.joined() {
            guard let id = UUID(uuidString: device.udid), ids.insert(id).inserted else { return nil }
        }
        return value
    }

    static func read(using runner: ProcessRunning = ProcessRunner.shared) -> Self? {
        guard let result = runner.run(executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                                      arguments: ["simctl", "list", "devices", "-j"],
                                      environment: nil, timeout: 30),
              !result.timedOut, result.status == 0 else { return nil }
        return decode(result.stdout)
    }

    static func platform(_ runtime: String) -> String {
        let parts = runtime.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
            .split(separator: "-")
        return [parts.first.map(String.init) ?? "", parts.dropFirst().joined(separator: ".")]
            .joined(separator: " ")
    }

    func items(home: URL, now: Date = Date()) -> [CacheItem] {
        let root = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices")
        let registrations = devices.flatMap { runtime, group in
            group.map { (runtime, $0, root.appendingPathComponent($0.udid).standardizedFileURL) }
        }
        let sizes = StorageMeasurementService.measure(registrations.map { $0.2 })
        return registrations.map { runtime, device, path in
            let size = sizes[path.path]
            let bytes = max(0, size?.allocatedBytes ?? 0, device.dataPathSize ?? 0)
            let lastUse = device.lastUse
            let elapsed = lastUse.map { now.timeIntervalSince($0) }
            let usage: String
            if let lastUse, let elapsed, elapsed >= 0 {
                usage = "上次使用 " + lastUse.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))
            } else {
                usage = "无可靠使用记录"
            }
            let advice: SimulatorAdvice
            if device.state != "Shutdown" {
                advice = device.state == "Booted" ? .running : .unknown
            } else if device.isAvailable == nil || !SimulatorCleanupExecutor.hasExpectedDataDirectory(device.dataPath, devicePath: path)
                        || size?.isComplete != true {
                advice = .unknown
            } else if device.isAvailable == false {
                advice = .unavailable
            } else if let elapsed, elapsed >= 30 * 86400 {
                advice = .inactive
            } else if let elapsed, elapsed >= 0, elapsed < 7 * 86400 {
                advice = .recent
            } else if bytes < 100 * 1024 * 1024 {
                advice = .small
            } else {
                advice = .review
            }
            var item = CacheItem(
                category: "CoreSimulator", name: device.name, path: path, size: bytes,
                sizeWarning: size?.warning,
                details: "\(Self.platform(runtime)) · \(usage) · \(device.udid)",
                risk: advice.isProtected ? .manual : .review, kind: .simulatorDevice,
                identifier: device.udid, note: advice.explanation,
                statusTitle: advice.title, isSelected: false
            )
            item.simulatorAdvice = advice
            return item
        }
    }
}

enum SimulatorAdvice: Hashable {
    case running, unknown, unavailable, inactive, recent, small, review

    var isProtected: Bool { self == .running || self == .unknown }
    var worthReviewing: Bool { self == .inactive || self == .unavailable }

    var title: String {
        switch self {
        case .running: return "正在运行"
        case .unknown: return "暂不可删"
        case .unavailable: return "设备不可用"
        case .inactive: return "闲置 ≥30 天"
        case .recent: return "近期使用 · 建议保留"
        case .small: return "占用很小 · 建议保留"
        case .review: return "按需保留"
        }
    }

    var explanation: String {
        let loss = "删除会移除整台设备及其中的 App、登录状态和数据，无法撤销。"
        switch self {
        case .running: return "如只想释放内存，请在「后台进程」中关机，设备数据会保留。"
        case .unknown: return "设备状态、路径或占用未核实，请等设备关机并重新扫描。"
        case .unavailable: return "可能缺少运行时，重新安装对应版本或可恢复使用。" + loss
        case .inactive: return "至少 30 天未使用，请先确认项目不再需要。" + loss
        case .recent: return "近 7 天内用过，建议保留测试环境。" + loss
        case .small: return "回收空间有限。" + loss
        case .review: return "关机不代表闲置。" + loss
        }
    }
}

extension CacheItem {
    var canChooseInXcode: Bool {
        if kind == .simulatorDevice { return risk != .manual && simulatorAdvice?.isProtected == false }
        if kind == .simulatorRuntime { return risk != .manual && runtimeInfo != nil }
        if category == "XCTest" { return risk == .safe && kind == .trash }
        return kind == .trash && (risk != .manual || XcodeStorageClassifier.category(for: self) == .deviceSupport)
    }

    var isRecommendedCache: Bool {
        recommendedAtScan && kind == .trash && risk == .safe && sizeWarning == nil && dependencyRepository == nil
    }
}
