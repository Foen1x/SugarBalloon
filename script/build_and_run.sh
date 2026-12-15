#!/usr/bin/env bash
set -euo pipefail
mode="${1:-run}"
configuration="${SUGARBALLOON_BUILD_CONFIGURATION:-debug}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
app="$root/dist/SugarBalloon.app"
binary="$app/Contents/MacOS/SugarBalloon"
bundle_id=com.foen1x.SugarBalloon
build_args=(-c "$configuration")
if [[ "${SUGARBALLOON_UNIVERSAL:-0}" == 1 ]]; then
  build_args+=(--scratch-path "$root/.build/universal" --arch x86_64 --arch arm64)
fi
swift build "${build_args[@]}" -j 6
bin_path="$(swift build "${build_args[@]}" --show-bin-path)"
if [[ "$mode" != --build-only ]]; then
  while read -r pid command; do
    if [[ "$command" == "$binary" ]]; then kill "$pid"; fi
  done < <(/bin/ps -ax -o pid=,command=)
fi
mkdir -p "$app/Contents/MacOS"
cp "$bin_path/SugarBalloon" "$binary"
cp "$bin_path/SugarBalloonChromeHost" "$app/Contents/MacOS/SugarBalloonChromeHost"
mkdir -p "$app/Contents/Resources/ChromeExtension"
cp "$root/Resources/Icons/"*.png "$root/Resources/Icons/SugarBalloon.icns" "$app/Contents/Resources/"
cp "$root/ChromeExtension/manifest.json" "$root/ChromeExtension/background.js" "$app/Contents/Resources/ChromeExtension/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleExecutable</key><string>SugarBalloon</string>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleName</key><string>SugarBalloon</string>
  <key>CFBundleIconFile</key><string>SugarBalloon.icns</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
signing_identity="${SUGARBALLOON_SIGN_IDENTITY:--}"
sign_args=(--force --sign "$signing_identity")
if [[ "$signing_identity" != "-" ]]; then
  sign_args+=(--options runtime --timestamp)
fi
/usr/bin/codesign "${sign_args[@]}" --identifier "$bundle_id.chromehost" "$app/Contents/MacOS/SugarBalloonChromeHost"
/usr/bin/codesign "${sign_args[@]}" --identifier "$bundle_id" "$app"
/usr/bin/codesign --verify --deep --strict "$app"
case "$mode" in
  run) /usr/bin/open -n "$app" ;;
  --build-only) ;;
  --debug) lldb -- "$binary" ;;
  --logs) /usr/bin/open -n "$app"; /usr/bin/log stream --info --style compact --predicate 'process == "SugarBalloon"' ;;
  --telemetry) /usr/bin/open -n "$app"; /usr/bin/log stream --debug --style compact --predicate "subsystem == \"$bundle_id\"" ;;
  --verify)
    /usr/bin/open -n "$app"
    for attempt in {1..15}; do
      if /bin/ps -ax -o command= | /usr/bin/grep -Fx "$binary" >/dev/null; then exit 0; fi
      sleep 1
    done
    exit 1 ;;
  *) printf 'Usage: %s [run|--verify|--build-only|--debug|--logs|--telemetry]\n' "$0" >&2; exit 2 ;;
esac
