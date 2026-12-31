# Builds and releases

[build-all.yml](https://github.com/nlistgarten/amt_manager/blob/main/.github/workflows/build-all.yml) runs on pull requests to `main`, pushes to `main` and `develop`, `v*` tags and manual dispatch. Open the run in **Actions** and inspect each job and artifact. Uploads request 30 days of retention.

| Job | Expected output |
| --- | --- |
| macOS | `amt_manager-macos.zip` containing the ad hoc signed app for local testing |
| Linux | `amt_manager-linux.tar.xz` with the executable, libraries and data |
| Windows | `amt_manager-windows.zip` with the executable, DLLs and data |
| Android | Unsigned `app-release.apk` and `app-release.aab` with three native ABIs |
| iOS | `amt_manager-ios-unsigned.zip` containing the device app. The job also builds a simulator app. |
| Relay | Linux executable |

These are the workflow's expected paths. A green compile step alone does not verify packaging. If an artifact is missing, compare the job's output directory with its upload pattern. Reproduce failures using the [platform build guide](build.md).

If Maven Central rate limits an Android dependency download (HTTP 429), the workflow waits 60 seconds and retries the affected package once. A failed App Bundle build doesn’t repeat a successful APK build. Other errors fail the step immediately.

If the rate limit affected Kotlin, the GitHub Actions retry uses [Google’s Maven Central mirror](https://docs.cloud.google.com/docs/buildpacks/java) first for `org.jetbrains.kotlin` plugin dependencies in Flutter’s own Gradle build. The script removes the temporary Gradle home when it exits. App repositories and local builds stay unchanged.

Run `bash scripts/test-android-packages.sh` to test the retry rules offline.

## When platform jobs run

**Plan builds** compares the pull request merge with its base. Push runs
(including `main`, `develop` and `v*` tags), scheduled runs, manual dispatches
and merge groups always request the complete matrix. Each new PR revision
cancels the previous build run for that PR; pushes, tags and manual runs have
independent queues.

| Changed files | Pull request jobs |
| --- | --- |
| Only documentation, handbook, tests, visual tools, `web/`, `theme/`, Rust core tests, dependency scans or non-build support files | None |
| Only `android/`, `scripts/build-android-rust.sh` or `scripts/build-android-packages.sh` | Android |
| Only `ios/` or `scripts/build-ios-rust.sh` | iOS |
| Only `macos/` or `scripts/preview-dmg.sh` | macOS |
| Only `linux/`, `scripts/preview-deb.sh` or `scripts/test-portable.sh` | Linux |
| Only `windows/`, `packaging/windows.iss` or `scripts/test-installer.ps1` | Windows |
| Only `relay-server/` | Relay |
| Only `scripts/build-desktop-rust.sh` | Linux, Windows, macOS |
| Only `scripts/check-packaged-sqlite.py` | Linux, Windows |
| Dart files under `lib/screens`, `lib/widgets`, `lib/models`, `lib/providers`, `lib/services` or `lib/utils` | Linux, Windows, Android |
| `lib/demo.dart` or Dart files under `lib/demo/` | None |
| Shared Rust sources or manifests, bridge, app entry point, dependencies, assets, `build-all.yml`, build/release verification scripts or unknown files | All jobs |

Mixed changes run the union of the affected jobs. Any unknown, root or shared
path requests every build. Missing or invalid history also requests every
build. Run `python3 -B scripts/test-build-plan.py` locally to check the rules.
Flutter tests run on Linux via the dedicated quality workflow, or in the
desktop build if that workflow is absent.

**Verify release packages** runs only after the input checks, generated
bindings check and all six builds succeed. If a build is skipped, fails or
is canceled while waiting for a runner, verification and publication stay
skipped. If all builds succeed but an archive is missing or incomplete,
verification fails and blocks publication.

To request the complete matrix on a PR, have a maintainer apply the `ci:apple`
label **before the next push**. Adding a label alone does not start a run. To
test all platforms, open **Actions → Build All Platforms → Run workflow** and
select a branch in that repository. Manual runs, version tags and the monthly
run (04:43 UTC on the first day of each month) always run all platforms.
Scheduled builds exercise the default branch and do not publish releases.

A skipped job produces no artifact. If a current job fails to acquire a hosted
runner, check the annotations for a capacity message. Once capacity returns, a
maintainer can choose **Re-run failed jobs** on that revision. Ignore
superseded runs. Verify a complete candidate from one commit before tagging
and never combine artifacts from different revisions.

## Apple signing

Local and pull request builds need no Apple account. macOS uses an ad hoc signature (`CODE_SIGN_IDENTITY = "-"`). The iOS job builds the device app with `--no-codesign` and tests the simulator build separately.

Reserve distribution signing for the project owner’s Apple Developer team. Keep certificates and provisioning profiles in a protected release environment. Before adding Apple downloads to a release, verify the team identifier against the owner’s approved value. For direct macOS downloads, use the team’s Developer ID Application certificate and [notarize the app](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). Verify the signature and notarization after extracting the download.

## Test a release without publishing

Run **Build All Platforms → Run workflow** on a branch. Even a manual dispatch on a tag cannot publish. The workflow checks the archive contents without running them. It verifies the expected files and collects only the approved downloads. The `release-candidate` artifact lasts seven days. Android, iOS and macOS verification builds stay in Actions. Never distribute them as signed apps.

To repeat locally, download all six application artifacts from one run into separate directories named after the artifacts. Check out that exact revision with clean lockfiles. Use Python 3.11 or later and [Syft 1.58.0](https://github.com/anchore/syft/releases/tag/v1.58.0) on your path. Choose a new output directory each time.

```sh
gh run download RUN_ID --repo nlistgarten/amt_manager --pattern 'amt_manager-*' --dir downloads
python3 -B scripts/test-release.py
python3 scripts/verify-release.py downloads candidate
python3 scripts/release_sbom.py candidate
(cd candidate && shasum -a 256 -c SHA256SUMS)
```

The file checks establish package layout. Test actual native loading, settings and restart separately. Check [installation status](https://github.com/nlistgarten/amt_manager/issues/18) and [desktop qualification](https://github.com/nlistgarten/amt_manager/issues/20).

### What the inventory covers

`amt_manager.cdx.json` is a CycloneDX software bill of materials (SBOM) for the source revision. It inventories the Dart lockfile and both Rust lockfiles, including development, optional and platform-specific packages. It does not determine which dependencies made it into each binary or inventory system libraries and SDKs. Match its project version to the commit and verify its checksum alongside the three downloads.

GitHub generates release notes from merged PRs using `.github/release.yml`. Review the preview before tagging. Use `bug` for fixes, `enhancement` for features, `dependencies` for updates and `documentation` for guides. Uncategorized PRs appear in Other changes.

## Before a release

1. The project owner or delegated release maintainer selects a reviewed commit on `main`. Follow the [contribution guide](https://github.com/nlistgarten/amt_manager/blob/main/CONTRIBUTING.md), reconcile the version and build number in `pubspec.yaml` with native metadata, and review the [license](https://github.com/nlistgarten/amt_manager/blob/main/LICENSE), third-party notices and distribution rights.
2. Run the release checks on that commit. Review the build records, test clean installs and upgrades, then restore a backup to test rollback. The Windows ZIP is portable. The preview installer is unsigned and stays off the release. Hold public versions until the owner accepts the outstanding platform checks.
3. Restrict creation of `v*` tags to release maintainers and protect the workflow on the default branch. Enable immutable releases in repository settings. Only push a new version tag such as `v1.2.3` when ready to publish. CI requires a tag push, validates all packages and uses GitHub's workflow identity to attest `SHA256SUMS` before creating a public release. No signing keys are required on PRs.
4. Verify the published manifest, source inventory and all three downloads in an empty directory. Replace `v1.2.3` with the actual tag. A GitHub attestation identifies the build workflow. Platform code signing requires a separate identity.

```sh
gh release download v1.2.3 --repo nlistgarten/amt_manager
gh attestation verify SHA256SUMS --repo nlistgarten/amt_manager \
  --signer-workflow nlistgarten/amt_manager/.github/workflows/build-all.yml \
  --source-ref refs/tags/v1.2.3
shasum -a 256 -c SHA256SUMS
```

After verifying the attestation, run `python3 scripts/verify-release.py --check /path/to/downloads` from a trusted project checkout with Python 3.11 or later. Use a directory containing only the three downloads, source inventory and manifest. This checks the complete file list, checksums and required package contents, including desktop SQLite. It cannot establish who published a manifest. For upgrade and rollback checks, see [Test upgrades across revisions](qualification.md#test-upgrades-across-revisions).

Keep the tag, downloads, checksums and attestations together. Retain a verified previous version for rollback. Stop on any failed verification. If a release is faulty, post an advisory, mark it superseded and issue a new version. Never retarget an existing tag or replace files in place. For a local rollback, stop the app or service, restore the old complete bundle and a compatible [state backup](credential-recovery.md), then verify before reconnecting.

## Portable desktop installs

On Linux x64, install GTK 3, Secret Service, EGL and OpenGL ES (including `libgles2` on Ubuntu), a working desktop keyring and the system libraries required by the plugins. Extract `amt_manager-linux.tar.xz` into a fresh, user-owned directory and launch `./amt_manager` there. Check for missing libraries on a verified copy with `ldd ./amt_manager` and `ldd lib/libamt_manager_core.so`. On Windows x64 extract the full ZIP and start `amt_manager.exe` beside the DLLs and data folder. A missing runtime or antivirus warning needs investigation before launch.

Upgrade by extracting into a second directory, never by copying files over the running app. Verify native loading and settings before retiring the previous directory. Removing the portable directory leaves account data and keychain entries. Follow the [recovery guide](credential-recovery.md) before clearing those separately.

## Test an upgrade before tagging

Run `python3 scripts/release_identity.py` from the repository root with Python 3.11 or newer. The application, core and relay must agree on the version. A release tag must be `v` followed by that exact version. Keep the positive Flutter build number after `+` and increase it for each new distribution build.

The Android job checks the APK identifier, version and build number with the Android SDK. It expects the unsigned APK diagnostic and rejects JAR signature files in either Android archive. The iOS job compares the built device plist with the expected identifier and version, then checks the absence of a profile and signature. These are development package IDs. Change the expected IDs alongside the platform projects once the owner selects distribution IDs. Passing these checks gives no permission to publish mobile packages.

### Windows preview

On a disposable Windows x64 machine with Inno Setup 6, build the release directory and run `ISCC /DAppVersion=0.0.1+1 packaging\windows.iss` from the repository root, substituting the version printed above. The unsigned `build/amt-manager-preview.exe` installs for the current user, adds a Start menu shortcut and registers an uninstaller. Close the client before replacing it. The hosted Windows job installs the preview twice, compares each installed file with its source and checks that the uninstaller leaves an unrelated file alone. The installer stays on the runner and out of release assets.

### Linux portable bundle

Extract two trusted archives into separate empty directories. Run `bash scripts/test-portable.sh old-bundle new-bundle` on Linux. The script works on temporary copies. It rejects a copy with the native core missing, switches to the new build, rolls back and deletes the copies. The original directories stay intact. Pass one path to test reinstalling the same build.

For real installations, stop the app and back up the database and matching secure store together before replacement. Keep the previous bundle available. If the new version fails, close it, restore the old bundle and its matching state, then confirm a read before resuming management. A binary rollback alone cannot undo a database migration.

## Mobile release ownership

The owner must choose stable package IDs, distribution channels, signing team and recovery contacts before shipping. The example IDs are not ready for stores. Keep mobile assets out of the public upload list until a separately reviewed, protected release job verifies the following.

- **Android** — Protect the upload keystore, alias and passwords in an owner-controlled release environment. Keep an independent encrypted recovery copy with a tested restore. Record the expected signing certificate fingerprint outside the build. Verify the release APK with `apksigner verify --print-certs` and check the App Bundle with `jarsigner -verify -strict` and the intended distribution service. Distinguish the upload identity from a store-managed app signing key. Test the key rotation or upload key reset process with the chosen distributor.
- **iOS** — Use the project owner’s team and a provisioning profile matching the bundle ID, entitlements and channel. Verify the exported app’s team, certificate chain and profile. Track profile expiration and test certificate reissuance with a second authorized maintainer.
- **Both** — Require owner approval, a trusted tag, credentials and matching identities. Fail closed on any missing value. Never expose these credentials to branch builds. Test install, upgrade, restart and removal on disposable devices and record results in [#19](https://github.com/nlistgarten/amt_manager/issues/19) before enabling a channel. Do not attach private keys, tokens or profiles to test reports.

## Inspect desktop previews

Use trusted CI artifacts only, on a disposable test machine. The separate
`preview-linux` and `preview-macos` artifacts expire after seven days. Neither
matches the `amt_manager-*` release input pattern. Both lack distribution
signatures. Do not bypass Gatekeeper or install a PR build on an operator workstation.

- **Ubuntu 24.04 amd64** — Inspect `dpkg-deb --info preview.deb` and
  `dpkg-deb --contents preview.deb`. CI unpacks twice and removes the package in
  a temporary dpkg root. A desktop shortcut launches `/opt/amt-manager-preview/amt_manager`.
  On a throwaway VM use `sudo apt install ./preview.deb`, launch from the desktop,
  then `sudo apt remove amt-manager-preview`. Keep the previous package for
  rollback. Back up the matching profile before changing builds. Package removal
  leaves personal files untouched. The private-root check does not resolve system
  dependencies or test a graphical session.
- **macOS** — Run `hdiutil verify preview.dmg`. CI mounts it read-only without
  Finder, copies the app to a temporary location and checks the ad hoc signature.
  This exercises packaging only. Distribution still requires the owner's signing,
  notarization and a clean download test.
- **Native credential storage** — On disposable GitHub-hosted macOS and Windows
  runners a separate ignored Rust test writes a random public marker in a unique
  test account, reads it from a second process and checks removal. This tests the
  native Keychain or Credential Manager provider. It never opens the app's store.
  Interactive unlock prompts and the Flutter plugin require separate checks.
