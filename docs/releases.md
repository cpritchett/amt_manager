# Builds and releases

[build-all.yml](https://github.com/nlistgarten/amt_manager/blob/main/.github/workflows/build-all.yml) runs on pull requests to `main`, pushes to `main` and `develop`, `v*` tags and manual dispatch. Open the run in **Actions** and inspect each job and artifact. Uploads request 30 days of retention.

| Job | Expected output |
| --- | --- |
| macOS | App bundle |
| Linux | `amt_manager-linux.tar.xz` with the executable, libraries and data |
| Windows | `amt_manager-windows.zip` with the executable, DLLs and data |
| Android | Unsigned `app-release.apk` with three native ABIs |
| iOS | `amt_manager-ios-unsigned.zip` containing the device app. The job also builds a simulator app. |
| Relay | Linux executable |

These are the workflow's expected paths. A green compile step alone does not verify packaging. If an artifact is missing, compare the job's output directory with its upload pattern. Reproduce failures using the [platform build guide](build.md).

## Before tagging

1. Verify the target commit and all required builds. Extract each artifact on a clean system, check native loading and exercise the documented startup path.
2. Confirm signatures, notarization where required, checksums and distribution rights. The Android APK and iOS device app are unsigned verification builds. They remain CI artifacts and are excluded from tag releases until signing is configured. Mobile signing and desktop distribution still need [release qualification](roadmap.md).
3. Only a maintainer ready to publish should push a `v*` tag. The release job downloads artifacts and creates a public release with draft and prerelease flags off. For a rehearsal, run the workflow on a branch without tagging.

If publication fails, check the tag prefix, required build results, uploaded paths and the release job's repository write permission.
