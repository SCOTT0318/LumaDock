#!/bin/bash
set -euo pipefail

if [[ "$GITHUB_REF_TYPE" != tag ||
      -z "$MACOS_DEVELOPER_ID_P12$MACOS_DEVELOPER_ID_PASSWORD$MACOS_NOTARY_KEY$MACOS_NOTARY_KEY_ID$MACOS_NOTARY_ISSUER" ]]; then
    if [[ "$GITHUB_REF_TYPE" == tag && "$GITHUB_REPOSITORY" == SCOTT0318/LumaDock ]]; then
        echo "Stage the locally signed Mac disk image on the draft release or configure Developer ID signing." >&2
        exit 1
    fi
    exec env -u MACOS_DEVELOPER_ID_P12 -u MACOS_DEVELOPER_ID_PASSWORD -u MACOS_NOTARY_KEY \
        -u MACOS_NOTARY_KEY_ID -u MACOS_NOTARY_ISSUER bash macOS/build.sh "$RELEASE_VERSION"
fi

if [[ -z "$MACOS_DEVELOPER_ID_P12" || -z "$MACOS_DEVELOPER_ID_PASSWORD" ||
      -z "$MACOS_NOTARY_KEY" || -z "$MACOS_NOTARY_KEY_ID" || -z "$MACOS_NOTARY_ISSUER" ]]; then
    echo "Configure all five macOS signing and notarization secrets." >&2
    exit 1
fi

umask 077
signing_dir=$(mktemp -d "$RUNNER_TEMP/lumadock-signing.XXXXXXXX")
keychain="$signing_dir/signing.keychain-db"
trap 'security delete-keychain "$keychain" >/dev/null 2>&1 || true; rm -rf "$signing_dir"' EXIT
password=$(openssl rand -hex 32)
echo "::add-mask::$password"
printf '%s' "$MACOS_DEVELOPER_ID_P12" | base64 --decode > "$signing_dir/certificate.p12"
printf '%s' "$MACOS_NOTARY_KEY" | base64 --decode > "$signing_dir/notary.p8"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security list-keychains -d user -s "$keychain"
security import "$signing_dir/certificate.p12" -P "$MACOS_DEVELOPER_ID_PASSWORD" -f pkcs12 -k "$keychain" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -k "$password" "$keychain" >/dev/null

identity=$(security find-identity -v -p codesigning "$keychain" |
    sed -nE 's/^[[:space:]]*[0-9]+\) [A-F0-9]+ "(Developer ID Application:.*)"$/\1/p')
if [[ -z "$identity" || "$identity" == *$'\n'* ]]; then
    echo "The certificate must contain one valid Developer ID Application signing identity." >&2
    exit 1
fi
xcrun notarytool store-credentials LumaDockRelease --keychain "$keychain" \
    --key "$signing_dir/notary.p8" --key-id "$MACOS_NOTARY_KEY_ID" --issuer "$MACOS_NOTARY_ISSUER"

unset MACOS_DEVELOPER_ID_P12 MACOS_DEVELOPER_ID_PASSWORD MACOS_NOTARY_KEY MACOS_NOTARY_KEY_ID MACOS_NOTARY_ISSUER
DEVELOPER_ID_APPLICATION="$identity" NOTARY_PROFILE=LumaDockRelease NOTARY_KEYCHAIN="$keychain" \
    bash macOS/build.sh "$RELEASE_VERSION"
