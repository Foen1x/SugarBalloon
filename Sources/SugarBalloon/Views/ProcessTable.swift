import AppKit
import SwiftUI

enum ProcessColumn: String, CaseIterable, Identifiable {
    case name, pid, user, cpu, memory, threads, state, parent, cpuTime, resident, read, write, launch, path, command
    var id: Self { self }
    static let defaults: [Self] = [.name, .pid, .user, .cpu, .memory, .threads, .state]
    var label: String {
        switch self {
        case .name: "进程名称"
        case .pid: "PID"
        case .user: "用户"
        case .cpu: "CPU %"
        case .memory: "内存占用"
        case .threads: "线程"
        case .state: "状态"
        case .parent: "PPID"
        case .cpuTime: "CPU 时间"
        case .resident: "驻留内存"
        case .read: "磁盘读取"
        case .write: "磁盘写入"
        case .launch: "启动时间"
        case .path: "可执行路径"
        case .command: "完整命令"
        }
    }

    var wide: Bool { [.name, .path, .command, .launch].contains(self) }

    func text(_ row: ProcessRow, _ command: ProcessCommand?) -> String {
        switch self {
        case .name: row.name
        case .pid: String(row.pid)
        case .user: row.user
        case .cpu: row.rates.map { String(format: "%.1f", $0.cpu) } ?? "—"
        case .memory: Display.bytes(row.footprint)
        case .threads: row.threads.map(String.init) ?? "—"
        case .state: row.status
        case .parent: row.parent.map(String.init) ?? "—"
        case .cpuTime: row.counters.map { String(format: "%.2f s", Double($0.cpuNS) / 1e9) } ?? "—"
        case .resident: Display.bytes(row.resident)
        case .read: Display.rate(row.rates?.read)
        case .write: Display.rate(row.rates?.written)
        case .launch: row.id.launchDate?.formatted(date: .abbreviated, time: .standard) ?? "—"
        case .path: command?.executable ?? command?.issue?.rawValue ?? "—"
        case .command: command?.shellLine(reveal: false) ?? command?.issue?.rawValue ?? "—"
        }
    }

    func sort(_ rows: [ProcessRow], ascending: Bool) -> [ProcessRow] {
        switch self {
        case .name: sorted(rows, by: { $0.name.localizedLowercase }, ascending: ascending)
        case .pid: sorted(rows, by: \.pid, ascending: ascending)
        case .user: sorted(rows, by: { row in row.owner.map { _ in row.user } }, ascending: ascending)
        case .cpu: sorted(rows, by: { $0.rates?.cpu }, ascending: ascending)
        case .memory: sorted(rows, by: \.footprint, ascending: ascending)
        case .threads: sorted(rows, by: \.threads, ascending: ascending)
        case .state: sorted(rows, by: \.state, ascending: ascending)
        case .parent: sorted(rows, by: \.parent, ascending: ascending)
        case .cpuTime: sorted(rows, by: { $0.counters?.cpuNS }, ascending: ascending)
        case .resident: sorted(rows, by: \.resident, ascending: ascending)
        case .read: sorted(rows, by: { $0.rates?.read }, ascending: ascending)
        case .write: sorted(rows, by: { $0.rates?.written }, ascending: ascending)
        case .launch: sorted(rows, by: { $0.id.launchDate }, ascending: ascending)
        case .path, .command: rows
        }
    }

    private func sorted<T: Comparable>(_ rows: [ProcessRow], by value: (ProcessRow) -> T?, ascending: Bool) -> [ProcessRow] {
        rows.sorted { lhs, rhs in
            switch (value(lhs), value(rhs)) {
            case let (a?, b?) where a != b: ascending ? a < b : a > b
            case (_?, nil): true
            case (nil, _?): false
            default: lhs.pid < rhs.pid
            }
        }
    }
}

@MainActor @Observable
final class ProcessViewport {
    var query = ""
    var onlyMine = false
    @ObservationIgnored var scrollOrigin = CGPoint.zero
}

@MainActor
struct ProcessTable: NSViewRepresentable {
    let rows: [ProcessRow]
    let columns: [ProcessColumn]
    let sampler: MetricsSampler
    let viewport: ProcessViewport
    let cacheGeneration: Int
    @Binding var selection: ProcessID?
    let sort: ProcessColumn
    let ascending: Bool
    let onSort: (ProcessColumn) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let table = NSTableView()
        table.headerView = NSTableHeaderView()
        table.usesAlternatingRowBackgroundColors = true
        table.allowsEmptySelection = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.rowHeight = 24
        table.setAccessibilityLabel("进程列表")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.update(self, table: table)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.view.viewport.scrollOrigin = scroll.contentView.bounds.origin
        coordinator.commandTasks.values.forEach { $0.cancel() }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var view: ProcessTable
        var rows: [ProcessRow] = []
        var commands: [ProcessID: ProcessCommand] = [:]
        var commandTasks: [ProcessID: Task<Void, Never>] = [:]
        var updating = false
        var restoredScroll = false

        init(_ view: ProcessTable) { self.view = view }

