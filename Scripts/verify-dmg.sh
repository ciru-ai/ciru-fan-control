#!/bin/bash
# Read-only package qualification. Does not register a helper or change fan mode.
set -euo pipefail
dmg=${1:?Usage: Scripts/verify-dmg.sh path/to/image.dmg}
work=$(mktemp -d "${TMPDIR:-/tmp}/ciru-fan-verify.XXXXXXXX")
cleanup() {
    if [[ -d "$work/mount/Ciru Fan Control.app" ]]; then hdiutil detach -quiet "$work/mount"; fi
    rm -rf "$work"
}
trap cleanup EXIT
mkdir "$work/mount"
hdiutil verify -quiet "$dmg"
codesign --verify --strict "$dmg"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/mount" "$dmg"
app="$work/mount/Ciru Fan Control.app"
cli="$app/Contents/MacOS/ciru-fan-ctrl"
plist="$app/Contents/Library/LaunchDaemons/ai.ciru.fancontrol.helper.plist"
codesign --verify --deep --strict "$app"
codesign --verify -R='identifier "ai.ciru.fancontrol"' "$app"
codesign --verify -R='identifier "ai.ciru.fancontrol.cli"' "$cli"
test "$(readlink "$work/mount/Applications")" = /Applications
test "$(/usr/libexec/PlistBuddy -c 'Print BundleProgram' "$plist")" = Contents/MacOS/ciru-fan-ctrl
for executable in "$app/Contents/MacOS/CiruFanControl" "$cli"; do
    lipo "$executable" -verify_arch arm64
done
"$cli" --help
"$cli" --status
if "$cli" --preset unknown > /dev/null 2>&1; then exit 1; else test "$?" = 64; fi
