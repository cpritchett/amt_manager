#!/usr/bin/env bash
# Target the Ubuntu 24.04 x64 runner. Never install into the host root.
set -euo pipefail
bundle=${1:?Pass the Flutter Linux x64 release bundle}
out=${2:?Pass the destination .deb}
[[ ! -e "$out" && -x "$bundle/amt_manager" ]]
for f in lib/{libamt_manager_core,libflutter_linux_gtk,libapp,libsqlite3}.so data/icudtl.dat; do
  [[ -s "$bundle/$f" ]] || { echo "Missing $f" >&2; exit 1; }
done
readelf -h "$bundle/amt_manager" | grep -q 'Advanced Micro Devices X86-64'
version=$(sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)$/\1+\2/p' pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]]
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
pkg=$tmp/pkg
name=amt-manager-preview
base=opt/$name
mkdir -p "$pkg/DEBIAN" "$pkg/$base" "$pkg/usr/share/applications"
cp -a "$bundle/." "$pkg/$base/"
install -Dm644 assets/amt-manager.svg "$pkg/usr/share/icons/hicolor/scalable/apps/$name.svg"
install -Dm644 LICENSE "$pkg/usr/share/doc/$name/copyright"
cat >"$pkg/usr/share/applications/$name.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=AMT Manager Preview
Exec=/$base/amt_manager
Icon=$name
Categories=System;Network;
Terminal=false
DESKTOP
cat >"$pkg/DEBIAN/control" <<CONTROL
Package: $name
Version: $version
Architecture: amd64
Maintainer: AMT Manager contributors <noreply@github.com>
Depends: libc6, libgtk-3-0t64, libsecret-1-0, libssl3t64, libstdc++6, libgbm1, libdrm2, libxcomposite1, libxdamage1, libxrandr2, libxfixes3, libepoxy0, libwayland-egl1
Recommends: gnome-keyring
Description: AMT Manager desktop installation preview for Ubuntu 24.04
CONTROL
dpkg-deb --root-owner-group -Zgzip -z2 --build "$pkg" "$tmp/preview.deb"
[[ $(dpkg-deb -f "$tmp/preview.deb" Version) == "$version" ]]
root=$tmp/target
mkdir -p "$root/var/lib/dpkg/"{updates,info,triggers}
touch "$root/var/lib/dpkg/status"
# Exercise dpkg's file replacement and removal without running maintainer scripts.
for pass in 1 2; do
  dpkg --log="$tmp/dpkg.log" --root="$root" --force-not-root --unpack "$tmp/preview.deb"
  diff -qr "$bundle" "$root/$base"
  [[ -x "$root/$base/amt_manager" ]]
done
dpkg --log="$tmp/dpkg.log" --root="$root" --force-not-root --remove "$name"
[[ ! -e "$root/$base" && ! -e "$root/usr/share/applications/$name.desktop" ]]
mv "$tmp/preview.deb" "$out"
echo 'Verified package, replacement and removal in a private dpkg root'
