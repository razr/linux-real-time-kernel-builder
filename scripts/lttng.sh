#!/usr/bin/env bash
# lttng.sh: optionally build LTTng into the kernel.
#
#   LTTNG_VERSION=false (default)  no LTTng
#   LTTNG_VERSION=2.15             lttng-modules from the Ubuntu archive (there is no LTTng
#                                  PPA for resolute); fails if the archive has another version
# Writes $WORK/lttng.config, which configure.sh merges after .config-fragment.
. "$(dirname "$0")/target.sh"
load_state

: "${LTTNG_VERSION:=false}"
rm -f "$WORK/lttng.config"
if [ "$LTTNG_VERSION" = false ]; then
  echo "== LTTNG_VERSION=false: no LTTng"
  exit 0
fi

cd "$WORK" || exit 1
apt-get source -q lttng-modules
LSRC="$(ls -d "$WORK"/lttng-modules-*/ | head -1)"
have="$(basename "$LSRC" | sed 's/^lttng-modules-//')"
case "$have" in
  "$LTTNG_VERSION"|"$LTTNG_VERSION".*) ;;
  *) echo "LTTNG_VERSION=$LTTNG_VERSION requested, archive has lttng-modules $have" >&2; exit 2 ;;
esac

(cd "$LSRC" && ./scripts/built-in.sh "$KSRC")
cat > "$WORK/lttng.config" <<'EOF'
CONFIG_LTTNG=y
# CONFIG_LTTNG_EXPERIMENTAL_BITWISE_ENUM is not set
# CONFIG_LTTNG_CLOCK_PLUGIN_TEST is not set
EOF
echo "== LTTng $have built in"
