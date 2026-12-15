import AppKit
import SwiftUI

struct ProcessScreen: View {
    let monitor: MonitorStore
    @Bindable var viewport: ProcessViewport
    let openCleanup: (ProcessID?) -> Void
    @Binding var selection: ProcessID?
    @Binding var sort: ProcessColumn
    @Binding var ascending: Bool
    @AppStorage("visibleProcessColumns") private var visible = ProcessColumn.defaults.map(\.rawValue).joined(separator: ",")
    @State private var previousSelection: ProcessRow?

    private var selectedRow: ProcessRow? { monitor.snapshot?.rows.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("搜索名称、PID 或用户", text: $viewport.query)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    .accessibilityIdentifier("process-search")
                Toggle("仅我的进程", isOn: $viewport.onlyMine).toggleStyle(.checkbox)
                Spacer()
                Menu {
                    ForEach(ProcessColumn.allCases) { column in
                        Toggle(column.label, isOn: Binding(get: { columns.contains(column) }, set: { set(column, $0) }))
                            .disabled(column == .name)
                    }
                } label: { Label("列", systemImage: "rectangle.split.3x1") }
                .fixedSize()
                Button {
                    monitor.pausedAt = monitor.pausedAt == nil ? .now : nil
                } label: {
                    Label(monitor.pausedAt == nil ? "暂停" : "继续", systemImage: monitor.pausedAt == nil ? "pause" : "play")
                }
            }
            .padding(.bottom, 12)
            HSplitView {
                VStack(spacing: 0) {
                    ProcessTable(rows: filtered, columns: columns, sampler: monitor.sampler, viewport: viewport,
                                 cacheGeneration: monitor.cacheGeneration,
                                 selection: $selection, sort: sort, ascending: ascending) { column in
                        if sort == column { ascending.toggle() }
                        else { sort = column; ascending = [.name, .user, .pid, .parent].contains(column) }
                    }
                    Divider()
                    HStack {
                        Text("\(filtered.count) 个进程")
                        Text("— 表示权限受限或暂无样本").foregroundStyle(.tertiary)
                        Spacer()
                        if let paused = monitor.pausedAt {
                            Text("已暂停 · \(paused.formatted(date: .omitted, time: .standard))")
                        } else if let sample = monitor.snapshot {
                            Text("采样于 \(sample.date.formatted(date: .omitted, time: .standard))")
                        } else {
                            Text("等待读取进程")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(MonitorStyle.surface)
                }
                .frame(minWidth: 340, idealWidth: 630)
                if let selection {
                    ProcessDetail(monitor: monitor, id: selection, row: selectedRow ?? previousSelection,
                                  sampleDate: monitor.snapshot?.date,
                                  exited: monitor.snapshot != nil && selectedRow == nil,
                                  action: { openCleanup(selection) })
                    .id(selection)
                    .frame(minWidth: 256, idealWidth: 300, maxWidth: 400)
                    .background(MonitorStyle.sidebar)
                }
            }
            .monitorPanel()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .onChange(of: selectedRow, initial: true) { _, new in
            if let new { previousSelection = new }
        }
        .onAppear { monitor.processPage = true }
        .onDisappear { monitor.processPage = false }
    }

    private var columns: [ProcessColumn] {
        let selected = Set(visible.split(separator: ",").map(String.init))
        return ProcessColumn.allCases.filter { $0 == .name || selected.contains($0.rawValue) }
    }

    private var filtered: [ProcessRow] {
        var rows = monitor.snapshot?.rows ?? []
        if viewport.onlyMine { rows = rows.filter { $0.owner == getuid() } }
        let query = viewport.query
        if !query.isEmpty {
            rows = rows.filter { $0.name.localizedCaseInsensitiveContains(query) || String($0.pid).contains(query)
                || $0.user.localizedCaseInsensitiveContains(query) }
        }
        return sort.sort(rows, ascending: ascending)
    }

    private func set(_ column: ProcessColumn, _ enabled: Bool) {
        var selected = Set(columns)
        if enabled { selected.insert(column) } else { selected.remove(column) }
        visible = ProcessColumn.allCases.filter(selected.contains).map(\.rawValue).joined(separator: ",")
    }
}

struct ProcessDetail: View {
    let monitor: MonitorStore
    let id: ProcessID
    let row: ProcessRow?
    let sampleDate: Date?
    let exited: Bool
    let action: () -> Void
    @State private var command: ProcessCommand?
    @State private var showArguments = false
    @State private var reveal = false
    @State private var copied = false
    @State private var ownerApp: String?
    @State private var points: [TrendPoint] = []
    @State private var lastSeen: Date?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row?.name ?? "PID \(id.pid)").font(.title3.bold()).textSelection(.enabled)
                    Text(exited ? "进程已退出" : "PID \(id.pid) · \(row?.user ?? "—")")
                        .foregroundStyle(.secondary)
                    if exited, let lastSeen {
                        Text("最后采样于 \(lastSeen.formatted(date: .omitted, time: .standard))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let row {
                    Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 8) {
                        detail("父进程", row.parent.map(String.init) ?? "—")
                        detail("所属应用", ownerApp ?? "—")
                        detail("内存占用", Display.bytes(row.footprint))
                        detail("驻留内存", Display.bytes(row.resident))
                        detail("启动时间", row.id.launchDate?.formatted(date: .abbreviated, time: .standard) ?? "—")
                    }.font(.caption)
                }
                if points.count >= 2 {
                    Text("近期进程 CPU").font(.caption).foregroundStyle(.secondary)
                    TrendChart(points: points, metric: .cpu, horizon: 120,
                               cpuScale: max(100, points.compactMap(\.cpu).max() ?? 100))
                        .frame(height: 48)
                }
                Button("管理内存…", action: action).disabled(exited || row?.owner != getuid() || ownerApp == nil)
                Divider()
                DisclosureGroup("启动参数", isExpanded: $showArguments) {
                    VStack(alignment: .leading, spacing: 9) {
                        if let command {
                            if let path = command.executable {
                                Text(path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            }
                            if let issue = command.issue {
                                Text(issue.rawValue).foregroundStyle(.secondary).font(.caption)
                            }
                            ForEach(Array((reveal ? command.arguments : command.redacted).enumerated()), id: \.offset) { index, value in
                                HStack(alignment: .top) {
                                    Text("[\(index)]").foregroundStyle(.secondary)
                                    Text(value.isEmpty ? "''" : value).textSelection(.enabled)
                                }.font(.system(.caption, design: .monospaced))
                            }
                            if command.issue == nil {
                                Toggle("显示参数原值", isOn: $reveal).toggleStyle(.checkbox)
                                Button(copied ? "已复制" : (reveal ? "复制命令原值" : "复制脱敏命令")) {
                                    guard let value = command.shellLine(reveal: reveal) else { return }
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(value, forType: .string)
                                    copied = true
                                }.disabled(command.shellLine(reveal: reveal) == nil)
                            }
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }.padding(.top, 8)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
        .onChange(of: sampleDate, initial: true) { _, date in
            guard let date, let row, !exited else { return }
            lastSeen = date
            if ownerApp == nil { ownerApp = applicationName(for: row) }
            if let cpu = row.rates?.cpu {
                points.append(TrendPoint(date: date, cpu: cpu, pressure: .unknown))
                points = Array(points.suffix(60))
            }
        }
        .task(id: showArguments) {
            if showArguments {
                let loaded = await monitor.sampler.command(for: id)
                if !Task.isCancelled { command = loaded }
            } else {
                command = nil
                reveal = false
                copied = false
            }
        }
        .onChange(of: exited) { _, ended in
            if ended {
                showArguments = false
                reveal = false
                command = nil
            }
        }
        .onChange(of: monitor.windowVisible) { _, visible in
            if !visible {
                showArguments = false
                points.removeAll()
            }
        }
        .onChange(of: reveal) { _, _ in copied = false }
    }

    private func applicationName(for row: ProcessRow) -> String? {
        guard let frame = monitor.snapshot else { return nil }
        var current = row
        for _ in 0..<48 {
            if let app = NSRunningApplication(processIdentifier: current.pid), app.activationPolicy == .regular {
                return app.localizedName
            }
            guard let parent = current.parent, let owner = current.owner,
                  let match = frame.rows.first(where: { $0.pid == parent && $0.owner == owner }),
                  let parentStart = match.id.launchDate, let currentStart = current.id.launchDate,
                  parentStart <= currentStart else { return nil }
            current = match
        }
        return nil
    }

    private func detail(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }
}
