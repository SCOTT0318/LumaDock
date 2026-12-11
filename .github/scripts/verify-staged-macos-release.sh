#!/bin/bash
set -euo pipefail

fail() {
    echo "$1" >&2
    exit 1
}

[[ "$#" == 2 ]] || fail 'Usage: verify-staged-macos-release.sh <input-dmg> <expected-sha256>'
input="$1"
if [[ "$input" != /* ]]; then input="$PWD/$input"; fi
expected_sha256="$2"
cd "$(dirname "$0")/../.."

version="$(awk '$1 == "MARKETING_VERSION" { print $3 }' macOS/Version.xcconfig)"
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ &&
    "$version" == "${RELEASE_VERSION:-$version}" ]] || fail 'The staged release version does not match macOS/Version.xcconfig.'
name="LumaDock-$version-macOS-universal.dmg"
[[ -f "$input" && ! -L "$input" && "${input##*/}" == "$name" ]] || fail "Expected a regular disk image named $name."
[[ "$expected_sha256" =~ ^[0-9a-f]{64}$ ]] || fail 'Expected one lowercase SHA-256 archive digest.'
pin="$(tr '[:upper:]' '[:lower:]' < macOS/ReleaseSigning.sha256)"
[[ "$pin" =~ ^[0-9a-f]{64}$ ]] || fail 'macOS/ReleaseSigning.sha256 must contain one certificate SHA-256 fingerprint.'
size="$(/usr/bin/stat -f '%z' "$input")"
(( size > 0 && size <= 200 * 1024 * 1024 )) || fail 'The staged disk image has an invalid size.'

umask 077
work="$(mktemp -d "${TMPDIR:-/tmp}/lumadock-staged.XXXXXXXX")"
archive="$work/$name"
mount="$work/mount"
attachment="$work/attachment.plist"
devices() {
    local index=0 node
    while node="$(/usr/libexec/PlistBuddy -c "Print :system-entities:$index:dev-entry" "$attachment" 2>/dev/null)"; do
        if [[ "$node" =~ ^(/dev/disk[0-9]+)(s[0-9]+)*$ ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; fi
        index=$((index + 1))
    done
}
cleanup() {
    local result=$? disk detached=true
    trap - EXIT
    if [[ -s "$attachment" ]]; then
        while IFS= read -r disk; do
            if ! /usr/bin/hdiutil detach "$disk"; then
                echo "Could not detach $disk. Inspection files remain in $work." >&2
                detached=false
                result=1
            fi
        done < <(devices | sort -u)
    fi
    if [[ "$detached" == true ]]; then rm -rf "$work"; fi
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

cp "$input" "$archive"
archive_sha256="$(shasum -a 256 "$archive" | awk '{print $1}')"
[[ "$archive_sha256" == "$expected_sha256" ]] || fail 'The staged disk image does not match the expected SHA-256 digest.'
/usr/bin/hdiutil verify "$archive" >/dev/null

# Attach without mounting any partitions. Mount only the single HFS+ volume produced by macOS/build.sh.
/usr/bin/hdiutil attach -readonly -nomount -plist "$archive" > "$attachment"
whole="$(devices | sort -u)"
[[ "$whole" =~ ^/dev/disk[0-9]+$ ]] || fail 'The staged image must attach as a single disk.'
volume=''
index=0
while node="$(/usr/libexec/PlistBuddy -c "Print :system-entities:$index:dev-entry" "$attachment" 2>/dev/null)"; do
    hint="$(/usr/libexec/PlistBuddy -c "Print :system-entities:$index:content-hint" "$attachment")"
    case "$hint" in
        Apple_HFS|Apple_HFSX)
            [[ -z "$volume" && "$node" =~ ^/dev/disk[0-9]+(s[0-9]+)*$ ]] || fail 'The staged image must have one HFS+ volume.'
            volume="$node"
            ;;
        Apple_partition_scheme|Apple_partition_map|Apple_Free|GUID_partition_scheme) ;;
        *) fail 'The staged image has an unexpected partition.' ;;
    esac
    index=$((index + 1))
done
[[ -n "$volume" ]] || fail 'The staged image has no HFS+ volume.'
mkdir "$mount"
/usr/sbin/diskutil mount readOnly -mountPoint "$mount" "$volume"

app="$mount/LumaDock.app"
widget="$app/Contents/PlugIns/LumaDockWidgets.appex"
[[ -d "$app" && ! -L "$app" && -d "$widget" && ! -L "$widget" ]] || fail 'The staged image does not contain the expected app and widget.'
[[ -L "$mount/Applications" && "$(readlink "$mount/Applications")" == /Applications ]] || fail 'The staged image is missing its Applications shortcut.'
for item in "$mount"/*; do
    [[ "$item" == "$app" || "$item" == "$mount/Applications" ]] || fail 'The staged image contains an unexpected visible item.'
done

verify_bundle() {
    local bundle="$1" identifier="$2" executable="$3"
    local info="$bundle/Contents/Info.plist" arch certificate_prefix leaf_sha256 leaf_sha1 requirement
    [[ -f "$info" && ! -L "$info" ]] || fail "Missing Info.plist for $identifier."
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info")" == "$identifier" &&
        "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info")" == "$version" &&
        "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$info")" == "$version" &&
        "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info")" == "$executable" ]] || fail "Unexpected identifier, version or executable for $identifier."

    /usr/bin/codesign --verify --strict --all-architectures -R "=identifier \"$identifier\"" "$bundle"
    for arch in arm64 x86_64; do
        xcrun lipo "$bundle/Contents/MacOS/$executable" -verify_arch "$arch"
        certificate_prefix="$work/$identifier-$arch-"
        /usr/bin/codesign --display --arch "$arch" --extract-certificates="$certificate_prefix" "$bundle"
        [[ -s "${certificate_prefix}0" ]] || fail "The $arch signature of $identifier has no leaf certificate."
        leaf_sha256="$(shasum -a 256 "${certificate_prefix}0" | awk '{print $1}')"
        [[ "$leaf_sha256" == "$pin" ]] || fail "The $arch signature of $identifier does not match the pinned certificate."
        leaf_sha1="$(shasum -a 1 "${certificate_prefix}0" | awk '{print $1}')"
        requirement="$(/usr/bin/codesign --display -r - --arch "$arch" "$bundle" 2>&1 | sed -n 's/^designated => //p')"
        [[ "$requirement" == "identifier \"$identifier\" and certificate leaf = H\"$leaf_sha1\"" ]] ||
            fail "The $arch signature of $identifier has an unexpected designated requirement."
    done
}

verify_bundle "$app" io.github.scott0318.LumaDock LumaDock
verify_bundle "$widget" io.github.scott0318.LumaDock.Widgets LumaDockWidgets
[[ "$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPointIdentifier' "$widget/Contents/Info.plist")" == com.apple.widgetkit-extension ]] || fail 'The staged widget has an unexpected extension point.'
for bundle in "$app" "$widget"; do
    [[ -s "$bundle/Contents/Resources/Metadata.appintents/extract.actionsdata" ]] || fail "Missing App Intents metadata in $bundle."
done
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"
[[ -x "$sparkle" ]] || fail 'The staged app is missing Sparkle.'
for arch in arm64 x86_64; do xcrun lipo "$sparkle" -verify_arch "$arch"; done
/usr/bin/codesign --verify --strict --deep --all-architectures "$app"

cp "$app/Contents/Info.plist" "$work/Info.plist"
output="$PWD/artifacts/macOS"
mkdir -p "$output"
cp "$work/Info.plist" "$output/staged-Info.plist"
mv -f "$archive" "$output/$name"
(cd "$output" && shasum -a 256 "$name" > SHA256SUMS-macOS.txt)
printf 'Verified staged macOS release %s\n' "$version"
