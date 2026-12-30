# Build the app

Use Git, Flutter 3.50.4 with its bundled Dart 3.14 SDK or a compatible stable release, stable Rust with Cargo and the native tools for your platform. Run commands at the repository root. Check `flutter doctor` and `flutter devices` first.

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

On Windows and Linux, run the Cargo command above before the Flutter release build. Keep the default Cargo output directory, `rust-core/target/release/`. CMake installs the native library if it exists. Without it the client can only use a relay.

- **Windows** needs Visual Studio with Desktop development with C++. Run `flutter build windows --release` and keep the entire `build/windows/x64/runner/Release/` directory together, including `amt_manager_core.dll`, Flutter, plugins and data.
- **Linux** needs GTK and Secret Service development headers. On Ubuntu, install `clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libdbus-1-dev` with apt. Run `flutter build linux --release`. The x64 bundle is in `build/linux/x64/release/bundle/`, with `lib/libamt_manager_core.so`. Unlock the desktop keyring before using saved credentials.

## Android

Use JDK 17, the Android SDK with Command-line Tools and its side-by-side NDK. Set `ANDROID_NDK_HOME` to the NDK directory when several versions are present. From the repository root, run

```sh
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
cargo install cargo-ndk --version 4.1.2 --locked
./scripts/build-android-rust.sh
flutter build apk --release
```

To check the Android App Bundle locally, run `flutter build appbundle --release`. Flutter uses `apkanalyzer` from Command-line Tools to check the output in `build/app/outputs/bundle/release/`.

The script targets API 24 and places the libraries under `android/app/src/main/jniLibs/`. Check `build/app/outputs/flutter-apk/app-release.apk` for both `libamt_manager_core.so` and `libc++_shared.so` under `lib/arm64-v8a/`, `lib/armeabi-v7a/` and `lib/x86_64/`. The App Bundle should contain the same paths under `base/`. The Rust library depends on the [NDK shared C++ runtime](https://developer.android.com/ndk/guides/cpp-support). A missing dependency can leave an apparently successful installation in relay mode. The release manifest needs Internet access for AMT and relay traffic. Android uses Flutter secure storage. The separate native keyring API reports that no Android backend is available.

## iOS

Use macOS with Xcode, its command line tools and the iOS SDK. Install the device target and the simulator target for your Mac.

```sh
rustup target add aarch64-apple-ios
if [ "$(uname -m)" = arm64 ]; then
  rustup target add aarch64-apple-ios-sim
else
  rustup target add x86_64-apple-ios
fi
./scripts/build-ios-rust.sh
flutter build ios --release --no-codesign
flutter build ios --simulator --debug
```

The script uses the same iOS 15 minimum as Runner. It creates `ios/Flutter/amt_manager_core.xcframework` with separate device and simulator variants. Xcode embeds the matching framework automatically. Rebuild it after editing the Rust core. Check for `Frameworks/amt_manager_core.framework/amt_manager_core` inside both `build/ios/iphoneos/Runner.app` and `build/ios/iphonesimulator/Runner.app`.

Contributor projects leave the Apple development team unset. The simulator build uses no team. Keep team identifiers and provisioning profiles out of the shared Xcode projects. Supply the project owner’s team only through a protected distribution workflow when one is available.

Both mobile release builds are unsigned. Use them for verification only. See [release requirements](releases.md) before distributing an app.

## Change the native API

The Flutter UI lives in `lib/`. `rust-core/` handles discovery, WS-MAN and console protocols. The Axum service in `relay-server/` uses the same core. Edit `rust-core/src/api/mod.rs` and regenerate the bridge with the version in `pubspec.lock`.

```sh
cargo install cargo-expand --version 1.0.132 --locked
cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked
flutter_rust_bridge_codegen generate
```

Ensure Cargo's bin directory is on `PATH`. Review and commit `lib/bridge/` and `rust-core/src/frb_generated.rs` together. Run the [checks](testing.md) before submitting.
