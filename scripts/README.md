# Mobile Build Integration

This directory contains scripts to build the Rust core library for mobile platforms and bundle it into the Flutter app.

## Android

### Prerequisites

1. **Android NDK**: Install via Android Studio or download from [developer.android.com/ndk](https://developer.android.com/ndk)
2. **Rust Android targets**: 
   ```bash
   rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
   ```
3. **cargo-ndk** (recommended): 
   ```bash
   cargo install cargo-ndk
   ```

### Building

```bash
./scripts/build-android-rust.sh
```

This will:
- Build the Rust core for all three Android ABIs (arm64-v8a, armeabi-v7a, x86_64)
- Copy the compiled `.so` libraries to `android/app/src/main/jniLibs/<abi>/`
- The Flutter app will automatically bundle these when you run `flutter build apk` or `flutter build appbundle`

### Manual Setup (without cargo-ndk)

If you don't have `cargo-ndk`, the script falls back to manual `cargo build` with the appropriate target triple. You'll need the Android NDK toolchain in your PATH.

## iOS

### Prerequisites

1. **Xcode Command Line Tools**: 
   ```bash
   xcode-select --install
   ```
2. **Rust iOS targets**:
   ```bash
   rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
   ```

### Building

```bash
./scripts/build-ios-rust.sh
```

This will:
- Build the Rust core for iOS device (ARM64)
- Build for iOS simulator (ARM64 on Apple Silicon, x86_64 on Intel)
- Create a universal static library using `lipo`
- Place it at `ios/Flutter/libamt_manager_core.a`

### Xcode Integration

After building, you need to link the static library in Xcode:

1. Open `ios/Runner.xcworkspace` in Xcode
2. Select the Runner project in the navigator
3. Go to **Build Phases** → **Link Binary With Libraries**
4. Click **+** → **Add Other...** → **Add Files...**
5. Navigate to `ios/Flutter/libamt_manager_core.a` and add it
6. In **Build Settings**, add to **Header Search Paths**:
   - `$(SRCROOT)/../rust-core/include` (if you have headers)
7. Add to **Other Linker Flags**:
   - `-lamt_manager_core`

Alternatively, you can use CocoaPods by creating a podspec that references the static library.

## Desktop

For desktop builds, just use the standard Flutter workflow:

```bash
cd rust-core
cargo build --release
cd ..
flutter run -d macos  # or linux/windows
```

The app will load the dylib/dll/so from the Rust core's target directory.

## CI/CD Integration

These scripts are designed to be used in CI/CD pipelines. Example GitHub Actions workflow:

```yaml
name: Build All Platforms

on: [push, pull_request]

jobs:
  build-android:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions-rust-lang/setup-rust-toolchain@v1
        with:
          targets: aarch64-linux-android,armv7-linux-androideabi,x86_64-linux-android
      - name: Install cargo-ndk
        run: cargo install cargo-ndk
      - name: Build Rust core
        run: ./scripts/build-android-rust.sh
      - name: Build Flutter APK
        run: |
          flutter pub get
          flutter build apk --release

  build-ios:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions-rust-lang/setup-rust-toolchain@v1
        with:
          targets: aarch64-apple-ios,aarch64-apple-ios-sim
      - name: Build Rust core
        run: ./scripts/build-ios-rust.sh
      - name: Build Flutter iOS
        run: |
          flutter pub get
          flutter build ios --release --no-codesign
```

## Troubleshooting

### Android: "linker not found"

Make sure the Android NDK is installed and `ANDROID_NDK_HOME` is set, or use `cargo-ndk` which handles this automatically.

### iOS: "undefined symbols"

Make sure you've added the static library to the linker phase in Xcode and that all required system frameworks are linked (Security, CFNetwork, etc.).

### Both: "flutter_rust_bridge not found"

Run `flutter_rust_bridge_codegen generate` first to generate the bindings, then build the Rust core.