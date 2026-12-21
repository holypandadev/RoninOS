#!/usr/bin/env bats
# The RoninOS kernel's tools (tools/kernel/, kernel/): its key, taking it from the published batch, the
# check that two builds are the same files. The build itself runs in .github/workflows/kernel.yml.

setup() { W=$(mktemp -d); }
teardown() { rm -rf "$W"; }

# a copy of the repository as it is (its files git knows), to change files in
clone() {
  mkdir "$W/r"; (cd "$BATS_TEST_DIRNAME/.." && git ls-files -z | xargs -0 cp -P --parents -t "$W/r" 2>/dev/null || true)
  cd "$W/r"; git init -q; git config user.email t@t; git config user.name t; git add -A; git commit -qm base; cd - >/dev/null
}

@test "the kernel's key changes with what makes the kernel, and only with that" {
  clone; cd "$W/r"
  k0=$(tools/kernel/key.sh); [ ${#k0} -eq 64 ]
  # the build tools of the other packages, another package: the same kernel, never built again
  echo "# x" >> tools/build/Dockerfile; echo x >> packages/roninos-tuning/debian/changelog; git commit -qam other
  [ "$(tools/kernel/key.sh)" = "$k0" ]
  for f in kernel/config.sh kernel/kernel.toml tools/kernel/build.sh tools/base-image; do
    git reset -q --hard HEAD; echo "# x" >> "$f"; git commit -qam "$f"
    [ "$(tools/kernel/key.sh)" != "$k0" ] || { echo "$f does not change the key"; false; }
    git reset -q --hard HEAD~1
  done
}

@test "the published kernel is taken only under this tree's key, each package checked against the signed index" {
  # a fake repository, signed with a key made here
  export GNUPGHOME="$W/g"; mkdir -m 700 "$GNUPGHOME"
  gpg --batch --quiet --passphrase '' --quick-gen-key "test <t@t>" ed25519 sign never
  gpg --export > "$W/key.pgp"
  v=$(awk -F' = ' '$1=="version"{gsub(/"/,"",$2); print $2; exit}' kernel/kernel.toml)
  r="$W/repo"; mkdir -p "$r"
  for p in linux-image linux-headers; do
    mkdir -p "$W/p/$p/DEBIAN"; printf 'Package: %s-%s-roninos\nVersion: %s-1\nArchitecture: amd64\nMaintainer: t <t@t>\nDescription: t\n' "$p" "$v" "$v" > "$W/p/$p/DEBIAN/control"
    dpkg-deb -b -Zxz "$W/p/$p" "$r/${p}-${v}-roninos_${v}-1_amd64.deb" >/dev/null
  done
  (cd "$r" && apt-ftparchive packages . > Packages && apt-ftparchive release . > Release && gpg --batch --yes --clearsign -o InRelease Release)
  tools/kernel/key.sh > "$r/kernel.key"
  export REPO_URL="file://$r" REPO_KEYRING="$W/key.pgp"
  run tools/kernel/fetch.sh "$W/out"
  [ "$status" -eq 0 ]
  [ -f "$W/out/linux-image-$v-roninos_$v-1_amd64.deb" ]
  [ -f "$W/out/linux-headers-$v-roninos_$v-1_amd64.deb" ]
  [ "$(cat "$W/out/kernel.key")" = "$(tools/kernel/key.sh)" ]
  # another key published: build it (3), take nothing
  echo 0000 > "$r/kernel.key"; rm -rf "$W/out"
  run tools/kernel/fetch.sh "$W/out"
  [ "$status" -eq 3 ]; [ ! -e "$W/out" ]
  # a package that is not the one the index lists
  tools/kernel/key.sh > "$r/kernel.key"; echo x >> "$r/linux-headers-$v-roninos_$v-1_amd64.deb"
  run tools/kernel/fetch.sh "$W/out"
  [ "$status" -eq 1 ]; [[ $output == *"not the one the index lists"* ]]
  # an index the key did not sign
  dpkg-deb -b -Zxz "$W/p/linux-headers" "$r/linux-headers-$v-roninos_$v-1_amd64.deb" >/dev/null
  sed -i 's/^Date: .*/Date: Thu, 01 Jan 2026 00:00:00 UTC/' "$r/InRelease"; grep -q '^Date: Thu, 01 Jan 2026' "$r/InRelease"
  run tools/kernel/fetch.sh "$W/out"
  [ "$status" -eq 1 ]; [[ $output == *"does not verify"* ]]
}

@test "two builds of the kernel pass only when they are the same files, and the check says which file differs" {
  for c in a b; do mkdir -p "$W/$c/x/DEBIAN" "$W/$c/x/usr/lib"; printf 'Package: x\nVersion: 1\nArchitecture: all\nMaintainer: t <t@t>\nDescription: t\n' > "$W/$c/x/DEBIAN/control"
    echo same > "$W/$c/x/usr/lib/f"; SOURCE_DATE_EPOCH=1 dpkg-deb --root-owner-group -b "$W/$c/x" "$W/$c/x_1_all.deb" >/dev/null; rm -r "$W/$c/x"
    (cd "$W/$c" && sha256sum -- *.deb > SHA256SUMS); done
  run tools/kernel/same.sh "$W/a" "$W/b"
  [ "$status" -eq 0 ]; [[ $output == *"the same, byte for byte"* ]]
  dpkg-deb -R "$W/a/x_1_all.deb" "$W/y"; echo other > "$W/y/usr/lib/f"
  SOURCE_DATE_EPOCH=1 dpkg-deb --root-owner-group -b "$W/y" "$W/b/x_1_all.deb" >/dev/null; (cd "$W/b" && sha256sum -- *.deb > SHA256SUMS)
  run tools/kernel/same.sh "$W/a" "$W/b"
  [ "$status" -eq 1 ]; [[ $output == *"./usr/lib/f"* ]]
}

@test "the kernel's config: Debian's with CachyOS's option and performance settings, no module signing, binder built in, Rust drivers kept" {
  [ -n "${KERNEL_CONFIG:-}" ] || skip "KERNEL_CONFIG: a config tools/kernel/build.sh made (KERNEL_CONFIG_ONLY=1; .github/workflows/kernel.yml)"
  c=$KERNEL_CONFIG
  grep -qx 'CONFIG_CACHY=y' "$c"
  grep -qx '# CONFIG_MODULE_SIG is not set' "$c"
  grep -qx '# CONFIG_SECURITY_LOCKDOWN_LSM is not set' "$c"
  grep -qx 'CONFIG_ANDROID_BINDER_IPC=y' "$c"
  grep -qx 'CONFIG_RUST=y' "$c"                     # Rust drivers and the panic screen's QR code
  grep -qx 'CONFIG_DRM_PANIC_SCREEN_QR_CODE=y' "$c"
  grep -qx '# CONFIG_X86_X32_ABI is not set' "$c"
  grep -qx 'CONFIG_LOCALVERSION="-roninos"' "$c"
  # the performance settings of CachyOS's default kernel (linux-cachyos PKGBUILD 7.3.10-1, its defaults;
  # proposal 2): 1000 Hz, full preemption, -O3, full tickless, transparent huge pages always, schedutil
  grep -qx 'CONFIG_HZ_1000=y' "$c"
  grep -qx 'CONFIG_HZ=1000' "$c"
  grep -qx 'CONFIG_PREEMPT=y' "$c"
  grep -qx '# CONFIG_PREEMPT_LAZY is not set' "$c"
  grep -qx 'CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE_O3=y' "$c"
  grep -qx 'CONFIG_NO_HZ_FULL=y' "$c"
  grep -qx 'CONFIG_TRANSPARENT_HUGEPAGE_ALWAYS=y' "$c"
  grep -qx 'CONFIG_CPU_FREQ_DEFAULT_GOV_SCHEDUTIL=y' "$c"
  grep -qx 'CONFIG_DEFAULT_TCP_CONG="cubic"' "$c"
  # EEVDF, as CachyOS's default kernel (no BORE), and every 64-bit PC (no CPU level)
  ! grep -q '^CONFIG_SCHED_BORE=y' "$c" || false
  grep -qx 'CONFIG_GENERIC_CPU=y' "$c"
  grep -qx 'CONFIG_X86_64_VERSION=1' "$c"
}

@test "the meta packages point at the kernel kernel.toml names" {
  v=$(awk -F' = ' '$1=="version"{gsub(/"/,"",$2); print $2; exit}' kernel/kernel.toml)
  r=$(awk -F' = ' '$1=="revision"{print $2; exit}' kernel/kernel.toml)
  c=packages/linux-roninos/debian/control
  grep -q "^Depends: \${misc:Depends}, linux-image-$v-roninos (= $v-$r)$" "$c"
  grep -q "^Depends: \${misc:Depends}, linux-headers-$v-roninos (= $v-$r)$" "$c"
  [ "$(dpkg-parsechangelog -l packages/linux-roninos/debian/changelog -S Version)" = "$v-$r" ]
}

@test "the kernel's release date is one date reads: else every build has its own time inside (audit 21 Dec, run 50875885666)" {
  d=$(awk -F' = ' '$1=="date"{gsub(/"/,"",$2); print $2; exit}' kernel/kernel.toml)
  run date -d "$d" +%s
  [ "$status" -eq 0 ]
  [[ $output =~ ^[0-9]+$ ]]
  # and the build stops when it is not, instead of going on with the time of the build
  grep -q 'date -d "$(toml linux date)" +%s) || die' tools/kernel/build.sh
}

@test "no package of Debian's kernel comes along with RoninOS's: its headers answer for what Debian's drivers ask" {
  # xone-dkms (Debian) depends on linux-headers-generic, which only Debian's own headers gave: every PC
  # got the headers of a kernel it does not run, and an entry for it in /lib/modules (21 Dec)
  sed -n '/^Package: linux-headers-roninos$/,/^$/p' packages/linux-roninos/debian/control | grep -qx 'Provides: linux-headers-generic'
  extra=$(grep -v '^#' mirror/backports.list | awk '{n=$1; sub(/.*\//, "", n); sub(/_.*/, "", n); print n}' | grep '^linux-' | grep -vxE 'linux-base|linux-libc-dev|linux-sysctl-defaults' || true)
  [ -z "$extra" ] || { echo "Debian's kernel in the list:" $extra; false; }
}
