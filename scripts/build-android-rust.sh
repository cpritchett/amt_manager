#!/usr/bin/env bash
# Build Rust core for Android and bundle into the Flutter app.
# Requires: cargo-ndk (cargo install cargo-ndk) or Android NDK in PATH.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
RUST_CORE="$PROJECT_ROOT/rust-core"
ANDROID_JNI_LIBS="$PROJECT_ROOT/android/app/src/main/jniLibs"

cd "$RUST_CORE"

# Android ABIs to build for
ABIS=("arm64-v8a" "armeabi-v7a" "x86_64")

# Map ABI names to Rust target triples
declare -A TARGETS=(
  ["arm64-v8a"]="aarch64-linux-android"
  ["armeabi-v7a"]="armv7-linux-androideabi"
  ["x86_64"]="x86_64-linux-android"
)

echo "Building Rust core for Android..."

for ABI in "${ABIS[@]}"; do
  TARGET="${TARGETS[$ABI]}"
  echo "  Building for $ABI ($TARGET)..."
  
  # Use cargo-ndk if available, otherwise fall back to manual NDK invocation
  if command -v cargo-ndk &> /dev/null; then
    cargo ndk -t "$ABI" -o "../android/app/src/main/jniLibs" build --release
  else
    # Manual build with cargo
    cargo build --release --target "$TARGET"
    
    # Copy the built library
    mkdir -p "$ANDROID_JNI_LIBS/$ABI"
    cp "target/$TARGET/release/libamt_manager_core.so" \
       "$ANDROID_JNI_LIBS/$ABI/libamt_manager_core.so"
  fi
done

echo "✓ Android Rust core libraries bundled successfully"
echo "Location: $ANDROID_JNI_LIBS"