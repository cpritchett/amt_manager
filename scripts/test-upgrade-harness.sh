#!/usr/bin/env bash
# Exercise the two-checkout Android driver without a device or signing keys.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P)
export PATH="$tmp/bin:$PATH" ANDROID_HOME="$tmp/sdk" CARGO_TARGET_DIR="$tmp/shared"
mkdir -p "$tmp/bin" "$ANDROID_HOME/build-tools/36.1.0" "$tmp/current/scripts"
for tree in current previous; do
  mkdir -p "$tmp/$tree"/{rust-core,tool}
  touch "$tmp/$tree/tool/profile_probe.dart" "$tmp/$tree/rust-core/Cargo.lock"
done
cp test-mobile-upgrade.sh "$tmp/current/scripts/"
cat >"$tmp/bin/git" <<'STUB'
#!/usr/bin/env bash
case "$3" in
  rev-parse) basename "$2" ;;
  merge-base) [[ "$5" == previous && "$6" == current ]] ;;
  *) exit 2 ;;
esac
STUB
cat >"$tmp/bin/cargo" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == ndk && "$CARGO_TARGET_DIR" == "$PWD/target" ]]
STUB
cat >"$tmp/bin/flutter" <<'STUB'
#!/usr/bin/env bash
set -eu
if [[ "$1" == pub ]]; then exit 0; fi
number=41
rotate=false
if [[ "$PWD" == */current ]]; then number=42; rotate=true; fi
[[ "$*" == *"--build-number=$number "* && "$*" == *"--dart-define=ROTATE_PROFILE=$rotate "* ]]
mkdir -p build/app/outputs/flutter-apk
echo "$number" >build/app/outputs/flutter-apk/app-debug.apk
STUB
cat >"$ANDROID_HOME/build-tools/36.1.0/aapt" <<'STUB'
#!/usr/bin/env bash
echo "package: name='com.example.amt_manager' versionCode='${WRONG_VERSION:-$(cat "$3")}' versionName='test'"
STUB
cat >"$tmp/current/scripts/test-android-profile.sh" <<'STUB'
set -eu
[[ $(cat "$1") == 41 && $(cat "$2") == 42 && "$3" == --upgrade ]]
STUB
chmod +x "$tmp/bin/"* "$ANDROID_HOME/build-tools/36.1.0/aapt"
driver="$tmp/current/scripts/test-mobile-upgrade.sh"
bash "$driver" android "$tmp/previous"
if bash "$driver" android "$tmp/current"; then exit 1; fi
if WRONG_VERSION=41 bash "$driver" android "$tmp/previous"; then exit 1; fi
echo 'Separate native builds, rotation flags and version checks passed'
