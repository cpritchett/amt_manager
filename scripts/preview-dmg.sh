#!/usr/bin/env bash
# Exercise the ad hoc build without using an identity, notarization or Finder.
set -euo pipefail
app=${1:?Pass the trusted ad hoc AMT Manager.app}
out=${2:?Pass the destination .dmg}
[[ $(basename "$app") == 'AMT Manager.app' && ! -e "$out" ]]
verify() {
  codesign --verify --deep --strict "$1"
  codesign -dv "$1" 2>&1 | grep -Fxq 'Signature=adhoc'
  [[ -x "$1/Contents/MacOS/AMT Manager" ]]
}
verify "$app"
tmp=$(mktemp -d)
mounted=false
cleanup() {
  if $mounted; then hdiutil detach "$tmp/media" || return 1; fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT
mkdir "$tmp/stage" "$tmp/media"
ditto "$app" "$tmp/stage/AMT Manager.app"
ln -s /Applications "$tmp/stage/Applications"
hdiutil create -quiet -volname 'AMT Manager Preview' -srcfolder "$tmp/stage" \
  -fs HFS+ -format UDZO "$tmp/preview.dmg"
hdiutil verify -quiet "$tmp/preview.dmg"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$tmp/media" "$tmp/preview.dmg"
mounted=true
[[ $(readlink "$tmp/media/Applications") == /Applications ]]
ditto "$tmp/media/AMT Manager.app" "$tmp/AMT Manager.app"
verify "$tmp/AMT Manager.app"
cmp "$app/Contents/Info.plist" "$tmp/AMT Manager.app/Contents/Info.plist"
mv "$tmp/preview.dmg" "$out"
echo 'Verified an extracted, ad hoc preview'
