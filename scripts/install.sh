#!/usr/bin/env sh
set -eu

repository=RoTorEx/ai-fleet
install_dir="$HOME/Applications"
requested_version=latest
local_bundle=
bundle_id=dev.ai-fleet
executable=AIFleet
app_name="AI Fleet.app"
archive_limit=$((64 * 1024 * 1024))
checksum_limit=4096
expanded_limit=$((192 * 1024 * 1024))

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Install AI Fleet from GitHub Releases or a local app bundle.

Usage:
  sh ai-fleet-install.sh [--version MAJOR.MINOR.PATCH] [--install-dir PATH]
  sh ai-fleet-install.sh --system [--version MAJOR.MINOR.PATCH]
  sh ai-fleet-install.sh [--system | --install-dir PATH] --from-bundle PATH

The default destination is ~/Applications/AI Fleet.app. --system selects
/Applications and never invokes sudo; the current user must have write access.

A running AI Fleet is asked to quit, replaced and started again. If the new
version does not start, the previous one is put back and started.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version)
            [ "$#" -ge 2 ] || fail "--version requires a value"
            requested_version="$2"
            shift 2
            ;;
        --install-dir)
            [ "$#" -ge 2 ] || fail "--install-dir requires a value"
            install_dir="$2"
            shift 2
            ;;
        --system)
            install_dir=/Applications
            shift
            ;;
        --from-bundle)
            [ "$#" -ge 2 ] || fail "--from-bundle requires a value"
            local_bundle="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *) fail "unknown option: $1" ;;
    esac
done

check_bundle_paths() {
    app=$1
    for path in "$app" "$app/Contents" "$app/Contents/MacOS" "$app/Contents/Info.plist" "$app/Contents/MacOS/$executable"; do
        [ ! -L "$path" ] || fail "the app bundle redirects a required path"
    done
    [ -f "$app/Contents/Info.plist" ] && [ -f "$app/Contents/MacOS/$executable" ] \
        || fail "the archive does not contain a complete app bundle"
    plist_bytes=$(/usr/bin/stat -f %z "$app/Contents/Info.plist")
    [ "$plist_bytes" -le 65536 ] || fail "the app bundle metadata is too large"
}

if [ -n "$local_bundle" ]; then
    [ "$requested_version" = latest ] || fail "--from-bundle uses the bundle version"
    [ -d "$local_bundle" ] && [ ! -L "$local_bundle" ] || fail "the local bundle is invalid"
    source_app=$(CDPATH= cd -- "$local_bundle" && pwd -P)
    # A local bundle may be another build of AI Fleet, such as its preview, which has its own
    # identifier, executable and name. It then replaces and restarts only that build.
    [ -f "$source_app/Contents/Info.plist" ] && [ ! -L "$source_app/Contents/Info.plist" ] \
        || fail "the local bundle is invalid"
    local_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$source_app/Contents/Info.plist" 2>/dev/null) \
        || fail "could not read the local bundle identifier"
    case "$local_id" in
        dev.ai-fleet) ;;
        dev.ai-fleet.*)
            bundle_id=$local_id
            executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$source_app/Contents/Info.plist" 2>/dev/null) \
                || fail "could not read the local bundle executable"
            app_name=$(basename "$source_app")
            printf '%s\n' "$executable" | grep -Eq '^[A-Za-z0-9_-]+$' || fail "the local bundle executable is invalid"
            case "$app_name" in *.app) ;; *) fail "the local bundle is invalid" ;; esac
            ;;
        *) fail "the local bundle is not AI Fleet" ;;
    esac
    check_bundle_paths "$source_app"
    version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$source_app/Contents/Info.plist") \
        || fail "could not read the local bundle version"
    tag="v$version"
