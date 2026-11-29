#!/usr/bin/env bash
# build.sh: build the kernel .deb packages (make bindeb-pkg); they land in $WORK.
. "$(dirname "$0")/target.sh"
load_state

cd "$KSRC" || exit 1
# remove kernel packages of earlier runs, so boot-test.sh and the CI upload only see this one
# (linux-buildinfo is the downloaded base-config package, not a build result)
for old in "$WORK"/linux-image-*.deb "$WORK"/linux-headers-*.deb "$WORK"/linux-libc-dev_*.deb \
           "$WORK"/linux-upstream_*.buildinfo "$WORK"/linux-upstream_*.changes; do
  [ -e "$old" ] && rm -f "$old"
done
# The kernel keeps DWARF debug info (eBPF needs the BTF made from it), so bindeb-pkg would
# also build linux-image-<release>-dbg (~1.6 GB). The build profile skips that package.
# HAVE_XXHASH=n: objtool builds its livepatch support (klp-checksum.c) only if it finds
# libxxhash; Ubuntu's build deps do not have it, the GitHub runner image does, and in this
# Ubuntu source klp-checksum.c does not compile. Off, so the host's packages do not matter.
# CC carries the target's baseline ISA (CC_ARCH_FLAGS, see target.sh), so the result does not
# depend on the host gcc's default -march.
make ARCH="$KARCH" CROSS_COMPILE="$CROSS_COMPILE" LOCALVERSION="$LOCALVERSION" \
  CC="${CROSS_COMPILE}gcc${CC_ARCH_FLAGS:+ $CC_ARCH_FLAGS}" \
  DPKG_FLAGS="-Ppkg.linux-upstream.nokerneldbg" \
  HAVE_XXHASH=n \
  -j"$(nproc)" bindeb-pkg
ls -l "$WORK"/*.deb
