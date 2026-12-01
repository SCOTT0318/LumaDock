#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Full Xcode includes the Intel back-deployment libraries on Apple Silicon hosts.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
version="$(cat macOS/VERSION)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
output="$PWD/artifacts/macOS"
mkdir -p "$output"
work="$(mktemp -d "${TMPDIR:-/tmp}/lumadock-build.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
sdk="$(xcrun --sdk macosx --show-sdk-path)"
app="$work/image/LumaDock.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$work/LumaDock.iconset"
sed "s/VERSION_PLACEHOLDER/$version/g" macOS/Info.plist > "$contents/Info.plist"
plutil -lint "$contents/Info.plist"

# Render each Finder representation from the original Windows application artwork.
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=""
        if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
        pixels=$((size * scale))
        sips -s format png -z "$pixels" "$pixels" assets/MonitorControl.png --out "$work/LumaDock.iconset/icon_${size}x${size}${suffix}.png" >/dev/null
    done
done
iconutil -c icns "$work/LumaDock.iconset" -o "$contents/Resources/LumaDock.icns"

bridge=macOS/Native/DisplayBridge.h
frameworks=(-framework AppKit -framework Carbon -framework IOKit -framework ApplicationServices -framework ServiceManagement)
sources=(macOS/Sources/*.swift)
for arch in arm64 x86_64; do
    target="$arch-apple-macos13.0"
    xcrun clang -target "$target" -isysroot "$sdk" -Wall -Wextra -O2 -c macOS/Native/DisplayBridge.c -o "$work/$arch.o"
    xcrun swiftc -swift-version 5 -O -target "$target" -sdk "$sdk" -module-cache-path "$work/modules" \
        -import-objc-header "$bridge" "${sources[@]}" "$work/$arch.o" "${frameworks[@]}" -o "$work/LumaDock-$arch"
done
xcrun lipo -create "$work/LumaDock-arm64" "$work/LumaDock-x86_64" -output "$contents/MacOS/LumaDock"
for arch in arm64 x86_64; do
    xcrun lipo "$contents/MacOS/LumaDock" -verify_arch "$arch"
done

# Each build exercises the same app settings, demo display controller and update validation used by the bundle.
arch="$(uname -m)"
xcrun swiftc -swift-version 5 -target "$arch-apple-macos13.0" -sdk "$sdk" -module-cache-path "$work/modules" \
    -import-objc-header "$bridge" macOS/Sources/{AppPreferences,DisplayController,ReleaseUpdater}.swift \
    macOS/Tests/MacTests.swift "$work/$arch.o" "${frameworks[@]}" -o "$work/mac-tests"
"$work/mac-tests"

identity="${DEVELOPER_ID_APPLICATION:--}"
sign=(--force --options runtime --sign "$identity")
if [[ "$identity" != "-" ]]; then sign+=(--timestamp); fi
codesign "${sign[@]}" "$app"
codesign --verify --strict --all-architectures "$app"
ln -s /Applications "$work/image/Applications"
name="LumaDock-$version-macOS-universal.dmg"
hdiutil create -quiet -volname "LumaDock $version" -srcfolder "$work/image" -fs HFS+ -format UDZO "$work/$name"
if [[ "$identity" != "-" ]]; then
    codesign "${sign[@]}" "$work/$name"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        xcrun notarytool submit "$work/$name" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$work/$name"
        xcrun stapler validate "$work/$name"
    fi
fi
hdiutil verify "$work/$name" >/dev/null
mv "$work/$name" "$output/$name"
(cd "$output" && shasum -a 256 "$name" > SHA256SUMS-macOS.txt)
echo "$output/$name"
