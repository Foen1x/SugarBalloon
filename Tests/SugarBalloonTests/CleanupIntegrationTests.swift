import AppKit
import Foundation
import SystemMetrics
import XCTest
@testable import SugarBalloon

@MainActor
final class CleanupIntegrationTests: XCTestCase {
    func testNormalExitAndConfirmedForceExit() async throws {
        guard let path = ProcessInfo.processInfo.environment["SUGARBALLOON_EXIT_FIXTURE"] else {
            throw XCTSkip("Run script/test_exit_flow.sh to build the macOS app fixture.")
        }
        let url = URL(fileURLWithPath: path)
        let suite = "SugarBalloon.ExitTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MonitorStore(defaults: defaults)

        let ordinary = try await openFixture(url, arguments: [])
        defer { if !ordinary.isTerminated { _ = ordinary.forceTerminate() } }
        let normalGroup = try await group(for: ordinary, store: store)
        store.runManual([normalGroup], extreme: false)
        try await wait(seconds: 20) { ordinary.isTerminated && !store.cleanupBusy }
        XCTAssertEqual(store.preferences.history.first?.result, "已退出")

        let holding = try await openFixture(url, arguments: ["--hold"])
        defer { if !holding.isTerminated { _ = holding.forceTerminate() } }
        let holdGroup = try await group(for: holding, store: store)
        store.runManual([holdGroup], extreme: true)
        try await wait(seconds: 20) { !store.cleanupBusy && !store.pendingExtreme.isEmpty }
        XCTAssertFalse(holding.isTerminated)
        XCTAssertEqual(store.pendingExtreme.map(\.id), [holdGroup.id])
        store.pendingExtreme = [] // The sheet's Cancel action.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(holding.isTerminated)

        store.runManual([holdGroup], extreme: true)
        try await wait(seconds: 20) { !store.cleanupBusy && !store.pendingExtreme.isEmpty }
        store.confirmForce(store.pendingExtreme)
        try await wait(seconds: 20) { holding.isTerminated && !store.cleanupBusy }
        XCTAssertEqual(store.preferences.history.first?.result, "已强制退出")
    }

    func testPreviewRecoveredPressureAndAutomaticExit() async throws {
        guard let path = ProcessInfo.processInfo.environment["SUGARBALLOON_EXIT_FIXTURE"] else {
            throw XCTSkip("Run script/test_exit_flow.sh to build the macOS app fixture.")
        }
        let suite = "SugarBalloon.AutomationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var pressure = Pressure.warning
        var pressureReads: Int?
        let store = MonitorStore(defaults: defaults, readPressure: {
            guard let remaining = pressureReads else { return pressure }
            pressureReads = remaining - 1
            return remaining > 0 ? pressure : .unknown
        })
        let app = try await openFixture(URL(fileURLWithPath: path), arguments: [])
        defer { if !app.isTerminated { _ = app.forceTerminate() } }
        let candidate = try await group(for: app, store: store)
        XCTAssertTrue(store.setRule(.quit, for: candidate))
        store.lastFront[app.processIdentifier] = store.now - 2_000
        func restorePreviousObservation() throws {
            let membership = try Dictionary(uniqueKeysWithValues: candidate.members.map { member in
                (member.id, try XCTUnwrap(member.counters))
            })
            let end = store.now
            var history = ActivityWindow()
            for seconds in stride(from: 310, through: 10, by: -10) {
                history.observe(.init(uptime: end - Double(seconds), members: membership))
            }
            store.windows[candidate.id] = history
            store.pressure = .warning
            store.pressureSince = end - 61
        }
        try restorePreviousObservation()

        await store.automationTick(generation: store.automaticRunGeneration)
        XCTAssertFalse(app.isTerminated)
        XCTAssertTrue(store.preferences.history.isEmpty)
        XCTAssertTrue(store.automaticDecision(for: candidate, rule: .quit).eligible)

        store.preferences.mode = .automatic
        for current in [Pressure.unknown, .normal] {
            pressure = current
            await store.automationTick(generation: store.automaticRunGeneration)
            XCTAssertFalse(app.isTerminated)
            XCTAssertEqual(store.pressure, current)
            XCTAssertNil(store.pressureSince)
            XCTAssertTrue(store.windows.isEmpty)
            XCTAssertTrue(store.preferences.history.isEmpty)
            try restorePreviousObservation()
        }

        pressure = .warning
        store.automaticNext = 0
        pressureReads = 2
        await store.automationTick(generation: store.automaticRunGeneration)
        XCTAssertFalse(app.isTerminated)
        XCTAssertEqual(store.pressure, .unknown)
        XCTAssertEqual(store.preferences.history.first?.result, "已跳过 · 压力、活动或授权已变更")
        XCTAssertTrue(store.preferences.cooldowns.isEmpty)

        pressureReads = nil
        try restorePreviousObservation()
        store.automaticNext = 0
        await store.automationTick(generation: store.automaticRunGeneration)
        XCTAssertTrue(app.isTerminated)
        XCTAssertEqual(store.preferences.history.first?.result, "已退出")
        XCTAssertEqual(store.preferences.history.first?.automatic, true)
        XCTAssertFalse(store.preferences.cooldowns.isEmpty)
    }

