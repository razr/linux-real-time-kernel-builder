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
make ARCH="$KARCH" CROSS_COMPILE="$CROSS_COMPILE" LOCALVERSION="$LOCALVERSION" \
  DPKG_FLAGS="-Ppkg.linux-upstream.nokerneldbg" \
  -j"$(nproc)" bindeb-pkg
ls -l "$WORK"/*.deb
