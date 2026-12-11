#!/usr/bin/env bats
# The daily check's pieces (tools/watch), with Nvidia's index and Flathub faked.

setup() {
  b=$(mktemp -d)
  # Nvidia's index: 620.70.10 and a newer 620.80.01; the 580 branch at 580.196.11 and 580.200.02
  printf 'Package: nvidia-driver\nVersion: 620.70.10-1\n\nPackage: nvidia-driver\nVersion: 620.80.01-1\n\nPackage: nvidia-driver\nVersion: 580.196.11-1\n\nPackage: nvidia-driver\nVersion: 580.200.02-1\n\n' | gzip > "$b/Packages.gz"
  printf '#!/bin/sh\nfor a; do last=$a; done\ncat "%s/Packages.gz"\n' "$b" > "$b/curl"
  chmod +x "$b/curl"
}

flathub() { # the GL extensions the fake Flathub has
  printf '#!/bin/sh\ncase "$*" in *remote-ls*) printf "%%s\\n" %s ;; esac\nexit 0\n' "$*" > "$b/flatpak"; chmod +x "$b/flatpak"
}

@test "a new Nvidia driver is taken only once Flathub has its GL extensions, 64 and 32 bit" {
  # owner 2026-12-11: Flatpak apps (Steam, OBS) on Nvidia need Flathub's GL.nvidia-<version>
  flathub org.freedesktop.Platform.GL.nvidia-620-70-10 org.freedesktop.Platform.GL32.nvidia-620-70-10 \
          org.freedesktop.Platform.GL.nvidia-620-80-01
  [ "$(PATH="$b:$PATH" tools/watch/nvidia-newest.sh 13 nvidia-driver)" = 620.70.10-1 ]
  # once Flathub has both, the newer one is taken
  flathub org.freedesktop.Platform.GL.nvidia-620-80-01 org.freedesktop.Platform.GL32.nvidia-620-80-01
  [ "$(PATH="$b:$PATH" tools/watch/nvidia-newest.sh 13 nvidia-driver)" = 620.80.01-1 ]
  # a branch prefix limits the choice to that branch
  flathub org.freedesktop.Platform.GL.nvidia-580-196-11 org.freedesktop.Platform.GL32.nvidia-580-196-11
  [ "$(PATH="$b:$PATH" tools/watch/nvidia-newest.sh 12 nvidia-driver 580.)" = 580.196.11-1 ]
  # nothing usable: no answer, and the caller keeps what it has
  flathub
  run env PATH="$b:$PATH" tools/watch/nvidia-newest.sh 13 nvidia-driver
  [ "$status" -ne 0 ]
}
