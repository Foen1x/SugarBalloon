import AppKit
import Foundation

extension MonitorStore {
    func refreshCleanupList() {
        cleanupListTask?.cancel()
        cleanupListTask = Task { [weak self] in
            guard let self else { return }
            let roots = Set(RunningApps.guiApps().map(\.processIdentifier))
            let sample: ProcessSnapshot
            if let snapshot, now - snapshot.uptime < 3 {
                sample = snapshot
            } else {
                sample = await sampler.descendants(of: roots)
            }
            guard !Task.isCancelled else { return }
            cleanupGroups = RunningApps.groups(rows: sample.rows, lastFront: lastFront, automated: false)
            cleanupLoaded = true
        }
    }

    func identity(for group: AppGroup) -> AppIdentity? {
        if let cached = appTrust[group.id] { return cached }
        guard let app = NSRunningApplication(processIdentifier: group.id.pid),
              MetricsSampler.identity(group.id.pid) == group.id,
              let identity = RunningApps.identity(of: app),
              MetricsSampler.identity(group.id.pid) == group.id else { return nil }
        appTrust[group.id] = identity
        return identity
    }

    func rule(for group: AppGroup) -> AppRule {
        if let identity = appTrust[group.id], let rule = preferences.rules[identity.key] { return rule }
        return .remind
    }

    func findRule(for group: AppGroup) -> AppRule {
        guard preferences.rules.keys.contains(where: { $0.hasPrefix(group.bundleID + "|") }),
              let identity = identity(for: group) else { return .remind }
        return preferences.rules[identity.key] ?? .remind
    }

    func setRule(_ rule: AppRule, for group: AppGroup) -> Bool {
        guard let identity = identity(for: group) else { return false }
        if rule == .remind { preferences.rules.removeValue(forKey: identity.key) }
        else { preferences.rules[identity.key] = rule }
        windows.removeValue(forKey: group.id)
        scheduleAutomation()
        return true
    }

