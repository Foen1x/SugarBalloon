import AppKit
import SwiftUI

struct ChromeCleanup: View {
    let monitor: MonitorStore
    @Environment(\.dismiss) private var dismiss
    @State private var session: ChromeSession?
    @State private var selected: Set<Int> = []
    @State private var setupResult: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("轻度回收 Chrome 标签", systemImage: "rectangle.on.rectangle")
                .font(.title3.bold())
            Text("卸载选中的后台标签以释放部分内存。标签仍保留，再次打开时重新载入，临时页面状态可能丢失。")
                .font(.callout).foregroundStyle(.secondary)
            Text(session?.status ?? "正在打开本机连接…")
                .font(.callout).accessibilityIdentifier("chrome-session-status")
            if let session, session.connected {
                List(session.tabs) { tab in
                    Toggle(isOn: Binding(get: { selected.contains(tab.id) }, set: {
                        if $0 { selected.insert(tab.id) } else { selected.remove(tab.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tab.title).lineLimit(2)
                            if let visit = tab.lastVisit {
                                Text("最近访问 \(visit.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.toggleStyle(.checkbox).disabled(session.busy)
                }
                HStack {
                    Button("更新标签") { selected.removeAll(); session.list() }.disabled(session.busy)
                    Spacer()
                    Button("卸载所选 \(selected.count) 个标签") {
                        guard !monitor.cleanupBusy, monitor.pendingExtreme.isEmpty, session.discard(selected) else { return }
                        monitor.cleanupBusy = true
                        selected.removeAll()
                    }.disabled(selected.isEmpty || session.busy || monitor.cleanupBusy || !monitor.pendingExtreme.isEmpty)
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    Text("首次连接时，安装本机连接并在 Chrome 扩展程序页面启用开发者模式，选择「加载已解压的扩展程序」。")
                    Button("安装本机连接并显示扩展文件夹") {
                        do {
                            try ChromeSetup.installHost()
                            if let folder = ChromeSetup.extensionFolder {
                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                            }
                            setupResult = "本机连接已安装。请选择 ChromeExtension 文件夹。"
                        } catch {
                            setupResult = "安装失败 · \(error.localizedDescription)"
                        }
                    }
                    if let setupResult { Text(setupResult).foregroundStyle(.secondary) }
                }.font(.callout)
                Spacer()
            }
            Divider()
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 550, height: 390)
        .onAppear {
            let current = ChromeSession { [weak monitor] _, _, result in
                monitor?.cleanupBusy = false
                monitor?.preferences.record(CleanupRecord(name: "Google Chrome", action: .light, result: result))
                monitor?.outcome = "Google Chrome · \(result)"
            }
            session = current
            current.open()
        }
        .onDisappear {
            session?.closeSession()
            session = nil
        }
        .onChange(of: session?.connected) { _, connected in
            if connected != true { selected.removeAll() }
        }
    }
}
