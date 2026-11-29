# Build a ```PREEMPT_RT``` kernel for Raspberry Pi and x86

[![RPI RT Kernel build](https://github.com/ros-realtime/linux-real-time-kernel-builder/actions/workflows/rpi4-kernel-build.yml/badge.svg)](https://github.com/ros-realtime/linux-real-time-kernel-builder/actions/workflows/rpi4-kernel-build.yml)

## Introduction

This repository builds a real-time (```PREEMPT_RT```) Linux kernel as Debian packages for the
ROS 2 real-time setup, for two targets:

| Target | Board | Ubuntu source package | Ubuntu flavour |
| :--- | :--- | :--- | :--- |
| `raspi` | Raspberry Pi 4 (arm64), the ROS 2 real-time reference board | `linux-raspi` | `raspi-realtime` |
| `x86` | x86_64 PCs and boards (amd64) | `linux-realtime` | `realtime` |

This branch (```lyrical-resolute```) targets Ubuntu 26.04 LTS (```resolute```), the Ubuntu release
of ROS 2 lyrical, kernel 7.0. Ubuntu is a ROS 2 Tier 1 platform, so the Ubuntu kernel is used.

```PREEMPT_RT``` is in the mainline kernel since 6.12, and Ubuntu 26.04 ships realtime flavours
of both kernels with ```CONFIG_PREEMPT_RT=y```. This builder takes that Ubuntu source and the
exact Ubuntu config of the release, and applies the ROS 2 real-time settings of
[`.config-fragment`](.config-fragment) on top (see [Kernel configuration](#kernel-configuration)).
If you do not need those settings, the prebuilt Ubuntu packages work as they are:
`sudo apt install linux-image-raspi-realtime` (Raspberry Pi) or `linux-image-realtime` (x86).

## How the kernel is built

The build is seven steps, one script each, run in this order everywhere (CI, an Ubuntu 26.04 container, an Ubuntu 26.04
machine). Every script reads the same settings from
[`scripts/target.sh`](scripts/target.sh).

| Step | Script | What it does, and why |
| :--- | :--- | :--- |
| 1 | `scripts/install-deps.sh` | Installs the kernel build dependencies (`apt-get build-dep linux` plus the tools `bindeb-pkg` needs). On a native build that is all. Only for a cross build (an amd64 host building `raspi`) it also adds the arm64 apt sources from `ports.ubuntu.com`, the cross compiler, and the arm64 `libssl-dev`, `libdw-dev`, `libelf-dev` and `zlib1g-dev`: the `linux-headers` package of `bindeb-pkg` builds the kernel's host tools (`sign-file`, `gendwarfksyms`, ...) for the target arch and links them against these. |
| 2 | `scripts/get-source.sh` | Finds the release (`UNAME_R`, newest by default) and downloads its source with `apt-get source <pkg>=<version>`. The version is taken from the release's `linux-buildinfo` package, so the source and the base config always belong to the same Ubuntu upload. Then it runs Ubuntu's `debian.<flavour>/reconstruct`: the source package (`orig.tar.gz` + `diff.gz`) cannot carry symlinks, and Ubuntu's own build restores them with that script (`make bindeb-pkg` does not). Without it the `raspi` link `arch/arm64/boot/dts/overlays -> ../../../arm/boot/dts/overlays` is an empty directory and the device-tree build fails. |
| 3 | `scripts/rt-patch.sh` | Optional: applies an RT patch from kernel.org (`RT_PATCH`). Off by default, see [RT patch](#rt-patch). |
| 4 | `scripts/lttng.sh` | Optional: builds LTTng into the kernel (`LTTNG_VERSION`). Off by default. |
| 5 | `scripts/configure.sh` | Takes the Ubuntu config of the release (`/usr/lib/linux/<uname_r>/config` from `linux-buildinfo`), merges `.config-fragment` (all targets) and `.config-fragment.<target>` (that target only, if present) with `merge_config.sh`, then checks every fragment line against the final `.config`. `merge_config.sh` only warns when a value does not take effect; the check fails the build instead, so the fragment cannot silently drift from what is built. |
| 6 | `scripts/build.sh` | `make bindeb-pkg`: builds the `linux-image`, `linux-headers` and `linux-libc-dev` packages into the work directory. The `linux-image-<release>-dbg` package (~1.6 GB, the kernel's debug info) is skipped with the build profile `pkg.linux-upstream.nokerneldbg`; the debug info itself stays enabled, because eBPF needs the BTF generated from it. `HAVE_XXHASH=n` keeps objtool's livepatch support (`klp-checksum.c`) off: objtool enables it whenever the host has `libxxhash-dev`, which Ubuntu's build deps do not include but the GitHub runner image does, and in the Ubuntu 7.0 source it does not compile. For `x86`, `CC` carries `-march=x86-64` (`CC_ARCH_FLAGS` in `target.sh`): the decompressor (`arch/x86/boot/compressed`) sets no `-march` on 64-bit and gets gcc's default, which is `x86-64-v3` on Ubuntu's `amd64v3` variant (used by the GitHub `ubuntu-26.04` runner); such a kernel stops with an invalid opcode (`andn`) on CPUs without AVX2/BMI2, before its first message. |
| 7 | `scripts/boot-test.sh` | Boots the built kernel on QEMU with a small busybox initrd and checks it is a ```PREEMPT_RT``` kernel, see [Boot test](#boot-test). |

### Build inputs

The same names are environment variables for the scripts and (lower case) inputs of
the CI workflows.

| Input | Default | Meaning, and why |
| :--- | :--- | :--- |
| `TARGET` | `raspi` | `raspi` or `x86`; picks the source package, flavour and architecture (`scripts/target.sh`). CI: `target`, also `all`. |
| `UBUNTU_VERSION` | `resolute` | Ubuntu codename. The base image and the apt suites use it, so the kernel is built with the toolchain of the Ubuntu it runs on. |
| `KERNEL_VERSION` | `7.0.0` | Ubuntu kernel ABI base version, used to find the newest release of that series. |
| `UNAME_R` | newest | A specific release, e.g. `7.0.0-1024-raspi-realtime` or `7.0.0-44-realtime`. It must match the target's flavour; with `target: all` leave it empty. |
| `RT_PATCH` | empty | An RT patch from kernel.org to apply, in the form `<version>-rt<N>`, e.g. `7.0.1-rt2` for `patch-7.0.1-rt2.patch.xz`. Empty applies none. How to find it: [RT patch](#rt-patch). |
| `LTTNG_VERSION` | `false` | `false` builds no LTTng. A version, e.g. `2.15`, builds `lttng-modules` from the Ubuntu archive into the kernel (there is no LTTng PPA for resolute); the build fails if the archive has another version. |
| `LOCALVERSION` | `-raspi` / `-realtime` | Suffix of the kernel release name (`uname -r`), so the packages do not collide with Ubuntu's own. |

### RT patch

The ```PREEMPT_RT``` core and arm64 support are in mainline (`ARCH_SUPPORTS_RT` in
`arch/arm64/Kconfig`), but kernel.org still publishes a small RT queue per release. For 7.0
(`patch-7.0.1-rt2`, 19 patches) it contains: the 8250 serial nbcon console,
`/sys/kernel/realtime`, the `-rtN` localversion, i915 graphics (x86), and ARM32 and powerpc
support. The Ubuntu `linux-raspi` 7.0 source already carries the 8250 nbcon console and
`/sys/kernel/realtime`, and ARM32/powerpc do not apply, so `raspi` needs no RT patch. For `x86`
the i915 patches matter on machines with Intel graphics; set `RT_PATCH` to apply them. Hunks
the Ubuntu source already has are skipped; a hunk that does not apply (`Hunk #n FAILED`)
fails the build.

There is no automatic selection: you choose the patch. To find it:

1. **The kernel version.** The RT patch must be for the same `major.minor` as the kernel. The
   release name tells it (`7.0.0-1024-raspi-realtime` is 7.0); the exact upstream version is
   `make kernelversion` in the source directory (e.g. `7.0.14`).
2. **The directory.** <https://cdn.kernel.org/pub/linux/kernel/projects/rt/>`<major.minor>/`
   holds the current patch, and `older/` below it the superseded ones. `rt-patch.sh` looks in both.
3. **The patch.** Take the newest `patch-<version>-rt<N>.patch.xz` of that `major.minor`. The
   RT queue is released only for some sublevels, so its version is usually lower than the
   Ubuntu kernel's (7.0: only `7.0.1-rt2`, the Ubuntu kernel is 7.0.14); hunks that do
   not apply are listed and fail the build. To see what a patch contains, read `patches/series` in the
   matching `patches-<version>-rt<N>.tar.xz` of the same directory.
4. **The form.** `RT_PATCH` is the file name without `patch-` and `.patch.xz`:
   `patch-7.0.1-rt2.patch.xz` becomes `RT_PATCH=7.0.1-rt2`. Not `.patch.gz`, not a URL, not
   the `patches-` tarball.

## Kernel configuration

[`.config-fragment`](.config-fragment) holds the ROS 2 real-time settings for all targets, and
`.config-fragment.<target>` (for now only [`.config-fragment.raspi`](.config-fragment.raspi)) the ones
that only work on one target; both are merged on top of the Ubuntu config of the release. Below, every line: the value Ubuntu already uses (the `Ubuntu` column, checked against
`7.0.0-1024-raspi-realtime` and `7.0.0-44-realtime`; the two configs agree on every option
except where the column names both), and why we set it. Lines that equal the Ubuntu value
change nothing today; they stay so the intent holds if Ubuntu changes its config, and the
check in step 5 enforces them.

### Real-time behaviour

| Option | Ubuntu | Ours | Why |
| :--- | :--- | :--- | :--- |
| `CONFIG_PREEMPT_RT=y` | y | y | The fully preemptible kernel: interrupt handlers run in threads, spinlocks become sleeping rt-mutexes with priority inheritance. This is what makes the kernel real-time. |
| `CONFIG_HIGH_RES_TIMERS=y` | y | y | High-resolution timers, so `clock_nanosleep` and periodic loops wake with microsecond precision instead of on the tick. |
| `CONFIG_HZ_1000=y` | y | y | A 1 ms tick, the finest jiffy granularity for tick-based timeouts and scheduler accounting. |
| `CONFIG_NO_HZ_FULL=y` | y | y | Allows stopping the tick on CPUs that run a single task, so an isolated real-time core gets no periodic timer interrupt. Takes effect only with the `nohz_full=<cpus>` boot parameter. |
| `CONFIG_CPU_ISOLATION=y` | y | y | The housekeeping framework behind `isolcpus=` and `nohz_full=`: without it the boot parameters that keep the kernel's own work off real-time CPUs do nothing. |
| `CONFIG_RCU_NOCB_CPU=y` | y | y | RCU callbacks of the CPUs named in `rcu_nocbs=<cpus>` run in kthreads that can be moved to housekeeping CPUs, instead of in softirq context on the real-time CPU. |
| `CONFIG_RCU_BOOST=y` | y | y | An RCU reader preempted by real-time tasks gets its priority boosted after `RCU_BOOST_DELAY` (500 ms), so it cannot hold up grace periods (and with them freeing memory) indefinitely. |
| `CONFIG_RT_GROUP_SCHED=n` | n | n | With it, every cgroup needs its own real-time budget (`cpu.rt_runtime_us`), and a new cgroup's is 0: a container or systemd service then cannot use `SCHED_FIFO` at all (`EPERM`) until a budget is set, and its real-time tasks are throttled by it. Without it the one global limit (`/proc/sys/kernel/sched_rt_runtime_us`) applies. |
| `CONFIG_SOFTLOCKUP_DETECTOR=n`, `CONFIG_HARDLOCKUP_DETECTOR=n` | n (x86: **y**) | n | The soft/hard lockup watchdog runs per-CPU timers and threads at the highest real-time priority (99), which interrupt real-time tasks, and a real-time task that legitimately holds a CPU can trigger false lockup reports (commit `d8328dd`, "Disable 99 priority tasks", which set `CONFIG_LOCKUP_DETECTOR=n`). In 7.0 `LOCKUP_DETECTOR` is a hidden symbol selected by these two (`lib/Kconfig.debug`), so they are what must be off; Ubuntu's x86 `realtime` config has both on. |
| `CONFIG_DETECT_HUNG_TASK=n` | y | **n** | `khungtaskd` wakes periodically to scan for tasks blocked too long; it adds background activity and reports tasks starved by real-time load as "hung" (same commit `d8328dd`). |
| `CONFIG_CPU_IDLE=n` (raspi only, `.config-fragment.raspi`) | y | **n** (x86: y) | No cpuidle: CPUs do not enter deep idle states, whose exit latency adds to the wake-up latency of a real-time task (commit `29319ff`). Costs power. Not possible on x86: `ACPI_PROCESSOR` selects `CPU_IDLE` (`drivers/acpi/Kconfig`), and x86 needs it for ACPI processor power and thermal management. On x86, limit idle states at boot instead, e.g. `intel_idle.max_cstate=0 processor.max_cstate=1` (or `idle=poll`), not yet tested with this kernel. |
| `CONFIG_CPU_FREQ=y` | y | y | Keep frequency scaling, so the governor can be chosen at run time (commit `d8328dd` turned it back on after `29319ff` had disabled it). |
| `CONFIG_CPU_FREQ_GOV_PERFORMANCE=y` | y | y | The `performance` governor: run at maximum frequency, no frequency transitions during real-time work. |
| `CONFIG_CPU_FREQ_GOV_ONDEMAND=y` | y | y | Keep `ondemand` available for machines that do not run real-time work. |
| `CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE=y` | n (raspi: `ondemand`, x86: `schedutil`) | **y** | Boot with `performance` instead of Ubuntu's default governor, so latency does not depend on the current load (commit `483090d`). |
| `CONFIG_VIRTUALIZATION=y` | y | y | KVM. It was off (commit `f6ee5e0`) because before 6.12 the RT patch did not allow KVM together with ```PREEMPT_RT```; Ubuntu 7.0 ships both, so it is on again. |
| `CONFIG_EFI_DISABLE_RUNTIME=y` | n | **y** | UEFI runtime services are off by default: some firmware calls take long enough to cause large latencies, which is why mainline defaults this to `y` with ```PREEMPT_RT``` (`drivers/firmware/efi/Kconfig`); Ubuntu turns it off. Costs: no EFI variables at run time (`efibootmgr` cannot change boot entries), no EFI RTC driver, no capsule firmware updates. Boot with `efi=runtime` to get them back. Matters on x86 (UEFI boot); the Raspberry Pi boots without UEFI. |
| `CONFIG_PCIEASPM_PERFORMANCE=y` | n (BIOS default) | **y** | Default PCIe ASPM policy `performance`: links do not enter the L0s/L1 power-saving states, whose exit latency adds to device I/O such as a NIC used for EtherCAT or a camera. Costs power. Changeable at run time in `/sys/module/pcie_aspm/parameters/policy`, or `pcie_aspm=off` at boot. |

### Tracing and introspection

| Option | Ubuntu | Ours | Why |
| :--- | :--- | :--- | :--- |
| `CONFIG_TRACEPOINTS=y`, `CONFIG_EVENT_TRACING=y`, `CONFIG_HAVE_SYSCALL_TRACEPOINTS=y` | y | y | Static kernel trace events (scheduler, IRQ, syscalls), used by eBPF, ftrace, `perf` and LTTng to analyse latency. `HAVE_SYSCALL_TRACEPOINTS` is an architecture capability, listed to document the dependency. |
| `CONFIG_TIMERLAT_TRACER=y`, `CONFIG_OSNOISE_TRACER=y` | y | y | The tracers `rtla timerlat` and `rtla osnoise` run on: timer wake-up latency of IRQ and thread, and the noise (interrupts, softirqs, other threads) a real-time CPU sees, each with its cause. Used by the [latency test](#guest-measure). |
| `CONFIG_HWLAT_TRACER=y` | y | y | Detects latency the kernel does not cause: firmware stalls such as SMIs, seen as gaps while interrupts are off. Run it on new hardware before blaming the kernel. |
| `CONFIG_PERF_EVENTS=y` | y | y | `perf` and the perf events eBPF programs attach to. |
| `CONFIG_KALLSYMS=y` | y | y | Symbol names in stack traces, ftrace and `perf` output. |
| `CONFIG_MODULES=y` | y | y | Loadable modules: most Ubuntu drivers are modules. |
| `CONFIG_IKCONFIG=y`, `CONFIG_IKCONFIG_PROC=y` | n | **y** | The config is built into the kernel and readable as `/proc/config.gz`, so the settings can be checked on the target. |
| `CONFIG_BPF_SYSCALL=y`, `CONFIG_BPF_JIT=y`, `CONFIG_BPF_EVENTS=y` | y | y | eBPF, the tracing method we use: load and JIT-compile BPF programs and attach them to trace events, kprobes, uprobes and perf events. |
| `CONFIG_KPROBES=y`, `CONFIG_KPROBE_EVENTS=y` | y | y | Dynamic probes on kernel functions, for eBPF programs and `bpftrace` probes on any kernel function. The old fragment disabled kprobes (commit `7b47e89`, with the LTTng settings, no reason recorded); with 7.0 that did not take effect anyway. |
| `CONFIG_UPROBE_EVENTS=y` | y | y | Dynamic probes on user-space functions, e.g. on the ROS 2 middleware library (`librmw_implementation.so`) to trace unmodified nodes. |
| `CONFIG_DEBUG_INFO_BTF=y` | y | y | BTF type information of the kernel (`/sys/kernel/btf/vmlinux`), which eBPF CO-RE programs (libbpf, `bpftrace`, `aya`) need to run on this kernel without recompiling. It requires DWARF debug info at build time, which is why the old `CONFIG_DEBUG_INFO=n` is gone. |

### Build

| Option | Ubuntu | Ours | Why |
| :--- | :--- | :--- | :--- |
| `CONFIG_SYSTEM_TRUSTED_KEYS=""`, `CONFIG_SYSTEM_REVOCATION_KEYS=""` | `debian/canonical-certs.pem`, `debian/canonical-revoked-certs.pem` | **empty** | Ubuntu's config points at certificate files in its `debian/` packaging directory, which `make bindeb-pkg` deletes and regenerates (`rm -rf debian` in `scripts/package/mkdebian`), so the build would fail. Ours is not a Canonical-signed kernel anyway. |
| `# CONFIG_AUFS_FS is not set` | (absent) | (absent) | aufs was an out-of-tree union filesystem in older Ubuntu kernels; it is not in the 7.0 source, so this line has no effect. |

## Boot test

`scripts/boot-test.sh` boots the kernel from the built `linux-image` package on QEMU, with
an initrd of a static busybox (`busybox-static`) and a small `/init`. The initrd is packed
with the kernel's own `usr/gen_init_cpio`, which can create the `/dev/console` node without
root: without it init starts with no stdin/stdout and prints nothing. busybox is the baseline-ISA build even on an ISA-variant system (`amd64v3`), whose own busybox
would need a newer CPU than the test's. `/init` prints
`uname -a`, `/sys/kernel/realtime` and whether `/sys/kernel/btf/vmlinux` exists, and powers off. The test passes when the kernel
version string contains `PREEMPT_RT`, `/sys/kernel/realtime` is `1`, and `/sys/kernel/btf/vmlinux`
exists (eBPF CO-RE tools can run).

| Target | QEMU | Options, and why |
| :--- | :--- | :--- |
| `raspi` | `qemu-system-aarch64` (Ubuntu's, `raspi4b` is upstream since QEMU 9.0) | `-M raspi4b` the Raspberry Pi 4 board model; `-dtb bcm2711-rpi-4-b.dtb` from the built package; `console=ttyAMA1` because with this kernel and dtb the PL011 UART is `ttyAMA1` (`ttyAMA0` gives no console). The board model has no KVM, so it runs emulated (TCG), which takes minutes. |
| `x86` | `qemu-system-x86_64` | `-m 1G`, `console=ttyS0` (the first serial port), `-enable-kvm -cpu host` when `/dev/kvm` is usable. |

Both use `rdinit=/init` (run the initrd's init), `panic=-1` with `-no-reboot` (a kernel
panic ends QEMU at once instead of rebooting), and a timeout (`BOOT_TIMEOUT`, default 600 s).
For diagnosis, the kernel also gets an early console (`earlyprintk=serial,ttyS0,115200` on x86,
`earlycon=pl011,mmio32,0xfe201000` on raspi), so it prints from its first instructions, before the
serial driver loads; QEMU logs every CPU reset (`-d cpu_reset,guest_errors`, the CPU state of a
triple fault) to `boot-test/qemu-debug.log`; the test prints QEMU's exit code and, on failure, the
end of that log.

## Latency test on QEMU (x86, manual)

> Not automated and not yet tried with this kernel; this is the planned setup.

The boot test only proves the kernel boots as ```PREEMPT_RT```. A latency test needs the
guest's vCPU to run on a real host CPU that nothing else uses. That works for `x86` with KVM.
It does not work for `raspi`: the `raspi4b` board model has no KVM mode, QEMU emulates every
instruction, and the measured latency would be the emulator's. It does not work on
GitHub-hosted runners either (shared VMs, no isolation), so CI only runs the boot test.

The result is the guest kernel's latency plus what the host adds. Use it to compare
configurations and catch regressions, not as the latency of the same kernel on bare metal.

### Host: isolate CPUs

Pick whole physical cores: two hyperthreads of one core share its execution units and
caches, so the sibling of an isolated CPU must be isolated (and stay idle) too. `lscpu -e`
shows which CPUs share a `CORE`. Example for a 4-core, 8-thread host where CPU *n* and *n+4*
are siblings: isolate cores 2 and 3 (CPUs 2,3,6,7), keep cores 0 and 1 (CPUs 0,1,4,5) for the
host.

Host kernel boot parameters (GRUB `GRUB_CMDLINE_LINUX_DEFAULT`, then `update-grub` and reboot):

| Parameter | Why |
| :--- | :--- |
| `isolcpus=managed_irq,domain,2,3,6,7` | The scheduler puts no tasks on these CPUs and keeps them out of load balancing; `managed_irq` also keeps kernel-managed device interrupts off them. |
| `nohz_full=2,3,6,7` | No periodic tick on these CPUs while they run a single task (the vCPU). |
| `rcu_nocbs=2,3,6,7` | RCU callbacks run on the housekeeping CPUs instead. |
| `irqaffinity=0,1,4,5` | Default affinity of all other interrupts: the housekeeping CPUs. |

After the reboot, check: `cat /sys/devices/system/cpu/isolated` shows `2-3,6-7`, and
`/proc/interrupts` shows no counts increasing on those CPUs.

The host kernel does not have to be ```PREEMPT_RT``` to start with. It still runs on the
isolated CPU for the guest's VM exits (timer, IPI, idle), and there it can wait for locks
held by tasks on the housekeeping CPUs; on a non-RT host such a wait is not bounded. If the
maximum latency shows spikes that follow host activity, try an RT host kernel (for example
this repository's `x86` build).

### QEMU: pin the threads

| QEMU thread | Where | Why |
| :--- | :--- | :--- |
| main loop, I/O threads | housekeeping CPUs: start QEMU with `taskset -c 0,1,4,5` | emulation and I/O work at unpredictable times; it must not preempt a vCPU |
| vCPU 1, the real-time vCPU | alone on CPU 3 (sibling CPU 7 stays idle), `SCHED_FIFO` | nothing else may run on its CPU |
| vCPU 0, the guest's housekeeping | CPU 2 (sibling CPU 6 stays idle) | must not share the real-time vCPU's CPU |

QEMU options: `-enable-kvm -cpu host` (the guest uses the host's TSC-deadline timer),
`-smp 2`, `-overcommit mem-lock=on` (guest memory is locked, so the guest does not fault
into the host's memory management), `-name rt,debug-threads=on` (vCPU threads are named
`CPU 0/KVM`, `CPU 1/KVM`). Then pin and prioritise them:

```bash
pid=$(pgrep -f -- '-name rt,debug-threads=on')
tid() { ps -T -p "$pid" -o spid=,comm= | awk -v n="CPU $1/KVM" '$0 ~ n {print $1}'; }
sudo taskset -pc 2 "$(tid 0)"
sudo taskset -pc 3 "$(tid 1)" && sudo chrt -f -p 80 "$(tid 1)"
```

### Guest: measure

Boot the guest with `isolcpus=1 nohz_full=1 rcu_nocbs=1` (vCPU 1 is the real-time CPU) and
a userland with `rt-tests` and `rtla`, e.g. an Ubuntu 26.04 cloud image; the busybox initrd
of the boot test has neither. Measure on vCPU 1, idle and with load on the host's
housekeeping CPUs:

```bash
sudo rtla timerlat top -c 1 -d 10m          # IRQ and thread latency, with the cause of spikes
sudo cyclictest -m -p 95 -a 1 -t 1 -D 10m   # the classic maximum latency
```

Keep the host quiet on the isolated CPUs while measuring: no builds, nothing pinned there.

## CI

`.github/workflows/rpi4-kernel-build.yml` is a callable workflow; `build-latest.yml` and
`build-stable.yaml` start it by hand (`workflow_dispatch`). Each target builds natively on a
GitHub-hosted Ubuntu 26.04 runner of its own architecture, without a container:
`raspi` on `ubuntu-26.04-arm`, `x86` on `ubuntu-26.04`. The job runs the seven steps above. It
uploads the `.deb` packages as the artifact `rt-kernel-debs-<target>` (kept for 7 days) after
step 6, before the boot test, so they stay available when the boot test fails.

`.github/workflows/boot-test.yml` repeats only the boot test, without rebuilding: start it by
hand with the build run's ID (`.../actions/runs/<run_id>`) and the target. It downloads that
run's artifact, builds `usr/gen_init_cpio` from its single source file of the same kernel
version (the boot test needs it, the kernel tree is not there), and runs
`scripts/boot-test.sh`.

## Local build

Any machine with Docker works, amd64 or arm64. The build runs in the official Ubuntu 26.04
image (`ubuntu:resolute`) with no image of our own: step 1 installs the build dependencies
inside the container, the same way CI installs them on a fresh runner, so every run starts
from the same clean Ubuntu (this takes a few minutes per run). From a checkout:

```bash
mkdir -p build
docker run --rm --device /dev/kvm -v "$PWD:/repo:ro" -v "$PWD/build:/work" \
  -e TARGET=raspi -e WORK=/work -e HOST_ID="$(id -u):$(id -g)" ubuntu:resolute bash -c '
    cp -a /repo /src && cd /src && scripts/install-deps.sh &&
    for s in get-source rt-patch lttng configure build boot-test; do scripts/$s.sh || exit 1; done;
    rc=$?; chown -R "$HOST_ID" /work; exit $rc'
ls build/*.deb
```

- `TARGET=raspi` or `x86`; the other [build inputs](#build-inputs) are passed the same way
  (`-e UNAME_R=...`, `-e RT_PATCH=...`, `-e LTTNG_VERSION=...`).
- When the host is not the target's architecture (an amd64 PC building `raspi`), step 1 also
  installs the cross toolchain, the target's apt architecture and the target's `-dev` libraries
  the `linux-headers` package needs; the rest is the same.
- `--device /dev/kvm` lets the `x86` boot test use KVM; drop it if the host has no
  `/dev/kvm` (the test then runs emulated, slower). The `raspi` boot test is always emulated.
- The container runs as root (step 1 installs packages); `chown` gives the results back to
  your user.
- About 20 GB of free disk space are needed in `build/`.

On an Ubuntu 26.04 machine of the target's architecture you can also run the scripts directly:
`sudo env TARGET=<raspi|x86> scripts/install-deps.sh` (pass the inputs explicitly: Ubuntu 26.04's
`sudo` does not keep the environment with `-E`), then the other six in order.

To change the configuration interactively, run `make ARCH=<arm64|x86> menuconfig` (plus
`CROSS_COMPILE=<prefix>` for a cross build) in the source directory, or edit
`.config-fragment` and rerun `scripts/configure.sh`.

## Deploy new kernel on Raspberry Pi

### Download and install Ubuntu 26.04 server image

Follow these links to download and install Ubuntu 26.04 on your Raspberry Pi

* [Install Ubuntu on a Raspberry Pi](https://ubuntu.com/download/raspberry-pi)
* [Download Ubuntu Raspberry Pi server image](https://ubuntu.com/download/raspberry-pi)
* [Create an Ubuntu image for a Raspberry Pi on Ubuntu](https://ubuntu.com/tutorials/create-an-ubuntu-image-for-a-raspberry-pi-on-ubuntu#2-on-your-ubuntu-machine)

```bash
# initial username and password
ubuntu/ubuntu
```

### Update your system

After that you need to connect to the Internet and update your system

```bash
$ sudo apt-get update && apt-get upgrade
```

### Install Ubuntu Desktop (optional)

Optionally you can install a desktop version

```bash
$ sudo apt-get update && apt-get upgrade && apt-get install ubuntu-desktop
```

### Copy a new kernel to your system and install it

Assumed you have already copied all ```*.deb``` kernel packages to your ```$HOME``` directory

```bash
cd $HOME
sudo dpkg -i linux-image-*.deb

sudo reboot
```

After reboot you should see the new RT kernel and real-time enabled (the kernel string below is from this build's QEMU boot test)

```bash
ubuntu@ubuntu:~$ uname -a
Linux ubuntu 7.0.14-raspi #1 SMP PREEMPT_RT Sat Nov 28 23:02:16 UTC 2026 aarch64 GNU/Linux
ubuntu@ubuntu:~$ cat /sys/kernel/realtime
1
```

## References

* [ROS Real-Time Working group documentation](https://ros-realtime.github.io/Guides/Real-Time-Operating-System-Setup/Real-Time-Linux/rt_linux_index.html)
* [Ubuntu raspi linux images](http://ports.ubuntu.com/pool/main/l/linux-raspi)
* [RT patches](https://cdn.kernel.org/pub/linux/kernel/projects/rt/)
* [Building Realtime ```RT_PREEMPT``` kernel for ROS 2](https://docs.ros.org/en/rolling/Tutorials/Miscellaneous/Building-Realtime-rt_preempt-kernel-for-ROS-2.html)