        func update(_ newView: ProcessTable, table: NSTableView) {
            updating = true
            defer { updating = false }
            let trimmedCache = view.cacheGeneration != newView.cacheGeneration && !commands.isEmpty
            if trimmedCache {
                commands.removeAll()
                commandTasks.values.forEach { $0.cancel() }
                commandTasks.removeAll()
            }
            view = newView
            let existing = table.tableColumns.map(\.identifier.rawValue)
            let columnsChanged = existing != view.columns.map(\.rawValue)
            if columnsChanged {
                for column in table.tableColumns { table.removeTableColumn(column) }
                for kind in view.columns {
                    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(kind.rawValue))
                    column.title = kind.label
                    column.minWidth = 44
                    let defaultWidth: Double
                    switch kind {
                    case .name: defaultWidth = 210
                    case .pid, .threads, .state: defaultWidth = 58
                    case .cpu: defaultWidth = 76
                    default: defaultWidth = kind.wide ? 280 : 92
                    }
                    column.width = UserDefaults.standard.object(forKey: "columnWidth.\(kind.rawValue)") as? Double ?? defaultWidth
                    table.addTableColumn(column)
                }
            }
            for column in table.tableColumns {
                let active = column.identifier.rawValue == view.sort.rawValue
                table.setIndicatorImage(active ? NSImage(systemSymbolName: view.ascending ? "chevron.up" : "chevron.down", accessibilityDescription: nil) : nil,
                                        in: column)
            }
            if columnsChanged || trimmedCache || rows != view.rows {
                let old = rows
                rows = view.rows
                if !columnsChanged, !trimmedCache, old.map(\.id) == rows.map(\.id) {
                    let visible = table.rows(in: table.visibleRect)
                    let first = min(visible.location, rows.count)
                    let end = first + min(visible.length, rows.count - first)
                    let changed = IndexSet((first..<end).filter { old[$0] != rows[$0] })
                    if !changed.isEmpty {
                        table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
                    }
                } else {
                    table.reloadData()
                }
            }
            if !restoredScroll, !rows.isEmpty, let scroll = table.enclosingScrollView {
                restoredScroll = true
                scroll.contentView.scroll(to: view.viewport.scrollOrigin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            if let selection = view.selection, let index = rows.firstIndex(where: { $0.id == selection }) {
                if table.selectedRow != index { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
            } else if table.selectedRow >= 0 {
                table.deselectAll(nil)
            }
            if !view.columns.contains(.command) && !view.columns.contains(.path) {
                commands.removeAll()
                commandTasks.values.forEach { $0.cancel() }
                commandTasks.removeAll()
            } else if commands.count > 120 || commandTasks.count > 120 {
                let range = table.rows(in: table.visibleRect)
                let visible = Set(rows.indices.dropFirst(min(range.location, rows.count)).prefix(range.length).map { rows[$0].id })
                commands = commands.filter { visible.contains($0.key) }
                for id in commandTasks.keys.filter({ !visible.contains($0) }) {
                    commandTasks.removeValue(forKey: id)?.cancel()
                }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            let index = table.selectedRow
            view.selection = rows.indices.contains(index) ? rows[index].id : nil
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            if let column = ProcessColumn(rawValue: tableColumn.identifier.rawValue), column != .command, column != .path {
                view.onSort(column)
            }
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard !updating, let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn else { return }
            UserDefaults.standard.set(column.width, forKey: "columnWidth.\(column.identifier.rawValue)")
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
            guard let tableColumn, let kind = ProcessColumn(rawValue: tableColumn.identifier.rawValue),
                  rows.indices.contains(index) else { return nil }
            let row = rows[index]
            let identifier = NSUserInterfaceItemIdentifier("cell.\(kind.rawValue)")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTextField ?? {
                let field = NSTextField(labelWithString: "")
                field.identifier = identifier
                field.lineBreakMode = .byTruncatingTail
                field.font = kind == .name ? .systemFont(ofSize: 12, weight: .medium)
                                           : .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                return field
            }()
            if kind == .command || kind == .path { loadCommand(row.id, table: tableView) }
            let value = kind.text(row, commands[row.id])
            cell.stringValue = value
            cell.textColor = value == "—" ? .secondaryLabelColor : .labelColor
            return cell
        }

        private func loadCommand(_ id: ProcessID, table: NSTableView) {
            guard commands[id] == nil, commandTasks[id] == nil else { return }
            commandTasks[id] = Task { [weak self, weak table, sampler = view.sampler] in
                let command = await sampler.command(for: id)
                guard !Task.isCancelled, let self, let table else { return }
                self.commandTasks[id] = nil
                self.commands[id] = command
                guard let row = self.rows.firstIndex(where: { $0.id == id }) else { return }
                let indices = table.tableColumns.indices.filter {
                    ["command", "path"].contains(table.tableColumns[$0].identifier.rawValue)
                }
                table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(indices))
            }
        }
    }
}

enum Display {
    static func bytes(_ value: UInt64?) -> String {
        guard let value else { return "—" }
        return bytes(Double(value))
    }

    private static func bytes(_ value: Double) -> String {
        if value >= 1_073_741_824 { return String(format: "%.2f GiB", value / 1_073_741_824) }
        if value >= 1_048_576 { return String(format: "%.1f MiB", value / 1_048_576) }
        if value >= 1024 { return String(format: "%.1f KiB", value / 1024) }
        return String(format: "%.0f B", value)
    }

    static func rate(_ value: Double?) -> String { value.map { bytes($0) + "/s" } ?? "—" }
}
