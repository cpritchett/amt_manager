#!/usr/bin/env bash
# Pass a trusted, older checkout to exercise two revisions. Debug builds only.
set -euo pipefail
platform=${1:?Choose android or ios}
current=$(cd "$(dirname "$0")/.." && pwd -P)
previous=$current
if [[ $# == 2 ]]; then
  previous=$(cd "$2" && pwd -P)
  [[ -f "$previous/tool/profile_probe.dart" && -f "$previous/rust-core/Cargo.lock" ]] || {
    echo 'Expected the root of a compatible checkout' >&2
    exit 2
  }
  old=$(git -C "$previous" rev-parse HEAD)
  new=$(git -C "$current" rev-parse HEAD)
  if [[ "$old" == "$new" ]] || ! git -C "$current" merge-base --is-ancestor "$old" "$new"; then
    echo 'Expected a different, earlier commit in the candidate history' >&2
    exit 2
  fi
  echo "Testing $old -> $new"
elif [[ $# != 1 ]]; then
  echo 'Expected platform and optional earlier checkout' >&2
  exit 2
fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
case "$platform" in
  android)
    arch=${ANDROID_TARGET:-android-arm64}
    case "$arch" in
      android-arm64) abi=arm64-v8a ;;
      android-x64) abi=x86_64 ;;
      *) echo 'Expected android-arm64 or android-x64' >&2; exit 2 ;;
    esac
    target=(apk --debug --target-platform "$arch")
    output=build/app/outputs/flutter-apk/app-debug.apk
    ;;
  ios)
    target=(ios --simulator --debug)
    output=build/ios/iphonesimulator/Runner.app
    ;;
  *) echo 'Expected android or ios' >&2; exit 2 ;;
esac
build() (
  cd "$1"
  if [[ "$platform" == ios ]]; then
    export XCODE_XCCONFIG_FILE="$current/tool/simulator.xcconfig"
  fi
  if [[ "$previous" != "$current" ]]; then
    # Cargo can reuse the other checkout's cdylib when the crate version
    # and target directory are identical, even across different commits.
    export CARGO_TARGET_DIR="$PWD/rust-core/target"
    flutter pub get --enforce-lockfile
    if [[ "$platform" == ios ]]; then
      # Build each revision's Rust sources with the candidate's packaging script.
      bash "$current/scripts/build-ios-rust.sh" --simulator-only "$PWD"
    else
      (cd rust-core && cargo ndk --link-libcxx-shared --platform 24 -t "$abi" \
        -o ../android/app/src/main/jniLibs build --locked --release)
    fi
  fi
  flutter build "${target[@]}" --no-pub --build-number="$2" \
    --dart-define=DISPOSABLE_PROFILE=true --dart-define=PROFILE_UPGRADE=true \
    --dart-define=ROTATE_PROFILE="$3" -t tool/profile_probe.dart
  if [[ "$platform" == ios ]]; then
    [[ $(plutil -extract CFBundleIdentifier raw "$output/Info.plist") == com.example.amtManager ]]
    [[ $(plutil -extract CFBundleVersion raw "$output/Info.plist") == "$2" ]]
  else
    metadata=$("${ANDROID_HOME:?}/build-tools/36.1.0/aapt" dump badging "$output")
    [[ "$metadata" == "package: name='com.example.amt_manager' versionCode='$2' "* ]]
  fi
  echo "Verified $platform app identity and build $2"
)
build "$previous" 41 false
first="$tmp/${output##*/}"
cp -R "$previous/$output" "$first"
build "$current" 42 true
bash "$current/scripts/test-$platform-profile.sh" "$first" "$current/$output" --upgrade