    func scheduleAutomation() {
        scheduleSystem()
        if sleeping || !pressure.elevated || preferences.mode == .paused || !preferences.rules.values.contains(.quit) {
            automationTask?.cancel()
            automationTask = nil
            automaticRunGeneration = UUID()
            windows.removeAll()
            automationNotes = [:]
            return
        }
        guard automationTask == nil else { return }
        let generation = UUID()
        automaticRunGeneration = generation
        automationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.automationTick(generation: generation)
                do { try await Task.sleep(for: .seconds(10), tolerance: .seconds(1)) }
                catch { return }
            }
        }
    }

    func automationTick(generation: UUID) async {
        guard pressure.elevated, preferences.mode != .paused else { return }
        let currentPressure = readPressure()
        guard currentPressure.elevated else {
            updatePressure(currentPressure)
            return
        }
        let apps = RunningApps.guiApps()
        let ids = Set(preferences.rules.compactMap { key, value in
            value == .quit ? key.split(separator: "|", maxSplits: 1).first.map(String.init) : nil
        })
        guard !ids.isEmpty else { return }
        let roots = Set(apps.compactMap { app in
            app.bundleIdentifier.map(ids.contains) == true ? app.processIdentifier : nil
        })
        let allPIDs = Set(apps.map(\.processIdentifier))
        guard !roots.isEmpty else { return }

        let frame: ProcessSnapshot
        if let snapshot, now - snapshot.uptime < 3 {
            frame = snapshot
        } else {
            frame = await sampler.descendants(of: roots, excluding: allPIDs.subtracting(roots))
        }
        guard !Task.isCancelled, automaticRunGeneration == generation, pressure.elevated else { return }
        let groups = RunningApps.groups(rows: frame.rows, lastFront: lastFront, automated: true)
            .filter { roots.contains($0.main.pid) }
        windows = windows.filter { entry in groups.contains { $0.id == entry.key } }

        var notes: [ProcessID: String] = [:]
        var first: AppGroup?
        for group in groups {
            let rule = findRule(for: group)
            let membership = Dictionary(uniqueKeysWithValues: group.members.compactMap { member in
                member.counters.map { (member.id, $0) }
            })
            let unresolved = group.members.contains { frame.unresolvedBranches.contains($0.pid) }
            let canObserve = group.protection == nil && group.main.id.isVerified &&
                rule == .quit && !unresolved && membership.count == group.members.count
            windows[group.id, default: ActivityWindow()].observe(canObserve
                 ? ActivityWindow.Sample(uptime: frame.uptime, members: membership) : nil)
            let decision = automaticDecision(for: group, rule: rule)
            notes[group.id] = unresolved ? "应用进程组无法完整核实" : decision.reason
            if decision.eligible && first == nil { first = group }
        }
        automationNotes = notes
        guard preferences.mode == .automatic, !cleanupBusy, pendingExtreme.isEmpty, now >= automaticNext,
              let group = first else { return }
        cleanupBusy = true
        defer { cleanupBusy = false }
        // The execution owns its result even if a pressure event stops observation.
        _ = await Task { await self.execute(group, action: .normal, force: false, automatic: true) }.value
        automaticNext = now + 10
    }

    func automaticDecision(for group: AppGroup, rule: AppRule) -> CleanupDecision {
        let identity = appTrust[group.id]
        return CleanupDecision.evaluate(now: now, pressureSince: pressureSince, lastFront: lastFront[group.main.pid],
                                        idleMinutes: preferences.idleMinutes, rates: windows[group.id]?.rates(now: now),
                                        rule: rule, cooldownEnd: identity.flatMap { preferences.cooldowns[$0.key] },
                                        date: .now, protection: group.protection)
    }

    func runManual(_ groups: [AppGroup], extreme: Bool) {
        guard !cleanupBusy, pendingExtreme.isEmpty, !groups.isEmpty else { return }
        runManualBatch(groups, action: extreme ? .extreme : .normal, force: false)
    }

    func confirmForce(_ groups: [AppGroup]) {
        guard !cleanupBusy else { return }
        let picked = Set(groups.map(\.id))
        let confirmed = pendingExtreme.filter { picked.contains($0.id) }
        pendingExtreme = []
        guard !confirmed.isEmpty else { return }
        runManualBatch(confirmed, action: .extreme, force: true)
    }

    func cancelPendingManual() {
        guard manualBatchActive else { return }
        manualBatchCancelled = true
    }

    private func runManualBatch(_ groups: [AppGroup], action: CleanupLevel, force: Bool) {
        cleanupBusy = true
        manualBatchActive = true
        manualBatchCancelled = false
        outcome = nil
        Task {
            var remaining: [AppGroup] = []
            for group in groups {
                if manualBatchCancelled { break }
                let waiting = await execute(group, action: action, force: force, automatic: false)
                if waiting, action == .extreme, !force { remaining.append(group) }
            }
            if manualBatchCancelled {
                outcome = "已取消尚未发送的退出请求"
            } else {
                pendingExtreme = remaining
            }
            manualBatchActive = false
            cleanupBusy = false
            refreshCleanupList()
        }
    }

    /// Returns true only when the same target was still present at the normal-quit deadline.
    private func execute(_ group: AppGroup, action: CleanupLevel, force: Bool, automatic: Bool) async -> Bool {
        var record = CleanupRecord(name: group.name, action: action, result: "", automatic: automatic,
                                   pressureBefore: pressure)
        func recordResult() {
            record.pressureAfter = pressure
            preferences.record(record)
            outcome = "\(group.name) · \(record.result)"
        }
        guard let target = validatedTarget(group, automatic: automatic, record: &record) else {
            recordResult()
            return false
        }
        let guiPIDs = Set(RunningApps.guiApps().map(\.processIdentifier))
        let initial = await sampler.descendants(of: [group.id.pid], excluding: guiPIDs.subtracting([group.id.pid]))
        if automatic {
            let fresh = initial.rows.filter { $0.owner == group.main.owner }
            let membership = Set(fresh.map(\.id))
            if membership != Set(group.members.map(\.id)) || fresh.contains(where: { $0.counters == nil }) ||
                group.members.contains(where: { initial.unresolvedBranches.contains($0.pid) }) {
                windows.removeValue(forKey: group.id)
                record.result = "已跳过 · 应用进程组已变更"
                recordResult()
                return false
            }
        }
        if !automatic, manualBatchCancelled {
            record.result = "已取消"
            recordResult()
            return false
        }
        guard let revalidated = validatedTarget(group, automatic: automatic, record: &record), revalidated == target else {
            if record.result.isEmpty { record.result = "已跳过 · 进程已变更" }
            recordResult()
            return false
        }
        let byID = Dictionary(uniqueKeysWithValues: initial.rows.map { ($0.id, $0) })
        let measuredMembers = Set(group.members.map(\.id)).union(initial.rows.lazy
            .filter { $0.owner == group.main.owner && $0.id.isVerified }.map(\.id))
        let before = measuredMembers.compactMap { byID[$0]?.footprint }
        if before.count == measuredMembers.count,
           !measuredMembers.contains(where: { initial.unresolvedBranches.contains($0.pid) }) {
            record.before = before.reduce(0, +)
            record.beforeMeasuredAt = initial.date
            record.beforeCoverage = measuredMembers.count
        }
        if automatic, let key = appTrust[group.id]?.key {
            var cooldowns = preferences.cooldowns.filter { $0.value > .now }
            cooldowns[key] = .now.addingTimeInterval(1800)
            preferences.cooldowns = cooldowns
        }

        let accepted = force ? target.forceTerminate() : target.terminate()
        if !accepted && !(target.isTerminated || MetricsSampler.checkGone(group.id)) {
            record.result = "退出请求失败"
            recordResult()
            return false
        }
        let deadline = now + 15
        while !target.isTerminated, !MetricsSampler.checkGone(group.id), now < deadline {
            try? await Task.sleep(for: .milliseconds(500), tolerance: .milliseconds(100))
        }
        guard target.isTerminated || MetricsSampler.checkGone(group.id) else {
            record.result = force ? "强制退出超时" : "仍在运行，可能需要处理保存对话框"
            recordResult()
            return true
        }

        record.result = force ? "已强制退出" : "已退出"
        outcome = "\(group.name) · \(record.result)"
        try? await Task.sleep(for: .seconds(10), tolerance: .seconds(1))
        let after = await sampler.targeted(Set(measuredMembers.map(\.pid)))
        let survivors = after.rows.filter { measuredMembers.contains($0.id) }
        let unverified = after.rows.contains { row in
            guard !row.id.isVerified, let previous = measuredMembers.first(where: { $0.pid == row.pid }) else { return false }
            return !MetricsSampler.checkGone(previous)
        }
        record.afterMeasuredAt = after.date
        record.afterCoverage = survivors.count
        let replacements = RunningApps.guiApps().filter { $0.bundleIdentifier == group.bundleID }
        let replacementPIDs = Set(replacements.map(\.processIdentifier)).subtracting(survivors.map(\.pid))
        if !replacementPIDs.isEmpty {
            record.note = "发现同一应用的其他运行实例，应用占用变化不可直接比较"
            record.after = nil
        } else if unverified {
            record.note = "有进程无法核实，应用占用变化不可直接比较"
            record.after = nil
        } else {
            let readings = survivors.compactMap(\.footprint)
            record.after = readings.count == survivors.count ? readings.reduce(0, +) : nil
            if !survivors.isEmpty { record.note = "\(survivors.count) 个辅助进程仍在运行" }
            if record.before == nil { record.after = nil }
        }
        recordResult()
        return false
    }

    private func validatedTarget(_ group: AppGroup, automatic: Bool,
                                 record: inout CleanupRecord) -> NSRunningApplication? {
        guard let target = NSRunningApplication(processIdentifier: group.id.pid),
              target.bundleIdentifier == group.bundleID, !target.isTerminated,
              let instance = MetricsSampler.instance(group.id.pid), instance.id == group.id else {
            record.result = "已跳过 · 进程已退出或已变更"
            return nil
        }
        if let reason = RunningApps.protection(target, owner: instance.owner,
                                               front: RunningApps.frontPID, automated: automatic) {
            record.result = "已跳过 · \(reason)"
            return nil
        }
        if findRule(for: group) == .protect {
            record.result = "已跳过 · 始终保护"
            return nil
        }
        if automatic {
            let current = readPressure()
            if !current.elevated { updatePressure(current) }
            guard preferences.mode == .automatic, !sleeping, pressure.elevated,
                  current.elevated,
                  let trusted = appTrust[group.id], RunningApps.identity(of: target) == trusted,
                  automaticDecision(for: group, rule: rule(for: group)).eligible else {
                record.result = "已跳过 · 压力、活动或授权已变更"
                return nil
            }
        }
        return target
    }
}
