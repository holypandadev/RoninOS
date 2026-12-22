#!/bin/bash
# Gives the kernel's headers package the postinst Debian's has: it runs /etc/kernel/header_postinst.d, where
# DKMS builds its drivers (WiFi, the Xbox adapter, the virtual camera, Nvidia). kernel.org's builddeb gives it
# to the image only: when dpkg set the kernel up before the headers were there, DKMS built nothing, without an
# error, and nobody tried again.
#   kernel/headers-postinst.sh <builddeb>
set -euo pipefail
f=${1:?usage: kernel/headers-postinst.sh <builddeb>}
at='ln -s /usr/src/linux-headers-$version $pdir/lib/modules/$version/build'   # the end of install_kernel_headers
[ "$(grep -cF "$at" "$f")" -eq 1 ] || { echo "kernel-headers-postinst: not one \"$at\" in $f" >&2; exit 1; }
add=$(cat <<'SH'
	mkdir -p "$pdir/DEBIAN"
	cat <<-EOF > "$pdir/DEBIAN/postinst"
	#!/bin/sh
	set -e
	[ "\$1" = configure ] || exit 0
	export DEB_MAINT_PARAMS="\$*"
	hookdirs=
	for dir in /etc/kernel/header_postinst.d /usr/share/kernel/header_postinst.d; do
		test -d "\$dir" || continue
		hookdirs="\$hookdirs \$dir"
	done
	test -z "\$hookdirs" || run-parts --report --exit-on-error --arg="$version" \$hookdirs
	exit 0
	EOF
	chmod 755 "$pdir/DEBIAN/postinst"
SH
)
ADD=$add awk -v at="$at" '{ print } index($0, at) { print ENVIRON["ADD"] }' "$f" > "$f.new"
cat "$f.new" > "$f"; rm "$f.new"   # keeps its mode
