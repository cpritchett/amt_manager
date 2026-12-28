#!/usr/bin/env bash
# Build Rust core for iOS and bundle into the Flutter app.
# Requires: Xcode command line tools, iOS SDK.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
RUST_CORE="$PROJECT_ROOT/rust-core"
IOS_LIBS="$PROJECT_ROOT/ios/Flutter"

cd "$RUST_CORE"

echo "Building Rust core for iOS..."

# Build for iOS device (ARM64)
echo "  Building for iOS device (aarch64-apple-ios)..."
cargo build --release --target aarch64-apple-ios

# Build for iOS simulator (x86_64 on Intel Macs, ARM64 on Apple Silicon)
if [[ $(uname -m) == "arm64" ]]; then
  echo "  Building for iOS simulator (aarch64-apple-ios-sim)..."
  cargo build --release --target aarch64-apple-ios-sim
else
  echo "  Building for iOS simulator (x86_64-apple-ios)..."
  cargo build --release --target x86_64-apple-ios
fi

# Create universal library for device + simulator using lipo
echo "  Creating universal library..."
mkdir -p "$IOS_LIBS"

if [[ $(uname -m) == "arm64" ]]; then
  # Apple Silicon: combine device + simulator ARM64
  lipo -create \
    "target/aarch64-apple-ios/release/libamt_manager_core.a" \
    "target/aarch64-apple-ios-sim/release/libamt_manager_core.a" \
    -output "$IOS_LIBS/libamt_manager_core.a"
else
  # Intel: just use device library (simulator needs separate handling)
  cp "target/aarch64-apple-ios/release/libamt_manager_core.a" \
     "$IOS_LIBS/libamt_manager_core.a"
fi

echo "✓ iOS Rust core library bundled successfully"
echo "Location: $IOS_LIBS/libamt_manager_core.a"
echo ""
echo "Next steps:"
echo "  1. Add the static library to your Xcode project"
echo "  2. Link it in Build Phases > Link Binary With Libraries"
echo "  3. Add header search paths if needed"