import AppKit
import SwiftUI

struct MonitorWindow: View {
    var monitor: MonitorStore
    @Bindable var navigation: MonitorNavigation
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let register: (OpenWindowAction, OpenSettingsAction) -> Void

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(MonitorStyle.line).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(navigation.page.label)
                    .font(.system(size: 24, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 24)
                    .padding(.top, 22)
                    .padding(.bottom, 14)
                switch navigation.page {
                case .overview:
                    OverviewScreen(monitor: monitor, showProcesses: { navigation.showProcesses($0) })
                case .processes:
                    ProcessScreen(monitor: monitor, viewport: navigation.processViewport,
                                  openCleanup: { navigation.showCleanup($0) },
                                  selection: $navigation.processSelection, sort: $navigation.sort,
                                  ascending: $navigation.ascending)
                case .cleanup:
                    CleanupScreen(monitor: monitor, target: navigation.cleanupSelection)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MonitorStyle.window)
        }
        .tint(MonitorStyle.accent)
        .onAppear { register(openWindow, openSettings) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(MonitorNavigation.Page.allCases) { page in
                let selected = navigation.page == page
                Button {
                    navigation.page = page
                } label: {
                    sidebarLabel(page.label, image: page.symbol)
                }
                .buttonStyle(SidebarButtonStyle(selected: selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 12)
            PressureBadge(pressure: monitor.pressure)
                .padding(.horizontal, 10).padding(.vertical, 8)
            Rectangle().fill(MonitorStyle.line).frame(height: 1).padding(.horizontal, 6)
            SettingsLink { sidebarLabel("设置", image: "gearshape") }
                .buttonStyle(SidebarButtonStyle())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 16)
        .frame(width: 159)
        .frame(maxHeight: .infinity)
        .background(MonitorStyle.sidebar)
    }

    private func sidebarLabel(_ title: String, image: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: image).frame(width: 19)
            Text(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .frame(height: 33)
        .contentShape(Rectangle())
    }
}

private struct SidebarButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(selected ? .semibold : .medium))
            .foregroundStyle(selected ? MonitorStyle.accent : .secondary)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(selected || configuration.isPressed ? MonitorStyle.selection : .clear)
            }
    }
}

enum MonitorStyle {
    static let window = color(0xF8FBFE, 0x0A111A)
    static let surface = color(0xFFFFFF, 0x121A25)
    static let sidebar = color(0xF1F7FB, 0x0D1520)
    static let selection = color(0xE1EFF9, 0x17364B)
    static let line = color(0xDDE5EB, 0x263548)
    static let accent = color(0x106F9E, 0x70C9F3)
    static let pressureNormal = color(0x1F713E, 0x77D99A)
    static let pressureWarning = color(0x8D5009, 0xF5BC70)
    static let pressureCritical = color(0xAF3039, 0xFF8891)

    private static func color(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

extension View {
    func monitorPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        return background(MonitorStyle.surface, in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(MonitorStyle.line).allowsHitTesting(false) }
    }
}

struct PressureBadge: View {
    let pressure: Pressure
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(pressure.tint).frame(width: 6, height: 6)
            Text("内存压力 · \(pressure.label)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("内存压力\(pressure.label)")
    }
}

extension Pressure {
    var tint: Color {
        switch self {
        case .normal: MonitorStyle.pressureNormal
        case .warning: MonitorStyle.pressureWarning
        case .critical: MonitorStyle.pressureCritical
        case .unknown: .secondary
        }
    }

    var chartValue: Double? {
        switch self {
        case .normal: 0.12
        case .warning: 0.53
        case .critical: 0.88
        case .unknown: nil
        }
    }
}

struct StatusMenu: View {
    let monitor: MonitorStore
    let navigation: MonitorNavigation
    let openMonitor: () -> Void
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label {
                    Text("SugarBalloon")
                } icon: {
                    if let image = StatusItemController.fixedImage {
                        Image(nsImage: image).renderingMode(.template)
                    }
                }
                .font(.headline)
                .foregroundStyle(MonitorStyle.accent)
                Spacer()
                PressureBadge(pressure: monitor.pressure)
            }
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 16) {
                    reading("CPU 使用率", monitor.system?.cpu.map { String(format: "%.1f%%", $0.total) })
                    Divider().frame(height: 30)
                    reading("内存占用", monitor.system?.memoryUsage.map { "\($0.usedPercent)%" })
                }
                TrendChart(points: monitor.trends, metric: .cpu).frame(height: 37)
                Text("近 15 分钟 CPU").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(12)
            .monitorPanel()
            if !monitor.topGroups.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("应用内存排行").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    ForEach(monitor.topGroups) { group in
                        Button {
                            navigation.showProcesses(selection: group.id)
                            openMonitor()
                        } label: {
                            HStack {
                                Text(group.name).lineLimit(1)
                                Spacer()
                                Text(Display.bytes(group.memory)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 3)
            }
            Divider()
            HStack {
                Button("进程列表") {
                    navigation.showProcesses()
                    openMonitor()
                }
                Button("内存清理") {
                    navigation.showCleanup()
                    openMonitor()
                }
                Spacer()
                Button(action: openSettings) { Image(systemName: "gearshape").accessibilityLabel("设置") }
                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power").accessibilityLabel("退出 SugarBalloon")
                }
            }
        }
        .padding(13).frame(width: 324)
        .tint(MonitorStyle.accent)
    }

    private func reading(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "—").font(.title3.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
