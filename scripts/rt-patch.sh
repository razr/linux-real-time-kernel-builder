#!/usr/bin/env bash
# rt-patch.sh: optionally apply an RT patch from kernel.org on top of the Ubuntu source.
#
# PREEMPT_RT is in mainline since 6.12 and the Ubuntu realtime flavours enable it, so the
# default (RT_PATCH empty) applies nothing. The remaining RT queue (e.g. patch-7.0.1-rt2:
# 8250 nbcon console, /sys/kernel/realtime, i915, ARM32, powerpc) can be applied by name:
#   RT_PATCH=7.0.1-rt2
# Hunks Ubuntu already carries are skipped; any other failure fails the step.
. "$(dirname "$0")/target.sh"
load_state

: "${RT_PATCH:=}"
if [ -z "$RT_PATCH" ]; then
  echo "== RT_PATCH not set: no RT patch applied"
  exit 0
fi

MM="$(echo "$RT_PATCH" | cut -d. -f1-2)"
BASE="https://cdn.kernel.org/pub/linux/kernel/projects/rt/$MM"
PATCH="$WORK/patch-$RT_PATCH.patch"

# download: the current patch is in <mm>/, superseded ones in <mm>/older/
curl -fsSL "$BASE/patch-$RT_PATCH.patch.xz" -o "$PATCH.xz" \
  || curl -fsSL "$BASE/older/patch-$RT_PATCH.patch.xz" -o "$PATCH.xz"
xz -df "$PATCH.xz"

cd "$KSRC" || exit 1
if ! OUT="$(patch -p1 --forward < "$PATCH")"; then
  echo "$OUT" | grep -q "Skipping patch" || { echo "$OUT"; exit 1; }
fi
echo "== applied $RT_PATCH"
