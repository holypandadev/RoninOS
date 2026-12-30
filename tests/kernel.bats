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
  for f in kernel/config.sh kernel/kernel.toml kernel/changes.py kernel/resolved/*/instead.patch tools/kernel/build.sh tools/base-image; do
    git reset -q --hard HEAD; echo "# x" >> "$f"; git commit -qam "$f"
    [ "$(tools/kernel/key.sh)" != "$k0" ] || { echo "$f does not change the key"; false; }
    git reset -q --hard HEAD~1
  done
  # nor the tools that only carry the kernel about: it takes almost two hours to build it twice
  for f in get fetch index same key previous; do
    echo "# x" >> "tools/kernel/$f.sh"; git commit -qam "$f"
    [ "$(tools/kernel/key.sh)" = "$k0" ] || { echo "$f.sh changes the key"; false; }
  done
}

@test "the published kernel is taken only under this tree's key, each package checked against the signed index" {
  # a fake repository, signed with a key made here
  export GNUPGHOME="$W/g"; mkdir -m 700 "$GNUPGHOME"
  gpg --batch --quiet --passphrase '' --quick-gen-key "test <t@t>" ed25519 sign never
  gpg --export > "$W/key.pgp"
  v=$(awk -F' = ' '$1=="version"{gsub(/"/,"",$2); print $2; exit}' kernel/kernel.toml)
  v=$v.$(awk -F' = ' '$1=="revision"{print $2; exit}' kernel/kernel.toml)-roninos
  r="$W/repo"; mkdir -p "$r"
  for p in linux-image linux-headers; do
    mkdir -p "$W/p/$p/DEBIAN"; printf 'Package: %s-%s\nVersion: %s-1\nArchitecture: amd64\nMaintainer: t <t@t>\nDescription: t\n' "$p" "$v" "$v" > "$W/p/$p/DEBIAN/control"
    dpkg-deb -b -Zxz "$W/p/$p" "$r/${p}-${v}_${v}-1_amd64.deb" >/dev/null
  done
  (cd "$r" && apt-ftparchive packages . > Packages && apt-ftparchive release . > Release && gpg --batch --yes --clearsign -o InRelease Release)
  tools/kernel/key.sh > "$r/kernel.key"
  export REPO_URL="file://$r" REPO_KEYRING="$W/key.pgp"
  run tools/kernel/fetch.sh "$W/out"
  [ "$status" -eq 0 ]
  [ -f "$W/out/linux-image-${v}_$v-1_amd64.deb" ]
  [ -f "$W/out/linux-headers-${v}_$v-1_amd64.deb" ]
  [ "$(cat "$W/out/kernel.key")" = "$(tools/kernel/key.sh)" ]
  # another key published: build it (3), take nothing
  echo 0000 > "$r/kernel.key"; rm -rf "$W/out"
  run tools/kernel/fetch.sh "$W/out"
  [ "$status" -eq 3 ]; [ ! -e "$W/out" ]
  # nothing published there: build it. A site that does not answer: nobody knows, so an error, never
  # "not published" (a second build of a kernel people already have; review of 22 Dec)
  run env REPO_URL="file://$W/none" tools/kernel/fetch.sh "$W/out"
  [ "$status" -eq 3 ]
  mkdir "$W/web"; (cd "$W/web" && exec python3 -u -m http.server --bind 127.0.0.1 0 > "$W/web.log" 2>&1) & web=$!
  for _ in $(seq 50); do port=$(sed -n 's/.* port \([0-9]*\) .*/\1/p' "$W/web.log"); [ -z "$port" ] || break; sleep 0.1; done
  run env REPO_URL="http://127.0.0.1:$port" tools/kernel/fetch.sh "$W/out"
  kill "$web"; wait "$web" || true
  [ "$status" -eq 3 ]
  run env REPO_URL="http://127.0.0.1:$port" tools/kernel/fetch.sh "$W/out"
  [ "$status" -eq 1 ]
  [[ $output == *"cannot tell"* ]]
  # a package that is not the one the index lists
  tools/kernel/key.sh > "$r/kernel.key"; echo x >> "$r/linux-headers-${v}_$v-1_amd64.deb"
  run tools/kernel/fetch.sh "$W/out"
  [ "$status" -eq 1 ]; [[ $output == *"not the one the index lists"* ]]
  # an index the key did not sign
  dpkg-deb -b -Zxz "$W/p/linux-headers" "$r/linux-headers-${v}_$v-1_amd64.deb" >/dev/null
  sed -i 's/^Date: .*/Date: Thu, 01 Jan 2026 00:00:00 UTC/' "$r/InRelease"; grep -q '^Date: Thu, 01 Jan 2026' "$r/InRelease"
  run tools/kernel/fetch.sh "$W/out"
  [ "$status" -eq 1 ]; [[ $output == *"does not verify"* ]]
}

