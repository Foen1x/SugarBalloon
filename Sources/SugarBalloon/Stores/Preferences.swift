import Foundation
import Observation

enum AppIconPlacement: String, CaseIterable, Identifiable {
    case menuBar, dock

    var id: Self { self }
    var label: String {
        switch self {
        case .menuBar: "仅显示在菜单栏"
        case .dock: "仅显示在 Dock"
        }
    }
}

enum MenuIconMode: String, CaseIterable, Identifiable {
    case fixed, cpu, memoryUsed, memoryAvailable

    var id: Self { self }

    var label: String {
        switch self {
        case .fixed: "固定图标"
        case .cpu: "CPU 使用率"
        case .memoryUsed: "内存占用率"
        case .memoryAvailable: "内存空闲率"
        }
    }

    var readsMemory: Bool { self == .memoryUsed || self == .memoryAvailable }

    func percentage(for sample: SystemSample?) -> Int? {
        switch self {
        case .fixed: nil
        case .cpu: sample?.cpu.map { min(100, max(0, Int($0.total.rounded()))) }
        case .memoryUsed: sample?.memoryUsage?.usedPercent
        case .memoryAvailable: sample?.memoryUsage?.availablePercent
        }
    }
}

@MainActor @Observable
final class Preferences {
    @ObservationIgnored private let defaults: UserDefaults

    var iconPlacement: AppIconPlacement { didSet { defaults.set(iconPlacement.rawValue, forKey: "iconPlacement") } }
    var menuIcon: MenuIconMode { didSet { defaults.set(menuIcon.rawValue, forKey: "menuIcon") } }
    var idleMinutes: Int { didSet { defaults.set(idleMinutes, forKey: "idleMinutes") } }
    var mode: AutomationMode { didSet { defaults.set(mode.rawValue, forKey: "mode") } }
    var rules: [String: AppRule] { didSet { save(rules, "rules") } }
    var cooldowns: [String: Date] { didSet { save(cooldowns, "cooldowns") } }
    var history: [CleanupRecord] { didSet { save(history, "history") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        iconPlacement = defaults.string(forKey: "iconPlacement").flatMap(AppIconPlacement.init(rawValue:)) ?? .menuBar
        menuIcon = defaults.string(forKey: "menuIcon").flatMap(MenuIconMode.init(rawValue:)) ?? .fixed
        idleMinutes = min(240, max(5, defaults.object(forKey: "idleMinutes") as? Int ?? 30))
        mode = defaults.string(forKey: "mode").flatMap(AutomationMode.init(rawValue:)) ?? .preview
        rules = Self.load([String: AppRule].self, "rules", defaults) ?? [:]
        cooldowns = (Self.load([String: Date].self, "cooldowns", defaults) ?? [:]).filter { $0.value > .now }
        history = Self.load([CleanupRecord].self, "history", defaults) ?? []
    }

    func record(_ entry: CleanupRecord) {
        let cutoff = Date.now.addingTimeInterval(-30 * 24 * 60 * 60)
        history = Array(([entry] + history.filter { $0.date >= cutoff }).prefix(50))
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ type: T.Type, _ key: String, _ defaults: UserDefaults) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
