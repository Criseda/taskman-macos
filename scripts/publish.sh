#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Publishes a release: signs the list of versions that TaskMan's updater reads (appcast.xml), adds it to the draft that
# the Release workflow made, and makes the draft public.
#
# Usage: scripts/publish.sh X.Y.Z   (or make publish VERSION=X.Y.Z)
#
# It runs on the maintainer's Mac because the private key is in their login keychain and nowhere else. macOS asks before
# the key is used. It signs only a zip that GitHub proves was built by the Release workflow from the commit that the
# tag names on this Mac, so a zip that was swapped, or built from anything else, is refused.
# A published release cannot be changed (docs/releasing.md), so everything is checked before that, the last step.
#
# TASKMAN_KEY_FILE names a key file to use instead of the keychain, for trials with a throwaway key.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { printf 'publish: %s\n' "$*" >&2; exit 1; }

version=${1:-}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "give the version as X.Y.Z, for example: make publish VERSION=0.2.0"
repo=Criseda/taskman-macos
tag=v$version
name=TaskMan-$version.zip

commit=$(git rev-parse --verify --quiet "refs/tags/$tag^{commit}") ||
    fail "this checkout has no tag $tag: the tag is made here, then pushed (docs/releasing.md)"

draft=$(gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft) ||
    fail "GitHub has no release $tag: push the tag, and wait for the Release workflow to finish"
[[ $draft == true ]] || fail "$tag is already published"
count=$(gh api --paginate "repos/$repo/releases" --jq ".[] | select(.tag_name == \"$tag\") | .id" | wc -l)
((count == 1)) || fail "GitHub has $((count)) drafts for $tag: delete them there, and run the Release workflow again"
assets=$(gh release view "$tag" --repo "$repo" --json assets --jq '.assets[] | select(.state == "uploaded") | .name')
for asset in "$name" "TaskMan-$version.dSYM.zip"; do
    grep -qxF "$asset" <<<"$assets" || fail "the draft has no $asset: is the Release workflow still running?"
done
# The updater reads the latest release's list, so an older version published now would stop everyone's updates.
latest=$(gh release view --repo "$repo" --json tagName --jq .tagName)
[[ $latest != "$tag" && $(printf '%s\n%s\n' "$latest" "$tag" | sort -V | tail -1) == "$tag" ]] ||
    fail "$latest is already public, and $tag is not newer"

sparkle=build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin
if [[ ! -x $sparkle/generate_appcast ]]; then
    echo "publish: fetching Sparkle's tools" >&2
    xcodebuild -resolvePackageDependencies -project TaskMan.xcodeproj -derivedDataPath build/DerivedData \
        -packageAuthorizationProvider netrc -onlyUsePackageVersionsFromResolvedFile >/dev/null ||
        fail "could not fetch Sparkle's tools"
fi

work=build/publish
rm -rf "$work"
mkdir -p "$work/feed"
gh release download "$tag" --repo "$repo" --pattern "$name" --dir "$work/feed"
zip=$work/feed/$name

gh attestation verify "$zip" --repo "$repo" --signer-workflow "$repo/.github/workflows/release.yml" \
    --source-ref "refs/tags/$tag" --source-digest "$commit" >"$work/attestation.log" 2>&1 ||
    { cat "$work/attestation.log" >&2; fail "nothing proves that the zip was built from $tag as it is on this Mac"; }

# What users will get, checked against this checkout.
ditto -x -k "$zip" "$work/unzipped"
app=$work/unzipped/TaskMan.app
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2"; }
codesign --verify --deep --strict "$app" || fail "the app's signature is not valid"
[[ $(plist CFBundleShortVersionString "$app/Contents/Info.plist") == "$version" ]] || fail "the app is not $version"
for key in SUPublicEDKey SUFeedURL; do
    [[ $(plist "$key" "$app/Contents/Info.plist") == "$(plist "$key" Info.plist)" ]] ||
        fail "the app's $key is not the one in Info.plist"
done

# The list has this version only: every older one updates straight to it. Its notes are the release's, without the SHA-256.
gh release view "$tag" --repo "$repo" --json body --jq .body | sed '/^SHA-256 of /d' >"$work/feed/${name%.zip}.md"
download=https://github.com/$repo/releases/download/$tag/
echo "publish: signing the list of versions" >&2
"$sparkle/generate_appcast" ${TASKMAN_KEY_FILE:+--ed-key-file "$TASKMAN_KEY_FILE"} --download-url-prefix "$download" \
    --maximum-deltas 0 --embed-release-notes "$work/feed" >"$work/appcast.log" 2>&1 ||
    { cat "$work/appcast.log" >&2; fail "could not sign the list"; }

# Sparkle's tool only warns when the key is the wrong one. This checks both signatures as an installed TaskMan does.
swift scripts/check-appcast.swift "$work/feed/appcast.xml" "$zip" "$version" "$download$name" \
    "$(plist SUPublicEDKey Info.plist)" ||
    { cat "$work/appcast.log" >&2; fail "the list is not right; nothing was published"; }

# From here on the release changes; until the last line it is still a draft, and this can be run again.
gh release upload "$tag" "$work/feed/appcast.xml" --repo "$repo" --clobber
# Without `--tag`, gh ignores `--verify-tag`, and GitHub would make a missing tag, on whatever `main` is by then.
gh release edit "$tag" --repo "$repo" --tag "$tag" --verify-tag --draft=false --latest >/dev/null

url=$(plist SUFeedURL Info.plist)
for _ in 1 2 3 4 5 6; do
    if curl -fsSL "$url" 2>/dev/null | cmp -s - "$work/feed/appcast.xml"; then
        echo "publish: TaskMan $version is public, and installed copies will find it"
        exit 0
    fi
    sleep 5
done
fail "$tag is public, but $url does not give its list yet: look again in a few minutes"
