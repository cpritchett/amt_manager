#!/usr/bin/env bash
# Run from the repository root after installing the pinned Rust toolchain.
set -euo pipefail
if [[ ${1:-} != --local ]]; then
  tmp=$(mktemp -d)
  trap 'rm -r "$tmp"' EXIT
  archive=cargo-deny-0.22.3-x86_64-unknown-linux-musl
  curl --fail --location --retry 3 \
    "https://github.com/EmbarkStudios/cargo-deny/releases/download/0.22.3/$archive.tar.gz" \
    -o "$tmp/deny.tar.gz"
  echo "f035cdae94653ba549241b4ef9e442b35649e9f7f5c1ee462381571763a9ff8c  $tmp/deny.tar.gz" | sha256sum --check
  tar -xzf "$tmp/deny.tar.gz" -C "$tmp" "$archive/cargo-deny"
  export PATH="$tmp/$archive:$PATH"
fi
for crate in rust-core relay-server; do
  cargo deny --config deny.toml --manifest-path "$crate/Cargo.toml" --locked check licenses advisories
done
