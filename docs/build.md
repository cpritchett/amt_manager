# Build the app

Use Git, stable Flutter 3.x with its bundled Dart SDK, stable Rust with Cargo and the native tools for your platform. Run commands at the repository root. Check `flutter doctor` and `flutter devices` first.

```sh
flutter pub get
flutter run -d macos -t lib/demo.dart
```

For the [live app](homelab.md), use `lib/main.dart`. It starts discovery. Check the [build issues](roadmap.md) before choosing another target.

## Desktop

On macOS install Xcode with Swift Package Manager. The Xcode build runs `scripts/build-desktop-rust.sh` and bundles `amt_manager_core.framework`. For a separate native build, use

```sh
cargo build --locked --release --manifest-path rust-core/Cargo.toml
```

The library is under `rust-core/target/release/`. For Linux or Windows, check the packaged `.so` or `.dll` loads on a clean host. A startup message about the Rust core falling back to the relay means direct connections are unavailable.

## Android

Install the Android SDK and NDK through Android Studio. Use Bash 4 or newer for the build script's associative arrays.

```sh
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
cargo install cargo-ndk
bash scripts/build-android-rust.sh
flutter build apk --release
```

Check `android/app/src/main/jniLibs/` for `arm64-v8a`, `armeabi-v7a` and `x86_64` libraries. If the linker is missing, check the NDK installation and target toolchain paths. The fallback without `cargo-ndk` expects the NDK linkers to be configured. Treat the APK as a development build.

## iOS

Use macOS with Xcode and its command line tools.

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
./scripts/build-ios-rust.sh
```

The script targets `ios/Flutter/libamt_manager_core.a`. Device and Apple silicon simulator builds both use ARM64. The current `lipo` step can fail when combining those slices. See [issue #3](https://github.com/nlistgarten/amt_manager/issues/3) before troubleshooting signing.

When a library for the intended platform is available, open `ios/Runner.xcworkspace`. Check **Runner → Build Phases → Link Binary With Libraries** for the archive and add it if missing. For undefined symbols, verify the platform slice, library search path and linker flags. Use `flutter build ios --release --no-codesign` for a local compile check. Distribution needs separate signing.

## Change the native API

The Flutter UI lives in `lib/`. `rust-core/` handles discovery, WS-MAN and console protocols. The Axum service in `relay-server/` uses the same core. Edit `rust-core/src/api/mod.rs` and regenerate the bridge with the version in `pubspec.lock`.

```sh
cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked
flutter_rust_bridge_codegen generate
```

Ensure Cargo's bin directory is on `PATH`. Review and commit `lib/bridge/` and `rust-core/src/frb_generated.rs` together. Run the [checks](testing.md) before submitting.
