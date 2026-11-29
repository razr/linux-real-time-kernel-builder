#!/usr/bin/env bash
# get-source.sh: download and unpack the Ubuntu realtime kernel source.
#
#   raspi: source package linux-raspi,    flavour raspi-realtime (CONFIG_PREEMPT_RT=y)
#   x86:   source package linux-realtime, flavour realtime
#
# UNAME_R (e.g. 7.0.0-1024-raspi-realtime, 7.0.0-44-realtime) picks a release; empty takes
# the newest one in the archive for KERNEL_VERSION. The source version is the version of
# the matching linux-buildinfo package, so source and base config always belong together.
# Writes $WORK/build.env (UNAME_R, SRC_VERSION, KSRC) for the later steps.
. "$(dirname "$0")/target.sh"

: "${UNAME_R:=}"

# resolve_uname_r: newest linux-buildinfo-<KERNEL_VERSION>-<abi>-<flavour> in the archive
resolve_uname_r() {
  if [ -z "$UNAME_R" ]; then
    UNAME_R="$(apt-cache search --names-only "^linux-buildinfo-${KERNEL_VERSION}-[0-9]+-${FLAVOUR}\$" \
      | awk '{print $1}' | sed 's/^linux-buildinfo-//' | sort -V | tail -1)"
  fi
  case "$UNAME_R" in
    *-"$FLAVOUR") ;;
    *) echo "UNAME_R='$UNAME_R' is not a $FLAVOUR release (TARGET=$TARGET)" >&2; exit 2 ;;
  esac
}

# resolve_version: the source package version that built that release
resolve_version() {
  SRC_VERSION="$(apt-cache show "linux-buildinfo-$UNAME_R:$ARCH" | awk '/^Version:/{print $2; exit}')"
  [ -n "$SRC_VERSION" ] || { echo "linux-buildinfo-$UNAME_R:$ARCH not in the archive" >&2; exit 2; }
}

# unpack_source: apt-get source <pkg>=<version> into $WORK
unpack_source() {
  cd "$WORK" || exit 1
  apt-get source -q --only-source "$SRC_PKG=$SRC_VERSION"   # --only-source: linux-raspi and linux-realtime are also meta binary packages
  KSRC="$(ls -d "$WORK/${SRC_PKG}-${KERNEL_VERSION}"*/ 2>/dev/null | head -1)"
  KSRC="${KSRC%/}"
  [ -n "$KSRC" ] || { echo "no unpacked $SRC_PKG source in $WORK" >&2; exit 2; }
}

# reconstruct: the source package (format 1.0, orig.tar.gz + diff.gz) cannot carry
# symlinks and file modes added after the orig; Ubuntu's debian.<flavour>/reconstruct
# restores them (its debian/rules runs it, `make bindeb-pkg` does not). E.g. raspi:
# arch/arm64/boot/dts/overlays -> ../../../arm/boot/dts/overlays, without which the
# dtbs build fails. dpkg-source leaves an empty directory where such a link belongs, and
# `ln -sf` onto a directory would put the link inside it, so empty ones are removed first.
reconstruct() {
  local debian rec link
  cd "$KSRC" || exit 1
  debian="$(. debian/debian.env && echo "$DEBIAN")"
  rec="$debian/reconstruct"
  [ -f "$rec" ] || { echo "== no $rec"; return 0; }
  sed -n "s/^.*ln -sf '[^']*' '\([^']*\)'.*$/\1/p" "$rec" | while read -r link; do
    [ -d "$link" ] && [ ! -L "$link" ] && rmdir "$link" 2>/dev/null || true
  done
  bash "$rec"
  echo "== ran $rec"
}

mkdir -p "$WORK"
resolve_uname_r
resolve_version
unpack_source
reconstruct
cat > "$STATE" <<EOF
UNAME_R=$UNAME_R
SRC_VERSION=$SRC_VERSION
KSRC=$KSRC
EOF
echo "== $TARGET: $SRC_PKG $SRC_VERSION ($UNAME_R) in $KSRC"
