# Check an installation or contribute a hardware result

A release can build successfully while the installed client cannot reopen its database, load the native bridge or reach a controller. Record each step separately. An empty cell never means supported.

## Evidence so far

| Target | Artifact and architecture | What ran | Still untested |
| --- | --- | --- | --- |
| macOS | Local release app, Apple silicon | Swift Package Manager build from a fresh checkout, ad hoc signature, native framework and loopback client test | Clean OS account, real keychain upgrade, notarized download |
| Windows | [x64 ZIP and preview installer](https://github.com/nlistgarten/amt_manager/actions/runs/52850694347/job/163607354120) | Hosted runner installed, replaced and removed the preview. Separate checks launched the unpacked app, reopened SQLite and tested native credential storage across processes. | Signed installer, upgrades with existing user credentials and locked credentials |
| Linux | [x64 tar.xz](https://github.com/nlistgarten/amt_manager/actions/runs/52850694347/job/163607354299) | Portable replacement and rollback, desktop launch, missing-core fallback, SQLite and a temporary Secret Service outage | Interactive keyring unlock and distribution-specific upgrades |
| Android | [Unsigned APK and App Bundle](https://github.com/nlistgarten/amt_manager/actions/runs/52850694347/job/163607354132), ARM64, ARMv7, x64 | CI inspected packaged libraries. A separate ARM64 emulator ran the debug upgrade below. | Distribution signatures and hardware-backed key prompts |
| iOS | [Unsigned device and simulator builds](https://github.com/nlistgarten/amt_manager/actions/runs/52850694347/job/163607354117), ARM64 | CI checked the framework platform. A separate ARM64 simulator ran the debug upgrade below. | Owner-signed device install, entitlements and upgrade |

The linked jobs ran on upstream commit `c3b14db`. The mobile upgrade checks used disposable profiles on Android 36.1 and iOS 26.5. Both passed first launch, cold restart, replacement, credential key rotation and a second cold restart from `d828f16` to `c3b14db`. Both revisions use schema version 1.

A [contributor tested two CI builds](https://github.com/nlistgarten/amt_manager/issues/18#issuecomment-8261806487) from `7083ad4` to `fe9c819`. On Windows Server 2025, the portable app preserved a database marker across the upgrade and cold restart. On a Pixel 11 Pro with Android 17, both APKs used the same disposable test key. The app upgraded in place. On the new build, a saved device reconnected after a cold restart without a password prompt.

### Test upgrades across revisions

Run **Actions → Cross-revision upgrades → Run workflow** on a trusted branch with the pinned baseline in its history. This builds the earlier commit and the candidate on fresh hosted runners. It does not publish packages or need distribution keys. Changes to the desktop upgrade tests also run the two desktop jobs on pull requests. Mobile emulator and simulator jobs run only on manual dispatch.

- [Windows](https://github.com/nlistgarten/amt_manager/actions/runs/52918004467/job/163831105557) compares installed files with each source bundle, checks the profile across copies of both installations, reinstalls the earlier binaries and checks removal. The preview installer uses separate test labels because both source versions are 0.0.1.
- [Linux](https://github.com/nlistgarten/amt_manager/actions/runs/52918004467/job/163831105914) keeps the previous bundle active if Rust or SQLite is missing. It also launches both bundles and checks the profile and relay fallback.
- Rollback here restores application files. To recover data after a schema change, restore a compatible [profile backup](credential-recovery.md).

### Verify packaged SQLite

The `sqlite3` 3.x Dart build hook provides the native library. Keep `sqlite3.dll` next to the Windows executable and `lib/libsqlite3.so` inside the Linux bundle. Each desktop CI job checks the actual archive on its own OS. The check loads the packaged file by absolute path and writes to an in-memory database. A system SQLite installation cannot satisfy a missing archive member.

For a trusted build from this checkout, run `python scripts/check-packaged-sqlite.py build/amt_manager-windows.zip` on Windows or `python3 scripts/check-packaged-sqlite.py build/amt_manager-linux.tar.xz` on Linux. This executes native code. Use an isolated runner for an unfamiliar build.

To check recovery, remove SQLite from a disposable copy of the bundle and launch it. Expect **Can’t open local storage** when the store fails. Device connections stay blocked until the app can read its saved settings and trust pins. Restore the complete installation, check directory permissions and choose **Try again**. Restart if the loader requires it. Keep the original database and keys.

### Test a desktop upgrade

Use trusted, extracted Linux packages under a disposable non-root account with Python 3.11+, Xvfb, xauth and libgles2 installed. Run `xvfb-run -a python3 scripts/check-desktop-launch.py old-bundle new-bundle`. Omit the second path to test reinstalling the same version. The probe runs the applications, so isolate the account from personal data and use only your own builds.

The probe copies each bundle, starts with an empty profile, checks the database schema and the path of the loaded Rust library, then writes a synthetic preference while the app is stopped. The Linux run also removes the core from the disposable copy and checks the relay fallback message before restoring it. Both replacement and another cold start must preserve the preference and pass SQLite's integrity check. This exercises process termination and restart. It does not test a platform installer, keychain access or a signed upgrade.

The Windows check runs only on a disposable GitHub-hosted runner. Windows uses the account's real Documents folder. The probe refuses pre-existing databases and relies on runner disposal to remove the synthetic profile. Never spoof runner variables on a workstation. No devices, credentials or tokens are required.

## Test secure storage with a temporary profile

Use only the separate `tool/profile_probe.dart` entrypoint on an empty test account or a fresh simulator. It opens the native bridge and the real application database, writes a random **synthetic marker** to SQLite and the secure storage plugin, then compares both copies on later launches. This marker is deliberately public test data. No passwords, pins or real hosts are needed. Never install a probe over your own app. Do not distribute probe builds.

Run `flutter pub get` and follow the [platform build instructions](build.md) for native prerequisites. Pass one trusted debug build to test a reinstall. To test an upgrade, pass a second test build with the same application ID and compatible signing. Both scripts create and remove their own device.

### Android emulator

Put the Android SDK's `emulator` and `platform-tools` directories on PATH and set `ANDROID_HOME`. The default image is `android-36.1/google_apis_playstore/arm64-v8a`. On x64, set `AMT_SYSTEM_IMAGE` to an installed x86_64 image relative to `system-images/`. The script checks the emulator name and refuses a busy port. Override `AMT_EMULATOR_PORT` if needed.

```sh
./scripts/build-android-rust.sh
flutter build apk --debug --dart-define=DISPOSABLE_PROFILE=true -t tool/profile_probe.dart
bash scripts/test-android-profile.sh build/app/outputs/flutter-apk/app-debug.apk
```

### iOS simulator

Run on macOS with the iPhone 16 device type and iOS 26.5 runtime installed, or set `SIM_DEVICE_TYPE` and `SIM_RUNTIME` to identifiers from `xcrun simctl list`. The test does not open Simulator windows. Keep Xcode's ad hoc simulator signing for Keychain access. Do not select a development team.

```sh
./scripts/build-ios-rust.sh
XCODE_XCCONFIG_FILE="$PWD/tool/simulator.xcconfig" flutter build ios --simulator --debug --dart-define=DISPOSABLE_PROFILE=true -t tool/profile_probe.dart
bash scripts/test-ios-profile.sh build/ios/iphonesimulator/Runner.app
```

### Linux Secret Service

Use a disposable desktop account with D-Bus, gnome-keyring, libsecret-tools, xdg-user-dirs, Xvfb and xauth. The script creates temporary home and XDG directories and a private session bus. It checks Secret Service directly before exercising the Flutter plugin. On a launch without a session bus, the Linux runner blocks secure storage reads and writes before calling libsecret. The plugin can otherwise abort the process. Restore the desktop session and restart the app. The probe requires a specific unavailable error on read and write and confirms the original marker survives on the next launch. This check covers startup, not a bus failure during an active session. Use `bash scripts/test-linux-profile.sh --service-only` for a provider-only check.

```sh
(cd rust-core && cargo build --release)
flutter build linux --release --dart-define=DISPOSABLE_PROFILE=true -t tool/profile_probe.dart
xvfb-run -a bash scripts/test-linux-profile.sh build/linux/x64/release/bundle/amt_manager
```

A simulated replacement and a service outage do not qualify a signed device upgrade, an interactive keyring unlock or AMT firmware. The production entrypoint and uploaded desktop archive do not include the probe.

## Repeat a clean installation

1. Use a disposable OS account or test device. Record the commit, OS, architecture, install method and app version. Preserve the original installation and its matching [key backups](credential-recovery.md). Keep the network isolated from real controllers.
2. Start from a fresh checkout and follow the [build guide](build.md). Keep `lib/bridge/` and `rust-core/src/frb_generated.rs` under version control. Exclude build reports, plugin output under ephemeral directories, Cargo targets and built libraries. Check `git status --short` after building. On macOS verify that Xcode resolves `FlutterGeneratedPluginSwiftPackage`.
3. Launch the full bundle. Confirm the native core loads through the [loopback bridge test](testing.md#test-capability-detection). A successful relay connection alone cannot establish this. With only the Rust core missing and storage working, expect relay-only operation. Configure HTTPS and approve the independently verified relay fingerprint. Direct access and native decoding remain unavailable. Restore the matching app bundle to recover.
4. Save a fictional manual device, a view and a setting. Check the app documents directory for `amt_credentials.db`. On Linux profiles without XDG Documents, check the application support directory under `XDG_DATA_HOME` (usually `~/.local/share`). That copy remains active if Documents becomes available later. Use only sample credentials in the account's secure store. Quit, restart and repeat after upgrading the same app identity. Compare saved identities, pins and preferences privately. Check that locking the secure store blocks credential access and does not replace the original key.
5. Run `flutter test test/installation_test.dart test/credential_recovery_test.dart`. The restore drill copies a closed database to a fresh location, checks that secrets cannot be opened without the original key, then restores simulated secure items and reopens twice. Delete the test profile when done.

Record each result in [#18](https://github.com/nlistgarten/amt_manager/issues/18). Include which step failed and whether rollback worked.

## Firmware evidence

| Generation and path | State | Evidence |
| --- | --- | --- |
| amtsim 14.0.45, direct loopback | Simulated | [Identity, power and capability reads](simulator.md). No physical generation or KVM claim. |
| Synthetic peers, direct and relay | Simulated | [TLS, streams and relay lifecycle](simulator.md#relay-lifecycle-on-loopback) |
| AMT 16.0.15.1662, Android 17 and Linux relay API | Hardware pass for the reported reads | [Device report](https://github.com/nlistgarten/amt_manager/issues/16#issuecomment-8261807267) on `fe9c819`. Direct inventory, profile refresh, single-address discovery and certificate replacement worked. The tester also checked relay authentication and power status. The overview omitted device details and the capability refresh gave no warning on a certificate mismatch. |
| Same controller, direct KVM over TLS in Client Control Mode | Hardware pass for video, reconnect and stop after external consent | [KVM report](https://github.com/nlistgarten/amt_manager/issues/9#issuecomment-8261807660) on `fe9c819`. The app reported a lost connection before consent. The tester submitted the code outside the app. Video worked with the display attached and went black when unplugged. |
| Standard Manageability, KVM input delivery and relay video, serial, virtual media and power changes | Untested on physical hardware | Record new results in [#16](https://github.com/nlistgarten/amt_manager/issues/16) or [#9](https://github.com/nlistgarten/amt_manager/issues/9). |

The [firmware qualification test sheet](firmware-qualification.md) holds the reusable read-only, console/media and disruptive checklists, with the record fields each result needs. Link simulator results from [#5](https://github.com/nlistgarten/amt_manager/issues/5) and KVM results from [#9](https://github.com/nlistgarten/amt_manager/issues/9) separately.

### One observation per report

Copy this into [#16](https://github.com/nlistgarten/amt_manager/issues/16) or [#9](https://github.com/nlistgarten/amt_manager/issues/9). Use **untested**, **simulated**, **unsupported**, **hardware pass** or **hardware failure**. A timeout, insufficient privileges or missing consent does not establish lack of support.

```text
Date (UTC), app commit and platform / architecture
Management profile, generation, firmware and provisioning mode
Direct or relay, transport and port, required privileges and consent
One operation and prerequisites
Expected outcome
Observed outcome and state
How the result was verified independently
Recovery performed or reason skipped
```

Start with one manually added machine on a network you administer. Read identity and power. Repeat after restarting the app. Test each path separately. Remove hostnames, addresses, serial numbers, IDs, fingerprints, tokens, raw traffic and console output before posting.

| Session | Record separately |
| --- | --- |
| Read-only baseline | Manual and duplicate entries, authorized SSDP and RMCP discovery, HTTP 16992 and HTTPS 16993 policy, Digest algorithm and nonce/opaque handling, approved TLS pin and expected mismatch refusal |
| Redirection with permission | SOL attach and detach, local and remote IDER media recognition and removal, direct and relay disconnect cleanup |
| KVM with permission | First frame and resolution, four corners at both window sizes, drag and wheel, separate captures, modifier release, reconnect to view-only, consent and cleanup |
| Disruptive tests | Only on an expendable machine with explicit permission and local recovery. Test each supported power operation separately. Check target confirmation, cancellation and independent state after On, GracefulShutdown, ForceRestart, ForceOff, Sleep, Hibernate or NMI. Leave unsafe cases untested. |

A response acknowledging a power command does not prove the transition occurred. Stop after an ambiguous result and check the machine before trying anything else.

### Upgrade an encrypted mobile profile

For a local cross-revision check, use a disposable full clone, the [build prerequisites](build.md) and a trusted ancestor containing the compatible profile probe. Run one platform at a time. On the default ARM64 targets, install `aarch64-linux-android` or `aarch64-apple-ios-sim` with rustup. Android also requires cargo-ndk, SDK build tools 36.1.0 and the emulator image above.

```sh
git worktree add --detach ../amt-previous d828f16fb2c565ce712e562f9f677fa7def043aa
bash scripts/test-mobile-upgrade.sh android ../amt-previous
# Or, on a Mac with the matching simulator runtime
bash scripts/test-mobile-upgrade.sh ios ../amt-previous
git worktree remove ../amt-previous
```

Each checkout resolves locked dependencies and builds its own Rust library. The script checks package identity and build numbers before installation. Build 41 saves a fictional credential through the real storage service and reopens it after a cold restart. Build 42 must decrypt it before rotating the key, verify the result and reopen it on the next launch. A missing marker, unexpected row or missing key fails the check. Only the debug probe opts in.

On x64 Android, set `ANDROID_TARGET=android-x64` with a matching `AMT_SYSTEM_IMAGE` and Rust target. To check two builds of the same sources instead, prepare native libraries and Flutter dependencies first and omit the earlier checkout argument. Neither mode tests distribution signatures or proves that future database migrations will work.
