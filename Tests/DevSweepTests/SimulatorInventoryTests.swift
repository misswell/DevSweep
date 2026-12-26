import Foundation
import XCTest
@testable import DevSweep

final class SimulatorInventoryTests: XCTestCase {
    private let key = "com.apple.CoreSimulator.SimRuntime.iOS-26-3"

    private struct Fixed: SimulatorRuntimeListing {
        let images: [SimulatorRuntimeInfo]
        func runtimes() throws -> [SimulatorRuntimeInfo] { images }
    }

    private func image(_ id: String, version: String, key: String) -> SimulatorRuntimeInfo {
        SimulatorRuntimeInfo(identifier: id, runtimeIdentifier: key,
                             platformIdentifier: "com.apple.platform.iphonesimulator", version: version,
                             deletable: true, sizeBytes: 1_000, mountPath: "/Library/Developer/CoreSimulator/Volumes/\(id)",
                             state: "Ready")
    }

    func testInvalidRegistrationCannotImplyNoDependencies() throws {
        let row = ["udid": UUID().uuidString, "state": "Shutdown", "name": "Unit"]
        for pairs in [[key: [row, row]], [key: [["udid": "../bad", "name": "Unit", "state": "Booted"]]]] {
            XCTAssertNil(SimulatorInventory.decode(try JSONSerialization.data(withJSONObject: ["devices": pairs])))
        }
        XCTAssertNil(SimulatorInventory.decode(Data("{}".utf8)))
    }

