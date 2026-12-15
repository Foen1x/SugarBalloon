import SwiftUI

struct MonitorSettings: View {
    let monitor: MonitorStore

    var body: some View {
        TabView {
            settings.tabItem { Label("通用", systemImage: "gearshape") }
            history.tabItem { Label("清理记录", systemImage: "clock") }
        }
        .padding(12).frame(width: 525, height: 410)
        .tint(MonitorStyle.accent)
    }

    private var settings: some View {
        @Bindable var preferences = monitor.preferences
        return Form {
            Section("图标") {
                Picker("显示位置", selection: $preferences.iconPlacement) {
                    ForEach(AppIconPlacement.allCases) { Text($0.label).tag($0) }
                }
                Picker("菜单栏样式", selection: $preferences.menuIcon) {
                    ForEach(MenuIconMode.allCases) { Text($0.label).tag($0) }
                }
                .disabled(preferences.iconPlacement == .dock)
                if preferences.iconPlacement == .menuBar {
                    Text("内存空闲率包含可回收的缓存。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("自动清理") {
                Picker("模式", selection: $preferences.mode) {
                    ForEach(AutomationMode.allCases) { Text($0.title).tag($0) }
                }
                Stepper("应用后台闲置 \(preferences.idleMinutes) 分钟", value: $preferences.idleMinutes, in: 5...240, step: 5)
                Text("在内存清理页面为具体应用开启自动正常退出。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
            .onChange(of: preferences.mode) { _, _ in monitor.scheduleAutomation() }
    }

    private var history: some View {
        VStack {
            if monitor.preferences.history.isEmpty {
                ContentUnavailableView("暂无清理记录", systemImage: "clock")
            } else {
                List(monitor.preferences.history) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.name).fontWeight(.medium)
                            Spacer()
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("\(entry.automatic ? "自动" : "手动") · \(entry.action.rawValue) · \(entry.result)")
                            .font(.caption)
                        if let before = entry.before, let after = entry.after {
                            Text("进程占用 \(Display.bytes(before)) → \(Display.bytes(after))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if let first = entry.beforeMeasuredAt, let last = entry.afterMeasuredAt,
                           let initialCount = entry.beforeCoverage, let finalCount = entry.afterCoverage {
                            Text("\(first.formatted(date: .omitted, time: .standard))（\(initialCount) 个进程） → \(last.formatted(date: .omitted, time: .standard))（\(finalCount) 个进程）")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let before = entry.pressureBefore, let after = entry.pressureAfter {
                            Text("内存压力 \(before.label) → \(after.label)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let note = entry.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    }.padding(.vertical, 5)
                }
                Button("清空清理记录", role: .destructive) { monitor.preferences.history = [] }
            }
        }.padding(10)
    }
}
