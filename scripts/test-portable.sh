#!/usr/bin/env bash
# Rehearse only trusted, extracted Linux bundles in an isolated prefix.
set -euo pipefail
first=${1:?Pass an extracted bundle and optionally its replacement}
next=${2:-$first}
prefix=$(mktemp -d)
trap 'rm -rf -- "$prefix"' EXIT
mkdir "$prefix/profile"
printf 'retained\n' > "$prefix/profile/setting"
activate_bundle() {
  local name=$1
  for file in amt_manager lib/libamt_manager_core.so lib/libflutter_linux_gtk.so lib/libsqlite3.so data/icudtl.dat; do
    [[ -s "$prefix/$name/$file" ]] || return 1
  done
  [[ -x "$prefix/$name/amt_manager" ]] || return 1
  ln -s "$name" "$prefix/staged"
  mv -Tf "$prefix/staged" "$prefix/current"
}
cp -a "$first" "$prefix/previous"
activate_bundle previous
cp -a "$next" "$prefix/broken"
for library in libamt_manager_core.so libsqlite3.so; do
  mv "$prefix/broken/lib/$library" "$prefix/parked"
  if activate_bundle broken; then exit 1; fi
  [[ $(readlink "$prefix/current") == previous ]]
  mv "$prefix/parked" "$prefix/broken/lib/$library"
done
cp -a "$next" "$prefix/candidate"
activate_bundle candidate
cmp "$next/amt_manager" "$prefix/current/amt_manager"
activate_bundle previous
[[ $(readlink "$prefix/current") == previous ]]
cmp "$first/amt_manager" "$prefix/current/amt_manager"
rm "$prefix/current"
rm -r "$prefix/previous" "$prefix/candidate" "$prefix/broken"
[[ $(cat "$prefix/profile/setting") == retained ]]
echo 'Installation, rejected upgrade, replacement, rollback and removal passed'
