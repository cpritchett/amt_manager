#!/usr/bin/env bash
# Run from the project root after building both debug crates into CARGO_TARGET_DIR.
set -euo pipefail
sim=${1:?Supply the absolute path to the amtsim executable}
target=${CARGO_TARGET_DIR:?Set CARGO_TARGET_DIR to the absolute Cargo build directory}
[[ $sim == /* && -x $sim && $target == /* ]] || exit 2
case "$(uname -s)" in
  Darwin) extension=dylib ;;
  Linux) extension=so ;;
  *) echo 'Requires macOS or Linux' >&2; exit 2 ;;
esac
export AMT_TEST_CORE="$target/debug/libamt_manager_core.$extension"
export AMT_TEST_RELAY="$target/debug/amt_manager-relay"
test -s "$AMT_TEST_CORE"
test -x "$AMT_TEST_RELAY"

listening() { (: > /dev/tcp/127.0.0.1/26992) 2>/dev/null; }
if listening; then
  echo 'Port 26992 is already in use. Stop the other listener first.' >&2
  exit 1
fi

state=$(mktemp -d)
(cd "$state" && exec "$sim" -listen 127.0.0.1:26992) &
pid=$!
cleanup() {
  kill "$pid" 2>/dev/null || true
  wait "$pid" || true
  rm -rf "$state"
}
trap cleanup EXIT
for _ in {1..100}; do
  kill -0 "$pid"
  if listening; then break; fi
  sleep 0.1
done
listening || { echo 'AMT simulator did not start' >&2; exit 1; }
AMTSIM_TEST_PASSWORD=password cargo test --locked --manifest-path rust-core/Cargo.toml --test amtsim -- --ignored
flutter test --no-pub test/amtsim_capability_test.dart test/relay_identity_test.dart
