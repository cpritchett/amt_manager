# CI/CD Pipeline

This directory contains GitHub Actions workflows for building AMT Manager on all platforms.

## Workflows

### `build-all.yml`

Builds the application for all supported platforms:

- **Desktop**: macOS, Linux, Windows
- **Mobile**: Android (APK), iOS (Xcode archive)
- **Relay Server**: Linux binary

Each platform builds independently in parallel, then artifacts are collected and uploaded. On tagged releases (`v*`), a GitHub Release is automatically created with all artifacts attached.

## Triggers

The workflow runs on:
- Push to `main` or `develop` branches
- Pull requests to `main`
- Tags matching `v*` (creates a release)
- Manual workflow dispatch

## Artifacts

All build artifacts are retained for 30 days and available in the Actions tab:

- `amt_manager-macos`: `.app` bundle
- `amt_manager-linux`: `.tar.xz` archive
- `amt_manager-windows`: `.exe` installer
- `amt_manager-android`: APK files (arm64, armv7, x86_64)
- `amt_manager-ios`: Xcode archive
- `amt_manager-relay-linux`: Relay server binary

## Creating a Release

To create a release with all platform binaries:

```bash
git tag v1.0.0
git push origin v1.0.0
```

The workflow will automatically:
1. Build all platforms
2. Create a GitHub Release
3. Attach all artifacts to the release

## Local Testing

To test the build scripts locally before pushing:

```bash
# Desktop
./scripts/build-desktop-rust.sh

# Android (requires NDK)
./scripts/build-android-rust.sh

# iOS (requires Xcode)
./scripts/build-ios-rust.sh
```

## Requirements

### For Local Builds

- Flutter SDK 3.24+
- Rust toolchain with appropriate targets installed
- Platform-specific SDKs (Android NDK, Xcode, etc.)

### For CI

All dependencies are installed automatically by the workflow:
- Flutter SDK via `subosito/flutter-action`
- Rust via `dtolnay/rust-toolchain`
- Java 17 for Android via `actions/setup-java`
- `cargo-ndk` and `flutter_rust_bridge_codegen` installed via cargo

## Customization

To modify the build process:

1. **Change Flutter version**: Edit `FLUTTER_VERSION` in `build-all.yml`
2. **Add more targets**: Update the `targets` list in the Rust setup step
3. **Modify artifact paths**: Update the `path` in upload-artifact steps
4. **Add signing**: Add code signing steps before artifact upload

## Troubleshooting

### Build fails on "flutter_rust_bridge_codegen not found"

The workflow installs it automatically. If building locally, run:
```bash
cargo install flutter_rust_bridge_codegen --locked
```

### Android build fails with "NDK not found"

The workflow uses `cargo-ndk` which handles this. For local builds, ensure `ANDROID_NDK_HOME` is set or use `cargo-ndk`.

### iOS build fails with "no codesigning identity"

The workflow uses `--no-codesign` flag. For distribution, you'll need to add proper code signing certificates to the keychain.

### Release not created

Releases are only created for tags matching `v*`. Make sure your tag follows semantic versioning (e.g., `v1.0.0`, `v2.1.3`).