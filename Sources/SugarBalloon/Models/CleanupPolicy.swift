import Foundation

enum AutomationMode: String, Codable, CaseIterable, Identifiable {
    case paused, preview, automatic
    var id: Self { self }
    var title: String {
        switch self {
        case .paused: "暂停"
        case .preview: "仅预览"
        case .automatic: "自动执行"
        }
    }
}

enum AppRule: String, Codable, CaseIterable, Identifiable {
    case remind, protect, quit
    var id: Self { self }
    var title: String {
        switch self {
        case .remind: "仅提醒"
        case .protect: "始终保护"
        case .quit: "允许自动正常退出"
        }
    }
}

enum CleanupLevel: String, Codable {
    case normal = "正常退出"
    case extreme = "极致清理"
    case light = "轻度回收"
}

struct CleanupRecord: Identifiable, Codable {
    var id = UUID()
    var date = Date.now
    var name: String
    var action: CleanupLevel
    var result: String
    var automatic: Bool = false
    var before: UInt64?
    var after: UInt64?
    var beforeMeasuredAt: Date?
    var afterMeasuredAt: Date?
    var beforeCoverage: Int?
    var afterCoverage: Int?
    var pressureBefore: Pressure?
    var pressureAfter: Pressure?
    var note: String?
}

struct AppIdentity: Hashable {
    let bundleID: String
    let signature: String
    var key: String { "\(bundleID)|\(signature)" }
}

struct AppGroup: Identifiable, Equatable {
    var id: ProcessID { main.id }
    let name: String
    let bundleID: String
    let main: ProcessRow
    let members: [ProcessRow]
    let lastFront: Double?
    let protection: String?

    var memory: UInt64? {
        let values = members.compactMap(\.footprint)
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    var measured: Int { members.lazy.filter { $0.footprint != nil }.count }
    var completeMemory: UInt64? { measured == members.count ? memory : nil }
}

struct ActivityWindow {
    struct Sample {
        let uptime: Double
        let members: [ProcessID: Counters]
    }

    private(set) var samples: [Sample] = []

    mutating func observe(_ sample: Sample?) {
        guard let sample, !sample.members.isEmpty else {
            samples.removeAll()
            return
        }
        if let last = samples.last {
            if sample.uptime <= last.uptime { return }
            if sample.uptime - last.uptime > 25 || sample.members.keys != last.members.keys ||
                sample.members.contains(where: { id, current in
                    guard let old = last.members[id] else { return true }
                    return current.rates(since: old, elapsed: sample.uptime - last.uptime) == nil
                }) {
                samples.removeAll()
            }
        }
        samples.append(sample)
        while samples.count > 2, samples[1].uptime <= sample.uptime - 300 {
            samples.removeFirst()
        }
    }

    func rates(now: Double, duration: Double = 300) -> ProcessRates? {
        guard let first = samples.first, let last = samples.last,
              last.uptime - first.uptime >= duration, now - last.uptime <= 25 else { return nil }
        var cpu = 0.0, read = 0.0, written = 0.0
        for (id, current) in last.members {
            guard let old = first.members[id],
                  let rate = current.rates(since: old, elapsed: last.uptime - first.uptime) else { return nil }
            cpu += rate.cpu
            read += rate.read
            written += rate.written
        }
        return ProcessRates(cpu: cpu, read: read, written: written)
    }
}

struct CleanupDecision: Equatable {
    let eligible: Bool
    let reason: String

    static func evaluate(now: Double, pressureSince: Double?, lastFront: Double?, idleMinutes: Int,
                         rates: ProcessRates?, rule: AppRule, cooldownEnd: Date?, date: Date,
                         protection: String?) -> Self {
        if let protection { return Self(eligible: false, reason: protection) }
        if rule == .protect { return Self(eligible: false, reason: "始终保护") }
        if let cooldownEnd, cooldownEnd > date { return Self(eligible: false, reason: "冷却中") }
        guard let pressureSince, now - pressureSince >= 60 else {
            return Self(eligible: false, reason: "内存压力尚未持续 60 秒")
        }
        guard let lastFront, (now - lastFront) / 60 >= Double(idleMinutes) else {
            return Self(eligible: false, reason: "尚未达到后台闲置时长")
        }
        guard let rates else { return Self(eligible: false, reason: "活动样本不足") }
        let activity = String(format: "CPU %.1f%% · 磁盘 %.1f KiB/s · %.0f 分钟未切回",
                              rates.cpu, (rates.read + rates.written) / 1024, (now - lastFront) / 60)
        guard rates.cpu < 1, rates.read + rates.written < 64 * 1024 else {
            return Self(eligible: false, reason: "有后台活动 · \(activity)")
        }
        return Self(eligible: rule == .quit, reason: rule == .quit ? activity : "仅提醒 · \(activity)")
    }
}
