#!/usr/bin/env sh
set -eu

repo_root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT HUP INT TERM
mkdir -p "$test_root/bin"

cat > "$test_root/bin/uname" <<'EOF'
#!/usr/bin/env sh
printf '%s\n' arm64
EOF

cat > "$test_root/bin/curl" <<'EOF'
#!/usr/bin/env sh
case "$*" in
    *%\{url_effective\}*)
        printf '%s\n' 'https://github.com/RoTorEx/ai-fleet/releases/tag/v9.8.7'
        ;;
    *)
        exit 42
        ;;
esac
EOF

chmod +x "$test_root/bin/uname" "$test_root/bin/curl"

if output=$(PATH="$test_root/bin:$PATH" sh "$repo_root/scripts/install.sh" \
    --install-dir "$test_root/install" 2>&1); then
    echo 'ERROR: installer unexpectedly completed with stubbed downloads' >&2
    exit 1
fi

printf '%s\n' "$output" \
    | grep -Fq 'Downloading AI Fleet v9.8.7 for aarch64…' \
    || {
        printf '%s\n' "$output" >&2
        echo 'ERROR: installer did not reach the architecture-specific download' >&2
        exit 1
    }

# Verify local bundle installation names the app "AI Fleet.app" and removes legacy "AIFleet.app".
cat > "$test_root/bin/codesign" <<'EOF'
#!/usr/bin/env sh
exit 0
EOF
cat > "$test_root/bin/pgrep" <<'EOF'
#!/usr/bin/env sh
exit 1
EOF
cat > "$test_root/bin/open" <<'EOF'
#!/usr/bin/env sh
printf '%s\n' "$*" > "$OPEN_LOG"
EOF
chmod +x "$test_root/bin/codesign" "$test_root/bin/pgrep" "$test_root/bin/open"

bundle="$test_root/src/AI Fleet.app"
mkdir -p "$bundle/Contents/MacOS" "$test_root/install/AIFleet.app/Contents/MacOS"
cp "$repo_root/AppBundle/Info.plist" "$bundle/Contents/Info.plist"
printf '#!/bin/sh\n' > "$bundle/Contents/MacOS/AIFleet"
chmod +x "$bundle/Contents/MacOS/AIFleet"

OPEN_LOG="$test_root/open.log" PATH="$test_root/bin:$PATH" \
    sh "$repo_root/scripts/install.sh" --install-dir "$test_root/install" --from-bundle "$bundle" >/dev/null
test -d "$test_root/install/AI Fleet.app"
test ! -e "$test_root/install/AIFleet.app"
grep -Fq "$test_root/install/AI Fleet.app" "$test_root/open.log"

# A running app that does not quit stops the installation and says why the quit request failed.
cat > "$test_root/bin/pgrep" <<'EOF'
#!/usr/bin/env sh
exit 0
EOF
cat > "$test_root/bin/osascript" <<'EOF'
#!/usr/bin/env sh
echo 'execution error: Not authorized to send Apple events to AI Fleet. (-1743)' >&2
exit 1
EOF
cat > "$test_root/bin/sleep" <<'EOF'
#!/usr/bin/env sh
exit 0
EOF
chmod +x "$test_root/bin/pgrep" "$test_root/bin/osascript" "$test_root/bin/sleep"
printf 'kept\n' > "$test_root/install/AI Fleet.app/kept"
if output=$(OPEN_LOG="$test_root/open.log" PATH="$test_root/bin:$PATH" \
    sh "$repo_root/scripts/install.sh" --install-dir "$test_root/install" --from-bundle "$bundle" 2>&1); then
    echo 'ERROR: installer replaced an app that was still running' >&2
    exit 1
fi
printf '%s\n' "$output" | grep -Fq 'The request to quit AI Fleet failed: execution error: Not authorized' \
    || { printf '%s\n' "$output" >&2; echo 'ERROR: installer hid why the quit request failed' >&2; exit 1; }
printf '%s\n' "$output" | grep -Fq 'quit the running AI Fleet app and retry' \
    || { printf '%s\n' "$output" >&2; echo 'ERROR: installer did not ask to quit the app' >&2; exit 1; }
test -f "$test_root/install/AI Fleet.app/kept"
test -z "$(find "$test_root/install" -name '.ai-fleet-install.*')"

echo 'Installer flow test passed.'
