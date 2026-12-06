#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
version="$(awk '$1 == "MARKETING_VERSION" { print $3 }' macOS/Version.xcconfig)"
if [[ ! "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ||
      "$version" != "${1:-$version}" ]]; then
    echo "macOS version $version does not match the release version ${1:-$version}." >&2
    exit 1
fi
output="$PWD/artifacts/macOS"
mkdir -p "$output"
work="$(mktemp -d "$output/.build.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

identity="${DEVELOPER_ID_APPLICATION:--}"
sign_settings=("CODE_SIGN_IDENTITY=$identity")
notary_args=()
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    if [[ "$identity" == "-" ]]; then
        echo 'Set a Developer ID Application signing identity to notarize LumaDock.' >&2
        exit 1
    fi
    notary_args=(--keychain-profile "$NOTARY_PROFILE")
    if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then notary_args+=(--keychain "$NOTARY_KEYCHAIN"); fi
fi
if [[ "$identity" == "-" ]]; then
    sign_settings+=("OTHER_CODE_SIGN_FLAGS=--options runtime")
else
    sign_settings+=("OTHER_CODE_SIGN_FLAGS=--timestamp" 'LUMADOCK_APP_ENTITLEMENTS=')
fi

# Xcode builds the widget first, extracts App Intents metadata and signs each nested product.
xcodebuild -quiet -project macOS/LumaDock.xcodeproj -scheme LumaDock -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/build" \
    'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO "${sign_settings[@]}" build

app="$work/image/LumaDock.app"
mkdir -p "$work/image"
ditto "$work/build/Build/Products/Release/LumaDock.app" "$app"
ext="$app/Contents/PlugIns/LumaDockWidgets.appex"
for bundle in "$app" "$ext"; do
    info="$bundle/Contents/Info.plist"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info")" == "$version" ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$info")" == "$version" ]]
    executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info")"
    for arch in arm64 x86_64; do
        xcrun lipo "$bundle/Contents/MacOS/$executable" -verify_arch "$arch"
    done
    codesign --verify --strict --all-architectures "$bundle"
    [[ -s "$bundle/Contents/Resources/Metadata.appintents/extract.actionsdata" ]]
done
[[ "$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPointIdentifier' "$ext/Contents/Info.plist")" == com.apple.widgetkit-extension ]]
sparkle="$app/Contents/Frameworks/Sparkle.framework"
[[ -x "$sparkle/Versions/B/Sparkle" ]]
for arch in arm64 x86_64; do
    xcrun lipo "$sparkle/Versions/B/Sparkle" -verify_arch "$arch"
done
codesign --verify --strict --deep --all-architectures "$app"

# Exercise display control, preferences and update checks with the demo backend.
sdk="$(xcrun --sdk macosx --show-sdk-path)"
host_target="$(uname -m)-apple-macos13.0"
xcrun clang -target "$host_target" -isysroot "$sdk" -O2 -c macOS/Native/DisplayBridge.c -o "$work/bridge.o"
xcrun swiftc -swift-version 5 -target "$host_target" -sdk "$sdk" -module-cache-path "$work/modules" \
    -import-objc-header macOS/Native/DisplayBridge.h macOS/Sources/{AppPreferences,BrightnessKeys,DisplayController,MonitorWidgetHost}.swift \
    macOS/Shared/MonitorWidgetSnapshot.swift \
    macOS/Tests/MacTests.swift "$work/bridge.o" -framework AppKit -framework IOKit -framework ApplicationServices \
    -framework ServiceManagement -framework Carbon -framework WidgetKit -o "$work/mac-tests"
"$work/mac-tests" "$app"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    # The updater mounts the image with hdiutil and copies the app out. Give the app its own offline ticket.
    archive="$work/LumaDock-notarization.zip"
    ditto -c -k --keepParent "$app" "$archive"
    xcrun notarytool submit "$archive" "${notary_args[@]}" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    codesign --verify --strict --deep --all-architectures "$app"
fi

ln -s /Applications "$work/image/Applications"
name="LumaDock-$version-macOS-universal.dmg"
hdiutil create -quiet -volname "LumaDock $version" -srcfolder "$work/image" -fs HFS+ -format UDZO "$work/$name"
if [[ "$identity" != "-" ]]; then
    codesign --force --timestamp --sign "$identity" "$work/$name"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        xcrun notarytool submit "$work/$name" "${notary_args[@]}" --wait
        xcrun stapler staple "$work/$name"
        xcrun stapler validate "$work/$name"
    fi
fi
hdiutil verify "$work/$name" >/dev/null
(cd "$work" && shasum -a 256 "$name" > SHA256SUMS-macOS.txt)
if [[ -e "$output/LumaDock.app" ]]; then mv "$output/LumaDock.app" "$work/previous.app"; fi
mv "$app" "$output/LumaDock.app"
mv "$work/$name" "$work/SHA256SUMS-macOS.txt" "$output/"
echo "$output/$name"
