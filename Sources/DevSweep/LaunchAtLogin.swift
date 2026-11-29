import AppKit
import Carbon
import Combine
import ServiceManagement

/// 系统用 `keyAELaunchedAsLogInItem` 标记登录项启动；手动打开不会带这个标记。
enum LoginItemLaunchDetector {
    static func isLoginItemLaunch(event: NSAppleEventDescriptor?) -> Bool {
        guard let event else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// 开机启动由系统登录项（SMAppService）负责注册，状态始终以系统为准。
@MainActor
final class LaunchAtLoginController: ObservableObject {
    struct Service {
        var status: () -> SMAppService.Status
        var register: () throws -> Void
        var unregister: () throws -> Void
        var openSystemSettingsLoginItems: () -> Void

        static var live: Service {
            Service(
                status: { SMAppService.mainApp.status },
                register: { try SMAppService.mainApp.register() },
                unregister: { try SMAppService.mainApp.unregister() },
                openSystemSettingsLoginItems: { SMAppService.openSystemSettingsLoginItems() }
            )
        }
    }

    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var isEnabled = false
    @Published private(set) var requiresApproval = false
    @Published private(set) var errorMessage: String?

    private let service: Service
    private var cancellables = Set<AnyCancellable>()

    init(service: Service = .live) {
        self.service = service
        refresh()
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.refresh()
            }
            .store(in: &cancellables)
    }

    var loginItemNotFound: Bool {
        status == .notFound
    }

    func refresh() {
        status = service.status()
        switch status {
        case .enabled:
            isEnabled = true
            requiresApproval = false
        case .requiresApproval:
            isEnabled = true
            requiresApproval = true
        case .notRegistered, .notFound:
            isEnabled = false
            requiresApproval = false
        @unknown default:
            isEnabled = false
            requiresApproval = false
        }
    }

    func setEnabled(_ enabled: Bool) {
        errorMessage = nil
        let current = service.status()
        do {
            if enabled {
                if current == .notRegistered || current == .notFound {
                    try service.register()
                }
            } else if current == .enabled || current == .requiresApproval {
                try service.unregister()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refresh()
        }
    }

    func openSystemSettings() {
        service.openSystemSettingsLoginItems()
    }
}
