import SwiftUI

struct OverviewScreen: View {
    let monitor: MonitorStore
    let showProcesses: (ProcessColumn) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    card("CPU 使用率", symbol: "cpu", column: .cpu) {
                        reading(monitor.system?.cpu.map { String(format: "%.1f%%", $0.total) } ?? "—")
                        HStack(spacing: 12) {
                            cpuPart("用户态", monitor.system?.cpu?.user)
                            cpuPart("系统态", monitor.system?.cpu?.system)
                            cpuPart("空闲", monitor.system?.cpu?.idle)
                        }
                        trend(.cpu)
                    }
                    card("内存占用", symbol: "memorychip", column: .memory) {
                        reading(monitor.system?.memoryUsage.map { "\($0.usedPercent)%" } ?? "—")
                        HStack {
                            if let usage = monitor.system?.memoryUsage {
                                Text("\(Display.bytes(usage.used)) / \(Display.bytes(usage.total))")
                            } else {
                                Text("物理内存 \(Display.bytes(monitor.system?.physical))")
                            }
                            Spacer(minLength: 5)
                            Text("压力 \(monitor.pressure.label)").foregroundStyle(monitor.pressure.tint)
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        trend(.pressure)
                    }
                }
                HStack(alignment: .top, spacing: 14) {
                    card("内存明细", symbol: "square.stack.3d.up") {
                        line("压缩内存", Display.bytes(monitor.system?.compressed))
                        line("联动内存", Display.bytes(monitor.system?.wired))
                        line("交换空间", Display.bytes(monitor.system?.swap))
                    }
                    card("磁盘", symbol: "internaldrive") {
                        line("读取", Display.rate(monitor.system?.disk?.incoming))
                        line("写入", Display.rate(monitor.system?.disk?.outgoing))
                        Text("可读块设备").font(.caption).foregroundStyle(.secondary)
                    }
                    card("网络", symbol: "network") {
                        line("接收", Display.rate(monitor.system?.network?.incoming))
                        line("发送", Display.rate(monitor.system?.network?.outgoing))
                        Text("活动以太网与 Wi-Fi 接口").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 22)
        }
        .onAppear { monitor.overviewPage = true }
        .onDisappear { monitor.overviewPage = false }
    }

    private func card<Content: View>(_ title: String, symbol: String, column: ProcessColumn? = nil,
                                    @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(MonitorStyle.accent)
                    .frame(width: 28, height: 28)
                    .background(MonitorStyle.selection, in: RoundedRectangle(cornerRadius: 7))
                Text(title).font(.callout.weight(.semibold))
                Spacer()
                if let column {
                    Button {
                        showProcesses(column)
                    } label: {
                        Image(systemName: "arrow.up.right")
                            .frame(width: 25, height: 25)
                            .accessibilityLabel("按 \(title) 查看进程")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("按 \(title) 查看进程")
                }
            }
            .accessibilityElement(children: .contain)
            content()
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .monitorPanel()
    }

    private func reading(_ value: String) -> some View {
        Text(value).font(.system(size: 34, weight: .semibold).monospacedDigit())
    }

    private func cpuPart(_ label: String, _ value: Double?) -> some View {
        Text(label + " " + (value.map { String(format: "%.1f%%", $0) } ?? "—"))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }

    private func trend(_ metric: TrendChart.Metric) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            TrendChart(points: monitor.trends, metric: metric).frame(height: 76)
            Text(metric == .cpu ? "CPU 趋势 · 近 15 分钟" : "内存压力 · 近 15 分钟")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private func line(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 5)
            Text(value).monospacedDigit()
        }
        .font(.callout)
        .lineLimit(1)
    }
}
