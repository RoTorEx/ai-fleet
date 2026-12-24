#!/bin/sh
set -eu
bundle=${1:?Pass the bundle path}
identity=${2:--}
codesign --force --sign "$identity" "$bundle/Contents/Helpers/fleet-session-engine"
codesign --force --sign "$identity" "$bundle"
codesign --verify --deep --strict "$bundle"
