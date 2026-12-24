#!/usr/bin/env sh
# Builds and opens "AI Fleet Preview": the Providers tab with invented accounts.
# It is a separate app with its own bundle ID, settings and home folder. It never
# touches the installed AI Fleet, real logins, the network or /Applications.
set -eu

repo_root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
cd "$repo_root"

work="${FLEET_PREVIEW_DIR:-$HOME/construction_side/$(basename "$repo_root").noindex/preview}"
app="$work/AI Fleet Preview.app"
build="$work/swift-build"

mkdir -p "$work"
swift build --build-path "$build" -Xswiftc -DFLEET_PREVIEW

# A running preview would keep showing the old build: stop it before replacing its bundle.
# The exact name cannot match the installed app's process, AIFleet.
if pgrep -x AIFleetPreview >/dev/null 2>&1; then
    pkill -x AIFleetPreview || true
    sleep 1
fi
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$build/debug/ai-fleet" "$app/Contents/MacOS/AIFleetPreview"
cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleDisplayName</key>
	<string>AI Fleet Preview</string>
	<key>CFBundleExecutable</key>
	<string>AIFleetPreview</string>
	<key>CFBundleIdentifier</key>
	<string>dev.ai-fleet.preview</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>AI Fleet Preview</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0</string>
	<key>CFBundleVersion</key>
	<string>0</string>
	<key>LSMinimumSystemVersion</key>
	<string>13.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>AIFleetQuitsOnTERM</key>
	<true/>
</dict>
</plist>
EOF
codesign --force --sign - "$app" >/dev/null 2>&1

echo "Built $app"
if [ "${1:-}" != "--no-open" ]; then
    open "$app"
    echo 'Opened AI Fleet Preview. Quit it with the ✕ in its header, or ⌘Q while its menu is open.'
fi
