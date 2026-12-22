# What RoninOS changes in Debian's config (run in the kernel tree by tools/kernel/build.sh).
# CachyOS's own option, and the performance settings of CachyOS's default kernel: the defaults of the
# linux-cachyos PKGBUILD (7.3.10-1: _HZ_ticks=1000, _preempt=full, _cc_harder=yes), with its commands.
# Its other defaults Debian's config already has (full tickless, huge pages always, schedutil, cubic);
# its scheduler is EEVDF (_cpusched=cachyos adds no BORE patch). Not taken: Clang with LTO (the DKMS
# modules would need Clang too) and a CPU level (RoninOS starts on every 64-bit PC). Proposal 2.
scripts/config -e CACHY
scripts/config -d HZ_250 -e HZ_1000 --set-val HZ 1000
scripts/config -e PREEMPT -d PREEMPT_LAZY
scripts/config -d CC_OPTIMIZE_FOR_PERFORMANCE -e CC_OPTIMIZE_FOR_PERFORMANCE_O3
# Secure Boot is off on every RoninOS PC, so module signatures protect nothing; a key made per build
# would also make the modules differ from build to build (docs.kernel.org/kbuild/reproducible-builds.html)
# Lockdown selects module signing; Debian's kernel turns it on only with Secure Boot on, which a
# RoninOS PC never has, so it is off here too (the lockdown= option on the command line goes with it).
scripts/config -d SECURITY_LOCKDOWN_LSM -d SECURITY_LOCKDOWN_LSM_EARLY
scripts/config -d MODULE_SIG -d MODULE_SIG_ALL --set-str MODULE_SIG_KEY "" --set-str SYSTEM_TRUSTED_KEYS ""
# the revision ($rev, kernel.toml's) in the kernel's name: a new build of the same version installs beside the one that
# works, as a new version does, and never over it. A fourth number: GRUB starts the
# last in sort -V, and live-build looks for a kernel whose name ends in the flavour, roninos
scripts/config --set-str BUILD_SALT "" --set-str LOCALVERSION ".$rev-roninos" -d LOCALVERSION_AUTO
# drivers of PC hardware that Debian's config leaves out (kernel/hardware.conf says which and why)
hardware() { sed 's/[[:space:]]*#.*//; /^[[:space:]]*$/d' "$k/hardware.conf"; }
for o in $(hardware); do scripts/config -m "$o"; done
# Options of Debian's config that only exist with Debian's own patches, which this kernel lacks:
# - Android's binder (Waydroid) is a module there; here it can only be built in
scripts/config -e ANDROID_BINDER_IPC --set-str ANDROID_BINDER_DEVICES "binder"
# - x32 system calls are built but off by default there (X86_X32_DISABLED); here they are not built
scripts/config -d X86_X32_ABI
