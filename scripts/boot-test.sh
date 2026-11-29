#!/usr/bin/env bash
# boot-test.sh: boot the built kernel on QEMU with a small busybox initrd and check that
# it is a PREEMPT_RT kernel (uname -v contains PREEMPT_RT, /sys/kernel/realtime is 1) that
# eBPF CO-RE tools can use (/sys/kernel/btf/vmlinux exists).
#
#   raspi: qemu-system-aarch64 -M raspi4b, console ttyAMA1, dtb bcm2711-rpi-4-b.dtb
#   x86:   qemu-system-x86_64 (KVM when /dev/kvm is usable), console ttyS0
# The kernel and dtb are taken from the built linux-image .deb, i.e. what is shipped.
. "$(dirname "$0")/target.sh"
load_state

: "${BOOT_TIMEOUT:=600}"
T="$WORK/boot-test"
rm -rf "$T" && mkdir -p "$T"

# install_qemu: the distro QEMU (raspi4b is upstream since QEMU 9.0)
install_qemu() {
  case "$TARGET" in
    raspi) QEMU=qemu-system-aarch64; PKG=qemu-system-arm ;;
    x86)   QEMU=qemu-system-x86_64;  PKG=qemu-system-x86 ;;
  esac
  command -v "$QEMU" >/dev/null || $SUDO apt-get install -q -y "$PKG"
}

# extract_kernel: vmlinuz (and the dtb) from the linux-image .deb
extract_kernel() {
  local deb
  for deb in "$WORK"/linux-image-*.deb; do
    case "$deb" in *-dbg_*) continue ;; esac
    break
  done
  [ -f "$deb" ] || { echo "no linux-image .deb in $WORK" >&2; exit 1; }
  dpkg-deb -x "$deb" "$T/image"
  KERNEL="$(ls "$T"/image/boot/vmlinuz-* | head -1)"
  if [ "$TARGET" = raspi ]; then
    DTB="$(find "$T/image" -name bcm2711-rpi-4-b.dtb | head -1)"
    [ -n "$DTB" ] || { echo "no bcm2711-rpi-4-b.dtb in $deb" >&2; exit 1; }
  fi
}

# make_initrd: static busybox + /init, packed with the kernel's own gen_init_cpio (no root)
make_initrd() {
  # busybox-static of the baseline ISA: the test checks that the kernel boots on a baseline
  # CPU (qemu64), and a busybox from an ISA variant (Ubuntu amd64v3, e.g. on the GitHub
  # runner) would itself need a newer CPU. apt only offers the variant's file; the
  # baseline .deb is next to it in the pool, without the variant suffix. Only apt's pool
  # path is used: the URI's scheme and host depend on the host's apt sources (the GitHub
  # runner's is "mirror+file:", which curl cannot fetch), so the file is taken from the
  # Ubuntu archive of the architecture.
  local uri pool archive
  uri="$(cd "$T" && apt-get download --print-uris "busybox-static:$ARCH" | cut -d"'" -f2)"
  pool="$(echo "$uri" | sed -E 's|^.*/(pool/.*)$|\1|; s/_(amd64)v[0-9]+\.deb$/_\1.deb/')"
  case "$ARCH" in
    amd64) archive=http://archive.ubuntu.com/ubuntu ;;
    *)     archive=http://ports.ubuntu.com/ubuntu-ports ;;
  esac
  uri="$archive/$pool"
  echo "== busybox: $uri"
  curl -fsSL "$uri" -o "$T/busybox-static.deb"
  dpkg-deb -x "$T/busybox-static.deb" "$T/bb"
  # the package path moved from /bin to /usr/bin; take whichever this release ships
  BUSYBOX=""
  for b in "$T"/bb/usr/bin/busybox "$T"/bb/bin/busybox; do
    [ -x "$b" ] && { BUSYBOX="$b"; break; }
  done
  [ -n "$BUSYBOX" ] || { echo "no busybox in busybox-static:$ARCH" >&2; exit 1; }
  cat > "$T/init" <<'EOF'
