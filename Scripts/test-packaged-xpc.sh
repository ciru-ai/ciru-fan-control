#!/bin/bash
# On a disposable CI Mac, exercise the production Mach services with the
# packaged clients. Hardware control stays disabled by the product's model gate.
set -euo pipefail
[[ ${RUNNER_ENVIRONMENT:-} == github-hosted && ${RUNNER_OS:-} == macOS ]] || {
    echo "This system launchd integration test runs on a disposable macOS GitHub runner." >&2
    exit 1
}
case "$(sysctl -n machdep.cpu.brand_string)" in *M5*) exit 1 ;; esac
dmg=${1:?Pass the built disk image}
work=$(mktemp -d)
label=ai.ciru.fancontrol.helper
app="/Applications/Ciru Fan Control.app"
plist="$work/$label.plist"
system_plist="/Library/LaunchDaemons/$label.plist"
test ! -e "$app" && test ! -e "$system_plist"
if sudo launchctl print "system/$label" >/dev/null 2>&1; then exit 1; fi
mkdir "$work/mount"
installed=0
cleanup() {
    if [[ $installed == 1 ]]; then
        sudo launchctl bootout "system/$label" 2>/dev/null || true
        sudo rm -f "$system_plist"
        sudo rm -rf "$app"
    fi
    if [[ -d "$work/mount/Ciru Fan Control.app" ]]; then hdiutil detach -quiet "$work/mount"; fi
    rm -rf "$work"
}
trap cleanup EXIT
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/mount" "$dmg"
sudo ditto "$work/mount/Ciru Fan Control.app" "$app"
installed=1
cli="$app/Contents/MacOS/ciru-fan-ctrl"
cp "$app/Contents/Library/LaunchDaemons/$label.plist" "$plist"
# For bare launchctl, resolve the BundleProgram just as Service Management
# would during registration. Actual SMAppService approval is a GUI hardware test.
/usr/libexec/PlistBuddy -c 'Delete BundleProgram' "$plist"
/usr/libexec/PlistBuddy -c "Add Program string $cli" "$plist"
sudo install -o root -g wheel -m 644 "$plist" "$system_plist"
sudo launchctl bootstrap system "$system_plist"
output=$("$cli" --status)
echo "$output"
grep -Fq 'Telemetry source: signed helper' <<< "$output"
grep -Fq 'Built for Apple M5 Mac Studio.' <<< "$output"
if "$cli" --preset max >"$work/error" 2>&1; then exit 1; fi
grep -Fq 'Built for Apple M5 Mac Studio.' "$work/error"
"$cli" --auto | grep -Fq 'Built for Apple M5 Mac Studio.'
# The listener must authenticate the caller even if the caller opts out of
# checking the server. Exercise both identifiers with a foreign signature.
swiftc Sources/FanWire/Models.swift Tests/PackagedXPC/main.swift -o "$work/probe"
for role in menu cli; do
    if [[ "$role" == menu ]]; then
        identifier=ai.ciru.fancontrol
        endpoint="$label"
    else
        identifier=ai.ciru.fancontrol.cli
        endpoint="$label.cli"
    fi
    codesign --force --sign - --identifier "$identifier" "$work/probe"
    "$work/probe" "$endpoint"
done
sudo launchctl kill SIGTERM "system/$label"
