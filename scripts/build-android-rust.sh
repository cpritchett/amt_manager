#!/usr/bin/env bash
# Match Flutter's three supported release ABIs and Android API floor.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root/rust-core"
out="$root/android/app/src/main/jniLibs"
if ! command -v cargo-ndk >/dev/null; then
  echo "Install cargo-ndk with cargo install cargo-ndk --locked" >&2
  exit 1
fi
cargo ndk --link-libcxx-shared --platform 24 -t arm64-v8a -t armeabi-v7a -t x86_64 -o "$out" build --locked --release
for abi in arm64-v8a armeabi-v7a x86_64; do
  test -s "$out/$abi/libamt_manager_core.so"
  test -s "$out/$abi/libc++_shared.so"
done
