#!/usr/bin/env bash
# Never contact the caller's keyring. Use an isolated home, runtime and session bus.
set -euo pipefail
target=${1:?Pass the profile probe executable or --service-only}
if [[ $target != --service-only ]]; then
  target=$(realpath "$target")
  [[ -x "$target" ]]
fi
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
export HOME=$root XDG_RUNTIME_DIR=$root/run XDG_DATA_HOME=$root/data
export XDG_CONFIG_HOME=$root/config XDG_CACHE_HOME=$root/cache
unset DBUS_SESSION_BUS_ADDRESS GNOME_KEYRING_CONTROL GNOME_KEYRING_PID
mkdir -m 700 "$root"/{run,data,config,cache,Documents}
printf 'XDG_DOCUMENTS_DIR="$HOME/Documents"\n' > "$root/config/user-dirs.dirs"
dbus-run-session -- bash -eu -o pipefail -s -- "$target" <<'SESSION'
# Use a generated disposable unlock value. Do not print secret-tool results.
head -c 32 /dev/urandom | base64 | tr -d '\n' | gnome-keyring-daemon --unlock --components=secrets >/dev/null
printf 'sample' | timeout 15 secret-tool store --label='AMT profile probe' amt probe
[[ $(timeout 15 secret-tool lookup amt probe) == sample ]]
bad_bus="unix:path=$HOME/offline"
if DBUS_SESSION_BUS_ADDRESS="$bad_bus" timeout 10 secret-tool lookup amt probe >/dev/null 2>&1; then
  echo 'Unexpected access to Secret Service' >&2
  exit 1
fi
[[ $(timeout 15 secret-tool lookup amt probe) == sample ]]
echo 'Disposable Secret Service write, outage and recovery passed'
if [[ $1 == --service-only ]]; then exit 0; fi
app=$1
probe() {
  local report="$HOME/Documents/amt-probe-result"
  rm -f "$report"
  DBUS_SESSION_BUS_ADDRESS="$2" timeout 60 "$app"
  [[ -s "$report" && $(cat "$report") == "$1" ]] || { echo "Expected $1" >&2; exit 1; }
  echo "Profile check passed ($1)"
}
probe created "$DBUS_SESSION_BUS_ADDRESS"
probe retained "$DBUS_SESSION_BUS_ADDRESS"
probe unavailable "$bad_bus"
probe retained "$DBUS_SESSION_BUS_ADDRESS"
SESSION
