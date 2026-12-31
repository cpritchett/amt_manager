#!/usr/bin/env bash
# Keep the device and simulator variants separate, even on ARM64 hosts.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ ${1:-} == --simulator-only && $# == 2 ]]; then
  root=$(cd "$2" && pwd -P)
fi
cd "$root/rust-core"
export IPHONEOS_DEPLOYMENT_TARGET=15.0
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/target}"
name=amt_manager_core
out="$root/ios/Flutter/$name.xcframework"
stage="$(mktemp -d "$root/ios/Flutter/.rust-XXXXXX")"
trap 'rm -r "$stage"' EXIT

sim=x86_64-apple-ios
if [[ "$(uname -m)" == arm64 ]]; then sim=aarch64-apple-ios-sim; fi
frameworks=()
targets=(aarch64-apple-ios "$sim")
case ${1:-} in
  --simulator-only) targets=("$sim") ;;
  '') ;;
  *) echo 'Expected --simulator-only or no arguments' >&2; exit 2 ;;
esac
for target in "${targets[@]}"; do
  cargo rustc --locked --release --target "$target" --lib --crate-type cdylib -- \
    -C "link-arg=-Wl,-install_name,@rpath/$name.framework/$name"
  bundle="$stage/$target/$name.framework"
  mkdir -p "$bundle"
  cp "$CARGO_TARGET_DIR/$target/release/lib$name.dylib" "$bundle/$name"
  cat >"$bundle/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleIdentifier</key><string>com.amt-manager.core</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>MinimumOSVersion</key><string>$IPHONEOS_DEPLOYMENT_TARGET</string>
</dict></plist>
PLIST
  frameworks+=(-framework "$bundle")
done

xcodebuild -create-xcframework "${frameworks[@]}" -output "$stage/$name.xcframework"
if [[ -d "$out" ]]; then mv "$out" "$stage/previous"; fi
mv "$stage/$name.xcframework" "$out"
