import AppKit
import Observation
import SwiftUI

@main
struct SugarBalloonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var monitor = MonitorStore()
    @State private var navigation = MonitorNavigation()

    var body: some Scene {
        Window("SugarBalloon", id: "monitor") {
            MonitorWindow(monitor: monitor, navigation: navigation) { openWindow, openSettings in
                delegate.configureIconPlacement(monitor: monitor, navigation: navigation,
                                                openWindow: openWindow, openSettings: openSettings)
            }
                .frame(minWidth: 910, minHeight: 500)
                .background(WindowObserver { monitor.setWindowVisibility($0) })
                .onAppear { monitor.start() }
        }
        .defaultSize(width: 1050, height: 625)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("系统监控") { delegate.openMonitor?() }.keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }
        Settings {
            MonitorSettings(monitor: monitor)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openMonitor: (() -> Void)?
    private var openPreferences: (() -> Void)?
    private var statusItem: StatusItemController?
    private var configured = false
    private lazy var dockIcon = Bundle.main.url(forResource: "SugarBalloon", withExtension: "icns")
        .flatMap(NSImage.init(contentsOf:))

    func configureIconPlacement(monitor: MonitorStore, navigation: MonitorNavigation,
                                openWindow: OpenWindowAction, openSettings: OpenSettingsAction) {
        openMonitor = {
            openWindow(id: "monitor")
            NSApp.activate()
        }
        openPreferences = {
            openSettings()
            NSApp.activate()
        }
        guard !configured else { return }
        configured = true
        observeIconPlacement(monitor: monitor, navigation: navigation)
    }

    private func observeIconPlacement(monitor: MonitorStore, navigation: MonitorNavigation) {
        let placement = withObservationTracking {
            monitor.preferences.iconPlacement
        } onChange: { [weak self, weak monitor, weak navigation] in
            Task { @MainActor in
                guard let monitor, let navigation else { return }
                self?.observeIconPlacement(monitor: monitor, navigation: navigation)
            }
        }

        switch placement {
        case .menuBar:
            if statusItem == nil {
                statusItem = StatusItemController(monitor: monitor, navigation: navigation,
                                                 openMonitor: { [weak self] in self?.openMonitor?() },
                                                 openSettings: { [weak self] in self?.openPreferences?() })
            }
            NSApp.setActivationPolicy(.accessory)
        case .dock:
            NSApp.setActivationPolicy(.regular)
            if let dockIcon { NSApp.applicationIconImage = dockIcon }
            statusItem?.remove()
            statusItem = nil
        }
        monitor.scheduleSystem()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, let openMonitor else { return true }
        openMonitor()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@Observable
@MainActor
final class MonitorNavigation {
    enum Page: String, CaseIterable, Identifiable {
        case overview, processes, cleanup
        var id: Self { self }
        var label: String {
            switch self {
            case .overview: "系统概览"
            case .processes: "进程列表"
            case .cleanup: "内存清理"
            }
        }
        var symbol: String {
            switch self {
            case .overview: "gauge.with.dots.needle.33percent"
            case .processes: "list.bullet.rectangle"
            case .cleanup: "memorychip"
            }
        }
    }

    var page: Page = .overview
    let processViewport = ProcessViewport()
    var processSelection: ProcessID?
    var cleanupSelection: ProcessID?
    var sort: ProcessColumn = .memory
    var ascending = false

    func showProcesses(_ column: ProcessColumn = .memory, selection: ProcessID? = nil) {
        sort = column
        ascending = false
        processSelection = selection
        page = .processes
    }

    func showCleanup(_ target: ProcessID? = nil) {
        cleanupSelection = target
        page = .cleanup
    }
}

struct WindowObserver: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.callback = onChange
        return view
    }

    func updateNSView(_ view: Host, context: Context) { view.callback = onChange }

    final class Host: NSView {
        var callback: ((Bool) -> Void)?
        private var tokens: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            tokens.forEach(center.removeObserver)
            tokens = []
            if let window {
                for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                             NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification,
                             NSWindow.willCloseNotification] {
                    tokens.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] event in
                        MainActor.assumeIsolated {
                            if event.name == NSWindow.willCloseNotification { self?.callback?(false) }
                            else { self?.publish() }
                        }
                    })
                }
            }
            DispatchQueue.main.async { [weak self] in self?.publish() }
        }

        private func publish() {
            guard let window else { callback?(false); return }
            callback?(window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible))
        }

        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
}
