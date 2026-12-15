#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
temp="$(mktemp -d "${TMPDIR:-/tmp}/sugar-exit.XXXXXX")"
trap 'rm -r -- "$temp"' EXIT
fixture="$temp/SugarExitFixture.app"
mkdir -p "$fixture/Contents/MacOS"
cat > "$temp/main.swift" <<'SWIFT'
import AppKit

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
        CommandLine.arguments.contains("--hold") ? .terminateCancel : .terminateNow
    }
}

let application = NSApplication.shared
let delegate = Delegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
SWIFT
swiftc -O "$temp/main.swift" -o "$fixture/Contents/MacOS/SugarExitFixture"
cat > "$fixture/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>SugarExitFixture</string>
<key>CFBundleName</key><string>SugarExitFixture</string>
<key>CFBundleIdentifier</key><string>com.foen1x.test.SugarExitFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign --sign - "$fixture"
cd "$root"
SUGARBALLOON_EXIT_FIXTURE="$fixture" swift test -j 6 --filter "${SUGARBALLOON_TEST_FILTER:-CleanupIntegrationTests}"
