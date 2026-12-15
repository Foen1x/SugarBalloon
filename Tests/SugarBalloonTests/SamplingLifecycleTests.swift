import Foundation
import XCTest
@testable import SugarBalloon

final class SamplingLifecycleTests: XCTestCase {
    @MainActor
    func testAuthorizedCandidateChecksLivePressureWithFixedMenuIcon() async throws {
        let name = "SugarBalloon.PressureSamplingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = MonitorStore(defaults: defaults, readPressure: { .warning })
        store.preferences.rules["com.foen1x.test.fixture|requirement"] = .quit
        store.pressure = .normal
        store.started = true

        store.scheduleAutomation()
        for _ in 0..<20 where store.pressure != .warning {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(store.pressure, .warning)
        XCTAssertNotNil(store.pressureSince)
        XCTAssertNil(store.system)

        store.preferences.mode = .paused
        store.scheduleAutomation()
        XCTAssertNil(store.systemTask)
    }

    @MainActor
    func testSystemSamplingFollowsDynamicMenuIconAndVisibleOverview() async throws {
        let name = "SugarBalloon.SystemSamplingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = MonitorStore(defaults: defaults)
        store.started = true

        XCTAssertEqual(store.preferences.iconPlacement, .menuBar)
        XCTAssertEqual(store.preferences.menuIcon, .fixed)
        store.scheduleSystem()
        XCTAssertNil(store.systemTask)

        store.preferences.menuIcon = .cpu
        store.scheduleSystem()
        XCTAssertNotNil(store.systemTask)

        store.preferences.menuIcon = .memoryAvailable
        XCTAssertEqual(Preferences(defaults: defaults).menuIcon, .memoryAvailable)
        store.scheduleSystem()
        XCTAssertNotNil(store.systemTask)
        for _ in 0..<20 where store.system == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let memory = try XCTUnwrap(store.system?.memoryUsage)
        XCTAssertEqual(memory.usedPercent + memory.availablePercent, 100)
        XCTAssertNil(store.system?.cpu)
        XCTAssertNil(store.system?.swap)
        XCTAssertNil(store.system?.disk)
        XCTAssertNil(store.system?.network)

        store.preferences.iconPlacement = .dock
        store.scheduleSystem()
        XCTAssertNil(store.systemTask)
        XCTAssertNil(store.system)
        XCTAssertEqual(Preferences(defaults: defaults).iconPlacement, .dock)
        XCTAssertEqual(store.preferences.menuIcon, .memoryAvailable)

        store.preferences.iconPlacement = .menuBar
        store.scheduleSystem()
        XCTAssertNotNil(store.systemTask)

        store.preferences.menuIcon = .fixed

        store.overviewPage = true
        store.setWindowVisibility(true)
        XCTAssertNotNil(store.systemTask)
        store.setWindowVisibility(false)
        XCTAssertNil(store.systemTask)
    }

    @MainActor
    func testFullScanFollowsVisibleProcessTable() async throws {
        let name = "SugarBalloon.SamplingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = MonitorStore(defaults: defaults)
        store.preferences.mode = .paused
        store.started = true

        store.scheduleTable()
        let initial = await store.sampler.fullScans
        XCTAssertEqual(initial, 0)
        store.processPage = true
        store.setWindowVisibility(true)
        for _ in 0..<25 where store.snapshot == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let visible = await store.sampler.fullScans
        XCTAssertGreaterThan(visible, 0)
        XCTAssertNotNil(store.snapshot)

        store.setWindowVisibility(false)
        XCTAssertNil(store.snapshot)
        try await Task.sleep(for: .seconds(3))
        let hidden = await store.sampler.fullScans
        XCTAssertEqual(hidden, visible)
    }
}
