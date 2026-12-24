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

# The remaining cases run stand-in apps as real processes: the installer finds them by their
# bundle, asks them to quit, replaces them, starts the new one and checks that it stays up.
#
# An AI Fleet that is really installed and running on this Mac must never be touched. The
# installer under test therefore sees, through this `pgrep`, only processes started from this
# test's own folder, and the stand-in `osascript` signals only those.
test_root=$(CDPATH= cd -- "$test_root" && pwd -P)
cat > "$test_root/bin/pgrep" <<'EOF'
#!/usr/bin/env sh
[ -n "${TEST_ROOT:-}" ] || exit 1
found=1
for pid in $(/usr/bin/pgrep "$@"); do
    case "$(ps -o comm= -p "$pid" 2>/dev/null)" in
        "$TEST_ROOT"/*) printf '%s\n' "$pid"; found=0 ;;
    esac
done
exit "$found"
EOF
cat > "$test_root/bin/codesign" <<'EOF'
#!/usr/bin/env sh
exit 0
EOF
# `open` starts the bundle's executable directly, without LaunchServices.
cat > "$test_root/bin/open" <<'EOF'
#!/usr/bin/env sh
printf '%s\n' "$*" >> "$OPEN_LOG"
"$1/Contents/MacOS/AIFleet" >/dev/null 2>&1 &
EOF
# The system's quit request, addressed to one process. Any other form is refused.
cat > "$test_root/bin/osascript" <<'EOF'
#!/usr/bin/env sh
[ -n "${TEST_ROOT:-}" ] || exit 1
printf '%s\n' "$*" >> "$OSA_LOG"
case "$*" in
    "-l JavaScript -e Application("*").quit()")
        pid=${4#Application(}
        pid=${pid%).quit()}
        case "$(ps -o comm= -p "$pid" 2>/dev/null)" in
            "$TEST_ROOT"/*) kill -USR1 "$pid" ;;
            *) echo 'the test was asked to signal a process outside its folder' >&2; exit 1 ;;
        esac
        ;;
    *)
        echo 'execution error: AI Fleet got an error: AppleEvent timed out. (-1712)' >&2
        exit 1
        ;;
esac
EOF
# The installer's seconds, shortened. Any shorter, and on a busy Mac a stand-in that crashes at
# its start can still be there for all five looks and pass for an app that stayed up.
cat > "$test_root/bin/sleep" <<'EOF'
#!/usr/bin/env sh
exec /bin/sleep 0.3
EOF
chmod +x "$test_root/bin/pgrep" "$test_root/bin/codesign" "$test_root/bin/open" "$test_root/bin/osascript" \
    "$test_root/bin/sleep"
cc -O -o "$test_root/stub-app" "$repo_root/scripts/testdata/stub-app.c"

export TEST_ROOT="$test_root" OPEN_LOG="$test_root/open.log" OSA_LOG="$test_root/osascript.log" APP_LOG="$test_root/app.log"
installed="$test_root/install/AI Fleet.app"
stand_ins() { "$test_root/bin/pgrep" -x AIFleet || true; }

# make_bundle NAME VERSION [BEHAVIOUR...] builds a stand-in release in $test_root/src/NAME.
make_bundle() {
    made="$test_root/src/$1/AI Fleet.app"
    version=$2
    shift 2
    mkdir -p "$made/Contents/MacOS" "$made/Contents/Resources"
    cp "$repo_root/AppBundle/Info.plist" "$made/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$made/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Delete :AIFleetQuitsOnTERM' "$made/Contents/Info.plist"
    cp "$test_root/stub-app" "$made/Contents/MacOS/AIFleet"
    printf '%s\n' "$APP_LOG" > "$made/Contents/Resources/log-path"
    printf '%s\n' "$version" > "$made/Contents/Resources/version"
    for behaviour in "$@"; do
        : > "$made/Contents/Resources/$behaviour"
        if [ "$behaviour" = handles-term ]; then
            /usr/libexec/PlistBuddy -c 'Add :AIFleetQuitsOnTERM bool true' "$made/Contents/Info.plist"
        fi
    done
}

install_from() {
    PATH="$test_root/bin:$PATH" sh "$repo_root/scripts/install.sh" \
        --install-dir "$test_root/install" --from-bundle "$test_root/src/$1/AI Fleet.app" 2>&1
}

running_version() {
    for pid in $(stand_ins); do
        case "$(ps -o args= -p "$pid")" in
            *" --fleet-"*) ;;
            "$test_root"/install/*) cat "${installed}/Contents/Resources/version"; return 0 ;;
        esac
    done
    echo none
}

# Ends only the stand-ins this test started from its own folder.
stop_stand_ins() {
    for pid in $(stand_ins); do kill -KILL "$pid" 2>/dev/null || true; done
}
trap 'stop_stand_ins; rm -rf "$test_root"' EXIT HUP INT TERM

expect() {
    printf '%s\n' "$output" | grep -Fq "$1" \
        || { printf '%s\n' "$output" >&2; cat "$APP_LOG" >&2; echo "ERROR: $2" >&2; exit 1; }
}
expect_log() {
    grep -Fxq "$1" "$APP_LOG" || { cat "$APP_LOG" >&2; echo "ERROR: $2" >&2; exit 1; }
}

# A first installation names the app "AI Fleet.app", removes the legacy "AIFleet.app" and
# starts the app.
mkdir -p "$test_root/install/AIFleet.app/Contents/MacOS"
make_bundle old 1.0.0
output=$(install_from old) || { printf '%s\n' "$output" >&2; echo 'ERROR: first installation failed' >&2; exit 1; }
test -d "$installed"
test ! -e "$test_root/install/AIFleet.app"
grep -Fq "$installed" "$OPEN_LOG"
expect 'Installed AI Fleet v1.0.0' 'the installer did not report the installed version'
[ "$(running_version)" = 1.0.0 ] || { echo 'ERROR: the installed app is not running' >&2; exit 1; }

# A running version without the TERM declaration gets the quit request addressed to its
# process, never TERM, and is replaced by the new version, which is started.
make_bundle new 2.0.0 handles-term
output=$(install_from new) || { printf '%s\n' "$output" >&2; echo 'ERROR: update from an old version failed' >&2; exit 1; }
grep -Eq '^-l JavaScript -e Application\([0-9]+\)\.quit\(\)$' "$OSA_LOG" \
    || { cat "$OSA_LOG" >&2; echo 'ERROR: the old version was not asked to quit by its process' >&2; exit 1; }
expect_log 'quit-on-request 1.0.0' 'the old version did not quit on the request'
expect_log 'started 2.0.0' 'the new version was not started'
[ "$(running_version)" = 2.0.0 ] || { echo 'ERROR: the new version is not running' >&2; exit 1; }

# The app's executable also runs as the MCP server of agent sessions. An update must neither
# end such a server nor take it for the app, here and in the cases below.
"$installed/Contents/MacOS/AIFleet" --fleet-mcp >/dev/null 2>&1 &
server_pid=$!
server_alive() {
    kill -0 "$server_pid" 2>/dev/null || { echo "ERROR: $1 ended an agent's MCP server" >&2; exit 1; }
}

# A running version that declares it is asked with TERM and no Apple event.
: > "$OSA_LOG"
make_bundle newer 3.0.0 handles-term
output=$(install_from newer) || { printf '%s\n' "$output" >&2; echo 'ERROR: update from a new version failed' >&2; exit 1; }
test ! -s "$OSA_LOG" || { cat "$OSA_LOG" >&2; echo 'ERROR: a version that quits on TERM got an Apple event' >&2; exit 1; }
expect_log 'quit-on-term 2.0.0' 'the running version did not quit cleanly on TERM'
[ "$(running_version)" = 3.0.0 ] || { echo 'ERROR: version 3.0.0 is not running' >&2; exit 1; }
server_alive 'an update'

# A new version that fails to start is taken out again; the previous one is put back and
# started.
make_bundle broken 4.0.0 handles-term crash
if output=$(install_from broken); then
    echo 'ERROR: the installer reported a version that never started as installed' >&2
    exit 1
fi
expect 'AI Fleet v4.0.0 did not start. The previous version (3.0.0) is back in place and running.' \
    'the installer did not say that it went back'
expect_log 'crashed 4.0.0' 'the broken version was never started'
[ "$(cat "$installed/Contents/Resources/version")" = 3.0.0 ] \
    || { echo 'ERROR: the previous version was not put back' >&2; exit 1; }
[ "$(running_version)" = 3.0.0 ] || { echo 'ERROR: the previous version was not started again' >&2; exit 1; }
[ "$(grep -c 'started 3.0.0' "$APP_LOG")" = 2 ] || { echo 'ERROR: the previous version was not restarted' >&2; exit 1; }
server_alive 'going back'

# With no app running, a server alone is not taken for a version that started.
for pid in $(stand_ins); do
    if [ "$pid" != "$server_pid" ]; then kill -KILL "$pid" 2>/dev/null || true; fi
done
if output=$(install_from broken); then
    echo 'ERROR: the installer took an MCP server for the started app' >&2
    exit 1
fi
server_alive 'a failed installation'
kill -KILL "$server_pid" 2>/dev/null || true
wait "$server_pid" 2>/dev/null || true
test -z "$(find "$test_root/install" -name '.ai-fleet-install.*')"

# A running app that does not quit stops the installation with nothing changed.
stop_stand_ins
make_bundle deaf 5.0.0 deaf
output=$(install_from deaf) || { printf '%s\n' "$output" >&2; echo 'ERROR: installing the deaf stand-in failed' >&2; exit 1; }
printf 'kept\n' > "$installed/kept"
if output=$(install_from new); then
    echo 'ERROR: installer replaced an app that was still running' >&2
    exit 1
fi
expect 'did not quit within 60 seconds. Nothing was changed; quit it and retry.' \
    'the installer did not say that the app is still running'
test -f "$installed/kept"
[ "$(running_version)" = 5.0.0 ] || { echo 'ERROR: the app that did not quit is gone' >&2; exit 1; }
test -z "$(find "$test_root/install" -name '.ai-fleet-install.*')"

# An AI Fleet with another identifier, such as the preview, is left alone.
stop_stand_ins
output=$(install_from old) || { printf '%s\n' "$output" >&2; echo 'ERROR: reinstalling failed' >&2; exit 1; }
other="$test_root/other/AI Fleet.app"
mkdir -p "$test_root/other"
cp -R "$test_root/src/old/AI Fleet.app" "$other"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.ai-fleet.other' "$other/Contents/Info.plist"
"$other/Contents/MacOS/AIFleet" >/dev/null 2>&1 &
other_pid=$!
output=$(install_from new) || { printf '%s\n' "$output" >&2; echo 'ERROR: update beside another build failed' >&2; exit 1; }
kill -0 "$other_pid" 2>/dev/null || { echo 'ERROR: the installer ended an app with another identifier' >&2; exit 1; }
kill -KILL "$other_pid"
wait "$other_pid" 2>/dev/null || true

echo 'Installer flow test passed.'