#!/bin/busybox sh
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t sysfs sysfs /sys
echo "BOOT-TEST uname: $(/bin/busybox uname -a)"
echo "BOOT-TEST realtime: $(/bin/busybox cat /sys/kernel/realtime 2>/dev/null || echo missing)"
echo "BOOT-TEST btf: $([ -e /sys/kernel/btf/vmlinux ] && echo yes || echo no)"
echo "BOOT-TEST-DONE"
/bin/busybox poweroff -f
EOF
  cat > "$T/initrd.list" <<EOF
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
dir /bin 0755 0 0
dir /proc 0755 0 0
dir /sys 0755 0 0
file /bin/busybox $BUSYBOX 0755 0 0
file /init $T/init 0755 0 0
EOF
  "$KSRC/usr/gen_init_cpio" "$T/initrd.list" | gzip -9 > "$T/initrd.gz"
}

# run_qemu: boot and capture the console
# Diagnostics, so an early failure is visible in the log:
#   earlyprintk/earlycon  the kernel prints from its first instructions, before the serial
#                         driver loads (raspi: the PL011 at 0xfe201000)
#   -d cpu_reset,guest_errors  QEMU logs the CPU state on every reset (a guest triple fault
#                         or reboot ends QEMU silently with -no-reboot) to qemu-debug.log
run_qemu() {
  local args=() accel=tcg rc
  case "$TARGET" in
    raspi)
      args=(-M raspi4b -kernel "$KERNEL" -dtb "$DTB" -initrd "$T/initrd.gz"
            -append "earlycon=pl011,mmio32,0xfe201000 console=ttyAMA1 rdinit=/init panic=-1") ;;
    x86)
      args=(-m 1G -kernel "$KERNEL" -initrd "$T/initrd.gz"
            -append "earlyprintk=serial,ttyS0,115200 console=ttyS0 rdinit=/init panic=-1")
      if [ -w /dev/kvm ]; then args+=(-enable-kvm -cpu host); accel="kvm, -cpu host"; fi ;;
  esac
  echo "== $QEMU ($accel)"
  set +e
  timeout "$BOOT_TIMEOUT" "$QEMU" "${args[@]}" -nographic -no-reboot \
    -d cpu_reset,guest_errors -D "$T/qemu-debug.log" < /dev/null | tee "$T/console.log"
  rc=${PIPESTATUS[0]}
  set -e
  case "$rc" in
    0)   echo "== QEMU exited (rc 0)" ;;
    124) echo "== QEMU timed out after ${BOOT_TIMEOUT}s" ;;
    *)   echo "== QEMU failed (rc $rc)" ;;
  esac
}

# check: the markers init printed
check() {
  local ok=1
  grep -q '^BOOT-TEST-DONE' "$T/console.log"                 || { echo "FAIL: init did not finish"; ok=0; }
  grep -q '^BOOT-TEST uname: .*PREEMPT_RT' "$T/console.log"  || { echo "FAIL: not a PREEMPT_RT kernel"; ok=0; }
  grep -q '^BOOT-TEST realtime: 1' "$T/console.log"          || { echo "FAIL: /sys/kernel/realtime is not 1"; ok=0; }
  grep -q '^BOOT-TEST btf: yes' "$T/console.log"             || { echo "FAIL: no /sys/kernel/btf/vmlinux"; ok=0; }
  if [ "$ok" != 1 ]; then
    echo "== last lines of $T/qemu-debug.log (QEMU -d cpu_reset,guest_errors):"
    tail -n 40 "$T/qemu-debug.log" 2>/dev/null || echo "(empty)"
    exit 1
  fi
  echo "== boot test passed: $(grep '^BOOT-TEST uname:' "$T/console.log" | tr -d '\r')"
}

install_qemu
extract_kernel
make_initrd
run_qemu
check
