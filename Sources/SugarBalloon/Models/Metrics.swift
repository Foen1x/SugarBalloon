import Foundation

enum Pressure: Int, Codable, CaseIterable {
    case unknown = 0, normal = 1, warning = 2, critical = 4

    var label: String {
        switch self {
        case .unknown: "未知"
        case .normal: "正常"
        case .warning: "警告"
        case .critical: "严重"
        }
    }

    var elevated: Bool { self == .warning || self == .critical }
}

struct ProcessID: Hashable, Codable, Sendable {
    let pid: Int32
    let seconds: UInt64
    let microseconds: UInt64
    var isVerified: Bool { seconds > 0 }
    var launchDate: Date? {
        isVerified ? Date(timeIntervalSince1970: Double(seconds) + Double(microseconds) / 1_000_000) : nil
    }
}

struct Counters: Equatable, Sendable {
    let cpuNS: UInt64
    let read: UInt64
    let written: UInt64

    func rates(since earlier: Self, elapsed: Double) -> ProcessRates? {
        guard elapsed > 0, cpuNS >= earlier.cpuNS, read >= earlier.read, written >= earlier.written else {
            return nil
        }
        return ProcessRates(cpu: Double(cpuNS - earlier.cpuNS) / 10_000_000 / elapsed,
                            read: Double(read - earlier.read) / elapsed,
                            written: Double(written - earlier.written) / elapsed)
    }
}

struct ProcessRates: Equatable, Sendable {
    let cpu: Double
    let read: Double
    let written: Double
}

struct ProcessRow: Identifiable, Equatable, Sendable {
    let id: ProcessID
    let name: String
    let owner: UInt32?
    let user: String
    let parent: Int32?
    let state: Int32?
    let threads: Int32?
    let footprint: UInt64?
    let resident: UInt64?
    let counters: Counters?
    var rates: ProcessRates?
    var pid: Int32 { id.pid }

    var status: String {
        switch state {
        case 1: "启动中"
        case 2: "可运行"
        case 3: "休眠"
        case 4: "已停止"
        case 5: "僵尸"
        default: "—"
        }
    }
}

struct CPULoad: Equatable {
    let user: Double
    let system: Double
    let idle: Double
    var total: Double { user + system }
}

struct ByteRates: Equatable {
    let incoming: Double
    let outgoing: Double
}

struct MemoryUsage: Equatable {
    let total: UInt64
    let used: UInt64

    init?(total: UInt64, used: UInt64) {
        guard total > 0 else { return nil }
        self.total = total
        self.used = min(used, total)
    }

    var usedPercent: Int { Int((Double(used) / Double(total) * 100).rounded()) }
    var availablePercent: Int { 100 - usedPercent }
}

struct SystemSample: Equatable {
    let cpu: CPULoad?
    let physical: UInt64?
    let wired: UInt64?
    let compressed: UInt64?
    let swap: UInt64?
    let disk: ByteRates?
    let network: ByteRates?
    var memoryUsage: MemoryUsage? = nil
}

struct TrendPoint: Identifiable, Equatable {
    let date: Date
    let cpu: Double?
    let pressure: Pressure
    var id: Date { date }
}

struct ProcessSnapshot {
    let uptime: Double
    let date: Date
    let rows: [ProcessRow]
    var unresolvedBranches: Set<Int32> = []
}
