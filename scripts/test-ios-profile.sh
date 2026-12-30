#!/usr/bin/env bash
# Use only a new simulator created by this run.
set -euo pipefail
app=${1:?Pass a simulator build of tool/profile_probe.dart}
replacement=${2:-$app}
id=com.example.amtManager
device=$(xcrun simctl create "AMT profile $$" "${SIM_DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-16}" "${SIM_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-26-5}")
cleanup() {
  xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
  xcrun simctl delete "$device"
}
trap cleanup EXIT
xcrun simctl bootstatus "$device" -b >/dev/null
probe() {
  local home report
  home=$(xcrun simctl get_app_container "$device" "$id" data)
  report="$home/Documents/amt-probe-result"
  [[ "$home" == /* && -d "$home" ]]
  rm -f "$report"
  for attempt in {1..5}; do
    if xcrun simctl launch "$device" "$id" >/dev/null; then break; fi
    [[ $attempt -lt 5 ]] || return 1
    sleep 2
  done
  for _ in {1..60}; do
    if [[ -s "$report" ]]; then
      xcrun simctl terminate "$device" "$id"
      [[ $(cat "$report") == "$1" ]] || { echo "Unexpected result for $2" >&2; exit 1; }
      echo "$2 passed"
      return
    fi
    sleep 1
  done
  echo "Timed out during $2" >&2
  exit 1
}
xcrun simctl install "$device" "$app"
probe created 'First launch'
probe retained 'Cold restart'
xcrun simctl install "$device" "$replacement"
if [[ ${3:-} == --upgrade ]]; then
  probe upgraded 'Upgrade and key rotation'
  probe reopened 'Cold restart after upgrade'
else
  probe retained 'Replacement'
fi
