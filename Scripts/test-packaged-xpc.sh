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
    if [[ -n "${fingerprint:-}" ]]; then
        sudo security remove-trusted-cert -d "$work/fixture.pem" >/dev/null 2>&1 || true
        sudo security delete-certificate -Z "$fingerprint" /Library/Keychains/System.keychain >/dev/null 2>&1 || true
    fi
    if [[ -n "${keychain:-}" ]]; then security delete-keychain "$keychain" >/dev/null 2>&1 || true; fi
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
# Managed IPC requires a certificate. This test identity is trusted only for
# code signing on this disposable runner. Product builds do not change trust.
chmod 700 "$work"
keychain="$work/fixture.keychain-db"
pass=$(/usr/bin/openssl rand -hex 24)
security create-keychain -p "$pass" "$keychain"
security unlock-keychain -p "$pass" "$keychain"
/usr/bin/openssl req -new -x509 -newkey rsa:3072 -sha256 -days 1 -nodes \
    -keyout "$work/fixture.key" -out "$work/fixture.pem" -config Tests/PackagedXPC/fixture.cnf >/dev/null 2>&1
/usr/bin/openssl pkcs12 -export -out "$work/fixture.p12" -inkey "$work/fixture.key" -in "$work/fixture.pem" -passout "pass:$pass"
security import "$work/fixture.p12" -f pkcs12 -k "$keychain" -P "$pass" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -k "$pass" "$keychain" >/dev/null
fingerprint=$(/usr/bin/openssl x509 -in "$work/fixture.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')
sudo security add-trusted-cert -d -r trustRoot -p codeSign -k /Library/Keychains/System.keychain "$work/fixture.pem"
security find-identity -v -p codesigning "$keychain" | grep -q "$fingerprint"
SIGN_IDENTITY="$fingerprint" SIGN_KEYCHAIN="$keychain" Scripts/build-dmg.sh --local
dmg=(dist/*.dmg)
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/mount" "${dmg[0]}"
sudo ditto "$work/mount/Ciru Fan Control.app" "$app"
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