# A published repository of the test's own, signed: the kernels it carries, the newest first
published() { # <kernel>...
  export GNUPGHOME="$W/g"; r="$W/repo"; rm -rf "$r" "$W/p"; mkdir -p "$r"
  [ -d "$GNUPGHOME" ] || { mkdir -m 700 "$GNUPGHOME"; gpg --batch --quiet --passphrase '' --quick-gen-key "test <t@t>" ed25519 sign never; gpg --export > "$W/key.pgp"; }
  # (dated the same each time: the same packages published again are the same files, whatever second it is)
  deb() { mkdir -p "$W/p/$1/DEBIAN"; printf 'Package: %s\nVersion: 1\nArchitecture: amd64\nMaintainer: t <t@t>\n%sDescription: t\n' "$1" "${2:+Depends: $2
}" > "$W/p/$1/DEBIAN/control"; SOURCE_DATE_EPOCH=1 dpkg-deb -b -Zxz "$W/p/$1" "$r/${1}_1_amd64.deb" >/dev/null; }
  for v; do deb "linux-headers-$v"; done
  deb linux-headers-roninos "linux-headers-$1 (= 1)"
  (cd "$r" && apt-ftparchive packages . > Packages && apt-ftparchive release . > Release && gpg --batch --yes --clearsign -o InRelease Release)
  export REPO_URL="file://$r" REPO_KEYRING="$W/key.pgp"
}
pins() { python3 -I -c "import tomllib; [print(f['dest'], f['url'], f['sha256']) for f in tomllib.load(open('versions.toml', 'rb'))['files']['roninos-modules']['fetch']]"; }

