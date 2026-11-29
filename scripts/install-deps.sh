#!/usr/bin/env bash
# install-deps.sh: install the kernel build dependencies (run as root or with sudo).
#
# Native build (host arch == target arch, e.g. the ubuntu-26.04-arm runner for raspi):
# only the build deps. Cross build (an amd64 host for raspi, e.g. a PC):
# also the cross compiler, the arm64 apt sources (ports.ubuntu.com) and the arm64 -dev
# libraries the linux-headers package of `make bindeb-pkg` links its host tools against
# (libssl, libdw, libelf, zlib).
. "$(dirname "$0")/target.sh"

export DEBIAN_FRONTEND=noninteractive
SOURCES=/etc/apt/sources.list.d/ubuntu.sources

# enable_deb_src: apt-get build-dep / apt-get source need the source indexes
enable_deb_src() {
  $SUDO sed -i 's/^Types: deb$/Types: deb deb-src/' "$SOURCES"
}

# setup_cross: only when the host cannot run the target arch
setup_cross() {
  [ -n "$CROSS_COMPILE" ] || return 0
  $SUDO dpkg --add-architecture "$ARCH"
  # the existing sources serve the host arch only; the target arch comes from ports
  grep -q '^Architectures:' "$SOURCES" || \
    $SUDO sed -i "/^Components:/a Architectures: $HOST_ARCH" "$SOURCES"
  $SUDO tee /etc/apt/sources.list.d/ubuntu-ports.sources >/dev/null <<EOF
Types: deb
URIs: http://ports.ubuntu.com/ubuntu-ports/
Suites: $UBUNTU_VERSION $UBUNTU_VERSION-updates $UBUNTU_VERSION-security
Components: main universe restricted
Architectures: $ARCH
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
}

echo "== TARGET=$TARGET: host $HOST_ARCH, target $ARCH${CROSS_COMPILE:+, cross $CROSS_COMPILE}"
enable_deb_src
setup_cross
$SUDO apt-get update
$SUDO apt-get build-dep -q -y linux
$SUDO apt-get install -q -y \
  git curl wget xz-utils fakeroot bc flex bison cpio kmod rsync \
  libncurses-dev openssl libssl-dev libelf-dev libudev-dev libpci-dev libiberty-dev dwarves \
  dpkg-dev
if [ -n "$CROSS_COMPILE" ]; then
  # the linux-headers package builds the kernel's host tools for the target arch;
  # gendwarfksyms links libdw, libelf and zlib, sign-file and extract-cert libssl
  $SUDO apt-get install -q -y "gcc-${CROSS_COMPILE%-}" \
    "libssl-dev:$ARCH" "libdw-dev:$ARCH" "libelf-dev:$ARCH" "zlib1g-dev:$ARCH"
fi
