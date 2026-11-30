#!/bin/bash
# On a disposable CI Mac, exercise the production Mach services with the
# packaged clients. Hardware control stays disabled by the product's model gate.
set -euo pipefail
[[ ${RUNNER_ENVIRONMENT:-} == github-hosted && ${RUNNER_OS:-} == macOS ]] || {
    echo "This system launchd integration test runs on a disposable macOS GitHub runner." >&2
    exit 1
}
case "$(sysctl -n machdep.cpu.brand_string)" in *M5*) exit 1 ;; esac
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
trap 'echo "Packaged XPC check failed at line $LINENO" >&2; if [[ -f "$work/helper.stderr" ]]; then tail -20 "$work/helper.stderr" >&2; fi' ERR
# A disposable signer exercises authenticated peers without installing a trust
# anchor or requiring a human keychain unlock on the CI runner.
umask 077
/usr/bin/openssl req -new -x509 -newkey rsa:3072 -sha256 -days 1 -nodes \
    -keyout "$work/fixture.key" -out "$work/fixture.pem" -config Tests/PackagedXPC/fixture.cnf >/dev/null 2>&1
/usr/bin/openssl pkcs8 -topk8 -nocrypt -in "$work/fixture.key" -out "$work/private.pem"
umask 022
package=apple-codesign-0.29.0-aarch64-apple-darwin
curl --fail --silent --show-error --location --retry 3 \
    "https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign%2F0.29.0/$package.tar.gz" \
    -o "$work/signer.tar.gz"
echo "d1a532150adaf90048260d76359261aa716abafc45c53c5dc18845029184334a  $work/signer.tar.gz" | shasum -a 256 -c -
tar -xzf "$work/signer.tar.gz" -C "$work" "$package/rcodesign"
signer="$work/$package/rcodesign"
identity=(--pem-source "$work/private.pem" --pem-source "$work/fixture.pem" --timestamp-url none)
dmg=(dist/*.dmg)
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/mount" "${dmg[0]}"
stage="$work/signed/Ciru Fan Control.app"
mkdir -p "$work/signed"
ditto "$work/mount/Ciru Fan Control.app" "$stage"
"$signer" sign "${identity[@]}" --code-signature-flags runtime \
    --code-signature-flags Contents/MacOS/ciru-fan-ctrl:runtime \
    --binary-identifier Contents/MacOS/ciru-fan-ctrl:ai.ciru.fancontrol.cli "$stage"
codesign --verify --deep --strict "$stage"
codesign --verify -R='identifier "ai.ciru.fancontrol.cli"' "$stage/Contents/MacOS/ciru-fan-ctrl"
sudo ditto "$stage" "$app"
installed=1
cli="$app/Contents/MacOS/ciru-fan-ctrl"
cp "$app/Contents/Library/LaunchDaemons/$label.plist" "$plist"
# For bare launchctl, resolve the BundleProgram just as Service Management
# would during registration. Actual SMAppService approval is a GUI hardware test.
/usr/libexec/PlistBuddy -c 'Delete BundleProgram' "$plist"
/usr/libexec/PlistBuddy -c "Add Program string $cli" "$plist"
/usr/libexec/PlistBuddy -c "Add StandardErrorPath string $work/helper.stderr" "$plist"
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
