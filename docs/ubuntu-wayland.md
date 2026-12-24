# Keep K1.1.2 on desktop Linux

## Ubuntu 24.04 x86-64 on Wayland

Paste this line into a terminal, then open **Keep** from your app menu. The terminal launcher is `sanderstek-keep`.

```sh
wget -qO- https://github.com/sanderstekpublic-lgtm/STEK-Keep/raw/main/Install-Ubuntu.sh | sh
```

The [installer](../Install-Ubuntu.sh) adds Keep’s software source to Ubuntu and installs Keep from it with `apt`, which asks for your password. The source is a signed package list on GitHub Pages. The installer checks the signing key against the one it expects before it adds it, and `apt` refuses a list signed by any other key. From then on a new Keep arrives with your other updates, in Software Updater or `sudo apt upgrade`, and Ubuntu asks that source for Keep’s package list whenever it looks for updates. Ubuntu’s unattended upgrades install from Ubuntu’s own archives only, so they leave Keep for you to update. If you installed Keep before RC 1.0.13, run the line once more to get the software source.

**If you installed Keep before build 2114,** run that line once more. The software source those builds added no longer answers: `sudo apt update` reports an error for it, and Keep gets no updates until you do. The installer writes the new source and key over the old ones (`/etc/apt/sources.list.d/sanderstek-keep.sources` and `/usr/share/keyrings/sanderstek-keep.gpg`) and installs the current build. Your vault in `~/.local/share/com.sanderstek.keep` and its key are not touched.

To stop the updates and keep the version you have:

```sh
sudo rm /etc/apt/sources.list.d/sanderstek-keep.sources /usr/share/keyrings/sanderstek-keep.gpg
```

Add `-s -- 1.1.2` after `sh` to install one named release from its GitHub release page. That path checks the `.deb` against its published SHA-256 checksum and does not add the software source.

To install without the installer, download the [Ubuntu package](https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases/download/v1.1.2/Keep-K-1.1.2-Ubuntu-amd64.deb) and its [SHA-256 checksum](https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases/download/v1.1.2/Keep-K-1.1.2-Ubuntu-amd64.deb.sha256) into one directory and run

```sh
sha256sum -c Keep-K-1.1.2-Ubuntu-amd64.deb.sha256 &&
  sudo apt install ./Keep-K-1.1.2-Ubuntu-amd64.deb
```

Want to build it yourself? The recipe follows. We help troubleshoot the Ubuntu build. You handle any distro packages you make from it.

## Install the toolchain

Use Ubuntu 24.04 LTS on x86-64. Build as your regular user. These commands need network access to Ubuntu, Flutter, pub.dev and the pinned native dependencies.

```sh
sudo apt update
sudo apt install build-essential clang cmake ninja-build pkg-config git curl \
  ca-certificates unzip xz-utils zip libgtk-3-dev liblzma-dev libssl-dev \
  libsecret-1-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  gnome-keyring gstreamer1.0-plugins-good
```

Use the Linux SDK for Flutter **3.50.4**, which includes Dart **3.14.4**. If you already have it, put its `bin` on your path and skip the download. Otherwise, from an empty directory you own:

```sh
curl -fLO https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.50.4-stable.tar.xz
echo '42e2c5ae1fb14b1653570b17d5f7b30d11cc3fb412d03e695ef8150bb8abf468  flutter_linux_3.50.4-stable.tar.xz' | sha256sum --check
tar -xf flutter_linux_3.50.4-stable.tar.xz
export PATH="$PWD/flutter/bin:$PATH"
flutter --version
```

## Build and launch

Start in the directory containing `pubspec.yaml`. This source snapshot includes the recipe for the Debian package. Building it requires no archive key or GitHub sign-in.

```sh
flutter pub get --enforce-lockfile
flutter build linux --release --no-pub
GDK_BACKEND=wayland ./build/linux/x64/release/bundle/keep
```

Launch from a terminal inside your logged-in Wayland desktop. Keep uses your session's Secret Service keyring to reopen the encrypted vault. On Ubuntu GNOME, unlock your login keyring if prompted. If GTK says it cannot open a display, check `echo "$WAYLAND_DISPLAY"` in that terminal.

To make the `.deb`, run `sh linux/package-deb.sh` from the checkout after the Flutter build. It writes the package under `build/linux/`. To move the unpackaged app, copy the entire `build/linux/x64/release/bundle/` directory. The executable needs its sibling `lib/` and `data/` directories.


## Fedora and Arch

- **Fedora.** Download the Ubuntu package above. With `alien` and the RPM build tools installed, run `alien --to-rpm --keep-version ./Keep-K-1.1.2-Ubuntu-amd64.deb`. Check the resulting RPM's dependencies on your Fedora release before installing it. [Alien manual](https://manpages.debian.org/trixie/alien/alien.1p.en.html).
- **Arch.** Use the same source tree, install the Arch equivalents of the Ubuntu build dependencies above, and use the pinned Flutter SDK and build commands. If you write a PKGBUILD, package the whole `bundle/` directory. We know you already had an editor open.

## Build help

Post the source tag, your Ubuntu version from `/etc/os-release`, `uname -m`, `flutter --version`, the command that failed and its first useful error in [r/Keep_SandersTek](https://www.reddit.com/r/Keep_SandersTek/). Remove personal paths, credentials, prompts and vault contents before posting.