@test "the drivers are built for the kernel people have too: a new kernel pins the headers of the published one" {
  clone; cd "$W/r"
  k=$(grep -om1 'linux-headers-[0-9][^ ]*-roninos' packages/linux-roninos/debian/control); k=${k#linux-headers-}
  other=$(pins | grep -v ^fetched/linux-headers-previous.deb)
  published 7.3.9.1-roninos
  want="fetched/linux-headers-previous.deb https://github.com/holypandadev/RoninOS/releases/latest/download/linux-headers-7.3.9.1-roninos_1_amd64.deb $(sha256sum < "$r/linux-headers-7.3.9.1-roninos_1_amd64.deb" | cut -c1-64)"
  # this tree's kernel is new, and what it pins is not the published one
  run tools/kernel/previous.sh check; echo "$output"
  [ "$status" -eq 1 ]; [[ $output == *"run tools/kernel/previous.sh"* ]]
  run tools/kernel/previous.sh; echo "$output"; [ "$status" -eq 0 ]
  [ "$(pins | grep ^fetched/linux-headers-previous.deb)" = "$want" ]
  [ "$(pins | grep -v ^fetched/linux-headers-previous.deb)" = "$other" ]
  run tools/kernel/previous.sh check; [ "$status" -eq 0 ]
  cp versions.toml "$W/once"; run tools/kernel/previous.sh; [ "$status" -eq 0 ]; cmp versions.toml "$W/once"
  # no such line yet
  sed -i '/fetched\/linux-headers-previous\.deb/d' versions.toml
  run tools/kernel/previous.sh; [ "$status" -eq 0 ]; cmp <(pins | sort) <(printf '%s\n%s\n' "$other" "$want" | sort)
  # once this tree's kernel is the published one, the one before it stays
  published "$k"; cp versions.toml "$W/once"
  run tools/kernel/previous.sh; [ "$status" -eq 0 ]; cmp versions.toml "$W/once"
  run tools/kernel/previous.sh check; [ "$status" -eq 0 ]
  # nothing published (a first batch): nothing to pin, no failure
  run env REPO_URL="file://$W/none" tools/kernel/previous.sh; echo "$output"; [ "$status" -eq 0 ]; cmp versions.toml "$W/once"
  # InRelease away while the batch is signed again: what Release.gpg signs says the same, and nothing is let through
  published 7.3.9.1-roninos; gpg --batch --yes -abs -o "$r/Release.gpg" "$r/Release"; rm "$r/InRelease"
  sed -i '/fetched\/linux-headers-previous\.deb/d' versions.toml; cp versions.toml "$W/none-pinned"
  run tools/kernel/previous.sh check; echo "$output"; [ "$status" -eq 1 ]; [[ $output == *"run tools/kernel/previous.sh"* ]]
  run tools/kernel/previous.sh; [ "$status" -eq 0 ]; [ "$(pins | grep ^fetched/linux-headers-previous.deb)" = "$want" ]
  cp "$W/none-pinned" versions.toml; sed -i 's/^Date: .*/Date: Thu, 01 Jan 2026 00:00:00 UTC/' "$r/Release"
  run tools/kernel/previous.sh; [ "$status" -eq 1 ]; [[ $output == *"does not verify"* ]]; cmp versions.toml "$W/none-pinned"
  rm "$r/Release.gpg"; run tools/kernel/previous.sh; [ "$status" -eq 1 ]; [[ $output == *"has no signature"* ]]
  cp "$W/once" versions.toml
  # an index the key did not sign pins nothing
  published 7.3.8.1-roninos; sed -i 's/^Date: .*/Date: Thu, 01 Jan 2026 00:00:00 UTC/' "$r/InRelease"
  run tools/kernel/previous.sh; [ "$status" -eq 1 ]; [[ $output == *"does not verify"* ]]; cmp versions.toml "$W/once"
}

@test "the kernel before this one, whose drivers are built too, is another kernel" {
  k=$(grep -om1 'linux-headers-[0-9][^ ]*-roninos' packages/linux-roninos/debian/control)
  p=$(pins | sed -n 's/^fetched\/linux-headers-previous.deb //p'); echo "$p"
  [[ $p == https://github.com/holypandadev/RoninOS/releases/latest/download/linux-headers-*-roninos_*_amd64.deb\ * ]]
  [[ $p != *"/${k}_"* ]]
  # a pull request is told when its new kernel does not have the published one there
  grep -q 'tools/kernel/previous.sh check' .github/workflows/ci.yml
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
  # the revision is in the kernel's own name: a new build installs beside the one that works (below)
  grep -qx "CONFIG_LOCALVERSION=\".$(awk -F' = ' '$1=="revision"{print $2; exit}' kernel/kernel.toml)-roninos\"" "$c"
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
  # every driver of kernel/hardware.conf, as a module; the BIOS chip's stays out
  for o in $(sed 's/[[:space:]]*#.*//; /^[[:space:]]*$/d' kernel/hardware.conf); do grep -qx "CONFIG_$o=m" "$c" || { echo "$o is not on"; false; }; done
  grep -qx '# CONFIG_SPI_INTEL_PCI is not set' "$c"
  # EEVDF, as CachyOS's default kernel (no BORE), and every 64-bit PC (no CPU level)
  ! grep -q '^CONFIG_SCHED_BORE=y' "$c" || false
  grep -qx 'CONFIG_GENERIC_CPU=y' "$c"
  grep -qx 'CONFIG_X86_64_VERSION=1' "$c"
}

@test "the meta packages point at the kernel kernel.toml names" {
  v=$(awk -F' = ' '$1=="version"{gsub(/"/,"",$2); print $2; exit}' kernel/kernel.toml)
  r=$(awk -F' = ' '$1=="revision"{print $2; exit}' kernel/kernel.toml)
  c=packages/linux-roninos/debian/control
  grep -q "^Depends: \${misc:Depends}, linux-image-$v.$r-roninos (= $v-$r)$" "$c"
  grep -q "^Depends: \${misc:Depends}, linux-headers-$v.$r-roninos (= $v-$r)$" "$c"
  [ "$(dpkg-parsechangelog -l packages/linux-roninos/debian/changelog -S Version)" = "$v-$r" ]
}

@test "a new build of the same kernel version installs beside the old one, never over it (review of 22 Dec)" {
  # DKMS takes the old kernel's modules out before the new files land: over it, a driver that then does not
  # build left a PC with Nvidia with no driver and no earlier kernel to start
  grep -q -- '--set-str LOCALVERSION ".$rev-roninos"' kernel/config.sh
  grep -q 'linux-image-"$ver.$rev-roninos"_' tools/kernel/build.sh
  # and it is the one GRUB starts (sort -V, as RoninHub and the earlier versions do): after the first one published,
  # which had no revision in its name, and after any lower revision or version
  now=$(sed -n 's/^Depends: .*linux-image-\([^ ]*\) (.*/\1/p' packages/linux-roninos/debian/control)
  v=${now%-roninos}; n=${v##*.}; v=${v%.*}
  [ "$n" -ge 1 ]
  for old in 7.3.10-roninos 7.3.9.12-roninos "$v.$((n - 1))-roninos"; do
    [ "$(printf '%s\n' "$now" "$old" | sort -V | tail -n 1)" = "$now" ] || { echo "GRUB would start $old, not $now"; false; }
  done
  [ "$(printf '%s\n' "$v.9-roninos" "$v.10-roninos" | sort -V | tail -n 1)" = "$v.10-roninos" ]
  # and every check that wants RoninOS's kernel by its name takes this one: live-build finds the ISO's by its
  # flavour, as the end of the name; the VM's self-test and the ISO's and the install's tests
  touch "$W/vmlinuz-$now"
  [ -e "$W"/vmlinuz-*"$(sed -n 's/^ *--linux-flavours \([^ ]*\) .*/\1/p' live/auto/config)" ]
  line=$(grep 'fail kernel "the running kernel' tests/vm/selftest/roninos-selftest.sh)
  (uname() { echo "$now"; }; fail() { echo "$2"; exit 1; }; eval "$line")
  ! (uname() { echo 7.3.4+deb13-amd64; }; fail() { exit 1; }; eval "$line") || false
  re=$(sed -n "s/^ *grep -qE '^squashfs-root\(.*\)' .*/\1/p" tests/iso.bats | grep vmlinuz)
  grep -qE "^$re" <<<"/boot/vmlinuz-$now"
  re=$(sed -n 's/.*re.fullmatch(r"vmlinuz-\([^"]*\)".*/\1/p' tests/vm/install-test.py)
  grep -qxE "$re" <<<"$now"
}

@test "an install may keep the kernel before this one only when the published driver brought it" {
  { echo 'import re'; sed -n '/^def kernels_ok/,/^$/p' tests/vm/install-test.py; cat <<'P'; } > "$W/k.py"
o, b, d = "7.3.11.1-roninos", "7.3.10.3-roninos", "7.3.4+deb13-amd64"
v = lambda *k: ["vmlinuz-" + i for i in k]
for images, own, brought, want in [
    (v(o), o, "", True), (v(b, o), o, b, True),
    (v(b, o), o, "", False),                     # nothing asked for it
    (v(d, o), o, "", False), (v(d, o), o, d, False), (v(d), d, "", False),    # Debian's
    (v(b), o, b, False),                         # this version's is missing
    (v(b, d, o), o, b, False),
    (v("7.3.12.1-roninos", o), o, "7.3.12.1-roninos", False),                 # a newer one would start instead
    (v("7.3.9.4-roninos", "7.3.10.3-roninos"), "7.3.10.3-roninos", "7.3.9.4-roninos", True),   # as numbers, not text
]:
    assert kernels_ok(images, own, brought) is want, (images, own, brought)
P
  command -v python3 >/dev/null || { apt-get update -qq; apt-get install -y -qq python3-minimal >/dev/null; }
  python3 "$W/k.py"
}

@test "the kernel's build starts from any of the three copies of Debian's image (review of 22 Dec)" {
  grep -q 'base=$("$root/tools/pull-base")' tools/kernel/build.sh
  ! grep -q 'cat "$root/tools/base-image"' tools/kernel/build.sh || false
}

@test "the headers' package runs DKMS's hook when it is set up, as Debian's does (review of 22 Dec)" {
  # when dpkg set the kernel up before the headers, DKMS built nothing, said nothing and nobody tried again
  b=${BUILDDEB:-$W/builddeb}
  [ -n "${BUILDDEB:-}" ] || printf 'install_kernel_headers () {\n\tpdir=debian/$1\n\tversion=${1#linux-headers-}\n\tmkdir -p $pdir/lib/modules/$version\n\tln -s /usr/src/linux-headers-$version $pdir/lib/modules/$version/build\n}\n' > "$b"
  cp "$b" "$W/b"; bash kernel/headers-postinst.sh "$W/b"
  sh -n "$W/b"
  # the function as the build runs it
  sed -n '/^install_kernel_headers () {$/,/^}$/p' "$W/b" > "$W/f"
  mkdir -p "$W/w/scripts/package"; printf '#!/bin/sh\n' > "$W/w/scripts/package/install-extmod-build"; chmod +x "$W/w/scripts/package/install-extmod-build"
  mkdir -p "$W/w/debian/linux-headers-1.2-3-t" "$W/hooks/header_postinst.d"
  printf '#!/bin/sh\necho "$1 [$DEB_MAINT_PARAMS]" > %s/ran\n' "$W" > "$W/hooks/header_postinst.d/dkms"; chmod +x "$W/hooks/header_postinst.d/dkms"
  (cd "$W/w" && CROSS_COMPILE= srctree=. sh -euc '. "$1"; install_kernel_headers linux-headers-1.2-3-t' sh "$W/f")
  p="$W/w/debian/linux-headers-1.2-3-t/DEBIAN/postinst"
  [ -x "$p" ]
  sed "s#/etc/kernel/header_postinst.d#$W/hooks/header_postinst.d#; s#/usr/share/kernel/header#$W/none/header#" "$p" > "$W/post"
  sh "$W/post" abort-upgrade 1
  [ ! -e "$W/ran" ]
  sh "$W/post" configure 1.2-2
  grep -qx '1.2-3-t \[configure 1.2-2\]' "$W/ran"
  # a hook that fails says so; no hooks folder is no error
  printf '#!/bin/sh\nexit 1\n' > "$W/hooks/header_postinst.d/dkms"
  ! sh "$W/post" configure 2>/dev/null || false
  rm -r "$W/hooks"
  sh "$W/post" configure
  # another builddeb stops the build at its start
  echo x > "$W/other"
  ! bash kernel/headers-postinst.sh "$W/other" 2>/dev/null || false
  grep -q '$k/headers-postinst.sh" scripts/package/builddeb' tools/kernel/build.sh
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
  # and Debian's wireguard asks for wireguard-modules, which only a kernel gives: without this,
  # "apt install wireguard" brought Debian's 6.12 kernel to a PC that has the module already
  sed -n '/^Package: linux-image-roninos$/,/^$/p' packages/linux-roninos/debian/control | grep -qx 'Provides: linux-image-generic, virtualbox-guest-modules, wireguard-modules (= 1.0.0)'
  extra=$(grep -v '^#' mirror/backports.list | awk '{n=$1; sub(/.*\//, "", n); sub(/_.*/, "", n); print n}' | grep '^linux-' | grep -vxE 'linux-base|linux-libc-dev|linux-sysctl-defaults' || true)
  [ -z "$extra" ] || { echo "Debian's kernel in the list:" $extra; false; }
}

@test "every file the kernel's build downloads has a second source, and the signatures come with the repository" {
  # Debian's pool deletes old versions, and a site can be down (audit of PR 85)
  grep -q 'tools/fetch-pinned "$1" "$w/$2" "$3"' tools/kernel/build.sh
  ! grep -nE '\b(curl|wget)\b' tools/kernel/build.sh || false
  ver=$(sed -n '/^\[linux\]/,/^\[cachyos\]/s/^version = "\(.*\)"/\1/p' kernel/kernel.toml)
  tag=$(sed -n 's/^tag = "\(.*\)"/\1/p' kernel/kernel.toml)
  base=$(sed -n '/^\[base\]/,/^\[config\]/s/^version = "\(.*\)"/\1/p' kernel/kernel.toml)
  [ -s "kernel/signatures/linux-$ver.tar.sign" ]
  [ -s "kernel/signatures/linux-$base.tar.sign" ]
  [ -s "kernel/signatures/$tag.tar.gz.asc" ]
}

# gh for tools/kernel/get.sh: $W/artifacts.json, and $W/runs.<n>.json for the nth look at the runs (the last one
# stays); a download gives the kernel of the artifact's run, whose files say which run it was
fake_gh() {
  mkdir -p "$W/bin"
  cat > "$W/bin/gh" <<'SH'
#!/bin/bash
d=$(dirname "$0")/..
if [ "$1 $2" = "run download" ]; then
  id=$3; while [ $# -gt 0 ]; do [ "$1" = -D ] && o=$2; shift; done
  mkdir -p "$o"; echo "run $id" > "$o/k.deb"; cp "$d/key" "$o/kernel.key"; (cd "$o" && sha256sum k.deb > SHA256SUMS); exit
fi
# $W/errors: how many of the next questions GitHub answers with an error
e=$(cat "$d/errors" 2>/dev/null || echo 0); echo x >> "$d/asked"
[ "$e" -eq 0 ] || { echo $((e - 1)) > "$d/errors"; echo "gh: HTTP 502" >&2; exit 1; }
u=$2; while [ $# -gt 0 ]; do [ "$1" = -q ] && q=$2; shift; done
case $u in
  */artifacts*) n=$(cat "$d/looks" 2>/dev/null || echo 0); f=$d/artifacts.$n.json; [ -e "$f" ] || f=$d/artifacts.json ;;
  */kernel.yml/runs*) n=$(( $(cat "$d/looks" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$d/looks"; f=$d/runs.$n.json; [ -e "$f" ] || f=$d/runs.json ;;
esac
jq -r "$q" "$f"
SH
  printf '#!/bin/sh\n' > "$W/bin/sleep"; chmod +x "$W/bin/gh" "$W/bin/sleep"
  tools/kernel/key.sh > "$W/key"
  echo '{"workflow_runs":[]}' > "$W/runs.json"; arts > "$W/artifacts.json"
}
# <run> <branch> <head repository> <sha>: this repository is number 1
art() { echo "{\"expired\":false,\"workflow_run\":{\"id\":$1,\"head_branch\":\"$2\",\"head_repository_id\":$3,\"repository_id\":1,\"head_sha\":\"$4\"}}"; }
arts() { local IFS=,; echo "{\"artifacts\":[$*]}"; }
krun() { echo "{\"id\":$1,\"head_branch\":\"$2\",\"head_repository\":{\"id\":$3},\"repository\":{\"id\":1},\"head_sha\":\"$4\",\"status\":\"$5\"}"; }
kruns() { local IFS=,; echo "{\"workflow_runs\":[$*]}"; }
get() { rm -rf "$W/out" "$W/looks"; run env PATH="$W/bin:$PATH" REPO_URL="file://$W/none" GITHUB_REPOSITORY=o/r SHA=abc EVENT="$1" timeout 60 tools/kernel/get.sh "$W/out"; echo "$output"; }

@test "main and the daily check take only the kernel main built, never one from a fork's branch called main (audit of PR 85)" {
  fake_gh
  arts "$(art 9 main 2 abc)" "$(art 8 lab/x 1 abc)" > "$W/artifacts.json"
  for e in push ""; do get "$e"; [ "$status" -ne 0 ]; [ ! -e "$W/out/k.deb" ]; done
  arts "$(art 9 main 2 abc)" "$(art 8 lab/x 1 abc)" "$(art 7 main 1 old)" > "$W/artifacts.json"
  for e in push ""; do get "$e"; [ "$status" -eq 0 ]; grep -qx 'run 7' "$W/out/k.deb"; done
}

@test "a pull request takes any kernel of its key this repository built twice the same, or its own commit's; never another fork's" {
  fake_gh
  arts "$(art 9 main 2 zzz)" > "$W/artifacts.json"
  get pull_request; [ "$status" -ne 0 ]
  arts "$(art 9 main 2 zzz)" "$(art 8 lab/x 1 old)" > "$W/artifacts.json"
  get pull_request; [ "$status" -eq 0 ]; grep -qx 'run 8' "$W/out/k.deb"
  # a fork's pull request that changes the kernel: its own run built it, and it publishes nothing
  arts "$(art 6 patch 2 abc)" > "$W/artifacts.json"
  get pull_request; [ "$status" -eq 0 ]; grep -qx 'run 6' "$W/out/k.deb"
}

@test "while main builds its kernel, main, the daily check and other pull requests wait for it instead of failing (audit of PR 85)" {
  fake_gh
  # main's run goes on for two looks, then its kernel is there
  for n in 1 2; do kruns "$(krun 7 main 1 old in_progress)" > "$W/runs.$n.json"; done
  arts "$(art 7 main 1 old)" > "$W/artifacts.3.json"; kruns "$(krun 7 main 1 old completed)" > "$W/runs.3.json"
  for e in push "" pull_request; do get "$e"; [ "$status" -eq 0 ]; grep -qx 'run 7' "$W/out/k.deb"; done
  # nobody builds it (a fork's run on its own "main" is not main's): said at once, not after hours
  rm "$W"/runs.?.json "$W"/artifacts.?.json
  kruns "$(krun 9 main 2 zzz in_progress)" > "$W/runs.json"
  for e in push "" pull_request; do get "$e"; [ "$status" -ne 0 ]; [[ $output == *"no kernel of key"* ]]; [ "$(cat "$W/looks")" -le 5 ]; done
}

@test "an error from GitHub while waiting for the kernel counts as not yet; only several in a row end the wait (audit of PR 86)" {
  fake_gh
  arts "$(art 7 main 1 old)" > "$W/artifacts.json"
  for n in 1 4; do
    echo "$n" > "$W/errors"
    get push
    [ "$status" -eq 0 ]
    grep -qx 'run 7' "$W/out/k.deb"
  done
  # GitHub down for good: said so, after a few looks, and not as a kernel nobody builds
  echo 999 > "$W/errors"; rm -f "$W/asked"
  get push
  [ "$status" -ne 0 ]
  [[ $output == *"GitHub does not answer"* ]]
  [ "$(wc -l < "$W/asked")" -le 10 ]
}

@test "the wait for the kernel leaves the build job time for its packages (audit of PR 86)" {
  looks=$(sed -n 's/^for _ in $(seq \([0-9]*\)); do$/\1/p' tools/kernel/get.sh)
  step=$(sed -n 's/^  sleep \([0-9]*\)$/\1/p' tools/kernel/get.sh)
  limit=$(sed -n '/^  build:$/,/^    steps:$/s/^    timeout-minutes: \([0-9]*\)$/\1/p' .github/workflows/ci.yml)
  [ $((looks * step / 60 + 90)) -le "$limit" ]
}

@test "main compares its kernel with one a pull request of this repository built, never a fork's (audit of PR 85)" {
  sed -n '/^  same:$/,$p' .github/workflows/kernel.yml | sed -n "s/^ *-q '\(.*\)')\$/\1/p" > "$W/q"
  [ "$(wc -l < "$W/q")" -eq 1 ]
  arts "$(art 9 patch 2 a)" "$(art 7 main 1 b)" "$(art 5 lab/x 1 c)" > "$W/a.json"
  [ "$(jq -r "$(cat "$W/q")" "$W/a.json")" = 5 ]
}

@test "the kernel's packages say what they need: the initramfs, its tools and the compiler DKMS builds with" {
  # without them the kernel was set up before initramfs-tools in the ISO, and nobody made its initrd:
  # an ISO that does not start (run 50914527108). kernel.org's packages name no dependency at all
  m=${MKDEBIAN:-$W/mkdebian}
  [ -n "${MKDEBIAN:-}" ] || cat > "$m" <<'MK'
Package: $packagename-${KERNELRELEASE}
Architecture: $debarch
Description: Linux kernel, version ${KERNELRELEASE}
 This package contains the Linux kernel.
EOF
cat <<EOF >> debian/control

Package: linux-headers-${KERNELRELEASE}
Architecture: $debarch
Description: Linux kernel headers for ${KERNELRELEASE} on $debarch
 This package provides kernel header files.
Package: linux-image-${KERNELRELEASE}-dbg
Description: Linux kernel debugging symbols for ${KERNELRELEASE}
EOF
MK
  cp "$m" "$W/m"
  bash kernel/depends.sh "$W/m"
  [ "$(grep -A1 -xF 'Depends: kmod, linux-base, initramfs-tools (>= 0.120+deb8u2) | linux-initramfs-tool' "$W/m" | tail -n 1)" = 'Description: Linux kernel, version ${KERNELRELEASE}' ]
  [ "$(grep -A1 -E '^Depends: gcc, gcc-14, ' "$W/m" | tail -n 1)" = 'Description: Linux kernel headers for ${KERNELRELEASE} on $debarch' ]
  [ "$(grep -c '^Depends: ' "$W/m")" -eq 2 ]
  # a release that writes its packages another way stops the build at its start, not after an hour
  echo 'Description: something else' > "$W/other"
  ! bash kernel/depends.sh "$W/other" 2>/dev/null || false
  grep -q 'kernel/depends.sh\|\$k/depends.sh' tools/kernel/build.sh
}

@test "the kernel's own patches apply after CachyOS's, and a full TPM log shows no warning at the start (owner 23 Dec)" {
  grep -q 'for f in "$k"/patches/\*.patch' tools/kernel/build.sh
  [ "$(grep -n 'patches/\*.patch' tools/kernel/build.sh | cut -d: -f1)" -gt "$(grep -n 'changes.py' tools/kernel/build.sh | tail -n 1 | cut -d: -f1)" ]
  grep -q '^-.*efi_warn("Failed to measure data' kernel/patches/efi-measure-quiet.patch
  grep -q '^+.*efi_debug("Failed to measure data' kernel/patches/efi-measure-quiet.patch
}

# kernel/changes.py on three small trees: a (the release CachyOS's tag was made on), b (CachyOS's), c (the one to
# change); each file is its lines. changes <version> [<a folder of resolved clashes>]
lines() { mkdir -p "$(dirname "$W/$1")"; printf '%s\n' $2 > "$W/$1"; }
changes() {
  mkdir -p "$W/t"; cp kernel/changes.py "$W/t/"; rm -rf "$W/t/resolved"; [ -z "${2:-}" ] || cp -r "$2" "$W/t/resolved"
  (cd "$W" && python3 -I t/changes.py a b c "$1")
}

@test "CachyOS's changes go on a newer release wherever its lines moved, and leave no other file" {
  lines a/x "1 2 3 4 5 6 7 8 9"; lines b/x "1 2 3 4 ours 5 6 7 8 9"; lines c/x "0 0 0 1 2 3 4 5 6 7 8 9"
  lines b/new/y "a b"; lines a/gone "a b"; lines c/gone "a b"
  run changes 7.3.11; echo "$output"; [ "$status" -eq 0 ]
  [ "$(paste -sd' ' "$W/c/x")" = "0 0 0 1 2 3 4 ours 5 6 7 8 9" ]
  [ "$(cd "$W/c" && find . -type f | sort | paste -sd' ')" = "./new/y ./x" ]
}

@test "a change kernel.org took in since is left out and said; one that only looks like it is a clash" {
  lines a/x "1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18"; lines b/x "1 2 3 one 4 5 6 7 8 9 10 11 12 13 14 two 15 16 17 18"
  lines c/x "1 2 3 one 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18"
  run changes 7.3.11; echo "$output"; [ "$status" -eq 0 ]
  [[ $output == *"x: kernel.org has a change already: @@"* ]]
  [ "$(paste -sd' ' "$W/c/x")" = "1 2 3 one 4 5 6 7 8 9 10 11 12 13 14 two 15 16 17 18" ]
  # kernel.org put something else there: nothing is changed, not even what fits
  lines c/x "1 2 3 theirs 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18"; cp "$W/c/x" "$W/before"
  run changes 7.3.11; echo "$output"; [ "$status" -eq 3 ]
  [[ $output == *"do not fit Linux 7.3.11"*"--- x"*"+one"* ]]
  [[ $output != *"+two"* ]]
  cmp "$W/c/x" "$W/before"
}

@test "a clash a person resolved is resolved from that release on, in its series, only for that very change" {
  lines a/x "1 2 3 4 5 6"; lines b/x "1 2 3 ours 4 5 6"
  r="$W/res/7.3.11-x"; mkdir -p "$r"
  (cd "$W" && diff -u a/x b/x > "$r/changes.patch" || [ $? -eq 1 ])
  lines a/z "1 2 3 theirs 4 5 6"; lines b/z "1 2 3 theirs ours 4 5 6"
  (cd "$W" && diff -u a/z b/z | sed 's|^\([-+]* [ab]\)/z|\1/x|' > "$r/instead.patch"); rm "$W/a/z" "$W/b/z"
  try() { lines c/x "1 2 3 theirs 4 5 6"; run changes "$1" "$W/res"; }
  for v in 7.3.11 7.3.12; do
    try $v; echo "$output"; [ "$status" -eq 0 ]
    [ "$(paste -sd' ' "$W/c/x")" = "1 2 3 theirs ours 4 5 6" ]
    [[ $output == *"x: a change goes in as kernel/resolved/7.3.11-x has it"* ]]
  done
  for v in 7.3.10 7.4.11; do try $v; [ "$status" -eq 3 ] || { echo "resolved for $v"; false; }; done
  # CachyOS changed its side since: a person has to look again
  lines b/x "1 2 3 ours2 4 5 6"; try 7.3.12; [ "$status" -eq 3 ]
  # nor when the place changed once more
  lines b/x "1 2 3 ours 4 5 6"; lines c/x "1 2 3 theirs2 4 5 6"; run changes 7.3.12 "$W/res"; [ "$status" -eq 3 ]
}

@test "the kernel's build takes the changes through kernel/changes.py, from the pair they were made with" {
  b=tools/kernel/build.sh
  grep -q 'python3 -I "$k/changes.py" "linux-$base" cachy "linux-$ver" "$ver") || die' $b
  # another release than the kernel's own: checked by its signature as well
  grep -q 'gpgv --keyring "$w/kernel.gpg" "$k/signatures/linux-$base.tar.sign" - || die' $b
  # each resolved clash is one change of one file, before and after
  for d in kernel/resolved/*/; do
    [[ $(basename "$d") =~ ^[0-9]+\.[0-9]+\.[0-9]+-[a-z0-9-]+$ ]]
    [ "$(grep -c '^@@ ' "$d/changes.patch")" = 1 ]
    [ "$(grep -c '^@@ ' "$d/instead.patch")" = 1 ]
  done
}
