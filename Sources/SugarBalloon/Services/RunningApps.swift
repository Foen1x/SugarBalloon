import AppKit
import Darwin
import Security

@MainActor
enum RunningApps {
    static var frontPID: Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    static func guiApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil && !$0.isTerminated
        }
    }

    static func identity(of app: NSRunningApplication) -> AppIdentity? {
        guard let bundleID = app.bundleIdentifier else { return nil }
        var code: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: app.processIdentifier)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        var requirementText: CFString?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &requirementText) == errSecSuccess,
              let requirementText else { return nil }
        return AppIdentity(bundleID: bundleID, signature: requirementText as String)
    }

    static func protection(_ app: NSRunningApplication, owner: UInt32?, front: Int32?, automated: Bool) -> String? {
        let pid = app.processIdentifier
        guard owner == getuid(), pid > 1, pid != getpid(), !app.isTerminated,
              app.activationPolicy == .regular, let id = app.bundleIdentifier else { return "系统或其他用户应用" }
        if front == pid || app.isActive { return "当前前台应用" }
        if ["com.apple.finder", "com.apple.dock", "com.apple.systemuiserver", "com.apple.loginwindow"].contains(id)
            || app.bundleURL?.path.hasPrefix("/System/Library/") == true { return "系统组件" }
        if automated {
            let protected = ["com.apple.Terminal", "com.googlecode.iterm2", "com.apple.Music",
                             "com.apple.TV", "com.apple.iChat", "com.apple.FaceTime", "com.apple.ScreenSharing",
                             "com.microsoft.rdc.macos", "com.spotify.client", "org.videolan.vlc"]
            if protected.contains(id) { return "默认保护的终端、播放器或会话应用" }
        }
        return nil
    }

    static func groups(rows: [ProcessRow], lastFront: [Int32: Double], automated: Bool) -> [AppGroup] {
        let byPID = Dictionary(rows.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let children = Dictionary(grouping: rows.filter { $0.parent != nil }, by: { $0.parent ?? 0 })
        let apps = guiApps()
        let guiPIDs = Set(apps.map(\.processIdentifier))
        let front = frontPID
        return apps.compactMap { app in
            guard let bundleID = app.bundleIdentifier, let main = byPID[app.processIdentifier] else { return nil }
            var members = [main]
            var seen = Set([main.pid])
            var index = 0
            while index < members.count {
                let parent = members[index]
                for child in children[parent.pid, default: []] where !guiPIDs.contains(child.pid) {
                    guard child.owner != nil, child.owner == main.owner,
                          let childDate = child.id.launchDate, let parentDate = parent.id.launchDate,
                          childDate >= parentDate, seen.insert(child.pid).inserted else { continue }
                    members.append(child)
                }
                index += 1
            }
            return AppGroup(name: app.localizedName ?? main.name, bundleID: bundleID, main: main,
                            members: members, lastFront: lastFront[main.pid],
                            protection: protection(app, owner: main.owner, front: front, automated: automated))
        }.sorted { lhs, rhs in
            if lhs.memory != rhs.memory { return (lhs.memory ?? 0) > (rhs.memory ?? 0) }
            return lhs.main.pid < rhs.main.pid
        }
    }
}
