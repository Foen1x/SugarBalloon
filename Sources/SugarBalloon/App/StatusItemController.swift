import AppKit
import Observation
import SwiftUI

@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: 28)
    private let popover = NSPopover()
    private let monitor: MonitorStore
    static let fixedImage: NSImage? = {
        let image = NSImage(named: "MenuBarIconTemplate")
            ?? NSImage(systemSymbolName: "balloon.fill", accessibilityDescription: nil)
        image?.size = NSSize(width: 21, height: 21)
        image?.isTemplate = true
        return image
    }()
    private var displayedMode: MenuIconMode?
    private var displayedPercent: Int?

    init(monitor: MonitorStore, navigation: MonitorNavigation,
         openMonitor: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.monitor = monitor
        super.init()
        item.button?.imagePosition = .imageOnly
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: StatusMenu(
            monitor: monitor, navigation: navigation,
            openMonitor: { [weak self] in self?.popover.close(); openMonitor() },
            openSettings: { [weak self] in self?.popover.close(); openSettings() }
        ))
        observeReading()
    }

    func remove() {
        popover.delegate = nil
        popover.close()
        if monitor.menuOpen { monitor.closeMenu() }
        NSStatusBar.system.removeStatusItem(item)
    }

    @objc private func togglePopover() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.close()
        } else {
            monitor.menuOpen = true
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverDidClose(_ notification: Notification) { monitor.closeMenu() }

    private func observeReading() {
        withObservationTracking {
            let mode = monitor.preferences.menuIcon
            let percent = mode == .fixed ? nil : mode.percentage(for: monitor.system)
            updateImage(mode: mode, percent: percent)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeReading() }
        }
        monitor.scheduleSystem()
    }

    private func updateImage(mode: MenuIconMode, percent: Int?) {
        guard mode != displayedMode || percent != displayedPercent, let button = item.button else { return }
        displayedMode = mode
        displayedPercent = percent
        let value = percent.map { "\($0)%" } ?? "—"
        let label = mode == .fixed ? "SugarBalloon" : "SugarBalloon · \(mode.label) \(value)"
        button.image = mode == .fixed ? Self.fixedImage : Self.percentageImage(value, percent: percent)
        button.setAccessibilityLabel(label)
        button.toolTip = label
    }

    private static func percentageImage(_ label: String, percent: Int?) -> NSImage {
        let image = NSImage(size: NSSize(width: 24, height: 18), flipped: false) { bounds in
            let text = NSAttributedString(string: label, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold),
                .foregroundColor: NSColor.black
            ])
            text.draw(at: NSPoint(x: (bounds.width - text.size().width) / 2, y: 5))
            let track = NSRect(x: 2, y: 2, width: bounds.width - 4, height: 1.5)
            NSColor.black.withAlphaComponent(0.24).setFill()
            NSBezierPath(roundedRect: track, xRadius: 0.75, yRadius: 0.75).fill()
            if let percent, percent > 0 {
                var fill = track
                fill.size.width *= CGFloat(percent) / 100
                NSColor.black.setFill()
                NSBezierPath(roundedRect: fill, xRadius: 0.75, yRadius: 0.75).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
