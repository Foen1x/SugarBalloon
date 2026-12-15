import Darwin
import Foundation
import OSLog
import SystemMetrics

actor MetricsSampler {
    private let log = Logger(subsystem: "com.foen1x.SugarBalloon", category: "Sampling")
    private var cpu: SBCPU?
    private var lastCPULoad: CPULoad?
    private var disk: (SBIO, Double)?
    private var network: (SBIO, Double)?
    private var previous: [ProcessID: Counters] = [:]
    private var previousTime: Double?
    private var users: [UInt32: String] = [:]
    private(set) var fullScans = 0

    func system(includeCPU: Bool, details: Bool, includeMemory: Bool = false) -> SystemSample? {
        guard includeCPU || includeMemory || details else {
            resetSystem()
            return nil
        }
        var load: CPULoad?
        if includeCPU {
            var sample = SBCPU()
            if sb_cpu(&sample) {
                if let last = cpu {
                    let user = Double(sample.user &- last.user) + Double(sample.nice &- last.nice)
                    let system = Double(sample.system &- last.system)
                    let idle = Double(sample.idle &- last.idle)
                    let total = user + system + idle
                    if total > 0 {
                        lastCPULoad = CPULoad(user: user / total * 100, system: system / total * 100, idle: idle / total * 100)
                    }
                    load = lastCPULoad
                }
                cpu = sample
            } else {
                cpu = nil
                lastCPULoad = nil
            }
        } else {
            cpu = nil
            lastCPULoad = nil
        }
        let memory = (details || includeMemory) ? sb_memory(details) : SBMemory()
        let usage = memory.has_vm ? MemoryUsage(total: memory.physical, used: memory.used) : nil
        guard details else {
            disk = nil
            network = nil
            return SystemSample(cpu: load, physical: nil, wired: nil, compressed: nil,
                                swap: nil, disk: nil, network: nil, memoryUsage: usage)
        }
        let now = ProcessInfo.processInfo.systemUptime
        return SystemSample(cpu: load,
                            physical: memory.physical > 0 ? memory.physical : nil,
                            wired: memory.has_vm ? memory.wired : nil,
                            compressed: memory.has_vm ? memory.compressed : nil,
                            swap: memory.has_swap ? memory.swap : nil,
                            disk: Self.ioRates(sb_disk(), time: now, previous: &disk),
                            network: Self.ioRates(sb_network(), time: now, previous: &network),
                            memoryUsage: usage)
    }

    func resetSystem() {
        cpu = nil
        lastCPULoad = nil
        disk = nil
        network = nil
    }

    func resetProcesses() {
        previous = [:]
        previousTime = nil
    }

    func processes(includeThreads: Bool = true) -> ProcessSnapshot? {
        guard !Task.isCancelled else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        var count: Int32 = 0
        guard let buffer = sb_process_ids(&count) else { return nil }
        defer { free(buffer) }
        fullScans += 1
        var rows: [ProcessRow] = []
        rows.reserveCapacity(Int(count))
        var counters: [ProcessID: Counters] = [:]
        let elapsed = previousTime.map { now - $0 } ?? 0
        for pid in UnsafeBufferPointer(start: buffer, count: Int(count)) {
            guard !Task.isCancelled else { return nil }
            guard pid > 0 else { continue }
            var row = read(pid, includeThreads: includeThreads)
            if row.id.isVerified, let sample = row.counters {
                if let prior = previous[row.id], elapsed < 10 {
                    row.rates = sample.rates(since: prior, elapsed: elapsed)
                }
                counters[row.id] = sample
            }
            rows.append(row)
        }
        previousTime = now
        previous = counters
        let milliseconds = (ProcessInfo.processInfo.systemUptime - now) * 1000
        log.debug("Full process scan finished. Rows: \(rows.count, privacy: .public). Duration: \(milliseconds, privacy: .public) ms.")
        return ProcessSnapshot(uptime: now, date: .now, rows: rows)
    }

    func targeted(_ pids: Set<Int32>) -> ProcessSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        let rows = pids.map { read($0, includeThreads: false) }
        return ProcessSnapshot(uptime: now, date: .now, rows: rows)
    }

    func descendants(of roots: Set<Int32>, excluding others: Set<Int32> = []) -> ProcessSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        var queue = Array(roots)
        var seen = roots.union(others)
        var rows: [ProcessRow] = []
        var unresolvedBranches: Set<Int32> = []
        var parents: [Int32: Int32] = [:]
        var index = 0
        while index < queue.count, !Task.isCancelled {
            let pid = queue[index]
            index += 1
            let row = read(pid, includeThreads: false)
            rows.append(row)
            if !row.id.isVerified || (parents[pid] != nil && parents[pid] != row.parent) {
                unresolvedBranches.insert(parents[pid] ?? pid)
            }
            var count: Int32 = 0
            guard let children = sb_child_ids(pid, &count) else {
                unresolvedBranches.insert(pid)
                continue
            }
            defer { free(children) }
            for child in UnsafeBufferPointer(start: children, count: Int(count)) where child > 0 {
                if seen.insert(child).inserted {
                    parents[child] = pid
                    queue.append(child)
                } else if let previous = parents[child], previous != pid {
                    unresolvedBranches.formUnion([previous, pid])
                }
            }
        }
        return ProcessSnapshot(uptime: now, date: .now, rows: rows, unresolvedBranches: unresolvedBranches)
    }

    private func read(_ pid: Int32, includeThreads: Bool) -> ProcessRow {
        var raw = sb_process(pid, includeThreads)
        let name = withUnsafeBytes(of: &raw.name) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        let owner = raw.has_identity ? raw.uid : nil
        let user: String
        if let owner {
            if let cached = users[owner] {
                user = cached
            } else {
                if let pointer = sb_user(owner) {
                    user = String(cString: pointer)
                    free(pointer)
                } else {
                    user = String(owner)
                }
                if users.count >= 256 { users.removeAll(keepingCapacity: true) }
                users[owner] = user
            }
        } else {
            user = "—"
        }
        return ProcessRow(id: ProcessID(pid: pid, seconds: raw.started_seconds, microseconds: raw.started_microseconds),
                          name: name.isEmpty ? "PID \(pid)" : name, owner: owner, user: user,
                          parent: raw.has_identity ? raw.ppid : nil, state: raw.has_identity ? raw.state : nil,
                          threads: raw.has_task ? raw.threads : nil, footprint: raw.has_rusage ? raw.footprint : nil,
                          resident: raw.has_rusage ? raw.rss : nil,
                          counters: raw.has_rusage ? Counters(cpuNS: raw.cpu_ns, read: raw.read, written: raw.written) : nil)
    }

    func command(for id: ProcessID) -> ProcessCommand {
        guard !Task.isCancelled else { return ProcessCommand(executable: nil, arguments: [], issue: .unavailable) }
        let initial = Self.identity(id.pid)
        guard initial == id || (!id.isVerified && initial == nil) else {
            let issue: ProcessCommand.Issue = Self.checkGone(id) ? .exited : .permission
            return ProcessCommand(executable: nil, arguments: [], issue: issue)
        }
        guard id.isVerified else { return ProcessCommand(executable: nil, arguments: [], issue: .permission) }
        let path = takePath(id.pid)
        var byteCount = 0
        var error: Int32 = 0
        guard let buffer = sb_command(id.pid, &byteCount, &error) else {
            let issue: ProcessCommand.Issue
            if Self.checkGone(id) { issue = .exited }
            else if Self.identity(id.pid) == nil || [EPERM, EACCES].contains(error) { issue = .permission }
            else if error == ENOMEM { issue = .truncated }
            else { issue = .unavailable }
            return ProcessCommand(executable: issue == .exited ? nil : path, arguments: [], issue: issue)
        }
        defer { free(buffer) }
        guard Self.identity(id.pid) == id else {
            let issue: ProcessCommand.Issue = Self.checkGone(id) ? .exited : .permission
            return ProcessCommand(executable: nil, arguments: [], issue: issue)
        }
        return ProcessCommand.parse(UnsafeRawBufferPointer(start: buffer, count: byteCount), executable: path)
    }

    nonisolated static func identity(_ pid: Int32) -> ProcessID? { instance(pid)?.id }

    nonisolated static func checkGone(_ id: ProcessID) -> Bool {
        if let current = identity(id.pid) { return current != id }
        // A temporarily unreadable process must not count as reclaimable memory.
        return kill(id.pid, 0) == -1 && errno == ESRCH
    }

    nonisolated static func instance(_ pid: Int32) -> (id: ProcessID, owner: UInt32)? {
        let info = sb_process(pid, false)
        guard info.has_identity, info.started_seconds > 0 else { return nil }
        return (ProcessID(pid: pid, seconds: info.started_seconds, microseconds: info.started_microseconds), info.uid)
    }

    private func takePath(_ pid: Int32) -> String? {
        guard let path = sb_path(pid) else { return nil }
        defer { free(path) }
        return String(cString: path)
    }

    private static func ioRates(_ current: SBIO, time: Double, previous: inout (SBIO, Double)?) -> ByteRates? {
        let last = previous
        previous = current.valid ? (current, time) : nil
        guard current.valid, let (old, before) = last, time > before,
              current.identity == old.identity, current.inbound >= old.inbound, current.outbound >= old.outbound else {
            return nil
        }
        return ByteRates(incoming: Double(current.inbound - old.inbound) / (time - before),
                         outgoing: Double(current.outbound - old.outbound) / (time - before))
    }
}
