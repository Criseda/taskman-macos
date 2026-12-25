# Releasing

Only when the maintainer says so: a release is public, and the tag starts it.

One Xcode is used everywhere, 27.3 now: on the maintainer's Mac and, as `DEVELOPER_DIR`, in `ci.yml` and
`release.yml`. After an Xcode update, change both files. Only CI's `test-macos-26` job differs: it runs the tests on the
oldest macOS TaskMan supports, whose runners have no Xcode 27.

1. Run all budgets (AGENTS.md, workflow rule 2) on the commit to release.
2. In a pull request: set `MARKETING_VERSION` in the Xcode project (Debug and Release; the build number follows it)
   and move CHANGELOG's "Unreleased" entries under `## X.Y.Z`, which becomes the release notes. Try it with
   `make release VERSION=X.Y.Z`.
3. Once merged, tag that commit on `main` `vX.Y.Z`, on the maintainer's Mac, and push the tag. The Release workflow tests
   and packages it, and makes a draft of the GitHub release; it refuses a tag that is not on `main` or does not match
   step 2. Run again, it replaces its draft.
4. On the maintainer's Mac, once the workflow is done: `make publish VERSION=X.Y.Z`. It checks that GitHub built the
   draft's zip from the commit that the tag names on this Mac, and that the version is newer than the latest release.
   Then it signs the list of versions (`appcast.xml`) with the key in the keychain (macOS asks to let
   `generate_appcast` use it), checks both signatures, adds the list and publishes. Until the last step nothing is
   public, and it can be run again.
   Published releases are immutable (a repository setting): the zip, the list and the tag cannot be replaced, so a
   mistake needs a new version. Never publish a draft by hand on GitHub: without its list, installed copies find no
   update until the next release.
5. The cask is `Casks/taskman.rb` in `Criseda/homebrew-tap`. The tap's daily Bump workflow (or a run by hand from its
   Actions tab) opens the pull request with the new version and SHA-256. The first release's cask is added by hand,
   after the release exists: the tap's CI downloads what the cask points at. Do not mark the GitHub release as a
   pre-release, or Bump will not see it.

The release app is archived (`xcodebuild archive`), not built: a plain build carries the `get-task-allow` entitlement,
which lets other processes attach to TaskMan. The benches measure the plain build: the same code, with its symbols.

## Updates (Sparkle)

Sparkle is a package of the app target only, at an exact version. To update it, change the version in the Xcode project
and run `xcodebuild -resolvePackageDependencies -project TaskMan.xcodeproj -packageAuthorizationProvider netrc`, which
rewrites `Package.resolved`; the build takes the version from there. Its licence ships with the app
(`App/Updates/Sparkle License.txt`): replace it with the new version's.

The app installs only what the maintainer's EdDSA key has signed, both the list of versions and the zip. The private key
is in the maintainer's login keychain and nowhere in the repository; the public one is `SUPublicEDKey` in `Info.plist`.
TaskMan has no Developer ID, so the key cannot be replaced for apps already installed: if it is lost, their users must
download a new version by hand. Keep a copy of it somewhere safe.

Each release carries its own `appcast.xml`, with that version only, and `SUFeedURL` reads the newest release's: every older
version updates straight to it. The key is not on GitHub, so whoever got into the account could not sign an update.
Nor could they have `make publish` sign one, by swapping a draft's zip or adding a draft: it asks for GitHub's proof
(an attestation) that the Release workflow built the zip from the tagged commit. Tag only a commit you have looked at.