    func testCancelManualBatchLeavesRemainingInstanceRunning() async throws {
        guard let path = ProcessInfo.processInfo.environment["SUGARBALLOON_EXIT_FIXTURE"] else {
            throw XCTSkip("Run script/test_exit_flow.sh to build the macOS app fixture.")
        }
        let url = URL(fileURLWithPath: path)
        let suite = "SugarBalloon.BatchTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MonitorStore(defaults: defaults)
        let first = try await openFixture(url, arguments: [])
        defer { if !first.isTerminated { _ = first.forceTerminate() } }
        let second = try await openFixture(url, arguments: [])
        defer { if !second.isTerminated { _ = second.forceTerminate() } }
        XCTAssertNotEqual(first.processIdentifier, second.processIdentifier)
        let firstGroup = try await group(for: first, store: store)
        let secondGroup = try await group(for: second, store: store)

        store.runManual([firstGroup, secondGroup], extreme: false)
        try await wait(seconds: 5) { first.isTerminated }
        XCTAssertTrue(store.manualBatchActive)
        store.cancelPendingManual()
        try await wait(seconds: 20) { !store.cleanupBusy }
        XCTAssertFalse(second.isTerminated)
        XCTAssertEqual(store.preferences.history.map(\.result), ["已退出"])
    }

    func testObserveCandidateInPreviewForPerformance() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SUGARBALLOON_EXIT_FIXTURE"],
              let duration = environment["SUGARBALLOON_BENCHMARK_SECONDS"].flatMap(Int.init),
              duration >= 10 else {
            throw XCTSkip("Set SUGARBALLOON_BENCHMARK_SECONDS and run script/test_exit_flow.sh.")
        }
        let suite = "SugarBalloon.ObservationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var pressure = Pressure.warning
        let store = MonitorStore(defaults: defaults, readPressure: { pressure })
        let app = try await openFixture(URL(fileURLWithPath: path), arguments: [])
        defer { if !app.isTerminated { _ = app.forceTerminate() } }
        let candidate = try await group(for: app, store: store)
        XCTAssertTrue(store.setRule(.quit, for: candidate))
        store.start()
        defer {
            pressure = .normal
            store.updatePressure(.normal)
        }
        store.lastFront[app.processIdentifier] = store.now - 2_000
        try await wait(seconds: 15) { store.windows[candidate.id]?.samples.isEmpty == false }
        let startTime = store.now
        let before = sb_process(getpid(), false)
        var smallest = before.footprint
        var largest = before.footprint
        while store.now - startTime < Double(duration) {
            try await Task.sleep(for: .seconds(min(15, duration)))
            let sample = sb_process(getpid(), false)
            smallest = min(smallest, sample.footprint)
            largest = max(largest, sample.footprint)
        }
        let after = sb_process(getpid(), false)
        let elapsed = store.now - startTime
        let scans = await store.sampler.fullScans
        XCTAssertTrue(before.has_rusage && after.has_rusage)
        XCTAssertTrue(store.windows[candidate.id]?.samples.isEmpty == false)
        XCTAssertFalse(app.isTerminated)
        XCTAssertTrue(store.preferences.history.isEmpty)
        XCTAssertEqual(scans, 0)
        let cpu = Double(after.cpu_ns - before.cpu_ns) / (elapsed * 1e7)
        print(String(format: "Observation benchmark: %.1f s, %.4f%% CPU, %llu–%llu bytes footprint, %llu bytes written, %d full scans",
                     elapsed, cpu, smallest, largest, after.written - before.written, scans))
    }

    private func openFixture(_ url: URL, arguments: [String]) async throws -> NSRunningApplication {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.createsNewApplicationInstance = true
        config.arguments = arguments
        let application = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NSRunningApplication, Error>) in
            NSWorkspace.shared.openApplication(at: url, configuration: config) { application, error in
                if let application { continuation.resume(returning: application) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileNoSuchFile)) }
            }
        }
        try await wait(seconds: 5) { application.isFinishedLaunching }
        return application
    }

    private func group(for app: NSRunningApplication, store: MonitorStore) async throws -> AppGroup {
        store.refreshCleanupList()
        try await wait(seconds: 8) { store.cleanupGroups.contains { $0.id.pid == app.processIdentifier } }
        let entry = try XCTUnwrap(store.cleanupGroups.first { $0.id.pid == app.processIdentifier })
        XCTAssertNil(entry.protection)
        return entry
    }

    private func wait(seconds: Double, condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "Fixture did not reach expected state"])
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }
}
