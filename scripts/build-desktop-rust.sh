#!/usr/bin/env bash
# Build Rust core for all desktop platforms.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
RUST_CORE="$PROJECT_ROOT/rust-core"

cd "$RUST_CORE"

echo "Building Rust core for desktop..."

# Detect host platform and build accordingly
case "$(uname -s)" in
  Darwin)
    echo "  Building for macOS..."
    cargo build --locked --release
    ;;
  Linux)
    echo "  Building for Linux..."
    cargo build --locked --release
    ;;
  MINGW*|MSYS*|CYGWIN*)
    echo "  Building for Windows..."
    cargo build --locked --release
    ;;
  *)
    echo "Unknown platform: $(uname -s)"
    exit 1
    ;;
esac

echo "✓ Desktop Rust core built successfully"
echo "Location: $RUST_CORE/target/release/"

# Package the macOS dylib as a framework for Flutter Rust Bridge.
if [[ "$(uname -s)" == "Darwin" ]]; then
  FRAMEWORK="$RUST_CORE/target/release/amt_manager_core.framework"
  FRAMEWORK_VERSIONS="$FRAMEWORK/Versions/A"
  rm -rf "$FRAMEWORK"
  mkdir -p "$FRAMEWORK_VERSIONS"
  cp "$RUST_CORE/target/release/libamt_manager_core.dylib" \
    "$FRAMEWORK_VERSIONS/amt_manager_core"
  ln -s A "$FRAMEWORK/Versions/Current"
  ln -s Versions/Current/amt_manager_core "$FRAMEWORK/amt_manager_core"
  mkdir -p "$FRAMEWORK_VERSIONS/Resources"
  cat > "$FRAMEWORK_VERSIONS/Resources/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>amt_manager_core</string>
  <key>CFBundleIdentifier</key>
  <string>com.amt_manager.core</string>
  <key>CFBundleName</key>
  <string>amt_manager_core</string>
  <key>CFBundlePackageType</key>
  <string>FMWK</string>
</dict>
</plist>
EOF
  ln -s Versions/Current/Resources "$FRAMEWORK/Resources"
  install_name_tool -id \
    "@rpath/amt_manager_core.framework/Versions/A/amt_manager_core" \
    "$FRAMEWORK_VERSIONS/amt_manager_core"
  # install_name_tool changes the binary. Sign the complete bundle after
  # packaging so strict verification includes the framework resources.
  if [[ "${CODE_SIGNING_ALLOWED:-YES}" != NO ]]; then
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$FRAMEWORK"
  fi
  echo "Framework: $FRAMEWORK"
fi