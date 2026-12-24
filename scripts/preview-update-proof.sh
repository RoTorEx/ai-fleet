#!/usr/bin/env sh
# Proves the installer's update on the preview build, in a folder of its own.
#
# Everything here has the preview's identity (dev.ai-fleet.preview, AIFleetPreview), so the
# installer can neither see nor signal an installed AI Fleet. The preview shows nothing in this
# trial and keeps its notes in a home folder beside the installed copy.
set -eu

repo_root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
built="${FLEET_PREVIEW_DIR:-$HOME/construction_side/$(basename "$repo_root").noindex/preview}/AI Fleet Preview.app"
[ -d "$built" ] || { echo "Build the preview first: sh scripts/preview.sh --no-open" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/ai-fleet-update-proof.XXXXXX")
work=$(CDPATH= cd -- "$work" && pwd -P)
apps="$work/Apps"
installed="$apps/AI Fleet Preview.app"
notes="$apps/home/update-trial"
agent=

running() {
    for pid in $(pgrep -x AIFleetPreview || true); do
        case "$(ps -o comm= -p "$pid")" in "$apps"/*) printf '%s\n' "$pid"; return 0 ;; esac
    done
    return 1
}
running_version() {
    if running >/dev/null; then /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$installed/Contents/Info.plist"; else echo none; fi
}
finish() {
    if pid=$(running); then kill -TERM "$pid" 2>/dev/null || true; sleep 3; fi
    if pid=$(running); then kill -KILL "$pid" 2>/dev/null || true; fi
    [ -z "$agent" ] || kill "$agent" 2>/dev/null || true
    rm -rf "$work"
}
trap finish EXIT HUP INT TERM
fail() { echo "FAILED: $*" >&2; [ ! -f "$notes/log.txt" ] || cat "$notes/log.txt" >&2; exit 1; }
noted() { grep -Fq "$1" "$notes/log.txt" || fail "the preview's notes lack: $1"; }

swiftc -O "$repo_root/scripts/preview-helper.swift" -o "$work/preview-helper" 2>/dev/null

# variant NAME VERSION [KEY...]: a copy of the built preview with its own version and behaviour.
variant() {
    copy="$work/src/$1/AI Fleet Preview.app"
    version=$2
    shift 2
    mkdir -p "$(dirname "$copy")"
    cp -R "$built" "$copy"
    plist="$copy/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" -c "Set :CFBundleVersion $version" \
        -c 'Add :PreviewUpdateTrial bool true' -c 'Delete :AIFleetQuitsOnTERM' "$plist"
    for key in "$@"; do
        if [ "$key" = helper ]; then cp "$work/preview-helper" "$copy/Contents/MacOS/preview-helper"
        else /usr/libexec/PlistBuddy -c "Add :$key bool true" "$plist"; fi
    done
    codesign --force --deep --sign - "$copy" >/dev/null 2>&1
}
install() {
    sh "$repo_root/scripts/install.sh" --install-dir "$apps" --from-bundle "$work/src/$1/AI Fleet Preview.app" 2>&1
}

# "old" stands for 2.2.1: no clean quit on TERM, and a helper inside its bundle.
variant old 2.2.1 helper
variant new 2.3.0 AIFleetQuitsOnTERM
variant newer 2.3.1 AIFleetQuitsOnTERM
variant broken 2.3.2 AIFleetQuitsOnTERM PreviewFailsAtStart

echo "== Start: install the old version"
install old | tail -1
old_pid=$(running) || fail "the old version is not running"
sleep 3
sleep 900 &
agent=$!
echo "A stand-in agent runs as process $agent."

echo "== The cause: a quit request addressed to the app's identifier"
echo "Applications macOS lists with the preview's identifier: $(lsappinfo list | grep -c 'bundleID="dev.ai-fleet.preview"')"
by_identifier=$(osascript -e 'with timeout of 5 seconds' -e 'tell application id "dev.ai-fleet.preview" to quit' -e 'end timeout' 2>&1) || true
echo "Answer: ${by_identifier:-none}"
if [ "$(running || true)" = "$old_pid" ]; then echo "The old version is still running as process $old_pid."
else echo "NOTE: the request by identifier got through this time."; fi

echo "== Proof 1: old to new"
[ "$(running || true)" = "$old_pid" ] || { install old | tail -1; old_pid=$(running); sleep 3; }
install new | tail -2 || fail "the update from the old version failed"
[ "$(running_version)" = 2.3.0 ] || fail "2.3.0 is not running"
noted "quit finished 2.2.1: renewal saved"
noted 'renewal "saved by 2.2.1"'
noted "started 2.3.0"
kill -0 "$agent" 2>/dev/null || fail "the stand-in agent ended"
kill -0 "$old_pid" 2>/dev/null && fail "the old process is still there"
echo "2.3.0 runs as process $(running); the old version saved its renewal before it ended; the agent still runs."

echo "== Proof 1b: new to newer, asked with TERM only"
install newer | tail -2 || fail "the update from the new version failed"
[ "$(running_version)" = 2.3.1 ] || fail "2.3.1 is not running"
noted "TERM received by 2.3.0"
noted "quit finished 2.3.0: renewal saved"
echo "2.3.1 runs as process $(running)."

echo "== Proof 2: a new version that fails to start"
good_pid=$(running)
if output=$(install broken); then fail "the installer reported a version that never started as installed"; fi
printf '%s\n' "$output" | tail -1
printf '%s\n' "$output" | grep -Fq 'did not start. The previous version (2.3.1) is back in place and running.' \
    || fail "the installer did not report that it went back"
noted "failed at start 2.3.2"
[ "$(running_version)" = 2.3.1 ] || fail "2.3.1 was not put back and started"
[ "$(running)" != "$good_pid" ] || fail "2.3.1 was never asked to quit"
kill -0 "$agent" 2>/dev/null || fail "the stand-in agent ended"
test -z "$(find "$apps" -name '.ai-fleet-install.*')" || fail "the installer left its working folder"
echo "2.3.1 is back and runs as process $(running); the agent still runs."

echo "== The preview's own notes"
cat "$notes/log.txt"
echo "Launch counter kept across all versions: $(cat "$notes/launches.txt")"
echo "UPDATE PROOF PASSED"
