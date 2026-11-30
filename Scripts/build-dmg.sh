#!/bin/bash
# Build on an Apple silicon Mac with Xcode. Output is placed in dist/.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:---local}
case "$mode" in
    --release) : "${SIGN_IDENTITY:?Set SIGN_IDENTITY to a Developer ID Application identity}" "${NOTARY_PROFILE:?Set NOTARY_PROFILE to a notarytool keychain profile}" ;;
    --local) ;;
    *) echo "Usage: Scripts/build-dmg.sh [--local|--release]" >&2; exit 64 ;;
esac

version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Packaging/Info.plist)
work=$(mktemp -d "${TMPDIR:-/tmp}/ciru-fan-build.XXXXXXXX")
keychain=""
cleanup() {
    if [[ -n "$keychain" ]]; then security delete-keychain "$keychain" >/dev/null 2>&1 || true; fi
    rm -rf "$work"
}
trap cleanup EXIT

swift build -c release --arch arm64
bin=$(swift build -c release --arch arm64 --show-bin-path)
stage="$work/image"
app="$stage/Ciru Fan Control.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Library/LaunchDaemons" "$app/Contents/Resources" "$work/FanControl.iconset" dist
install -m 755 "$bin/CiruFanControl" "$bin/ciru-fan-ctrl" "$app/Contents/MacOS/"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
install -m 644 Packaging/ai.ciru.fancontrol.helper.plist "$app/Contents/Library/LaunchDaemons/"
install -m 644 LICENSE "$app/Contents/Resources/LICENSE.txt"
plutil -lint "$app/Contents/Info.plist" "$app/Contents/Library/LaunchDaemons/ai.ciru.fancontrol.helper.plist"
swift Packaging/Icon.swift "$work/FanControl.iconset"
iconutil -c icns -o "$app/Contents/Resources/FanControl.icns" "$work/FanControl.iconset"
ln -s /Applications "$stage/Applications"

opts=(--options runtime --timestamp=none)
suffix="-preview"
if [[ "$mode" == --release ]]; then
    opts=(--options runtime --timestamp)
    suffix=""
    /usr/libexec/PlistBuddy -c "Set CiruDistributionChannel release" "$app/Contents/Info.plist"
elif [[ -z "${SIGN_IDENTITY:-}" ]]; then
    # A unique disposable signer lets a local build authenticate its own XPC peers.
    # Trust stores and keychain search lists are never modified.
    umask 077
    pass=$(/usr/bin/openssl rand -hex 24)
    keychain="$work/build.keychain-db"
    security create-keychain -p "$pass" "$keychain"
    security unlock-keychain -p "$pass" "$keychain"
    /usr/bin/openssl req -new -x509 -newkey rsa:3072 -sha256 -days 365 -nodes -keyout "$work/local.key" -out "$work/local.pem" -config Packaging/local-signing.cnf >/dev/null 2>&1
    /usr/bin/openssl pkcs12 -export -out "$work/local.p12" -inkey "$work/local.key" -in "$work/local.pem" -passout "pass:$pass"
    security import "$work/local.p12" -k "$keychain" -P "$pass" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$pass" "$keychain" >/dev/null
    SIGN_IDENTITY=$(/usr/bin/openssl x509 -in "$work/local.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')
    opts+=(--keychain "$keychain")
    umask 022
fi
codesign --force --sign "$SIGN_IDENTITY" "${opts[@]}" --identifier ai.ciru.fancontrol.cli "$app/Contents/MacOS/ciru-fan-ctrl"
codesign --force --sign "$SIGN_IDENTITY" "${opts[@]}" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
if [[ "$mode" == --release ]]; then
    codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
    ditto -c -k --keepParent "$app" "$work/app.zip"
    xcrun notarytool submit "$work/app.zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose=2 "$app"
fi
name="Ciru-Fan-Control-$version-arm64$suffix.dmg"
dmg="$work/$name"
hdiutil create -quiet -format UDZO -volname "Ciru Fan Control" -srcfolder "$stage" "$dmg"
codesign --force --sign "$SIGN_IDENTITY" "${opts[@]}" "$dmg"
hdiutil verify -quiet "$dmg"
if [[ "$mode" == --release ]]; then
    xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
fi
install -m 644 "$dmg" "dist/$name"
(cd dist && shasum -a 256 "$name" > "$name.sha256")
echo "Created dist/$name"