    func testUseHistoryAndAvailabilityGuideButNeverPreselectDevices() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-26T12:00:00Z"))
        let cases: [(String, String, Bool?, String?, SimulatorAdvice)] = [
            ("Cache log", "Shutdown", true, "2026-11-26T12:00:00Z", .inactive),
            ("Test", "Shutdown", true, "2026-12-26T10:00:00.123Z", .recent),
            ("Booted", "Booted", true, nil, .running),
            ("Transition", "Booting", false, nil, .unknown),
            ("Unavailable", "Shutdown", false, nil, .unavailable),
            ("Unknown", "Shutdown", nil, nil, .unknown),
            ("No history", "Shutdown", true, nil, .review),
            ("No date", "Shutdown", true, "not-a-date", .review)
        ]
        var entries: [[String: Any]] = []
        for (name, state, available, date, _) in cases {
            let id = UUID().uuidString
            let folder = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(id)/data")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var entry: [String: Any] = ["udid": id, "name": name, "state": state,
                                        "dataPath": folder.path, "dataPathSize": 1_000_000_000]
            if let date { entry["lastUsedAt"] = date }
            if let available { entry["isAvailable"] = available }
            entries.append(entry)
        }
        let json = try JSONSerialization.data(withJSONObject: ["devices": [key: entries]])
        let inventory = try XCTUnwrap(SimulatorInventory.decode(json))
        let items = inventory.items(home: home, now: now)
        XCTAssertEqual(items.count, cases.count)
        for (name, _, _, _, advice) in cases {
            let item = try XCTUnwrap(items.first { $0.name == name })
            XCTAssertEqual(item.simulatorAdvice, advice, name)
            XCTAssertEqual(item.canChooseInXcode, !advice.isProtected, name)
            XCTAssertEqual(XcodeStorageClassifier.category(for: item),
                           advice == .unavailable ? .unavailableSimulators : .simulatorDevices)
            XCTAssertFalse(item.isSelected)
            XCTAssertFalse(CleanupSelection.isBatchSelectable(item))
            XCTAssertTrue(item.details.contains("iOS 26.3"))
            XCTAssertFalse(SelectionMemory.restore([item], from: [item.path.path: true])[0].isSelected)
        }
        let inactive = try XCTUnwrap(items.first { $0.simulatorAdvice == .inactive })
        XCTAssertTrue(CleanupSelection.confirmation(for: [inactive]).contains("无法撤销"))
    }

    @MainActor
    func testFullInventoryControlsRuntimeSelectionAndTotals() throws {
        let old = image("OLD", version: "26.3.1", key: key)
        let newest = image("NEW", version: "27.3", key: "com.apple.CoreSimulator.SimRuntime.iOS-27-3")
        let runtimeLister = Fixed(images: [old, newest])
        let device = SimulatorInventory.Device(udid: UUID().uuidString, name: "Registered", state: "Shutdown",
            isAvailable: true, dataPath: nil, dataPathSize: nil, lastUsedAt: nil, lastBootedAt: nil)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SimulatorInventoryTests"))
        defer { defaults.removePersistentDomain(forName: "SimulatorInventoryTests") }
        defaults.set(["OLD"], forKey: XcodeRuntimeSource.selectionDefaultsKey)
        defaults.set(true, forKey: XcodeStorageSelection.categoryKeyPrefix + "simulatorDevices")
        let source = XcodeRuntimeSource(defaults: defaults)
        var selection = XcodeStorageSelection(defaults: defaults)
        XCTAssertFalse(selection.isCategoryEnabled(.simulatorDevices))
        selection.setCategory(.runtimes, enabled: true)
        for inventory in [SimulatorInventory(devices: [key: []]), SimulatorInventory(devices: [:]), SimulatorInventory(devices: [key: [device]]), nil] {
            var collector = ScanCollector()
            let entries = CacheScanner.simulatorRuntimeItems(runtimeLister: runtimeLister,
                inventory: inventory, home: URL(fileURLWithPath: "/tmp"), collector: &collector)
            source.synchronize(items: entries, error: nil)
            XCTAssertTrue(source.selectedRuntimeIdentifiers.isEmpty)
            let allowed = inventory?.devices[key]?.isEmpty == true
            XCTAssertEqual(source.selectableRuntimeIdentifiers, allowed ? ["OLD"] : [])
            let snapshot = XcodeStorageSnapshot.build(items: entries, runtimeItems: source.runtimeSummaries,
                                                       diskTotalBytes: nil, diskAvailableBytes: nil)
            XCTAssertEqual(snapshot.summary.totalBytes, 2_000)
            XCTAssertEqual(snapshot.summary.simulatorDeviceBytes, 0)
            XCTAssertEqual(snapshot.summary.deletableRuntimeBytes, allowed ? 1_000 : 0)
            let plan = XcodeCleanupPlan.make(items: entries, selection: selection, rows: snapshot.rows,
                selectedRuntimeIdentifiers: ["OLD", "NEW"], runtimeBytesByIdentifier: ["OLD": 1_000, "NEW": 1_000])
            XCTAssertEqual(plan.runtimeIdentifiers, allowed ? ["OLD"] : [])
            XCTAssertEqual(plan.totalBytes, allowed ? 1_000 : 0)
            source.setRuntimeSelected("OLD", selected: true)
        }
    }

    func testRecommendedPlanExcludesManualClonesDevicesAndPartialMeasurements() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SimulatorPlanTests"))
        defer { defaults.removePersistentDomain(forName: "SimulatorPlanTests") }
        var selection = XcodeStorageSelection(defaults: defaults)
        let cache = CacheItem(category: "Xcode", name: "DerivedData", path: URL(fileURLWithPath: "/tmp/DerivedData"), size: 42)
        let busy = CacheItem(category: "XCTest", name: "XCTest", path: URL(fileURLWithPath: "/tmp/clone"), size: 50, risk: .manual)
        let partial = CacheItem(category: "Xcode", name: "DerivedData", path: URL(fileURLWithPath: "/tmp/other"),
                                size: 30, sizeWarning: "partial")
        let simulator = CacheItem(category: "CoreSimulator", name: "Unit", path: URL(fileURLWithPath: "/tmp/unit"),
                                  size: 80, risk: .manual, kind: .simulatorDevice)
        let items = [cache, busy, partial, simulator]
        let rows = XcodeStorageRows.rows(from: XcodeStorageSummary(items: items), items: items)
        selection.selectRecommended(items)
        let plan = XcodeCleanupPlan.make(items: items, selection: selection, rows: rows,
                                         selectedRuntimeIdentifiers: [], runtimeBytesByIdentifier: [:])
        XCTAssertEqual(plan.items.map(\.id), [cache.id])
        XCTAssertTrue(XcodeLaunchPreflight.preflight(activity: .unknown, targets: [simulator]).isBlocked)
    }

    @MainActor
    func testRecommendationsRespectScopeAndOriginalScanDecision() throws {
        let suite = "ScopedRecommendations-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DevSweepStore(defaults: defaults, home: home)
        func item(_ name: String, _ risk: RiskLevel = .safe, selected: Bool = true) -> CacheItem {
            CacheItem(category: "Xcode", name: name, path: home.appendingPathComponent(name),
                      size: 100, risk: risk, isSelected: selected)
        }
        var old = item("old")
        old.isSelected = false
        var recent = item("recent", selected: false)
        recent.isSelected = true
        let page = [old, recent, item("review", .review), item("manual", .manual)]
        let outside = item("outside", .review)
        store.applyScanResult(ScanReport(scannedRoots: [], items: page + [outside], checkedPaths: 5,
            matchedPaths: 5, skippedPaths: 0, permissionFailures: 0,
            incompleteMeasurements: 0, diagnostics: [], duration: 0))
        let revision = store.itemsRevision
        store.selectRecommended(in: page)
        XCTAssertEqual(store.itemsRevision, revision + 1)
        XCTAssertEqual(Set(store.items.filter(\.isSelected).map(\.name)), ["old", "outside"])
    }

    func testSingleDeviceChoiceNeverAddsNewlyVisibleSiblings() throws {
        let suite = "DeviceChoice-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var selection = XcodeStorageSelection(defaults: defaults)
        selection.setItemSelected(true, path: "/first", in: .simulatorDevices, siblings: ["/first"])
        XCTAssertTrue(selection.isItemSelected("/first", in: .simulatorDevices))
        XCTAssertFalse(selection.isItemSelected("/second", in: .simulatorDevices))
        XCTAssertFalse(XcodeStorageSelection(defaults: defaults).isItemSelected("/first", in: .simulatorDevices))
        selection.resetIndividualChoices()
        XCTAssertFalse(selection.isItemSelected("/first", in: .simulatorDevices))
    }
}
