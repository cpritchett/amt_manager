#!/usr/bin/env bash
# Use a fresh, headless virtual device. Never fall back to the default adb target.
set -euo pipefail
apk=${1:?Pass a debug APK of tool/profile_probe.dart}
replacement=${2:-$apk}
image=${AMT_SYSTEM_IMAGE:-android-36.1/google_apis_playstore/arm64-v8a}
: "${ANDROID_HOME:?Set ANDROID_HOME}"
[[ -f "$ANDROID_HOME/system-images/$image/system.img" ]]
port=${AMT_EMULATOR_PORT:-5588}
serial=emulator-$port
adb start-server
if adb devices | cut -f1 | grep -Fxq "$serial"; then echo "$serial is in use" >&2; exit 1; fi
tmp=$(mktemp -d)
export ANDROID_AVD_HOME="$tmp" ANDROID_EMULATOR_HOME="$tmp/home"
name=amt_$$
mkdir "$tmp/home" "$tmp/$name.avd"
printf 'path=%s\ntarget=%s\n' "$tmp/$name.avd" "${image%%/*}" > "$tmp/$name.ini"
cat >"$tmp/$name.avd/config.ini" <<CONFIG
AvdId=$name
abi.type=${image##*/}
hw.cpu.arch=$(if [[ $image == */arm64-v8a ]]; then echo arm64; else echo x86_64; fi)
hw.cpu.ncore=2
hw.ramSize=2048
hw.lcd.width=720
hw.lcd.height=1280
hw.lcd.density=320
disk.dataPartition.size=2G
image.sysdir.1=system-images/$image/
CONFIG
emulator -avd "$name" -port "$port" -no-window -no-audio -no-snapshot -no-boot-anim -gpu swiftshader_indirect >"$tmp/boot" 2>&1 &
pid=$!
cleanup() {
  kill "$pid" 2>/dev/null || true
  wait "$pid" || true
  rm -rf -- "$tmp"
}
trap cleanup EXIT
device() { adb -s "$serial" "$@"; }
for _ in {1..180}; do
  if ! kill -0 "$pid" 2>/dev/null; then echo 'Emulator exited' >&2; exit 1; fi
  if [[ $(device shell getprop sys.boot_completed 2>/dev/null) == 1 ]]; then break; fi
  sleep 1
done
[[ $(device shell getprop sys.boot_completed) == 1 ]]
[[ $(device emu avd name | head -1 | tr -d '\r') == "$name" ]]
package=com.example.amt_manager
report=app_flutter/amt-probe-result
probe() {
  device shell run-as "$package" rm -f "$report"
  device shell am start -W -n "$package/.MainActivity" >/dev/null
  for _ in {1..60}; do
    if device shell run-as "$package" test -s "$report"; then
      device shell am force-stop "$package"
      [[ $(device shell run-as "$package" cat "$report") == "$1" ]] || { echo "Unexpected result for $2" >&2; exit 1; }
      echo "$2 passed"
      return
    fi
    sleep 1
  done
  echo "Timed out during $2" >&2
  exit 1
}
device install -t "$apk"
probe created 'First launch'
probe retained 'Cold restart'
device install -t -r "$replacement"
if [[ ${3:-} == --upgrade ]]; then
  probe upgraded 'Upgrade and key rotation'
  probe reopened 'Cold restart after upgrade'
else
  probe retained 'Replacement'
fi
