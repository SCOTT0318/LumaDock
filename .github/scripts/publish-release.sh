#!/bin/bash
set -euo pipefail

tag="v$RELEASE_VERSION"
[[ "$GITHUB_REF_TYPE" == tag && "$GITHUB_REF_NAME" == "$tag" ]]
commit=$(git rev-parse HEAD)
repository="repos/$GITHUB_REPOSITORY"

windows_name="LumaDock-$RELEASE_VERSION.exe"
macos_name="LumaDock-$RELEASE_VERSION-macOS-universal.dmg"
windows_files=("release-artifacts/LumaDock-Windows/$windows_name" "release-artifacts/LumaDock-Windows/SHA256SUMS.txt")
macos_files=("release-artifacts/LumaDock-macOS/$macos_name" "release-artifacts/LumaDock-macOS/SHA256SUMS-macOS.txt")
unified_macos_files=("${macos_files[@]}")
signature="${macos_files[1]}.sig"
if [[ -s "$signature" ]]; then
    unified_macos_files+=("$signature")
elif [[ "$GITHUB_REPOSITORY" == SCOTT0318/LumaDock ]]; then
    echo "Missing macOS update checksum signature." >&2
    exit 1
fi
appcast="release-artifacts/LumaDock-macOS/appcast.xml"
if [[ -s "$appcast" ]]; then
    unified_macos_files+=("$appcast")
elif [[ "$GITHUB_REPOSITORY" == SCOTT0318/LumaDock ]]; then
    echo "Missing signed Sparkle update feed." >&2
    exit 1
fi

check_package() {
    local installer=$1 manifest=$2
    [[ -s "$installer" && -s "$manifest" ]]
    (cd "$(dirname "$installer")" && diff -u <(sha256sum "${installer##*/}") <(tr -d '\r' < "${manifest##*/}"))
}

release_json() {
    gh api --paginate --slurp "$repository/releases?per_page=100" |
        jq -c --arg tag "$1" 'first(.[][] | select(.tag_name == $tag)) // {}'
}

is_public() {
    jq -e '.draft == false and .prerelease == false' >/dev/null <<< "$1"
}

asset_digest() {
    jq -er --arg name "$2" '
        first(.assets[] | select(.name == $name and .state == "uploaded" and .size > 0) | .digest) |
        select(type == "string" and test("^sha256:[0-9a-f]{64}$"))
    ' <<< "$1"
}

verify_upload() {
    local release=$1 path digest
    shift
    for path; do
        digest=$(sha256sum "$path")
        if [[ "$(asset_digest "$release" "${path##*/}")" != "sha256:${digest%% *}" ]]; then
            echo "GitHub returned an incorrect digest for ${path##*/}." >&2
            return 1
        fi
    done
}

stage_release() {
    local json=$1 release_tag=$2 title=$3 notes=$4
    shift 4
    if [[ "$json" == '{}' ]]; then
        local notes_args=(--generate-notes)
        if [[ -f "$notes" ]]; then notes_args=(--notes-file "$notes"); fi
        gh release create "$release_tag" --verify-tag --draft --title "$title" "${notes_args[@]}" >/dev/null || return
    elif ! jq -e '.draft and (.prerelease | not)' >/dev/null <<< "$json"; then
        echo "A release for $release_tag already exists outside the draft publication workflow." >&2
        return 1
    fi
    gh release upload "$release_tag" --clobber "$@" >&2 || return
    json=$(release_json "$release_tag") || return
    verify_upload "$json" "$@" || return
    printf '%s\n' "$json"
}

# The previous Mac updater only discovers macos-v* tags. Ship the same DMG under
# that tag once so installed copies can move to the shared release channel.
bridge_tag="macos-$tag"
bridge='{}'
if [[ "$tag" == v1.1.0 ]]; then
    bridge=$(release_json "$bridge_tag")
fi
unified=$(release_json "$tag")

if is_public "$unified"; then
    if [[ "$tag" == v1.1.0 ]] && ! is_public "$bridge"; then
        echo "The public release exists without the Mac transition release." >&2
        exit 1
    fi
    for path in "${windows_files[@]}" "${unified_macos_files[@]}"; do
        asset_digest "$unified" "${path##*/}" >/dev/null
    done
    echo "$tag is already published."
    exit 0
fi

check_package "${windows_files[@]}"
check_package "${macos_files[@]}"

if ! is_public "$bridge"; then
    unified=$(stage_release "$unified" "$tag" "LumaDock $RELEASE_VERSION" "docs/releases/$tag.md" \
        "${windows_files[@]}" "${unified_macos_files[@]}")
    if [[ "$tag" == v1.1.0 ]]; then
        if ! gh api "$repository/git/ref/tags/$bridge_tag" >/dev/null 2>&1; then
            gh api --method POST "$repository/git/refs" -f "ref=refs/tags/$bridge_tag" -f "sha=$commit" >/dev/null
        fi
        bridge_commit=$(gh api "$repository/commits/$bridge_tag" --jq '.sha')
        if [[ "$bridge_commit" != "$commit" ]]; then
            echo "$bridge_tag already points to a different commit." >&2
            exit 1
        fi
        notes=$(mktemp)
        trap 'rm -f "$notes"' EXIT
        printf '기존 macOS 앱이 업데이트를 찾을 수 있도록 제공하는 호환 릴리스입니다.\n\n[통합 릴리스](https://github.com/%s/releases/tag/%s)에서 설치 안내와 변경 내역을 확인하세요.\n' \
            "$GITHUB_REPOSITORY" "$tag" > "$notes"
        bridge=$(stage_release "$bridge" "$bridge_tag" "LumaDock $RELEASE_VERSION for macOS" "$notes" "${macos_files[@]}")
        gh release edit "$bridge_tag" --draft=false --latest=false
    fi
fi

# A retry after the transition release was published uses the prepared unified
# draft so it keeps shipping the same bytes even after a build job reruns.
if [[ "$tag" == v1.1.0 ]]; then
    for path in "${macos_files[@]}"; do
        unified_digest=$(asset_digest "$unified" "${path##*/}")
        bridge_digest=$(asset_digest "$bridge" "${path##*/}")
        [[ "$unified_digest" == "$bridge_digest" ]]
    done
fi
for path in "${windows_files[@]}" "${unified_macos_files[@]}"; do
    asset_digest "$unified" "${path##*/}" >/dev/null
done
gh release edit "$tag" --draft=false --latest
