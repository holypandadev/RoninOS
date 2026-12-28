#!/bin/bash
# Builds the RoninOS kernel packages into <out>: linux-image-X.Y.Z.R-roninos and
# linux-headers-X.Y.Z.R-roninos (R: kernel.toml's revision).
#   tools/kernel/build.sh <out>
# The same inputs give the same files, on any machine (the proposal, 7A): kernel.org's release and
# CachyOS's tag, both checked against their signatures and pinned sha256, Debian's config with RoninOS's
# changes (kernel/config.sh, kernel/patches), compilers as Debian had them on a fixed date, the release
# date as the build time, fixed user, host and folder, and no module signing key.
# Outside its container it runs itself in one, from the pinned Debian image (tools/base-image).
set -euo pipefail
die() { echo "kernel-build: $*" >&2; exit 1; }
out=${1:?usage: tools/kernel/build.sh <out>}
root=$(cd "$(dirname "$0")/../.." && pwd)
if [ ! -e /.roninos-kernel ]; then
  mkdir -p "$out"; out=$(realpath "$out")
  # KERNEL_BUILD_DIR: a host folder for the build's 30 GB (CI: the runner's second disk); it is /build inside
  work=(); [ -z "${KERNEL_BUILD_DIR:-}" ] || { mkdir -p "$KERNEL_BUILD_DIR"; work=(-v "$(realpath "$KERNEL_BUILD_DIR"):/build"); }
  base=$("$root/tools/pull-base")   # Docker Hub, or the same image from another copy when it refuses
  exec docker run --rm -v "$root:/src:ro" -v "$out:/out" "${work[@]}" -e KERNEL_CONFIG_ONLY -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
    "$base" bash -c 'touch /.roninos-kernel && exec /src/tools/kernel/build.sh /out'
fi

k=/src/kernel
# a value of kernel.toml (python3 is not in the base image yet: awk, for its plain key = value lines)
toml() { awk -v t="[$1]" -v k="$2" '$0==t{s=1;next} /^\[/{s=0} s && $1==k {sub(/^[^=]*= */,""); gsub(/^"|"$/,""); print; exit}' "$k/kernel.toml"; }
ver=$(toml linux version); base=$(toml base version); rev=$(toml package revision); snap=$(toml package snapshot)
[ -n "$ver" ] && [ -n "$base" ] && [ -n "$rev" ] && [ -n "$snap" ] || die "kernel.toml lacks a version, revision or snapshot"

