# shellcheck shell=bash
# shellcheck disable=SC2034  # the variables are used by the step scripts that source this file
# target.sh: per-target settings, sourced by every step script (one source of truth).
#
# Inputs (environment):
#   TARGET          raspi | x86                      (default raspi)
#   KERNEL_VERSION  Ubuntu kernel ABI base, e.g. 7.0.0 (default 7.0.0)
#   UBUNTU_VERSION  Ubuntu codename, e.g. resolute   (default resolute)
#   WORK            directory for sources and the built .deb files (default ./build)
set -euo pipefail

: "${TARGET:=raspi}"
: "${KERNEL_VERSION:=7.0.0}"
: "${UBUNTU_VERSION:=resolute}"
: "${WORK:=$PWD/build}"

case "$TARGET" in
  raspi)
    ARCH=arm64            # Debian architecture of the kernel
    KARCH=arm64           # kernel ARCH= for make
    SRC_PKG=linux-raspi   # Ubuntu source package
    FLAVOUR=raspi-realtime
    CC_ARCH_FLAGS=""
    : "${LOCALVERSION:=-raspi}"
    ;;
  x86)
    ARCH=amd64
    KARCH=x86
    SRC_PKG=linux-realtime
    FLAVOUR=realtime
    : "${LOCALVERSION:=-realtime}"
    # baseline ISA for the whole build: the decompressor (arch/x86/boot/compressed) sets no
    # -march on 64-bit and gets gcc's default, which is x86-64-v3 with Ubuntu's amd64v3
    # variant (e.g. the GitHub ubuntu-26.04 runner); such a kernel fails on CPUs without
    # AVX2/BMI2 (invalid opcode before the first message)
    CC_ARCH_FLAGS="-march=x86-64"
    ;;
  *)
    echo "unknown TARGET=$TARGET (raspi|x86)" >&2
    exit 2
    ;;
esac

HOST_ARCH="$(dpkg --print-architecture)"
if [ "$HOST_ARCH" = "$ARCH" ]; then
  CROSS_COMPILE=""
else
  # GNU triple of the target (not dpkg-architecture: dpkg-dev is not installed before step 1)
  case "$ARCH" in
    arm64) CROSS_COMPILE=aarch64-linux-gnu- ;;
    amd64) CROSS_COMPILE=x86_64-linux-gnu- ;;
  esac
fi

SUDO=""
[ "$(id -u)" = 0 ] || SUDO=sudo

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$WORK/build.env"   # written by get-source.sh, read by the later steps

# $WORK is created by get-source.sh, not here: install-deps.sh runs as root (sudo in CI),
# and a root-owned $WORK makes the later steps, which run as the user, fail.
export TARGET KERNEL_VERSION UBUNTU_VERSION WORK ARCH KARCH SRC_PKG FLAVOUR LOCALVERSION \
       HOST_ARCH CROSS_COMPILE CC_ARCH_FLAGS

# load_state: read what get-source.sh recorded (UNAME_R, SRC_VERSION, KSRC)
load_state() {
  [ -f "$STATE" ] || { echo "missing $STATE: run scripts/get-source.sh first" >&2; exit 2; }
  # shellcheck disable=SC1090
  . "$STATE"
}
