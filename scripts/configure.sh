#!/usr/bin/env bash
# configure.sh: the Ubuntu config of the release + .config-fragment (common to all targets)
# + .config-fragment.<target> (only that target, if present) + lttng.config (if LTTng).
#
# The base config is /usr/lib/linux/<uname_r>/config from linux-buildinfo-<uname_r>, the
# exact config Ubuntu built that release with. merge_config.sh only warns when a fragment
# value does not take effect, so every fragment line is checked against the final .config.
. "$(dirname "$0")/target.sh"
load_state

FRAGMENTS=("$REPO/.config-fragment")
[ -f "$REPO/.config-fragment.$TARGET" ] && FRAGMENTS+=("$REPO/.config-fragment.$TARGET")
[ -f "$WORK/lttng.config" ] && FRAGMENTS+=("$WORK/lttng.config")

# base_config: extract the release config from linux-buildinfo
base_config() {
  cd "$WORK" || exit 1
  rm -rf buildinfo && mkdir buildinfo
  apt-get download -q "linux-buildinfo-$UNAME_R:$ARCH"
  dpkg-deb -x linux-buildinfo-"$UNAME_R"_*.deb buildinfo
  cp "buildinfo/usr/lib/linux/$UNAME_R/config" "$KSRC/.config"
}

# merge_fragments: apply the fragments
merge_fragments() {
  cd "$KSRC" || exit 1
  ARCH="$KARCH" CROSS_COMPILE="$CROSS_COMPILE" ./scripts/kconfig/merge_config.sh .config "${FRAGMENTS[@]}"
}

# verify_fragments: every CONFIG_X=v / "# CONFIG_X is not set" must hold in .config
verify_fragments() {
  local bad=0 line sym val
  while IFS= read -r line; do
    case "$line" in
      CONFIG_*=*)
        sym="${line%%=*}"; val="${line#*=}"
        if [ "$val" = n ]; then
          grep -q "^$sym=" "$KSRC/.config" && { echo "not off: $line"; bad=1; }
        else
          grep -qxF "$line" "$KSRC/.config" || { echo "missing: $line"; bad=1; }
        fi ;;
      "# CONFIG_"*" is not set")
        sym="${line#\# }"; sym="${sym%% *}"
        grep -q "^$sym=" "$KSRC/.config" && { echo "not off: $line"; bad=1; } ;;
    esac
  done < <(cat "${FRAGMENTS[@]}")
  [ "$bad" = 0 ] || { echo "== .config does not match the fragments" >&2; exit 1; }
  echo "== .config matches the fragments"
}

base_config
merge_fragments
verify_fragments
