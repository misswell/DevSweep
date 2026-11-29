import AppKit
import Carbon
import ServiceManagement
import XCTest
@testable import DevSweep

@MainActor
final class LaunchAtLoginTests: XCTestCase {
    func testEnabledStatusTurnsToggleOn() {
        let controller = makeController(status: { .enabled })

        XCTAssertTrue(controller.isEnabled)
        XCTAssertFalse(controller.requiresApproval)
        XCTAssertFalse(controller.loginItemNotFound)
    }

    func testRequiresApprovalKeepsToggleOnAndShowsHint() {
        let controller = makeController(status: { .requiresApproval })

        XCTAssertTrue(controller.isEnabled)
        XCTAssertTrue(controller.requiresApproval)
    }

    func testEnablingRegistersAndRefreshesStatus() {
        var current = SMAppService.Status.notRegistered
        var registerCalls = 0
        let controller = makeController(
            status: { current },
            register: {
                registerCalls += 1
                current = .enabled
            }
        )

        XCTAssertFalse(controller.isEnabled)

        controller.setEnabled(true)

        XCTAssertEqual(registerCalls, 1)
        XCTAssertTrue(controller.isEnabled)
        XCTAssertNil(controller.errorMessage)
    }

    func testRegistrationFailureIsReportedAndLeavesToggleOff() {
        struct RegistrationError: LocalizedError {
            var errorDescription: String? { "被系统拒绝" }
        }

        let controller = makeController(
            status: { .notRegistered },
            register: { throw RegistrationError() }
        )

        controller.setEnabled(true)

        XCTAssertFalse(controller.isEnabled)
        XCTAssertEqual(controller.errorMessage, "被系统拒绝")
    }

    func testDisablingUnregistersAndRefreshesStatus() {
        var current = SMAppService.Status.enabled
        var unregisterCalls = 0
        let controller = makeController(
            status: { current },
            unregister: {
                unregisterCalls += 1
                current = .notRegistered
            }
        )

        controller.setEnabled(false)

        XCTAssertEqual(unregisterCalls, 1)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertNil(controller.errorMessage)
    }

    func testLoginItemLaunchIsDetectedFromOpenApplicationEvent() {
        let event = makeOpenApplicationEvent(launchedAsLoginItem: true)

        XCTAssertTrue(LoginItemLaunchDetector.isLoginItemLaunch(event: event))
    }

    func testManualOpenApplicationIsNotTreatedAsLoginItemLaunch() {
        let event = makeOpenApplicationEvent(launchedAsLoginItem: false)

        XCTAssertFalse(LoginItemLaunchDetector.isLoginItemLaunch(event: event))
        XCTAssertFalse(LoginItemLaunchDetector.isLoginItemLaunch(event: nil))
    }

    private func makeController(
        status: @escaping () -> SMAppService.Status,
        register: @escaping () throws -> Void = {},
        unregister: @escaping () throws -> Void = {}
    ) -> LaunchAtLoginController {
        LaunchAtLoginController(
            service: LaunchAtLoginController.Service(
                status: status,
                register: register,
                unregister: unregister,
                openSystemSettingsLoginItems: {}
            )
        )
    }

    private func makeOpenApplicationEvent(launchedAsLoginItem: Bool) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        if launchedAsLoginItem {
            event.setParam(
                NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem),
                forKeyword: keyAEPropData
            )
        }
        return event
    }
}