else
    case "$(uname -m)" in
        arm64) architecture=aarch64 ;;
        x86_64)
            [ "$requested_version" != latest ] || fail "New releases require Apple Silicon; use --version for a historical Intel release."
            architecture=x86_64 ;;
        *) fail "unsupported Mac architecture: $(uname -m)" ;;
    esac

    if [ "$requested_version" = latest ]; then
        release_url=$(curl -q -fsSL --proto '=https' --proto-redir '=https' --max-time 20 \
            -o /dev/null -w '%{url_effective}' "https://github.com/$repository/releases/latest") \
            || fail "could not resolve the latest GitHub Release"
        tag=${release_url##*/}
        version=${tag#v}
        [ "$release_url" = "https://github.com/$repository/releases/tag/$tag" ] \
            || fail "GitHub returned an unexpected release URL"
    else
        version=$requested_version
        tag="v$version"
    fi
fi

printf '%s\n' "$version" \
    | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' \
    || fail "release version must be MAJOR.MINOR.PATCH"
[ "$tag" = "v$version" ] || fail "GitHub returned an invalid release tag"

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/ai-fleet-install.XXXXXX")
stage_dir=
backup_app=
legacy_backup_app=
destination="$install_dir/$app_name"
legacy_destination="$install_dir/AIFleet.app"

cleanup() {
    rm -rf "$work_dir"
    [ -n "$stage_dir" ] || return 0
    if [ -e "$backup_app" ]; then
        if [ ! -e "$destination" ]; then mv "$backup_app" "$destination" || true; fi
        if [ -e "$backup_app" ]; then
            echo "Previous app saved at $backup_app" >&2
            return 0
        fi
    fi
    if [ -e "$legacy_backup_app" ]; then
        if [ ! -e "$destination" ] && [ ! -e "$legacy_destination" ]; then
            mv "$legacy_backup_app" "$legacy_destination" || true
        fi
        if [ -e "$legacy_backup_app" ]; then
            echo "Previous app saved at $legacy_backup_app" >&2
            return 0
        fi
    fi
    rm -rf "$stage_dir"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

download_asset() (
    asset=$1
    limit=$2
    source_url="$download_base/$asset"
    output="$work_dir/$asset"
    ulimit -f "$(((limit + 511) / 512))"
    final_url=$(curl -q -fsSL --proto '=https' --proto-redir '=https' --retry 3 \
        --connect-timeout 15 --max-time 60 --max-filesize "$limit" \
        -o "$output" -w '%{url_effective}' "$source_url") || exit 1
    case "$final_url" in
        "$source_url"|https://release-assets.githubusercontent.com/*|https://objects.githubusercontent.com/*) ;;
        *) exit 1 ;;
    esac
    size=$(/usr/bin/stat -f %z "$output")
    [ "$size" -gt 0 ] && [ "$size" -le "$limit" ]
)

if [ -z "$local_bundle" ]; then
    archive="AIFleet-$tag-macos-$architecture.zip"
    download_base="https://github.com/$repository/releases/download/$tag"
    echo "Downloading AI Fleet $tag for ${architecture}…"
    download_asset "$archive.sha256" "$checksum_limit" || fail "could not download the release checksum"
    checksum=$(awk 'NR == 1 {print $1; exit}' "$work_dir/$archive.sha256")
    printf '%s\n' "$checksum" | grep -Eq '^[0-9a-fA-F]{64}$' || fail "release checksum is invalid"
    download_asset "$archive" "$archive_limit" || fail "No downloadable $architecture archive for $tag"
    actual_checksum=$(shasum -a 256 "$work_dir/$archive" | awk 'NR == 1 {print $1; exit}')
    [ "$actual_checksum" = "$(printf '%s' "$checksum" | tr '[:upper:]' '[:lower:]')" ] \
        || fail "release checksum verification failed"
    zip_summary=$(LC_ALL=C /usr/bin/zipinfo -t "$work_dir/$archive") || fail "the release archive is invalid"
    printf '%s\n' "$zip_summary" | awk -v limit="$expanded_limit" '
        $1 ~ /^[0-9]+$/ && $1 >= 1 && $1 <= 4096 && ($2 == "file," || $2 == "files,") &&
        $3 ~ /^[0-9]+$/ && $3 >= 1 && $3 <= limit && $4 == "bytes" && $5 == "uncompressed," { ok = 1 }
        END { exit !ok }
    ' || fail "the release archive exceeds its extraction limits"

    mkdir -p "$work_dir/extracted"
    /usr/bin/tar -x --no-same-owner --mac-metadata -f "$work_dir/$archive" -C "$work_dir/extracted"
    if [ -d "$work_dir/extracted/AI Fleet.app" ]; then
        source_app="$work_dir/extracted/AI Fleet.app"
    else
        source_app="$work_dir/extracted/AIFleet.app"
    fi
fi
source_plist="$source_app/Contents/Info.plist"
check_bundle_paths "$source_app"
[ -x "$source_app/Contents/MacOS/$executable" ] || fail "release does not contain AI Fleet.app"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$source_plist")" = "$bundle_id" ] \
    || fail "release bundle identifier is invalid"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$source_plist")" = "$version" ] \
    || fail "release bundle version is invalid"
codesign --verify --deep --strict "$source_app" \
    || fail "release code signature verification failed"

mkdir -p "$install_dir"
[ -w "$install_dir" ] || fail "install directory is not writable: $install_dir"
stage_dir=$(mktemp -d "$install_dir/.ai-fleet-install.XXXXXX")
stage_app="$stage_dir/new.app"
backup_app="$stage_dir/previous.app"
legacy_backup_app="$stage_dir/legacy.app"
ditto "$source_app" "$stage_app"

plist_value() {
    /usr/libexec/PlistBuddy -c "Print :$1" "$2/Contents/Info.plist" 2>/dev/null
}

