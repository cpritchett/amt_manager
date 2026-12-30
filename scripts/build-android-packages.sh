#!/usr/bin/env bash
# Retry only the affected unsigned package, after Flutter's own quick retry.
set -euo pipefail
log=$(mktemp)
trap 'rm -f "$log"' EXIT

for package in apk appbundle; do
  if flutter build "$package" --release 2>&1 | tee "$log"; then
    continue
  else
    status=$?
  fi
  if ! grep -Eq "Could not (GET|HEAD) 'https://repo[.]maven[.]apache[.]org/[^']+'[.] Received status code 429 " "$log"; then
    exit "$status"
  fi
  echo "Maven Central rate limited the $package build. Retrying once in 60 seconds." >&2
  sleep 60
  flutter build "$package" --release
done
