import AppKit
import CryptoKit
import Foundation
import Observation
import SystemMetrics

@MainActor @Observable
final class ChromeSession {
    struct Tab: Decodable, Identifiable {
        let id: Int
        let title: String
        let window: Int
        let lastAccessed: Double?
        var lastVisit: Date? { lastAccessed.map { Date(timeIntervalSince1970: $0 / 1000) } }
    }

    private struct Request: Encodable {
        let id: String
        let type: String
        let tabs: [Int]?
    }

    private struct Reply: Decodable {
        struct Result: Decodable {
            let id: Int
            let status: String
        }

        let id: String?
        let type: String?
        let version: Int?
        let error: String?
        let tabs: [Tab]?
        let results: [Result]?
    }

    var status = "请在 Chrome 工具栏中点按 SugarBalloon 扩展。"
    var connected = false
    var busy = false
    var tabs: [Tab] = []
    let record: (Int, Int, String) -> Void

    @ObservationIgnored private var listener: DispatchSourceRead?
    @ObservationIgnored private var stream: DispatchIO?
    @ObservationIgnored private var peerID = UUID()
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var messageBuffer = Data()

    init(record: @escaping (Int, Int, String) -> Void) {
        self.record = record
    }

    func open() {
        guard listener == nil else { return }
        guard let pointer = sb_chrome_socket_path() else {
            status = "无法定位本机连接目录。"
            return
        }
        defer { free(pointer) }
        let path = String(cString: pointer)
        let descriptor = sb_listen_chrome(pointer)
        guard descriptor >= 0 else {
            status = "无法打开 Chrome 连接，另一个 SugarBalloon 窗口可能正在使用它。"
            return
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.acceptConnection(descriptor) }
        }
        source.setCancelHandler {
            unlink(path)
            close(descriptor)
        }
        listener = source
        source.activate()
    }

    func closeSession() {
        disconnect(status: "Chrome 连接已关闭。")
        listener?.cancel()
        listener = nil
    }

    func list() { send(type: "list", tabs: nil) }

    @discardableResult
    func discard(_ ids: Set<Int>) -> Bool {
        let allowed = ids.intersection(tabs.map(\.id)).sorted()
        guard !allowed.isEmpty else { return false }
        return send(type: "discard", tabs: allowed)
    }

    private func acceptConnection(_ descriptor: Int32) {
        let client = accept(descriptor, nil, nil)
        guard client >= 0 else { return }
        guard stream == nil, sb_verify_local_peer(client) else { close(client); return }
        var one: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let peer = UUID()
        peerID = peer
        let channel = DispatchIO(type: .stream, fileDescriptor: client, queue: .main) { _ in close(client) }
        channel.setLimit(lowWater: 1)
        channel.setLimit(highWater: 65536)
        stream = channel
        messageBuffer.removeAll(keepingCapacity: true)
        channel.read(offset: 0, length: Int.max, queue: .main) { [weak self] done, data, error in
            MainActor.assumeIsolated {
                guard let self, self.peerID == peer else { return }
                if let data, !data.isEmpty {
                    self.messageBuffer.append(contentsOf: data)
                    self.parseMessages()
                }
                if done || error != 0 { self.disconnect(status: "Chrome 已断开连接。") }
            }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.peerID == peer, !self.connected else { return }
            self.disconnect(status: "Chrome 未完成连接，请重新点按扩展。")
        }
    }

    private func parseMessages() {
        while messageBuffer.count >= 4 {
            let length = messageBuffer.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).littleEndian) }
            guard length > 0 && length <= 1_048_576 else {
                disconnect(status: "收到无效的 Chrome 消息。")
                return
            }
            guard messageBuffer.count >= length + 4 else { return }
            let message = Data(messageBuffer.dropFirst(4).prefix(length))
            messageBuffer.removeFirst(length + 4)
            guard let reply = try? JSONDecoder().decode(Reply.self, from: message) else {
                disconnect(status: "收到无法识别的 Chrome 消息。")
                return
            }
            receive(reply)
        }
    }

    @discardableResult
    private func send(type: String, tabs: [Int]?) -> Bool {
        guard !busy, connected, let stream else { return false }
        let request = Request(id: UUID().uuidString, type: type, tabs: tabs)
        guard let json = try? JSONEncoder().encode(request) else { return false }
        var length = UInt32(json.count).littleEndian
        var message = withUnsafeBytes(of: &length) { Data($0) }
        message.append(json)
        pending = request
        busy = true
        let peer = peerID
        let data = message.withUnsafeBytes { DispatchData(bytes: $0) }
        stream.write(offset: 0, data: data, queue: .main) { [weak self] _, _, error in
            MainActor.assumeIsolated {
                if error != 0, self?.peerID == peer {
                    self?.disconnect(status: "发送请求时 Chrome 断开连接。")
                }
            }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, self.pending?.id == request.id else { return }
            self.disconnect(status: "Chrome 请求超时。")
        }
        return true
    }

    private func receive(_ reply: Reply) {
        if !connected {
            guard reply.type == "ready", reply.version == 1 else {
                disconnect(status: "扩展版本不匹配。")
                return
            }
            timeout?.cancel()
            connected = true
            status = "Chrome 已连接。请选择要卸载的后台标签。"
            list()
            return
        }

        guard let request = pending, request.id == reply.id else { return }
        timeout?.cancel()
        pending = nil
        busy = false
        if let error = reply.error {
            status = error
            if let ids = request.tabs { record(0, ids.count, "结果未知 · Chrome 返回错误") }
        } else if request.type == "list", let values = reply.tabs {
            tabs = values
            status = values.isEmpty ? "没有符合条件的后台标签。" : "请选择要卸载的后台标签。"
        } else if request.type == "discard", let ids = request.tabs, let results = reply.results {
            let selected = Set(ids)
            let successes = Set(results.filter { $0.status == "discarded" && selected.contains($0.id) }.map(\.id))
            tabs.removeAll { selected.contains($0.id) }
            status = "已卸载 \(successes.count) 个标签，\(ids.count - successes.count) 个未卸载。"
            record(successes.count, ids.count, status)
        } else if let count = request.tabs?.count {
            status = "Chrome 未返回可核实的处理结果。"
            record(0, count, status)
        }
    }

    private func disconnect(status: String) {
        peerID = UUID()
        stream?.close(flags: .stop)
        stream = nil
        connected = false
        timeout?.cancel()
        timeout = nil
        if let count = pending?.tabs?.count { record(0, count, "结果未知 · Chrome 连接中断") }
        pending = nil
        busy = false
        tabs = []
        messageBuffer.removeAll()
        self.status = status
    }
}

enum ChromeSetup {
    struct Manifest: Decodable { let key: String }

    static var extensionFolder: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("ChromeExtension", isDirectory: true)
    }

    static func installHost() throws {
        guard let folder = extensionFolder,
              let host = Bundle.main.url(forAuxiliaryExecutable: "SugarBalloonChromeHost"),
              FileManager.default.isExecutableFile(atPath: host.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard let key = Data(base64Encoded: manifest.key) else { throw CocoaError(.fileReadCorruptFile) }
        let origin = SHA256.hash(data: key).prefix(16).flatMap { [$0 >> 4, $0 & 15] }
            .map { String(UnicodeScalar(Int($0) + 97)!) }.joined()
        let config: [String: Any] = [
            "name": "com.foen1x.sugarballoon", "description": "SugarBalloon Chrome connection",
            "type": "stdio", "path": host.path, "allowed_origins": ["chrome-extension://\(origin)/"]
        ]
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let directory = support.appendingPathComponent("Google/Chrome/NativeMessagingHosts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let payload = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
        try payload.write(to: directory.appendingPathComponent("com.foen1x.sugarballoon.json"), options: .atomic)
    }
}
