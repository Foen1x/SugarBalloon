import SwiftUI

struct CleanupScreen: View {
    let monitor: MonitorStore
    let target: ProcessID?
    @State private var selected: Set<ProcessID> = []
    @State private var search = ""
    @State private var extreme = false
    @State private var message: String?
    @State private var showChrome = false
    @State private var focusInitialTarget = true

    private var visibleGroups: [AppGroup] {
        monitor.cleanupGroups.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    private var selectedGroups: [AppGroup] {
        monitor.cleanupGroups.filter { selected.contains($0.id) && allowed($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择要退出的后台应用。所列占用为采样值。")
                .font(.callout).foregroundStyle(.secondary)
            controls
            applications
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .monitorPanel()
            if let outcome = monitor.outcome {
                Text(outcome).font(.callout)
                    .accessibilityIdentifier("cleanup-outcome")
            }
            HStack {
                Button("轻度回收…") { showChrome = true }
                    .disabled(monitor.cleanupBusy || !monitor.pendingExtreme.isEmpty)
                Spacer()
                if monitor.manualBatchActive {
                    Button("取消待发请求") { monitor.cancelPendingManual() }
                        .disabled(monitor.manualBatchCancelled)
                }
                Toggle("极致清理", isOn: $extreme).toggleStyle(.checkbox)
                    .help("先请求正常退出，再让你确认是否强制退出仍处于后台的应用。")
                Button("请求退出 \(selectedGroups.count) 个应用") {
                    monitor.runManual(selectedGroups, extreme: extreme)
                    selected.removeAll()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selectedGroups.isEmpty || monitor.cleanupBusy || !monitor.pendingExtreme.isEmpty)
            }
            .padding(.vertical, 3)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .onAppear { monitor.refreshCleanupList() }
        .onChange(of: monitor.cleanupGroups) { _, groups in
            if focusInitialTarget, let target, let group = groups.first(where: { app in
                app.members.contains { $0.id == target }
            }) {
                if allowed(group) { selected.insert(group.id) }
                focusInitialTarget = false
            }
            for group in groups where monitor.rule(for: group) == .remind {
                _ = monitor.findRule(for: group)
            }
        }
        .sheet(isPresented: Binding(get: { !monitor.pendingExtreme.isEmpty }, set: { shown in
            if !shown { monitor.pendingExtreme = [] }
        })) {
            ForceConfirmation(groups: monitor.pendingExtreme) {
                monitor.confirmForce($0)
            } cancel: {
                monitor.pendingExtreme = []
            }
        }
        .sheet(isPresented: $showChrome) { ChromeCleanup(monitor: monitor) }
        .alert("内存清理", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            TextField("筛选应用", text: $search).textFieldStyle(.roundedBorder)
                .frame(width: 190).accessibilityIdentifier("cleanup-search")
            Spacer()
            Picker("自动清理", selection: mode) {
                ForEach(AutomationMode.allCases) { Text($0.title).tag($0) }
            }.frame(width: 195)
            Button { monitor.refreshCleanupList() } label: {
                Image(systemName: "arrow.clockwise").accessibilityLabel("更新清单")
            }
            .help("更新清单")
        }
    }

    @ViewBuilder private var applications: some View {
        if monitor.cleanupGroups.isEmpty {
            if monitor.cleanupLoaded {
                ContentUnavailableView("当前没有可列出的应用", systemImage: "memorychip")
            } else {
                ProgressView("正在读取应用").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if visibleGroups.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 11) {
                    Text("应用")
                    Spacer()
                    Text("内存占用")
                    Text("应用规则").frame(width: 145, alignment: .leading)
                }
                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(MonitorStyle.sidebar)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleGroups) { group in
                            groupRow(group)
                            Divider().padding(.leading, 26)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func groupRow(_ group: AppGroup) -> some View {
        HStack(spacing: 11) {
            Toggle(group.name, isOn: Binding(get: { selected.contains(group.id) }, set: {
                if $0 { selected.insert(group.id) } else { selected.remove(group.id) }
            }))
            .labelsHidden().toggleStyle(.checkbox).disabled(!allowed(group) || monitor.cleanupBusy)
            VStack(alignment: .leading, spacing: 3) {
                Text(group.name).font(.callout.weight(.medium))
                let explanation = group.protection ?? monitor.automationNotes[group.id] ?? lastFront(group)
                Text(explanation)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).help(explanation)
            }
            if group.bundleID == "com.google.Chrome" {
                Button { showChrome = true } label: {
                    Image(systemName: "rectangle.on.rectangle").accessibilityLabel("Chrome 轻度回收")
                }
                .disabled(monitor.cleanupBusy || !monitor.pendingExtreme.isEmpty)
                .help("通过 Chrome 扩展卸载后台标签")
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Display.bytes(group.memory)).font(.callout.monospacedDigit())
                Text("已统计 \(group.measured)/\(group.members.count) 个进程")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Picker("应用规则", selection: Binding(get: { monitor.rule(for: group) }, set: {
                if !monitor.setRule($0, for: group) { message = "无法验证 \(group.name) 的签名身份。" }
            })) {
                ForEach(AppRule.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden().frame(width: 145)
            .disabled(group.protection == "系统组件" || group.main.owner != getuid())
        }.padding(.vertical, 10)
    }

    private func allowed(_ group: AppGroup) -> Bool {
        group.protection == nil && group.id.isVerified && monitor.rule(for: group) != .protect
    }

    private func lastFront(_ group: AppGroup) -> String {
        guard let time = group.lastFront else { return "前台时间未知" }
        let minutes = Int(max(0, monitor.now - time) / 60)
        return minutes == 0 ? "刚刚处于前台或开始观察" : "已 \(minutes) 分钟未切回（观测内）"
    }

    private var mode: Binding<AutomationMode> {
        Binding(get: { monitor.preferences.mode }, set: {
            monitor.preferences.mode = $0
            monitor.scheduleAutomation()
        })
    }
}

struct ForceConfirmation: View {
    let groups: [AppGroup]
    let execute: ([AppGroup]) -> Void
    let cancel: () -> Void
    @State private var selected: Set<ProcessID>

    init(groups: [AppGroup], execute: @escaping ([AppGroup]) -> Void, cancel: @escaping () -> Void) {
        self.groups = groups
        self.execute = execute
        self.cancel = cancel
        _selected = State(initialValue: Set(groups.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("强制退出所选应用？", systemImage: "exclamationmark.triangle")
                .font(.title3.bold())
            Text("这些应用仍在运行。强制退出可能丢失未保存的工作。")
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(groups) { group in
                        Toggle(group.name, isOn: Binding(get: { selected.contains(group.id) }, set: {
                            if $0 { selected.insert(group.id) } else { selected.remove(group.id) }
                        })).toggleStyle(.checkbox)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 160)
            HStack {
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("强制退出", role: .destructive) { execute(groups.filter { selected.contains($0.id) }) }
                    .disabled(selected.isEmpty)
            }
        }.padding(22).frame(width: 450)
    }
}
