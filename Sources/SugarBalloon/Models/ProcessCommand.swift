import Foundation

struct ProcessCommand: Equatable {
    let executable: String?
    let arguments: [String]
    let issue: Issue?
    let validUTF8: Bool

    enum Issue: String {
        case permission = "权限受限"
        case exited = "进程已退出"
        case truncated = "参数数据不完整"
        case unavailable = "系统未提供启动参数"
        case encoding = "部分参数无法按 UTF-8 无损显示"
    }

    init(executable: String?, arguments: [String], issue: Issue?, validUTF8: Bool = true) {
        self.executable = executable
        self.arguments = arguments
        self.issue = issue
        self.validUTF8 = validUTF8
    }

    static func parse(_ raw: UnsafeRawBufferPointer, executable fallback: String?) -> Self {
        func incomplete(_ executable: String?) -> Self {
            Self(executable: executable, arguments: [], issue: .truncated)
        }
        guard raw.count >= 4 else { return incomplete(fallback) }
        let argc = Int(raw.loadUnaligned(as: Int32.self))
        let bytes = raw.bindMemory(to: UInt8.self)
        var index = 4
        guard let pathEnd = bytes[index...].firstIndex(of: 0) else { return incomplete(fallback) }
        let path = bytes[index..<pathEnd]
        let executable = fallback ?? (path.isEmpty ? nil : String(decoding: path, as: UTF8.self))
        guard argc > 0, argc <= bytes.count - pathEnd - 1 else {
            return argc == 0 ? Self(executable: executable, arguments: [], issue: .unavailable) : incomplete(executable)
        }

        index = pathEnd + 1
        while index < bytes.count, bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        var validUTF8 = true
        for _ in 0..<argc {
            guard index < bytes.count, let end = bytes[index...].firstIndex(of: 0) else {
                return incomplete(executable)
            }
            let arg = bytes[index..<end]
            let decoded = String(bytes: arg, encoding: .utf8)
            validUTF8 = validUTF8 && decoded != nil
            arguments.append(decoded ?? String(decoding: arg, as: UTF8.self))
            index = end + 1
        }
        return Self(executable: executable, arguments: arguments, issue: validUTF8 ? nil : .encoding, validUTF8: validUTF8)
    }

    var redacted: [String] {
        let secrets = ["password", "passwd", "passphrase", "secret", "token", "api-key",
                       "apikey", "api_key", "access-key", "authorization", "cookie"]
        var hideNext = false
        return arguments.map { argument in
            if hideNext {
                hideNext = false
                return "••••"
            }
            let key = argument.prefix { $0 != "=" }.lowercased()
            guard secrets.contains(where: { key.hasSuffix($0) }) else { return argument }
            if let index = argument.firstIndex(of: "=") {
                return String(argument[...index]) + "••••"
            }
            hideNext = argument.hasPrefix("-")
            return argument
        }
    }

    func shellLine(reveal: Bool) -> String? {
        guard issue == nil, validUTF8, let executable, !arguments.isEmpty else { return nil }
        let visible = reveal ? arguments : redacted
        let args = ([executable] + Array(visible.dropFirst())).map(Self.quote).joined(separator: " ")
        return arguments.first == executable ? args : "/bin/bash -c " + Self.quote("exec -a \"$0\" \"$@\"") + " " + Self.quote(visible[0]) + " " + args
    }

    private static func quote(_ argument: String) -> String {
        "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
