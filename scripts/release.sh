#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Makes the files of a release in dist/: TaskMan-<version>.zip (what GitHub Releases and the `taskman` cask in
# Criseda/homebrew-tap serve), its debug symbols, and the release notes.
#
# Usage: scripts/release.sh X.Y.Z   (or make release VERSION=X.Y.Z)
#
# X.Y.Z must be the version the app reports (MARKETING_VERSION in the Xcode project) and have a "## X.Y.Z"
# section in CHANGELOG.md, which becomes the notes. Publishes nothing: .github/workflows/release.yml drafts the
# release when the tag vX.Y.Z is pushed, and scripts/publish.sh publishes it (docs/releasing.md).
#
# The app is archived, not just built: a plain build carries the get-task-allow entitlement, which lets any
# process of the user attach to TaskMan, and keeps its symbols, which double the binary.
# It is signed ad hoc and not notarised (SPEC.md §3), so macOS blocks its first launch.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { printf 'release: %s\n' "$*" >&2; exit 1; }

version=${1:-}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "give the version as X.Y.Z, for example: make release VERSION=0.1.0"

# Before the build, so a mistake shows at once. Every configuration must agree.
project=$(sed -n 's/^[[:space:]]*MARKETING_VERSION = \(.*\);$/\1/p' TaskMan.xcodeproj/project.pbxproj | sort -u)
[[ $project == "$version" ]] ||
    fail "the Xcode project's MARKETING_VERSION is ${project//$'\n'/ and }, not $version"
notes=$(awk -v version="$version" '
    /^## / { found = ($2 == version); next }
    found' CHANGELOG.md)
[[ $notes == *[![:space:]]* ]] || fail "CHANGELOG.md has no \"## $version\" section, or it is empty"
# Without it the released app could never install an update: Sparkle refuses to start (docs/releasing.md, "Updates").
/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" Info.plist >/dev/null 2>&1 || fail "Info.plist has no SUPublicEDKey"

work=build/release
zip=dist/TaskMan-$version.zip
rm -rf "$work"
mkdir -p "$work" dist
rm -f "$zip" "dist/TaskMan-$version.dSYM.zip" dist/release-notes.md

echo "release: archiving TaskMan $version" >&2
xcodebuild -project TaskMan.xcodeproj -scheme TaskMan -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build/DerivedData \
    -packageAuthorizationProvider netrc -onlyUsePackageVersionsFromResolvedFile \
    -archivePath "$work/TaskMan.xcarchive" archive >"$work/xcodebuild.log" 2>&1 ||
    { tail -20 "$work/xcodebuild.log" >&2; fail "the app did not build"; }

# ditto keeps the bundle and its signature intact, which zip(1) may not.
ditto -c -k --sequesterRsrc --keepParent "$work/TaskMan.xcarchive/Products/Applications/TaskMan.app" "$zip"
ditto -c -k --keepParent "$work/TaskMan.xcarchive/dSYMs/TaskMan.app.dSYM" "dist/TaskMan-$version.dSYM.zip"

# Check what users get: the app as it comes out of the zip.
ditto -x -k "$zip" "$work/unzipped"
app=$work/unzipped/TaskMan.app
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/Info.plist"; }
codesign --verify --deep --strict "$app" || fail "the zipped app's signature is not valid"
[[ $(plist CFBundleShortVersionString) == "$version" && $(plist CFBundleVersion) == "$version" ]] ||
    fail "the app reports $(plist CFBundleShortVersionString) ($(plist CFBundleVersion)), not $version"
[[ $(lipo -archs "$app/Contents/MacOS/TaskMan") == arm64 ]] || fail "the app is not arm64 only"
entitlements=$(codesign -d --entitlements - "$app" 2>/dev/null)
[[ $entitlements != *get-task-allow* ]] || fail "the app has the get-task-allow entitlement"
size=$(stat -f %z "$zip")
((size < 10 * 1048576)) || fail "$zip is $size bytes, over the 10 MiB budget (P10)"

sha=$(shasum -a 256 "$zip" | cut -d' ' -f1)
# shellcheck disable=SC2016  # the backquotes are Markdown
printf '%s\n\nSHA-256 of `%s`: `%s`\n' "$(sed '/./,$!d' <<<"$notes")" "$(basename "$zip")" "$sha" >dist/release-notes.md

echo "$zip"
echo "$sha"