# the compilers and tools as Debian had them on that date
rm -f /etc/apt/sources.list.d/*
cat > /etc/apt/sources.list <<EOS
deb [check-valid-until=no] http://snapshot.debian.org/archive/debian/$snap trixie main
deb [check-valid-until=no] http://snapshot.debian.org/archive/debian/$snap trixie-updates main
deb [check-valid-until=no] http://snapshot.debian.org/archive/debian-security/$snap trixie-security main
EOS
apt-get -o Acquire::Retries=5 update -qq
DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 install -y -qq --no-install-recommends \
  build-essential bc bison flex libssl-dev libelf-dev dwarves rsync cpio kmod python3 debhelper libdw-dev \
  xz-utils ca-certificates zstd gpgv gnupg rustc rust-src bindgen >/dev/null

w=/tmp/dl; rm -rf "$w"; mkdir -p "$w"
# Debian's pool deletes old versions and a site can be down: tools/fetch-pinned then takes the same file
# from snapshot.debian.org or from RoninOS's own copy (tools/publish-upstream.sh)
get() { # <url> <file> <sha256>
  /src/tools/fetch-pinned "$1" "$w/$2" "$3" || die "cannot download $1"
  echo "$3  $w/$2" | sha256sum -c --quiet - || die "checksum mismatch for $1"
}
ring() { cat "$k"/keys/"$1"-*.asc | gpg --dearmor > "$w/$1.gpg"; }
get "$(toml linux url)" linux.tar.xz "$(toml linux sha256)"
ring kernel; xz -dc "$w/linux.tar.xz" | gpgv --keyring "$w/kernel.gpg" "$k/signatures/linux-$ver.tar.sign" - || die "the kernel's signature does not verify"
get "$(toml cachyos url)" cachyos.tar.gz "$(toml cachyos sha256)"
if [ "$base" != "$ver" ]; then
  get "$(toml base url)" base.tar.xz "$(toml base sha256)"
  xz -dc "$w/base.tar.xz" | gpgv --keyring "$w/kernel.gpg" "$k/signatures/linux-$base.tar.sign" - || die "the signature of Linux $base does not verify"
fi
ring cachyos; gpgv --keyring "$w/cachyos.gpg" "$k/signatures/$(toml cachyos tag).tar.gz.asc" "$w/cachyos.tar.gz" || die "CachyOS's signature does not verify"
get "$(toml config url)" config.deb "$(toml config sha256)"

# always the same folder: paths end up in the packages
b=/build; mkdir -p "$b"; find "$b" -mindepth 1 -delete; mkdir -p "$b/cachy" "$b/cfg"
tar -C "$b" -xf "$w/linux.tar.xz"; tar -C "$b/cachy" -xzf "$w/cachyos.tar.gz" --strip-components=1
src="$b/linux-$ver"; [ -d "$src" ] || die "the tarball has no linux-$ver"
# CachyOS's changes: the difference between its tree and kernel.org's, applied without fuzz
[ "$base" = "$ver" ] || tar -C "$b" -xf "$w/base.tar.xz"
[ -d "$b/linux-$base" ] || die "the tarball has no linux-$base"
(cd "$b" && python3 -I "$k/changes.py" "linux-$base" cachy "linux-$ver" "$ver") || die "CachyOS's changes do not apply"
[ "$base" = "$ver" ] || rm -rf "$b/linux-$base"
rm -rf "$b/cachy"
# RoninOS's own changes, few and small, each with its reason at the top of its file
for f in "$k"/patches/*.patch; do (cd "$src" && patch -p1 -s -F0 < "$f") || die "${f##*/} does not apply"; done
dpkg-deb -x "$w/config.deb" "$b/cfg"; cp "$b/cfg/$(toml config path)" "$src/.config" || die "no config in Debian's package"
cd "$src"
. "$k/config.sh"
make -s olddefconfig
! grep -q '^CONFIG_MODULE_SIG=y' .config || die "module signing is still on"
grep -q '^CONFIG_CACHY=y' .config || die "CONFIG_CACHY is not on"
# a driver of the list that a new series renames, or that lacks another option, would be left out in silence
for o in $(hardware); do grep -qx "CONFIG_$o=m" .config || die "kernel/hardware.conf: $o is not a module in the config"; done
"$k/depends.sh" scripts/package/mkdebian || die "cannot give the packages their dependencies"
"$k/headers-postinst.sh" scripts/package/builddeb || die "cannot give the headers their postinst"
# KERNEL_CONFIG_ONLY=1: stop here and give the config (tests check it without a 95-minute build)
if [ -n "${KERNEL_CONFIG_ONLY:-}" ]; then cp .config /out/config; [ -z "${HOST_UID:-}" ] || chown "$HOST_UID:${HOST_GID:-$HOST_UID}" /out/config; exit 0; fi
# pahole writes BTF in parallel: without reproducible_build its order changes from build to build
sed -i 's/consistent_func$/consistent_func,reproducible_build/' scripts/Makefile.btf
grep -q 'consistent_func,reproducible_build$' scripts/Makefile.btf || die "cannot make BTF reproducible"
# the file with sched_ext (sched_ext schedulers: scx_lavd, scx_bpfland) at -O2, the rest of the kernel at -O3: at
# -O3 GCC inlines more into scx_bpf_error_bstr, pahole then keeps it out of BTF, and the kernel registers
# none of sched_ext's functions (-22): no such scheduler would start
grep -q '^CFLAGS_build_policy.o ' kernel/sched/Makefile || die "sched_ext is no longer built in kernel/sched/build_policy.o"
echo 'CFLAGS_build_policy.o += -O2' >> kernel/sched/Makefile
# the Debian changelog's date: mkdebian runs date -R, which knows no SOURCE_DATE_EPOCH
# (an unreadable date left it empty, and each build had its own time inside: run 50875885666)
SOURCE_DATE_EPOCH=$(date -d "$(toml linux date)" +%s) || die "kernel.toml's date is not one date reads: $(toml linux date)"
[[ $SOURCE_DATE_EPOCH =~ ^[0-9]+$ ]] || die "no build time from kernel.toml's date"
export SOURCE_DATE_EPOCH
mkdir -p "$b/bin"; printf '#!/bin/sh\n[ "$*" = -R ] && exec /bin/date -R -d @%s\nexec /bin/date "$@"\n' "$SOURCE_DATE_EPOCH" > "$b/bin/date"
chmod 755 "$b/bin/date"; export PATH="$b/bin:$PATH"
export KBUILD_BUILD_TIMESTAMP="$(toml linux date)" KBUILD_BUILD_USER=roninos KBUILD_BUILD_HOST=roninos KBUILD_BUILD_VERSION=1
export KDEB_CHANGELOG_DIST=trixie DEBFULLNAME=holypanda.dev DEBEMAIL=239265931+holypandadev@users.noreply.github.com
export DEB_BUILD_PROFILES=pkg.linux-upstream.nokerneldbg
make -j"$(nproc)" bindeb-pkg KDEB_PKGVERSION="$ver-$rev" > "$b/build.log" 2>&1 || { tail -n 80 "$b/build.log"; die "the build failed"; }
# a kernel function BPF programs may call, left out of BTF: the kernel boots and that part does not work
! grep -F 'WARN: resolve_btfids' "$b/build.log" || die "functions missing from BTF"
cd "$b"
# no file in the packages is newer than the release date (dpkg-deb brings later ones back to it): a
# build's own time inside would make every build differ
rel=$(TZ=UTC date -d "@$SOURCE_DATE_EPOCH" '+%F %T')
for d in linux-image-*.deb linux-headers-*.deb; do
  late=$(dpkg-deb --fsys-tarfile "$d" | TZ=UTC tar --full-time -tv | awk -v r="$rel" '$4" "$5 > r {print $4" "$5" "$6; exit}')
  [ -z "$late" ] || die "$d has a file newer than the release date: $late"
done
# linux-libc-dev is not published: it would replace Debian's (proposal 1)
cp linux-image-"$ver.$rev-roninos"_*.deb linux-headers-"$ver.$rev-roninos"_*.deb /out/ || die "no kernel packages"
cp build.log /out/build.log
(cd /out && sha256sum -- *.deb > SHA256SUMS)
[ -n "${HOST_UID:-}" ] && chown -R "$HOST_UID:${HOST_GID:-$HOST_UID}" /out
cat /out/SHA256SUMS
