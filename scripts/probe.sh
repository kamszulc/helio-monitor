#!/usr/bin/env bash
# Runs helio-probe as a small app. macOS ends a plain command that touches Bluetooth when the program it was
# started from (a terminal, an editor) does not say why it needs it; an app of its own gets its own question.
# Example: scripts/probe.sh info
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PACKAGE="$ROOT/Packages/HelioKit"
APP="$ROOT/build/probe/Helio Probe.app"

# The bundle id from the same files the app is built with: Local.xcconfig wins over Shared.xcconfig.
BUNDLE_ID="$(cat "$ROOT/ios/Config/Shared.xcconfig" "$ROOT/ios/Config/Local.xcconfig" 2>/dev/null |
    sed -n 's/^[[:space:]]*HELIO_BUNDLE_ID[[:space:]]*=[[:space:]]*\([A-Za-z0-9.-]*\).*/\1/p' | tail -n 1)"
PROBE_ID="${BUNDLE_ID:?HELIO_BUNDLE_ID is missing in ios/Config}.probe"

mkdir -p "$ROOT/build/probe"
swift build --package-path "$PACKAGE" --product helio-probe -c release >"$ROOT/build/probe/build.log" 2>&1 || {
    grep -E 'error' "$ROOT/build/probe/build.log" >&2
    exit 1
}
BINARY="$(swift build --package-path "$PACKAGE" -c release --show-bin-path)/helio-probe"

if ! cmp -s "$BINARY" "$ROOT/build/probe/signed-from" ||
    ! grep -qF "<string>$PROBE_ID</string>" "$APP/Contents/Info.plist" 2>/dev/null; then
    rm -rf "$APP"
    mkdir -p "$APP/Contents/MacOS"
    cp "$BINARY" "$APP/Contents/MacOS/helio-probe"
    cat >"$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$PROBE_ID</string>
<key>CFBundleName</key><string>Helio Probe</string>
<key>CFBundleExecutable</key><string>helio-probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSUIElement</key><true/>
<key>NSBluetoothAlwaysUsageDescription</key><string>Łączy się z opaską Helio Strap, żeby odczytać z niej dane.</string>
</dict></plist>
PLIST
    # With a developer identity the permission survives a rebuild. Without one macOS asks again each time.
    IDENTITY="$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')"
    codesign --force --sign "${IDENTITY:--}" "$APP" 2>/dev/null || { echo "error: signing failed" >&2; exit 1; }
    cp "$BINARY" "$ROOT/build/probe/signed-from"
fi

# An app has no terminal: its output goes through files. `open` does not return its exit code
# either, so the probe writes it as the last line.
LOGS="$(mktemp -d)"
trap 'kill "${TAIL:-}" 2>/dev/null; rm -rf "$LOGS"' EXIT
touch "$LOGS/out" "$LOGS/err"
tail -q -n +1 -f "$LOGS/out" "$LOGS/err" &
TAIL=$!
disown
open -n -W --env HELIO_PROBE_DIRECTORY="$PWD" --stdout "$LOGS/out" --stderr "$LOGS/err" "$APP" --args "$@" 2>"$LOGS/open"
sleep 1
STATUS="$(sed -n 's/.* exit code \([0-9]*\)$/\1/p' "$LOGS/err" | tail -n 1)"
[ -n "$STATUS" ] || cat "$LOGS/open" >&2
exit "${STATUS:-1}"
