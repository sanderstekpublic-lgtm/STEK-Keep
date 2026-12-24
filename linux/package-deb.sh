#!/bin/sh
# Run after flutter build linux --release on Ubuntu 24.04 amd64.
set -eu
cd "$(dirname "$0")/.."

bundle=build/linux/x64/release/bundle
if [ "$(dpkg --print-architecture)" != amd64 ] || [ ! -x "$bundle/keep" ]; then
  echo "Build the Linux x64 release bundle on Ubuntu amd64 first." >&2
  exit 1
fi

# The package name below says K. Stop on any other stage.
named=$(sed -n '1s/^# Keep [^ ]* \([A-Za-z]*\).*/\1/p' PRODUCT-VERSION.md)
if [ "$named" != K ]; then
  echo "PRODUCT-VERSION.md names the stage '$named'. This script labels its package K. Change it for another stage." >&2
  exit 1
fi

version=$(sed -n 's/^version: //p' pubspec.yaml | tr -d '\r')
release=${version%+*}
build=${version#*+}
output="build/linux/Keep-K-$release-Ubuntu-amd64.deb"
# The epoch ranks 1.1.0 above the release candidates, which went up to 2.x.
debian="1:${release}+${build}-1"
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT

install -d "$stage/DEBIAN" "$stage/usr/lib/sanderstek-keep" "$stage/usr/bin" \
  "$stage/usr/share/applications" "$stage/usr/share/pixmaps" "$stage/usr/share/doc/sanderstek-keep"
cp -a "$bundle/." "$stage/usr/lib/sanderstek-keep/"
ln -s ../lib/sanderstek-keep/keep "$stage/usr/bin/sanderstek-keep"
install -m644 assets/keep-mark.png "$stage/usr/share/pixmaps/com.sanderstek.keep.png"
install -m644 LICENSE.md "$stage/usr/share/doc/sanderstek-keep/copyright"
install -m644 LICENSE PRIVACY.md THIRD-PARTY.md "$stage/usr/share/doc/sanderstek-keep/"
cat > "$stage/usr/share/applications/com.sanderstek.keep.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Keep
Comment=Write and roleplay with your Figures
Exec=sanderstek-keep
Icon=com.sanderstek.keep
Terminal=false
Categories=Game;RolePlaying;
DESKTOP
cat > "$stage/DEBIAN/control" <<CONTROL
Package: sanderstek-keep
Version: ${debian}
Architecture: amd64
Maintainer: SandersTek <370295402+sanderstekpublic-lgtm@users.noreply.github.com>
Section: games
Priority: optional
Installed-Size: $(du -sk "$stage/usr" | cut -f1)
Depends: libc6, libstdc++6, libgcc-s1, libgtk-3-0t64, libsecret-1-0, libssl3t64, libegl1, libgl1, libgstreamer1.0-0, libgstreamer-plugins-base1.0-0, gstreamer1.0-plugins-base, gstreamer1.0-plugins-good, gnome-keyring | org.freedesktop.secrets
Homepage: https://github.com/sanderstekpublic-lgtm/STEK-Keep
Description: Private AI roleplay and companionship for adults
 Keep stores Figures and conversations in an encrypted local vault and
 connects to the model provider you select.
CONTROL
chmod 755 "$stage"
dpkg-deb -Zxz --root-owner-group --build "$stage" "$output"
