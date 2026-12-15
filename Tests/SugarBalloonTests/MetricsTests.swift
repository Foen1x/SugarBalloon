import Darwin
import Foundation
import XCTest
@testable import SugarBalloon

final class MetricsTests: XCTestCase {
    func testRatesAndRollingWindow() throws {
        let id = ProcessID(pid: 123, seconds: 1, microseconds: 0)
        let before = Counters(cpuNS: 1_000_000_000, read: 0, written: 0)
        let after = Counters(cpuNS: 4_000_000_000, read: 4 * 1_048_576, written: 0)
        let rates = try XCTUnwrap(after.rates(since: before, elapsed: 2))
        XCTAssertEqual(rates.cpu, 150)
        XCTAssertEqual(rates.read, 2 * 1_048_576)
        XCTAssertNil(before.rates(since: after, elapsed: 2))

        var window = ActivityWindow()
        for time in stride(from: 100, through: 400, by: 10) {
            window.observe(.init(uptime: Double(time), members: [id: before]))
        }
        XCTAssertEqual(window.rates(now: 400)?.cpu, 0)
        XCTAssertNil(window.rates(now: 426))
        window.observe(.init(uptime: 410, members: [
            ProcessID(pid: 123, seconds: 2, microseconds: 0): before
        ]))
        XCTAssertNil(window.rates(now: 410))
    }

    func testKnownProcessCommandRetainsEmptyAndUnicodeArguments() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "exec sleep 60", "sugar-review", "Space Arg", "", "中文", "a'b", "--token=fixture-secret"]
        // A shell exec replaces argv. Keep an actual shell command as a live process instead.
        child.arguments?[1] = "read -r PRESERVED"
        let keepOpen = Pipe()
        child.standardInput = keepOpen
        try child.run()
        defer {
            try? keepOpen.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        let id = try XCTUnwrap(MetricsSampler.identity(child.processIdentifier))
        let sampler = MetricsSampler()
        let command = await sampler.command(for: id)
        XCTAssertNil(command.issue)
        XCTAssertEqual(Array(command.arguments.suffix(5)), ["Space Arg", "", "中文", "a'b", "--token=fixture-secret"])
        XCTAssertEqual(command.redacted.last, "--token=••••")
        XCTAssertTrue(try XCTUnwrap(command.shellLine(reveal: true)).contains("'' '中文' 'a'\\''b'"))
        XCTAssertFalse(try XCTUnwrap(command.shellLine(reveal: false)).contains("fixture-secret"))

        let wrong = ProcessID(pid: id.pid, seconds: id.seconds, microseconds: id.microseconds + 1)
        let replaced = await sampler.command(for: wrong)
        XCTAssertEqual(replaced.issue, .exited)
        XCTAssertTrue(replaced.arguments.isEmpty)
        let descendants = await sampler.descendants(of: [getpid()])
        XCTAssertTrue(descendants.rows.contains { $0.id == id })
    }

    func testProcessAndSystemSamplerReadLiveSystem() async throws {
        let sampler = MetricsSampler()
        let first = await sampler.processes()
        let initial = try XCTUnwrap(first)
        let current = try XCTUnwrap(initial.rows.first { $0.pid == getpid() })
        XCTAssertTrue(current.id.isVerified)
        XCTAssertEqual(current.owner, getuid())
        XCTAssertGreaterThan(current.footprint ?? 0, 0)
        XCTAssertGreaterThan(current.threads ?? 0, 0)
        try await Task.sleep(for: .milliseconds(100))
        let second = await sampler.processes()
        let currentRates = try XCTUnwrap(second?.rows.first { $0.id == current.id }?.rates)
        XCTAssertGreaterThanOrEqual(currentRates.cpu, 0)
        let system = await sampler.system(includeCPU: true, details: true)
        XCTAssertGreaterThan(system?.physical ?? 0, 0)
        XCTAssertNotNil(system?.wired)
        var load: CPULoad?
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(200))
            load = await sampler.system(includeCPU: true, details: false)?.cpu
            if load != nil { break }
        }
        let cpu = try XCTUnwrap(load)
        XCTAssertEqual(cpu.total + cpu.idle, 100, accuracy: 0.0001)
    }

    func testCleanupPolicyBoundaryAndProtection() {
        let date = Date()
        let idle = ProcessRates(cpu: 0.4, read: 8 * 1024, written: 0)
        func decision(_ pressureDuration: Double, rule: AppRule = .quit, protection: String? = nil,
                      lastFront: Double? = 100, cooldown: Date? = nil, activity: ProcessRates? = idle) -> CleanupDecision {
            CleanupDecision.evaluate(now: 2000, pressureSince: 2000 - pressureDuration, lastFront: lastFront,
                                     idleMinutes: 30, rates: activity, rule: rule, cooldownEnd: cooldown, date: date,
                                     protection: protection)
        }
        XCTAssertFalse(decision(59).eligible)
        XCTAssertTrue(decision(60).eligible)
        XCTAssertFalse(decision(60, rule: .remind).eligible)
        XCTAssertFalse(decision(60, rule: .protect).eligible)
        XCTAssertFalse(decision(60, protection: "当前前台应用").eligible)
        XCTAssertFalse(decision(60, lastFront: nil).eligible)
        XCTAssertFalse(decision(60, cooldown: date.addingTimeInterval(30)).eligible)
        XCTAssertFalse(decision(60, activity: nil).eligible)
        XCTAssertFalse(decision(60, activity: .init(cpu: 1, read: 0, written: 0)).eligible)
    }
}
