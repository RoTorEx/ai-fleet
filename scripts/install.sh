#!/usr/bin/env sh
set -eu

repository=RoTorEx/ai-fleet
install_dir="$HOME/Applications"
requested_version=latest
local_bundle=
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
    for path in "$app" "$app/Contents" "$app/Contents/MacOS" "$app/Contents/Info.plist" "$app/Contents/MacOS/AIFleet"; do
        [ ! -L "$path" ] || fail "the app bundle redirects a required path"
    done
    [ -f "$app/Contents/Info.plist" ] && [ -f "$app/Contents/MacOS/AIFleet" ] \
        || fail "the archive does not contain a complete app bundle"
    plist_bytes=$(/usr/bin/stat -f %z "$app/Contents/Info.plist")
    [ "$plist_bytes" -le 65536 ] || fail "the app bundle metadata is too large"
}

if [ -n "$local_bundle" ]; then
    [ "$requested_version" = latest ] || fail "--from-bundle uses the bundle version"
    [ -d "$local_bundle" ] && [ ! -L "$local_bundle" ] || fail "the local bundle is invalid"
    source_app=$(CDPATH= cd -- "$local_bundle" && pwd -P)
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
destination="$install_dir/AI Fleet.app"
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
[ -x "$source_app/Contents/MacOS/AIFleet" ] || fail "release does not contain AI Fleet.app"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$source_plist")" = "dev.ai-fleet" ] \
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

if pgrep -x AIFleet >/dev/null 2>&1; then
    # The reason a quit request fails (no permission to control the app, no answer) is kept for the error below.
    quit_error=$(osascript -e 'with timeout of 5 seconds' -e 'tell application id "dev.ai-fleet" to quit' -e 'end timeout' 2>&1 >/dev/null) || true
    attempt=0
    while pgrep -x AIFleet >/dev/null 2>&1 && [ "$attempt" -lt 60 ]; do
        sleep 1
        attempt=$((attempt + 1))
    done
fi
if pgrep -x AIFleet >/dev/null 2>&1; then
    [ -z "${quit_error:-}" ] || printf 'The request to quit AI Fleet failed: %s\n' "$quit_error" >&2
    fail "quit the running AI Fleet app and retry"
fi

if [ -e "$destination" ]; then
    mv "$destination" "$backup_app"
fi
if [ -e "$legacy_destination" ]; then
    mv "$legacy_destination" "$legacy_backup_app"
fi
if mv "$stage_app" "$destination"; then
    rm -rf "$backup_app" "$legacy_backup_app"
else
    [ ! -e "$backup_app" ] || mv "$backup_app" "$destination"
    [ ! -e "$legacy_backup_app" ] || mv "$legacy_backup_app" "$legacy_destination"
    fail "could not install AI Fleet"
fi

open "$destination"
echo "Installed AI Fleet $tag at $destination"
