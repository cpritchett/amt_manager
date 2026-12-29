# Builds and releases

[build-all.yml](https://github.com/nlistgarten/amt_manager/blob/main/.github/workflows/build-all.yml) runs on pull requests to `main`, pushes to `main` and `develop`, `v*` tags and manual dispatch. Open the run in **Actions** and inspect each job and artifact. Uploads request 30 days of retention.

| Job | Expected output |
| --- | --- |
| macOS | Ad hoc signed app bundle for local testing |
| Linux | `amt_manager-linux.tar.xz` with the executable, libraries and data |
| Windows | `amt_manager-windows.zip` with the executable, DLLs and data |
| Android | Unsigned `app-release.apk` with three native ABIs |
| iOS | `amt_manager-ios-unsigned.zip` containing the device app. The job also builds a simulator app. |
| Relay | Linux executable |

These are the workflow's expected paths. A green compile step alone does not verify packaging. If an artifact is missing, compare the job's output directory with its upload pattern. Reproduce failures using the [platform build guide](build.md).

## When Apple jobs run

**Plan Apple builds** compares the PR merge with its base, or the branch tip with the previous push. Each new PR revision cancels the previous build run for that PR. Branch pushes, tags and manual runs have independent queues.

| Changed files | Pull request | Push to `main` or `develop` |
| --- | --- | --- |
| Only documentation, tests, relay or non-Apple platform files covered by the rules | Neither | Neither |
| Only `ios/` or its Rust build script | iOS | iOS |
| Only `macos/` or the desktop Rust build script | macOS | macOS |
| Dart files under `screens`, `widgets`, `models`, `providers`, `services` or `utils` inside `lib/` | Neither | Both |
| Shared Rust sources, bridge, app entry point, dependencies, assets, platform workflow or unknown files | Both | Both |

Mixed changes run the union of the affected jobs. Missing history requests both builds. Linux, Windows, Android and relay jobs still run. Flutter tests run on Linux via the dedicated quality workflow, or in the desktop build if that workflow is absent. Run `python3 -B scripts/test-apple-builds.py` locally to check the rules.

To require both Apple jobs on a PR, have a maintainer apply the `ci:apple` label **before the next push**. Adding a label alone does not start a run. For a full rehearsal, open **Actions → Build All Platforms → Run workflow** and select a branch in that repository. Manual runs, version tags and the monthly run (04:43 UTC on the first day of each month) always request all platforms. Scheduled builds exercise the default branch and do not publish releases.

A skipped Apple job produces no artifact. If a current job fails to acquire a hosted runner, check the annotations for a capacity message. Once capacity returns, a maintainer can choose **Re-run failed jobs** on that revision. Ignore superseded runs. Verify a complete candidate from one commit before tagging and never combine artifacts from different revisions.

## Apple signing

Local and pull request builds need no Apple account. macOS uses an ad hoc signature (`CODE_SIGN_IDENTITY = "-"`). The iOS job builds the device app with `--no-codesign` and tests the simulator build separately.

Reserve distribution signing for the project owner’s Apple Developer team. Keep certificates and provisioning profiles in a protected release environment. Before adding Apple downloads to a release, verify the team identifier against the owner’s approved value. For direct macOS downloads, use the team’s Developer ID Application certificate and [notarize the app](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). Verify the signature and notarization after extracting the download.

## Before tagging

1. Verify the target commit and all required builds. Extract each artifact on a clean system, check native loading and exercise the documented startup path.
2. Confirm signatures, notarization where required, checksums and distribution rights. The tag workflow publishes only Linux, Windows and relay artifacts. macOS, iOS and Android stay in Actions until distribution signing is ready. Mobile signing and desktop distribution still need [release qualification](roadmap.md).
3. Only a maintainer ready to publish should push a `v*` tag. The release job downloads artifacts and creates a public release with draft and prerelease flags off. For a rehearsal, run the workflow on a branch without tagging.

If publication fails, check the tag prefix, required build results, uploaded paths and the release job's repository write permission.
