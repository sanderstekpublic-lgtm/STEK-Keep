#!/bin/sh
# Installs or updates Keep on Ubuntu 24.04 amd64.
#
# Latest release, from a terminal:
#   wget -qO- https://github.com/sanderstekpublic-lgtm/STEK-Keep/raw/main/Install-Ubuntu.sh | sh
#
# This adds Keep's software source to Ubuntu and installs Keep from it. From
# then on Ubuntu updates Keep together with the rest of the system, and asks
# that source for Keep's package list whenever it looks for updates. To stop
# that and keep the installed version:
#   sudo rm /etc/apt/sources.list.d/sanderstek-keep.sources /usr/share/keyrings/sanderstek-keep.gpg
#
# A named release, without the software source:
#   wget -qO- https://github.com/sanderstekpublic-lgtm/STEK-Keep/raw/main/Install-Ubuntu.sh | sh -s -- 1.1.2
#
# That downloads the Debian package and its published SHA-256 checksum, checks
# one against the other and hands the package to apt.
#
# Either way apt asks for your password.
set -eu

# Everything runs from main, called on the last line, so a shell reading this text from a
# pipe has all of it before any command can consume the rest.
main() {
    arch=$(dpkg --print-architecture)
    if [ "$arch" != amd64 ]; then
        echo "Keep's Ubuntu package is built for amd64. This system is $arch." >&2
        exit 1
    fi
    if [ "$(id -u)" -eq 0 ]; then
        root=
    else
        root=sudo
    fi

    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    # apt reads the package as its own unprivileged user.
    chmod 755 "$work"

    if [ $# -gt 0 ]; then
        named "$1"
    else
        latest
    fi
}

# The software source: Keep's signed package list on GitHub Pages.
latest() {
    source=https://sanderstekpublic-lgtm.github.io/STEK-Keep/apt
    # The key that signs the package list. apt refuses a list signed by any other.
    # Fingerprint 20E2 FF08 C448 D832 498C 574B DB27 F7D7 841E 75EB.
    key_sha256=69ff9e1ebf9e906d2c8588384ee063963e61f308e91b9b50857ce112567aae09

    if ! wget -q -O "$work/sanderstek-keep.gpg" "$source/sanderstek-keep.gpg"; then
        echo "Could not read $source/sanderstek-keep.gpg." >&2
        exit 1
    fi
    if ! echo "$key_sha256  $work/sanderstek-keep.gpg" | sha256sum --check --status; then
        echo "The signing key at $source is not the one this installer expects. Nothing was installed." >&2
        exit 1
    fi
    cat > "$work/sanderstek-keep.sources" <<SOURCE
Types: deb
URIs: $source
Suites: stable
Components: main
Architectures: amd64
Signed-By: /usr/share/keyrings/sanderstek-keep.gpg
SOURCE

    echo 'Adding the Keep software source'
    $root install -m 644 "$work/sanderstek-keep.gpg" /usr/share/keyrings/sanderstek-keep.gpg
    $root install -m 644 "$work/sanderstek-keep.sources" /etc/apt/sources.list.d/sanderstek-keep.sources
    # Keep's libraries come from Ubuntu's archive. Package lists that have not
    # been refreshed name versions the archive no longer holds, and the install
    # then stops on 404. A list of another source that will not refresh is left
    # to the install step, which names what it could not fetch.
    $root apt-get update -q </dev/null ||
        echo 'Some package lists did not refresh. Continuing with the ones Ubuntu has.' >&2
    # Keep's own list has to be fresh. With an old one apt would call the
    # installed version the newest. Without List-Cleanup=0 apt would delete the
    # lists of every other source here.
    $root apt-get update -q --error-on=any \
        -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/sanderstek-keep.sources \
        -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 </dev/null
    $root apt-get install -y sanderstek-keep </dev/null
    echo "Keep $(dpkg-query -W -f='${Version}' sanderstek-keep) is installed. Open Keep from your app menu."
    echo 'Ubuntu will update Keep with the rest of the system.'
}

# One release by its number, from its GitHub release page.
named() {
    case $1 in
        *[!0-9.]* | '') echo 'Give the version as three numbers, such as 1.1.2.' >&2; exit 1 ;;
    esac
    from=https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases/download/v$1
    if ! wget -q -O "$work/receipt.json" "$from/release-receipt.json"; then
        echo "Could not read $from/release-receipt.json." >&2
        exit 1
    fi
    version=$(sed -n 's/.*"version": *"\([0-9]*\.[0-9]*\.[0-9]*\)".*/\1/p' "$work/receipt.json" | head -n 1)
    # The stage is whatever word the release carries: Alpha, RC, K or a later one.
    stage=$(sed -n 's/.*"stage": *"\([A-Za-z][A-Za-z]*\)".*/\1/p' "$work/receipt.json" | head -n 1)
    if [ "$version" != "$1" ] || [ -z "$stage" ]; then
        echo 'Invalid release identity.' >&2
        exit 1
    fi

    # K1.1 is version 1.1.0 of stage K.
    if [ "$stage" = K ]; then name="Keep K${version%.0}"; else name="Keep $stage $version"; fi
    deb=Keep-$stage-$version-Ubuntu-amd64.deb
    echo "Downloading $name"
    if ! wget -q -O "$work/$deb" "$from/$deb" || ! wget -q -O "$work/$deb.sha256" "$from/$deb.sha256"; then
        echo "Could not download $from/$deb and its checksum. Check the connection, and that release v$version has an Ubuntu package." >&2
        exit 1
    fi
    # Check the package we will install, even if the checksum names a different file.
    actual=$(cd "$work" && sha256sum "$deb")
    if [ "$actual" != "$(cat "$work/$deb.sha256")" ]; then
        echo 'The package does not match its published checksum. Nothing was installed.' >&2
        exit 1
    fi

    # A named package is already verified. Cached dependency lists may suffice.
    $root apt-get update -q </dev/null || echo 'Using cached dependency lists.' >&2
    $root apt-get install -y "$work/$deb" </dev/null
    echo "$name is installed. Open Keep from your app menu."
}

main "$@"