# The bundle a process runs from, when that process is the AI Fleet app with this identifier.
# The same executable also runs as the `ai-fleet` command and as the MCP server of agent
# sessions (`--fleet-cli`, `--fleet-mcp`, ...). Those are not the app: an update leaves them alone.
fleet_bundle_of() {
    process_path=$(ps -o comm= -p "$1" 2>/dev/null) || return 1
    case "$process_path" in
        */Contents/MacOS/"$executable") ;;
        *) return 1 ;;
    esac
    case "$(ps -o args= -p "$1" 2>/dev/null)" in
        *" --fleet-"*) return 1 ;;
    esac
    process_bundle=${process_path%/Contents/MacOS/"$executable"}
    [ "$(plist_value CFBundleIdentifier "$process_bundle")" = "$bundle_id" ] || return 1
    printf '%s\n' "$process_bundle"
}

# Every running AI Fleet with this identifier, wherever it was started from.
running_fleets() {
    for candidate in $(pgrep -x "$executable" 2>/dev/null || true); do
        if fleet_bundle_of "$candidate" >/dev/null; then printf '%s\n' "$candidate"; fi
    done
}

# The process that runs from one bundle, if any.
fleet_running_from() {
    for candidate in $(running_fleets); do
        if [ "$(fleet_bundle_of "$candidate")" -ef "$1" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

# Asks one running AI Fleet to quit the way its own Quit command does.
ask_to_quit() {
    quit_bundle=$(fleet_bundle_of "$1") || return 0
    if [ "$(plist_value AIFleetQuitsOnTERM "$quit_bundle")" = true ]; then
        kill -TERM "$1" 2>/dev/null || true
    else
        # Versions before 2.3.0 quit only on the system's quit request. It is addressed to the
        # process: a request addressed to the app's identifier can land at the helper inside the
        # bundle, which never answers. The app ends before it answers, so only its exit counts.
        osascript -l JavaScript -e "Application($1).quit()" >/dev/null 2>"$work_dir/quit-error.$1" &
    fi
}

# Starts the app in one bundle and waits until it has stayed up for five seconds. An app that
# ends again, or that has not appeared after ten seconds, did not start.
start_and_check() {
    open "$1" 2>/dev/null || return 1
    started=
    steady=0
    attempt=0
    while [ "$attempt" -lt 15 ]; do
        sleep 1
        attempt=$((attempt + 1))
        if now_running=$(fleet_running_from "$1"); then
            if [ "$now_running" = "$started" ]; then steady=$((steady + 1)); else started=$now_running; steady=1; fi
            if [ "$steady" -ge 5 ]; then return 0; fi
        elif [ -n "$started" ] || [ "$attempt" -ge 10 ]; then
            return 1
        fi
    done
    return 1
}

quit_wait=60
to_quit=$(running_fleets)
for pid in $to_quit; do ask_to_quit "$pid"; done
attempt=0
while [ -n "$(running_fleets)" ] && [ "$attempt" -lt "$quit_wait" ]; do
    sleep 1
    attempt=$((attempt + 1))
done
for pid in $(running_fleets); do
    if [ -s "$work_dir/quit-error.$pid" ]; then
        printf 'The request to quit AI Fleet failed: %s\n' "$(cat "$work_dir/quit-error.$pid")" >&2
    fi
    fail "AI Fleet (process $pid) did not quit within $quit_wait seconds. Nothing was changed; quit it and retry."
done

previous_version=
if [ -e "$destination" ]; then
    previous_version=$(plist_value CFBundleShortVersionString "$destination" || true)
    mv "$destination" "$backup_app"
fi
if [ -e "$legacy_destination" ]; then
    mv "$legacy_destination" "$legacy_backup_app"
fi
if ! mv "$stage_app" "$destination"; then
    [ ! -e "$backup_app" ] || mv "$backup_app" "$destination"
    [ ! -e "$legacy_backup_app" ] || mv "$legacy_backup_app" "$legacy_destination"
    fail "could not install AI Fleet"
fi

if start_and_check "$destination" \
    && [ "$(plist_value CFBundleShortVersionString "$destination")" = "$version" ]; then
    rm -rf "$backup_app" "$legacy_backup_app"
    echo "Installed AI Fleet $tag at $destination; it is running as process $(fleet_running_from "$destination")."
    exit 0
fi

# The new version did not start: put the previous one back and start it again.
for pid in $(running_fleets); do
    if [ "$(fleet_bundle_of "$pid")" -ef "$destination" ]; then kill -KILL "$pid" 2>/dev/null || true; fi
done
mv "$destination" "$stage_dir/failed.app"
restored=
if [ -e "$backup_app" ]; then
    mv "$backup_app" "$destination"
    restored=$destination
elif [ -e "$legacy_backup_app" ]; then
    mv "$legacy_backup_app" "$legacy_destination"
    restored=$legacy_destination
fi
rm -rf "$stage_dir/failed.app"
if [ -z "$restored" ]; then
    fail "AI Fleet $tag did not start and was removed again. No earlier version was installed."
fi
if [ "$restored" = "$destination" ] && start_and_check "$restored"; then
    fail "AI Fleet $tag did not start. The previous version${previous_version:+ ($previous_version)} is back in place and running."
fi
open "$restored" 2>/dev/null || true
fail "AI Fleet $tag did not start. The previous version${previous_version:+ ($previous_version)} is back in place; check that it is running."
