# What RoninOS changes in Debian's config (run in the kernel tree by tools/kernel/build.sh).
# CachyOS's own option; HZ, preemption and the scheduler stay as Debian has them (proposal 2).
scripts/config -e CACHY
# Secure Boot is off on every RoninOS PC, so module signatures protect nothing; a key made per build
# would also make the modules differ from build to build (docs.kernel.org/kbuild/reproducible-builds.html)
# Lockdown selects module signing; Debian's kernel turns it on only with Secure Boot on, which a
# RoninOS PC never has, so it is off here too (the lockdown= option on the command line goes with it).
scripts/config -d SECURITY_LOCKDOWN_LSM -d SECURITY_LOCKDOWN_LSM_EARLY
scripts/config -d MODULE_SIG -d MODULE_SIG_ALL --set-str MODULE_SIG_KEY "" --set-str SYSTEM_TRUSTED_KEYS ""
scripts/config --set-str BUILD_SALT "" --set-str LOCALVERSION "-roninos" -d LOCALVERSION_AUTO
# Options of Debian's config that only exist with Debian's own patches, which this kernel lacks:
# - Android's binder (Waydroid) is a module there; here it can only be built in
scripts/config -e ANDROID_BINDER_IPC --set-str ANDROID_BINDER_DEVICES "binder"
# - x32 system calls are built but off by default there (X86_X32_DISABLED); here they are not built
scripts/config -d X86_X32_ABI
