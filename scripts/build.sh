#!/usr/bin/env bash
# build.sh: build the kernel .deb packages (make bindeb-pkg); they land in $WORK.
. "$(dirname "$0")/target.sh"
load_state

cd "$KSRC" || exit 1
# The kernel keeps DWARF debug info (eBPF needs the BTF made from it), so bindeb-pkg would
# also build linux-image-<release>-dbg (~1.6 GB). The build profile skips that package.
make ARCH="$KARCH" CROSS_COMPILE="$CROSS_COMPILE" LOCALVERSION="$LOCALVERSION" \
  DPKG_FLAGS="-Ppkg.linux-upstream.nokerneldbg" \
  -j"$(nproc)" bindeb-pkg
ls -l "$WORK"/*.deb
