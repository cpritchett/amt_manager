#!/usr/bin/env bash
# Build two test revisions from this checkout. No distribution keys.
set -euo pipefail
platform=${1:?Choose android or ios}
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
case "$platform" in
  android)
    target=(apk --debug --target-platform "${ANDROID_TARGET:-android-arm64}")
    output=build/app/outputs/flutter-apk/app-debug.apk
    ;;
  ios)
    target=(ios --simulator --debug)
    export XCODE_XCCONFIG_FILE="$PWD/tool/simulator.xcconfig"
    output=build/ios/iphonesimulator/Runner.app
    ;;
  *) echo 'Expected android or ios' >&2; exit 2 ;;
esac
build() {
  flutter build "${target[@]}" --no-pub --build-number="$1" \
    --dart-define=DISPOSABLE_PROFILE=true --dart-define=PROFILE_UPGRADE=true \
    --dart-define=ROTATE_PROFILE="$2" -t tool/profile_probe.dart
}
build 41 false
first="$tmp/${output##*/}"
cp -R "$output" "$first"
build 42 true
bash "scripts/test-$platform-profile.sh" "$first" "$output" --upgrade
