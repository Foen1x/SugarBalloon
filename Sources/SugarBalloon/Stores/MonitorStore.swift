import AppKit
import Foundation
import Observation
import OSLog
import SystemMetrics

@MainActor @Observable
final class MonitorStore {
    let preferences: Preferences
    @ObservationIgnored let readPressure: () -> Pressure
    let sampler = MetricsSampler()
    var system: SystemSample?
    var pressure: Pressure = .unknown
    var trends: [TrendPoint] = []
    var snapshot: ProcessSnapshot?
    var topGroups: [AppGroup] = []
    var menuOpen = false { didSet { scheduleSystem(); if menuOpen { refreshTopGroups() } } }
    var windowVisible = false { didSet { scheduleSystem(); scheduleTable() } }
    var processPage = false { didSet { scheduleTable() } }
    var overviewPage = false { didSet { scheduleSystem() } }
    var pausedAt: Date? { didSet { scheduleTable() } }
    var sleeping = false
    var cacheGeneration = 0
    var lastFront: [Int32: Double] = [:]
    var pressureSince: Double?
    var started = false

    var cleanupGroups: [AppGroup] = []
    var cleanupLoaded = false
    var cleanupBusy = false
    var manualBatchActive = false
    var manualBatchCancelled = false
    var automationNotes: [ProcessID: String] = [:]
    var appTrust: [ProcessID: AppIdentity] = [:]
    var windows: [ProcessID: ActivityWindow] = [:]
    var pendingExtreme: [AppGroup] = []
    var outcome: String?
    var automaticRunGeneration = UUID()
    var automaticNext: Double = 0

    @ObservationIgnored var systemTask: Task<Void, Never>?
    @ObservationIgnored var tableTask: Task<Void, Never>?
    @ObservationIgnored var automationTask: Task<Void, Never>?
    @ObservationIgnored var rankTask: Task<Void, Never>?
    @ObservationIgnored var cleanupListTask: Task<Void, Never>?
    @ObservationIgnored var pressureSource: DispatchSourceMemoryPressure?
    @ObservationIgnored var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored var lastForegroundPID: Int32?
    @ObservationIgnored var tableSampling = false
    @ObservationIgnored var scheduleKey: String?
    @ObservationIgnored let log = Logger(subsystem: "com.foen1x.SugarBalloon", category: "Monitor")

    init(defaults: UserDefaults = .standard, readPressure: @escaping () -> Pressure = {
        Pressure(rawValue: Int(sb_pressure())) ?? .unknown
    }) {
        preferences = Preferences(defaults: defaults)
        self.readPressure = readPressure
    }

    var now: Double { ProcessInfo.processInfo.systemUptime }

