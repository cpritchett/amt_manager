#!/usr/bin/env bash
# GitHub Actions on Linux, macOS and Windows (Git Bash).
set -euo pipefail
version=3.50.4
revision=fd84ba6db81a704a5cc59ea539c3ecc244c930b3
sdk="${RUNNER_TEMP:?}/flutter"
if [[ ${RUNNER_OS:-} == Windows ]]; then
  sdk=$(cygpath -m "$sdk")
fi

# Verify the tag before checking out or executing any SDK code.
git clone --quiet --no-checkout --depth 1 --single-branch --branch "$version" \
  --config core.autocrlf=false https://github.com/flutter/flutter.git "$sdk"
if [[ $(git -C "$sdk" rev-parse "refs/tags/$version^{commit}") != "$revision" ]]; then
  echo "Flutter $version does not match the pinned revision." >&2
  exit 1
fi
git -C "$sdk" checkout --quiet --detach "$revision"
printf 'FLUTTER_ROOT=%s\nFLUTTER_REVISION=%s\n' "$sdk" "$revision" >> "${GITHUB_ENV:?}"
printf '%s/bin\n' "$sdk" >> "${GITHUB_PATH:?}"