    func start() {
        guard !started else { return }
        started = true
        resetFrontObservation()
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let source = self.pressureSource else { return }
                let direct = self.readPressure()
                let flags = source.data
                let fallback: Pressure = flags.contains(.critical) ? .critical : flags.contains(.warning) ? .warning : .normal
                self.updatePressure(direct == .unknown ? fallback : direct)
            }
        }
        pressureSource = source
        source.activate()
        updatePressure(readPressure())
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, handler: @escaping @MainActor (MonitorStore, Notification) -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated { if let self { handler(self, notification) } }
            }
            workspaceObservers.append(token)
        }
        observe(NSWorkspace.didActivateApplicationNotification) { store, event in
            store.frontChanged(event.application?.processIdentifier)
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { store, event in
            guard let pid = event.application?.processIdentifier else { return }
            store.lastFront[pid] = store.now
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { store, event in
            guard let pid = event.application?.processIdentifier else { return }
            store.lastFront.removeValue(forKey: pid)
            store.appTrust = store.appTrust.filter { $0.key.pid != pid }
            store.windows = store.windows.filter { $0.key.pid != pid }
        }
        observe(NSWorkspace.willSleepNotification) { store, _ in store.sleepChanged(true) }
        observe(NSWorkspace.didWakeNotification) { store, _ in store.sleepChanged(false) }
        observe(NSWorkspace.sessionDidResignActiveNotification) { store, _ in store.sleepChanged(true) }
        observe(NSWorkspace.sessionDidBecomeActiveNotification) { store, _ in store.sleepChanged(false) }
        scheduleSystem()
        scheduleTable()
    }

    private func resetFrontObservation() {
        let timestamp = now
        lastFront = Dictionary(uniqueKeysWithValues: RunningApps.guiApps().map { ($0.processIdentifier, timestamp) })
        lastForegroundPID = RunningApps.frontPID
    }

    private func frontChanged(_ next: Int32?) {
        if let old = lastForegroundPID {
            lastFront[old] = now
        }
        if let next {
            lastFront[next] = now
            windows = windows.filter { $0.key.pid != next }
        }
        lastForegroundPID = next
    }

    private func sleepChanged(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        windows.removeAll()
        pressureSince = nil
        resetFrontObservation()
        if value {
            updatePressure(.unknown)
        } else {
            updatePressure(readPressure())
        }
        scheduleSystem()
        scheduleTable()
        scheduleAutomation()
    }

    func updatePressure(_ level: Pressure) {
        guard !sleeping || level == .unknown else { return }
        guard pressure != level || (level.elevated && pressureSince == nil) else { return }
        pressure = level
        if level.elevated {
            cacheGeneration &+= 1
            if pressureSince == nil { pressureSince = now }
            if !windowVisible && !menuOpen {
                topGroups = []
                snapshot = nil
            }
        } else {
            pressureSince = nil
            windows.removeAll()
        }
        appendTrend(cpu: nil)
        scheduleAutomation()
    }

    func scheduleSystem() {
        guard started else { return }
        let details = !sleeping && windowVisible && overviewPage
        let dashboardVisible = details || (!sleeping && menuOpen)
        let menuIcon = preferences.iconPlacement == .menuBar ? preferences.menuIcon : .fixed
        let cpu = !sleeping && (dashboardVisible || menuIcon == .cpu)
        let memory = !sleeping && (dashboardVisible || menuIcon.readsMemory)
        let fast = cpu || memory
        let observesCandidates = preferences.mode != .paused && preferences.rules.values.contains(.quit)
        let checksPressure = !sleeping && (dashboardVisible || observesCandidates)
        let key = "\(cpu),\(memory),\(details),\(checksPressure)"
        guard key != scheduleKey else { return }
        scheduleKey = key
        systemTask?.cancel()
        systemTask = nil
        if !fast {
            system = nil
            appendTrend(cpu: nil)
            Task { await sampler.resetSystem() }
        }
        guard fast || checksPressure else { return }
        systemTask = Task { [weak self] in
            guard let sampler = self?.sampler else { return }
            while !Task.isCancelled {
                let value = fast ? await sampler.system(includeCPU: cpu, details: details, includeMemory: memory) : nil
                guard !Task.isCancelled, let self else { return }
                if checksPressure {
                    // A kernel pressure transition can outlast a coalesced dispatch notification.
                    let current = self.readPressure()
                    if current != .unknown { self.updatePressure(current) }
                }
                if let value {
                    self.system = value
                    self.appendTrend(cpu: value.cpu?.total)
                }
                do {
                    try await Task.sleep(for: .seconds(fast ? 2 : 10), tolerance: .milliseconds(fast ? 200 : 1000))
                } catch { return }
            }
        }
    }

    func scheduleTable() {
        let needed = started && windowVisible && processPage && pausedAt == nil && !sleeping
        guard tableSampling != needed else { return }
        tableSampling = needed
        tableTask?.cancel()
        tableTask = nil
        if !needed {
            if !windowVisible { snapshot = nil }
            return
        }
        tableTask = Task { [weak self] in
            guard let sampler = self?.sampler else { return }
            await sampler.resetProcesses()
            while !Task.isCancelled {
                let sample = await sampler.processes()
                guard !Task.isCancelled, let self else { return }
                if let sample { self.snapshot = sample }
                do { try await Task.sleep(for: .seconds(2), tolerance: .milliseconds(200)) }
                catch { return }
            }
        }
    }

    private func appendTrend(cpu: Double?) {
        let date = Date.now
        let expiry = date.addingTimeInterval(-900)
        if let first = trends.first, first.date < expiry {
            trends.removeAll { $0.date < expiry }
        }
        if let last = trends.last, last.cpu == nil, cpu == nil, last.pressure == pressure { return }
        trends.append(TrendPoint(date: date, cpu: cpu, pressure: pressure))
        if trends.count > 480 { trends.removeFirst(trends.count - 480) }
    }

    func refreshTopGroups() {
        rankTask?.cancel()
        rankTask = Task { [weak self] in
            guard let self else { return }
            let sample: ProcessSnapshot?
            if let snapshot, now - snapshot.uptime < 3 {
                sample = snapshot
            } else {
                let roots = Set(RunningApps.guiApps().map(\.processIdentifier))
                sample = await sampler.descendants(of: roots)
            }
            guard !Task.isCancelled, menuOpen, let sample else { return }
            topGroups = Array(RunningApps.groups(rows: sample.rows, lastFront: lastFront, automated: false).prefix(3))
        }
    }

    func closeMenu() {
        menuOpen = false
        rankTask?.cancel()
        topGroups = []
    }

    func setWindowVisibility(_ visible: Bool) {
        guard windowVisible != visible else { return }
        windowVisible = visible
        if !visible, pausedAt == nil {
            snapshot = nil
            cleanupGroups = []
            cleanupLoaded = false
        }
    }
}

private extension Notification {
    var application: NSRunningApplication? {
        userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }
}
