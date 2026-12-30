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

@test "the build containers' Debian image is pinned by digest, and upstream.py can move the pin" {
  grep -qE '^debian:trixie@sha256:[0-9a-f]{64}$' tools/base-image
  for f in tools/build/Dockerfile tools/dev/Dockerfile; do grep -qx 'FROM ${BASE}' "$f"; done
  for f in tools/build/run.sh tools/dev/run.sh; do grep -q -- '--build-arg BASE="$base"' "$f"; done
  ! grep -n 'debian:trixie' .github/workflows/*.yml || false     # the workflows read tools/base-image
  d=$(mktemp -d); echo "debian:trixie@sha256:$(printf a%.0s {1..64})" > "$d/base-image"
  new=$(printf b%.0s {1..64})
  run python3 -I -c "import sys; sys.path.insert(0, 'tools/watch'); import upstream; print(upstream.move_base_image('$d/base-image', lambda: 'sha256:$new'))"
  [ "$status" -eq 0 ]
  [ "$(cat "$d/base-image")" = "debian:trixie@sha256:$new" ]
  [[ "$output" == *"Debian base image (debian:trixie)"* ]]
  # unchanged: nothing moved, nothing said
  run python3 -I -c "import sys; sys.path.insert(0, 'tools/watch'); import upstream; print(upstream.move_base_image('$d/base-image', lambda: 'sha256:$new'))"
  [ "$output" = None ]
}

# A copy of the tree update.sh works on, with Nvidia's index, Flathub, backports and Mozilla faked:
# Nvidia 620.70.10 → 620.80.01, 580.196.11 → 580.200.02, libfoo 1.0 → 2.0 in backports,
# Firefox 161.0 → 162.0.1.
fake_tree() {
  t=$(mktemp -d); git -C "$t" init -q
  mkdir -p "$t/tools/watch" "$t/tools/nvidia" "$t/tools/stack" "$t/tools/firefox" "$t/mirror" \
           "$t/packages/roninos-nvidia/debian" "$t/packages/roninos-nvidia-legacy/debian" "$t/packages/roninos-branding/debian"
  cp tools/watch/update.sh "$t/tools/watch/"
  printf '#!/bin/sh\ncase $1 in 13) echo 620.80.01-1;; 12) echo 580.200.02-1;; esac\n' > "$t/tools/watch/nvidia-newest.sh"
  printf '#!/bin/sh\necho "https://x/nvidia-driver_$2_amd64.deb 00 $2"\n[ "$1" != 12 ] || echo "https://x/nvidia-kernel-dkms_$2_amd64.deb 00 $2"\n' > "$t/tools/nvidia/make-list.sh"
  printf '#!/bin/sh\nr=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)\nprintf "# gate\\nhttp://x/libfoo_2.0_amd64.deb 11 2.0\\n" > "$r/mirror/backports.list"\n' > "$t/tools/stack/make-list.sh"
  printf '#!/bin/sh\nprintf "# Firefox\\nhttps://m/firefox_162.0.1~build1_amd64.deb 22 162.0.1~build1\\nhttps://m/firefox-l10n-fr_162.0.1~build1_all.deb 33 162.0.1~build1\\n"\n' > "$t/tools/firefox/make-list.sh"
  chmod +x "$t"/tools/*/*.sh
  printf '# gate\nhttp://x/libfoo_1.0_amd64.deb 11 1.0\n' > "$t/mirror/backports.list"
  printf '# Firefox 161.0~build2 from https://m, index of 2026-12-01T00:00:00Z (x)\nhttps://m/firefox_161.0~build2_amd64.deb 44 161.0~build2\n' > "$t/mirror/firefox.list"
  printf '[mirrorset.backports]\nlist = "mirror/backports.list"\n\n[mirrorset.firefox]\nversion = "161.0"\nlist = "mirror/firefox.list"\nsource = ["https://archive.mozilla.org/pub/firefox/releases/{v}/source/firefox-{v}.source.tar.xz"]\nsource_sha256 = { "https://archive.mozilla.org/pub/firefox/releases/161.0/source/firefox-161.0.source.tar.xz" = "%s" }\n\n[pkg.other]\nversion = "161.0"\n' "$(printf 'a%.0s' $(seq 64))" > "$t/versions.toml"
  # Mozilla's SHA256SUMS of 162.0.1 (the source's line among the others)
  mkdir -p "$t/moz/162.0.1"; export MOZILLA_RELEASES="file://$t/moz"
  printf '%s  linux-x86_64/en-US/firefox-162.0.1.tar.xz\n%s  source/firefox-162.0.1.source.tar.xz\n' "$(printf 'c%.0s' $(seq 64))" "$(printf 'b%.0s' $(seq 64))" > "$t/moz/162.0.1/SHA256SUMS"
  echo "https://x/nvidia-driver_620.70.10-1_amd64.deb 00 620.70.10-1" > "$t/packages/roninos-nvidia/mirror.list"
  echo "https://x/nvidia-driver_580.196.11-1_amd64.deb 00 580.196.11-1" > "$t/packages/roninos-nvidia-legacy/mirror.list"
  for p in roninos-nvidia:620.70.10 roninos-nvidia-legacy:580.196.11 roninos-branding:0.6.8; do
    printf '%s (%s) trixie; urgency=medium\n\n  * x\n\n -- a <a@b>  Sun, 13 Dec 2026 00:00:00 +0000\n' "${p%%:*}" "${p#*:}" \
      > "$t/packages/${p%%:*}/debian/changelog"
  done
  git -C "$t" add -A; git -C "$t" -c user.name=t -c user.email=t@t commit -qm base
}

@test "the daily check names each part it moved: each Nvidia branch, backports, Firefox" {
  fake_tree
  run "$t/tools/watch/update.sh" "$t"
  [ "$status" -eq 0 ]
  [ "$(sort "$t/out/watch-parts" | tr '\n' ' ')" = "backports firefox nvidia nvidia-legacy " ]
}

@test "the daily check moves the Nvidia package RoninOS patches with its branch: the file it is made from, its version, its changelog" {
  fake_tree
  mkdir -p "$t/packages/nvidia-kernel-open-dkms/debian"
  printf 'nvidia-kernel-open-dkms (620.70.10-1+roninos3) trixie; urgency=medium\n\n  * x\n\n -- a <a@b>  Sun, 13 Dec 2026 00:00:00 +0000\n' > "$t/packages/nvidia-kernel-open-dkms/debian/changelog"
  printf '\n[files.nvidia-kernel-open-dkms]\nversion = "620.70.10-1"\nfetch = [\n  { url = "https://x/nvidia-kernel-open-dkms_620.70.10-1_amd64.deb", sha256 = "%s", dest = "fetched/nvidia.deb" },\n]\n\n[pkg.after]\nversion = "1"\n' "$(printf 'a%.0s' $(seq 64))" >> "$t/versions.toml"
  printf '#!/bin/sh\necho "https://x/nvidia-driver_$2_amd64.deb 00 $2"\n[ "$1" != 13 ] || echo "# patched by RoninOS (packages/nvidia-kernel-open-dkms): https://x/nvidia-kernel-open-dkms_$2_amd64.deb %s $2"\n' "$(printf 'd%.0s' $(seq 64))" > "$t/tools/nvidia/make-list.sh"
  git -C "$t" add -A; git -C "$t" -c user.name=t -c user.email=t@t commit -qm patched
  run env WATCH_ONLY=nvidia "$t/tools/watch/update.sh" "$t"
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(head -n1 "$t/packages/nvidia-kernel-open-dkms/debian/changelog")" = "nvidia-kernel-open-dkms (620.80.01-1+roninos1) trixie; urgency=medium" ]
  grep -qx "  { url = \"https://x/nvidia-kernel-open-dkms_620.80.01-1_amd64.deb\", sha256 = \"$(printf 'd%.0s' $(seq 64))\", dest = \"fetched/nvidia.deb\" }," "$t/versions.toml"
  [ "$(git -C "$t" diff -U0 versions.toml | grep -c '^[-+] *[v{]')" -eq 4 ]
  grep -qx 'version = "620.80.01-1"' "$t/versions.toml"
  # the 580 branch has nothing patched, but RoninOS builds its modules from the same file (roninos-modules)
  printf '\n[files.roninos-modules]\nversion = "580.196.11-1"\nfetch = [\n  { url = "https://x/nvidia-kernel-dkms_580.196.11-1_amd64.deb", sha256 = "%s", dest = "fetched/nvidia-kernel-dkms.deb" },\n  { url = "https://x/linux-headers-1.deb", sha256 = "%s", dest = "fetched/linux-headers-previous.deb" },\n]\n' "$(printf 'a%.0s' $(seq 64))" "$(printf 'c%.0s' $(seq 64))" >> "$t/versions.toml"
  printf '#!/bin/sh\necho "https://x/nvidia-driver_$2_amd64.deb 00 $2"\necho "https://x/nvidia-kernel-dkms_$2_amd64.deb %s $2"\n' "$(printf 'f%.0s' $(seq 64))" > "$t/tools/nvidia/make-list.sh"
  git -C "$t" add -A; git -C "$t" -c user.name=t -c user.email=t@t commit -qm moved
  run env WATCH_ONLY=nvidia-legacy "$t/tools/watch/update.sh" "$t"
  [ "$status" -eq 0 ]
  git -C "$t" diff --quiet -- packages/nvidia-kernel-open-dkms
  [ "$(git -C "$t" diff -U0 versions.toml | grep -c '^[-+] *[v{]')" -eq 4 ]
  grep -qx "  { url = \"https://x/nvidia-kernel-dkms_580.200.02-1_amd64.deb\", sha256 = \"$(printf 'f%.0s' $(seq 64))\", dest = \"fetched/nvidia-kernel-dkms.deb\" }," "$t/versions.toml"
  # the previous kernel's headers, in the same list, are not the driver's
  grep -qx "  { url = \"https://x/linux-headers-1.deb\", sha256 = \"$(printf 'c%.0s' $(seq 64))\", dest = \"fetched/linux-headers-previous.deb\" }," "$t/versions.toml"
}

@test "a driver package that nothing asks for any more stays in the list while Nvidia makes it" {
  # 620.70.10's packages stopped asking for libnvidia-fbc1: a PC with the one before could not update
  t=$(mktemp -d)
  p() { printf 'Package: %s\nArchitecture: %s\nVersion: %s\nSHA256: 00\nFilename: ./%s_%s_%s.deb\n%s\n' "$1" "$2" "$3" "$1" "$3" "$2" "${4:+Depends: $4
}"; }
  { p nvidia-driver amd64 1-1 "libkept (= 1-1), libgone (= 1-1)"; p libkept amd64 1-1; p libkept i386 1-1; p libgone amd64 1-1; p libhelper amd64 9-1
    p nvidia-driver amd64 2-1; p libkept amd64 2-1; p libkept i386 2-1; p libnever amd64 2-1; } > "$t/Packages"
  printf '# Nvidia 1-1 from x\n' > "$t/old"
  for f in nvidia-driver_1-1_amd64 libkept_1-1_amd64 libgone_1-1_amd64 libhelper_9-1_amd64; do
    v=${f#*_}; echo "https://x/$f.deb 00 ${v%_*}" >> "$t/old"
  done
  run python3 -I tools/nvidia/closure.py "$t/Packages" 2-1 nvidia-driver
  [ "$(cut -d' ' -f1-3 <<<"$output")" = "nvidia-driver amd64 2-1" ]
  # only what the list had, for the architecture it had, and only where Nvidia made it again
  run env KEEP="$t/old" python3 -I tools/nvidia/closure.py "$t/Packages" 2-1 nvidia-driver
  [ "$(cut -d' ' -f1-3 <<<"$output")" = "$(printf 'libkept amd64 2-1\nnvidia-driver amd64 2-1')" ]
  # and the daily check gives it the list the branch had
  fake_tree
  printf '#!/bin/sh\necho "https://x/nvidia-driver_$2_amd64.deb 00 $2"\nsed "s/^/# was: /" "$KEEP"\n' > "$t/tools/nvidia/make-list.sh"
  run env WATCH_ONLY=nvidia "$t/tools/watch/update.sh" "$t"
  [ "$status" -eq 0 ]
  grep -qx '# was: https://x/nvidia-driver_620.70.10-1_amd64.deb 00 620.70.10-1' "$t/packages/roninos-nvidia/mirror.list"
}

@test "the daily check moves Firefox to Mozilla's newest release, and the version of its source code with it" {
  fake_tree
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(cat "$t/out/watch-parts")" = firefox ]
  grep -qx 'https://m/firefox-l10n-fr_162.0.1~build1_all.deb 33 162.0.1~build1' "$t/mirror/firefox.list"
  ! grep -q 161.0 "$t/mirror/firefox.list" || false
  grep -qx -- '- Firefox: 161.0 → 162.0.1' "$t/out/watch.md"
  # only the Firefox entry's version moves, and its source's sha256 with it, from Mozilla's SHA256SUMS
  # (tools/publish-sources.sh publishes no source without its pinned sha256)
  [ "$(git -C "$t" diff -U0 versions.toml | grep '^[-+]v')" = "$(printf -- '-version = "161.0"\n+version = "162.0.1"')" ]
  grep -qx "source_sha256 = { \"https://archive.mozilla.org/pub/firefox/releases/162.0.1/source/firefox-162.0.1.source.tar.xz\" = \"$(printf 'b%.0s' $(seq 64))\" }" "$t/versions.toml"
  [ "$(grep -c '^source_sha256' "$t/versions.toml")" -eq 1 ]
  [ "$(git -C "$t" diff --name-only | sort | tr '\n' ' ')" = "mirror/firefox.list versions.toml " ]
  # the same release again: nothing moves
  git -C "$t" add -A; git -C "$t" -c user.name=t -c user.email=t@t commit -qm moved
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  [ "$status" -eq 0 ]; [ ! -s "$t/out/watch-parts" ]; git -C "$t" diff --quiet -- mirror versions.toml
}

@test "Firefox does not move while its source's sha256 cannot be read: the source code could not be published" {
  fake_tree
  rm "$t/moz/162.0.1/SHA256SUMS"
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  echo "$output"; [ "$status" -eq 0 ]; [ ! -s "$t/out/watch-parts" ]
  [[ "$output" == *"Firefox: the sha256 of its source code could not be read"* ]]
  grep -q 161.0 "$t/mirror/firefox.list"
  git -C "$t" diff --quiet -- mirror versions.toml
  # a SHA256SUMS without the source's line, or with something that is no sha256: the same
  printf 'zz  source/firefox-162.0.1.source.tar.xz\n' > "$t/moz/162.0.1/SHA256SUMS"
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  [ ! -s "$t/out/watch-parts" ]; git -C "$t" diff --quiet -- mirror versions.toml
}

@test "Mozilla's repository out of reach skips Firefox; an index it did not sign holds Firefox back, said in an issue" {
  fake_tree
  printf '#!/bin/sh\necho "make-list: cannot download x" >&2\nexit 3\n' > "$t/tools/firefox/make-list.sh"
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  [ "$status" -eq 0 ]; [ ! -s "$t/out/watch-parts" ]
  [[ "$output" == *"Firefox: Mozilla's repository did not answer"* ]]
  grep -q 161.0 "$t/mirror/firefox.list"
  printf '#!/bin/sh\necho "make-list: InRelease is not signed with Mozilla'"'"'s key" >&2\nexit 1\n' > "$t/tools/firefox/make-list.sh"
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  # audit 2026-12-16: a new Mozilla key stopped the whole check; now only Firefox waits, loudly
  [ "$status" -eq 0 ]; [ ! -s "$t/out/watch-parts" ]
  grep -q 161.0 "$t/mirror/firefox.list"
  grep -q "InRelease is not signed with Mozilla's key" "$t/out/firefox-held.md"
  # the check opens (or updates) an issue with it
  grep -q 'out/firefox-held.md' .github/workflows/watch.yml
  grep -q 'Firefox held back' .github/workflows/watch.yml
}

@test "the daily check hands make-list the date of the index Firefox was last taken from" {
  fake_tree
  printf '# Firefox 161.0~build2 from https://m index of 2026-12-01T10:00:00Z (x)\nhttps://m/firefox_161.0~build2_amd64.deb 44 161.0~build2\n' > "$t/mirror/firefox.list"
  printf '#!/bin/sh\necho "not-before=$MOZILLA_NOT_BEFORE" >&2\nexit 3\n' > "$t/tools/firefox/make-list.sh"
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  [[ "$output" == *"not-before=2026-12-01T10:00:00Z"* ]]
}

@test "WATCH_ONLY: the daily check moves one part and leaves the rest as they are" {
  fake_tree
  run env WATCH_ONLY=nvidia-legacy "$t/tools/watch/update.sh" "$t"
  [ "$status" -eq 0 ]
  [ "$(cat "$t/out/watch-parts")" = nvidia-legacy ]
  [ "$(git -C "$t" diff --name-only | sort | tr '\n' ' ')" = "packages/roninos-nvidia-legacy/debian/changelog packages/roninos-nvidia-legacy/mirror.list " ]
  grep -q 580.200.02 "$t/out/watch.md"
  ! grep -q 620 "$t/out/watch.md" || false
}

# upstream.py with the network faked: every MOVE entry and the base image have a newer version.
upstream_fake() { # <dir> [WATCH_ONLY]
  cp versions.toml "$1/"; mkdir -p "$1/tools"; cp tools/base-image "$1/tools/"
  local src=$PWD
  (cd "$1" && env WATCH_ONLY="${2:-}" python3 -I -c "
import sys; sys.path.insert(0, '$src/tools/watch'); import upstream
upstream.github_latest = lambda url: '999.0.0'
upstream.github_releases = lambda url: []
upstream.codeberg_latest = lambda url: '999.0'
upstream.gnome_latest = lambda url: '${FAKE_GNOME:-999.0}'
upstream.sid_version = lambda source, suite=None: '999.0-1'
upstream.stable_version = lambda source: '${FAKE_STABLE:-1.7.6-1~deb13u1}'
upstream.sha256 = lambda url, codename='sid': 'f' * 64
upstream.registry_digest = lambda: 'sha256:' + 'e' * 64
upstream.get = lambda *a, **k: b'[{\"version\": \"go1.25.999\"}, {\"version\": \"go1.99.0\"}]'
sys.argv = ['upstream.py', 'versions.toml']; upstream.main()" >/dev/null)
}

@test "the apps, tools and sid rebuilds the daily check moves are each a part of their own" {
  d=$(mktemp -d); upstream_fake "$d"
  run sort "$d/out/watch-parts"
  [[ "$output" == *uv* && "$output" == *zed* && "$output" == *libinput* ]]
  ! grep -qx hyprland "$d/out/watch-parts" || false     # the desktop is only listed for a person
  # watched since the audit of 2026-12-13: themes, the controller rules, the installer's pictures
  for p in adw-gtk3 darkly python3-textual-image game-devices-udev; do
    grep -qx "$p" "$d/out/watch-parts" || { echo "$p is not watched"; false; }
  done
  grep -q 'game-devices-udev/archive/999.0.tar.gz' "$d/versions.toml"
  # a new series of a GNOME app waits for its first fix release
  ! grep -qx decibels "$d/out/watch-parts" || false
}

@test "nothing the daily check moves by itself changes the kernel's key: nobody would build that kernel" {
  # audit of PR 86: it moved tools/base-image, which makes the kernel. A candidate takes only a kernel
  # main built, so every check would have failed until a person moved the image on main
  d=$(mktemp -d); git ls-files -z kernel tools/kernel tools/base-image versions.toml | xargs -0 cp --parents -t "$d"
  git -C "$d" init -q; git -C "$d" add -A; k0=$("$d/tools/kernel/key.sh")
  for only in '' base-image; do
    upstream_fake "$d" "$only"; git -C "$d" add -A
    [ "$("$d/tools/kernel/key.sh")" = "$k0" ] || { echo "WATCH_ONLY='$only' changes the kernel's key"; false; }
    ! grep -qx base-image "$d/out/watch-parts" || false
  done
  grep -qx uv "$d/out/watch-parts"      # it did run and move the rest
}

@test "what the daily check cannot do for the kernel by itself is said: a series that ended" {
  d=$(mktemp -d); cat > "$d/t.py" <<'PY'
import sys, json, datetime; sys.path.insert(0, 'tools/watch'); import upstream as u
open(sys.argv[1] + '/k', 'w').write('[linux]\nversion = "7.3.10"\n[cachyos]\ntag = "cachyos-7.3.10-1"\n')
def look(tags, org, days=15):
    def get(url, accept=None):
        if 'kernel.org' in url:
            return json.dumps({'releases': [{'version': v, 'iseol': e} for v, e in org]}).encode()
        return json.dumps([{'tag_name': t, 'published_at': (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=days + i)).strftime('%Y-%m-%dT%H:%M:%SZ')} for i, t in enumerate(tags)]).encode()
    u.get = get
    return u.kernel_report(sys.argv[1] + '/k')
now = ['cachyos-7.4.0-1', 'cachyos-7.3.10-1', 'cachyos-6.18.70-1', 'cachyos-7.4-rc7-1', 'cachyos-7.3.9-1']
assert look(now, [('7.4', False), ('7.3.10', False), ('6.18.70', False), ('next-20261221', False)]) == []
# a newer one comes in by itself, with or without a tag of CachyOS's (tools/watch/kernel.py): nothing for a person
assert look(now, [('7.3.11', False)]) == look(['cachyos-7.3.11-2', 'cachyos-7.3.9-1'], [('7.3.11', False)]) == []
assert look(now, [('7.3.10', True)]) == look(now, [('7.4.1', False)]) == ['kernel: the 7.3 series gets no more fixes from kernel.org (pinned: 7.3.10)']
# ended, and the next one is on its way in
assert look(now + ['cachyos-7.4.3-1', 'cachyos-7.4.2-1'], [('7.3.10', True)]) == []
# an answer it cannot read is an error, never "nothing newer"
for bad in (([], [('7.3.10', False)]), (now, [])):
    try: look(*bad)
    except ValueError: continue
    raise SystemExit('read as nothing newer')
PY
  python3 -I "$d/t.py" "$d"
  # could not look: no report, so the workflow leaves the issue as it is
  upstream_fake "$d"
  [ ! -e "$d/out/kernel-report.md" ]
  [ -e "$d/out/upstream-report.md" ]
  grep -q 'elif \[ -e out/kernel-report.md \]; then' .github/workflows/watch.yml
  grep -q 'tools/issue.sh open "$t" out/kernel-issue.md' .github/workflows/watch.yml
}

@test "a Decibels that needs a libadwaita newer than Debian stable's is not tried; one that can be built is" {
  # 17 Dec: issue #26 sat open for days over Decibels 49, which no one can build on Debian 13
  d=$(mktemp -d); FAKE_GNOME=999.1 upstream_fake "$d"
  ! grep -q decibels "$d/out/watch-parts" || false
  [ ! -s "$d/out/upstream-skipped.txt" ]           # held is not "could not look": the issue can close
  d=$(mktemp -d); FAKE_GNOME=999.1 FAKE_STABLE=1.8.0-1~bpo13+1 upstream_fake "$d"
  grep -qx decibels "$d/out/watch-parts"
  grep -q '^- decibels: 48.0 → 999.1$' "$d/out/watch.md"
  d=$(mktemp -d); FAKE_GNOME=48.1 upstream_fake "$d"   # a fix of the 48 series needs nothing newer
  grep -q '^- decibels: 48.0 → 48.1$' "$d/out/watch.md"
}

@test "stable_version reads Debian's answer: epoch and revision dropped; an answer it cannot read skips the part" {
  run python3 -I -c "
import sys, json; sys.path.insert(0, 'tools/watch'); import upstream as u
def answer(a): u.get = lambda *x, **k: json.dumps(a).encode()
answer([{'libadwaita-1': {'stable': {'1.7.6-1~deb13u1': {}}, 'trixie-backports': {'1:1.8.0-1~bpo13+1': {}}}}])
assert u.stable_version('libadwaita-1') == '1.8.0', u.stable_version('libadwaita-1')
for bad in ([], {'error': 'x'}, [{'libadwaita-1': {'stable': {'1.8.rc1-1': {}, '1.8.0-1': {}}}}]):
    answer(bad)
    try:
        u.stable_version('libadwaita-1'); print('read', bad); sys.exit(1)
    except (KeyError, ValueError):
        pass      # caught by main(): the part goes to the skipped list
"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "WATCH_ONLY: upstream.py moves only the named part" {
  d=$(mktemp -d); upstream_fake "$d" uv
  [ "$(cat "$d/out/watch-parts")" = uv ]
  diff <(python3 -I -c "import tomllib; d=tomllib.load(open('versions.toml','rb')); d['pkg'].pop('uv'); print(d)") \
       <(python3 -I -c "import tomllib; d=tomllib.load(open('$d/versions.toml','rb')); print(d['pkg']['uv']['version']); d['pkg'].pop('uv'); print(d)" | tail -n +2)
  grep -q "'999.0.0'" <(python3 -I -c "import tomllib; print(tomllib.load(open('$d/versions.toml','rb'))['pkg']['uv'])")
  [ "$(cat "$d/tools/base-image")" = "$(cat tools/base-image)" ]
}

@test "after a failed candidate, each part is tried alone, one after the other" {
  p=$(mktemp); printf 'nvidia\nbackports\nuv\n' > "$p"
  # a whole candidate with three parts failed: the first part next, the others queued
  [ "$(tools/watch/next-part.sh '' '' "$p" failure)" = "nvidia backports,uv" ]
  # a part's own run, passed or not: the next in the queue
  [ "$(tools/watch/next-part.sh nvidia backports,uv /dev/null failure)" = "backports uv" ]
  [ "$(tools/watch/next-part.sh backports uv /dev/null success)" = "uv " ]
  # the last part: nothing more
  [ -z "$(tools/watch/next-part.sh uv '' /dev/null failure)" ]
  # a whole candidate that passed, or failed with a single part: nothing to split
  [ -z "$(tools/watch/next-part.sh '' '' "$p" success)" ]
  printf 'nvidia\n' > "$p"
  [ -z "$(tools/watch/next-part.sh '' '' "$p" failure)" ]
}

@test "main's packages that never reached people go out first when the candidate that would have taken them fails" {
  p=$(mktemp); next() { UNPUBLISHED=$1 tools/watch/next-part.sh "$2" "$3" "$p" "$4"; }
  printf 'nvidia\nuv\n' > "$p"
  [ "$(next why '' '' failure)" = "republish nvidia,uv" ]
  [ -z "$(next why '' '' success)" ]          # it took them along
  printf 'nvidia\n' > "$p"; [ "$(next why '' '' failure)" = "republish " ]
  printf 'republish\n' > "$p"; [ -z "$(next why '' '' failure)" ]     # itself: the next check tries again
}

# a clone of a main that is <hours> old, whose batch says it is of <commit | none>
published_from() { # <hours> <what the commit after changes>
  r=$(mktemp -d); trunk=main; git init -q -b "$trunk" "$r/o"; mkdir "$r/bin"
  c() { GIT_COMMITTER_DATE="@$(( $(date +%s) - $1 * 3600 )) +0000" git -C "$r/o" -c user.name=t -c user.email=t@t commit -q -m x; }
  mkdir -p "$r/o/packages" "$r/o/docs"; echo 1 > "$r/o/packages/a"; echo 1 > "$r/o/docs/a"; git -C "$r/o" add -A; c 90
  first=$(git -C "$r/o" rev-parse HEAD)
  echo 2 > "$r/o/$2/a"; git -C "$r/o" add -A; c "$1"
  git clone -q --depth=1 "file://$r/o" "$r/w"      # as the workflow's checkout: no history
  printf '#!/bin/sh\n[ -e "%s/notes" ] || exit 1\ncat "%s/notes"\n' "$r" "$r" > "$r/bin/gh"; chmod +x "$r/bin/gh"
}
unpublished() { (cd "$r/w" && PATH="$r/bin:$PATH" GITHUB_REPOSITORY=o/r "$BATS_TEST_DIRNAME/../tools/watch/unpublished.sh" 2>/dev/null); }

@test "a publish that failed after main moved is seen by the next check, not left for a person (review 23 Dec)" {
  published_from 7 packages
  echo "RoninOS package batch x. Packages of commit $first" > "$r/notes"
  [ "$(unpublished)" = "the published batch is of ${first:0:7}, and the packages changed since" ]
  # main's own batch is out
  echo "Packages of commit $(git -C "$r/o" rev-parse HEAD)" > "$r/notes"; [ -z "$(unpublished)" ]
  # one from before batches said it
  echo "RoninOS package batch x." > "$r/notes"; [ -n "$(unpublished)" ]
  # GitHub not answering is no answer
  rm "$r/notes"; run unpublished; [ "$status" -eq 0 ]; [ -z "$output" ]
  # its own publish may still be running
  published_from 1 packages; echo "Packages of commit $first" > "$r/notes"; [ -z "$(unpublished)" ]
  # nothing that makes a package changed: there is nothing to publish
  published_from 7 docs; echo "Packages of commit $first" > "$r/notes"; [ -z "$(unpublished)" ]
}

@test "main published again is a candidate like any other: an empty commit on it, built, tested and published" {
  python3 -I - <<'PY'
import re
w = open('.github/workflows/watch.yml').read()
step = lambda name: re.search(r'      - name: ' + re.escape(name) + r'\n(.*?)(?=\n      - |\n  \S|\Z)', w, re.S).group(1)
look, put = step("Look whether main's packages reached people"), step('Put them on a candidate branch')
assert 'tools/watch/unpublished.sh' in look and "inputs.only == '' || inputs.only == 'republish'" in look
assert 'UNPUBLISHED: ${{ steps.unpublished.outputs.why }}' in put
assert 'UNPUBLISHED: ${{ needs.detect.outputs.unpublished }}' in step('Try the next part on its own')
# every batch says its commit, or the check would publish the same one for ever
p = open('.github/workflows/publish.yml').read()
assert 'SOURCE_COMMIT: ${{ inputs.commit || github.event.workflow_run.head_sha }}' in p
assert 'commit: ${{ needs.release.outputs.commit }}' in w and 'commit: ${{ steps.move.outputs.commit }}' in w
PY
  grep -q 'Packages of commit $SOURCE_COMMIT' tools/publish-apt.sh
  # the step as written, with nothing new and with main waiting
  body=$(sed -n '/- name: Put them on a candidate branch/,/- name: Settle the issue of what was held back/p' .github/workflows/watch.yml | sed -n '/run: |/,$p' | sed '1d;$d' | sed 's/^          //')
  r=$(mktemp -d); trunk=main; git init -q --bare -b "$trunk" "$r/o.git"; git init -q -b "$trunk" "$r/w"
  mkdir -p "$r/w/tools/watch" "$r/w/out"; cp tools/watch/push-candidate.sh "$r/w/tools/watch/"; echo out > "$r/w/.gitignore"; git -C "$r/w" add -A
  git -C "$r/w" -c user.name=t -c user.email=t@t commit -q -m base; base=$(git -C "$r/w" rev-parse HEAD)
  git --git-dir="$r/o.git" fetch -q "$r/w" "+$base:refs/heads/$trunk"
  body=${body//https:\/\/x-access-token:\$\{GH_TOKEN\}@github.com\/\$\{GITHUB_REPOSITORY\}.git/$r/o.git}
  put() { : > "$r/out"; : > "$r/w/out/watch-parts"; (cd "$r/w" && env UNPUBLISHED="$1" ONLY= GH_TOKEN=x GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=7 GITHUB_OUTPUT="$r/out" GITHUB_STEP_SUMMARY="$r/sum" bash -e -c "$body"); }
  put ""; ! grep -q '^branch=' "$r/out" || false
  put "the published batch is of abc"; cat "$r/out"
  grep -qx 'parts=republish' "$r/out"
  b=$(sed -n 's/^branch=//p' "$r/out"); [ -n "$b" ]
  [ "$(git --git-dir="$r/o.git" rev-parse "$b^")" = "$base" ]
  git --git-dir="$r/o.git" diff --quiet "$base" "$b"
}

@test "Hyprland's libraries of a new series: it, its plugins and roninos-snap are built again, each with a version of its own" {
  fake_tree; mkdir -p "$t/packages/roninos-snap/debian"
  cp packages/roninos-snap/debian/{control,changelog} "$t/packages/roninos-snap/debian/"; cp tools/watch/upstream.py "$t/tools/watch/"
  sed -n '/^\[deb.hyprland\]/,/^rev/p;/^\[deb.hyprland-plugins\]/,/^rev/p' versions.toml >> "$t/versions.toml"
  l='http://d/libaquamarine-dev_0.16.0-3%7ebpo13%2b1_amd64.deb 11 0.16.0-3~bpo13+1'
  printf '# gate\nhttp://x/libfoo_1.0_amd64.deb 11 1.0\n%s\n' "$l" > "$t/mirror/backports.list"
  git -C "$t" add -A; git -C "$t" -c user.name=t -c user.email=t@t commit -qm hypr
  moves() { # <the library's new line>
    printf '#!/bin/sh\nr=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)\nprintf "# gate\\nhttp://x/libfoo_2.0_amd64.deb 11 2.0\\n%%s\\n" "%s" > "$r/mirror/backports.list"\n' "$1" > "$t/tools/stack/make-list.sh"
    git -C "$t" checkout -q -- mirror packages versions.toml
    run env WATCH_ONLY=backports "$t/tools/watch/update.sh" "$t"; echo "$output"; [ "$status" -eq 0 ]
    revs=$(sed -n 's/^rev = //p' "$t/versions.toml" | xargs); snap=$(dpkg-parsechangelog -l "$t/packages/roninos-snap/debian/changelog" -S Version)
  }
  was=$(sed -n 's/^rev = //p' "$t/versions.toml" | xargs); old=$(dpkg-parsechangelog -l packages/roninos-snap/debian/changelog -S Version)
  read -r h p <<<"$was"
  # a fix of the same series keeps the plugins' ABI: nothing to do
  moves "${l//0.16.0/0.16.1}"; [ "$revs $snap" = "$was $old" ]
  moves "${l//0.16.0-/0.17.0+ds-}"; [ "$revs" = "$((h + 1)) $((p + 1))" ]; dpkg --compare-versions "$snap" gt "$old"
  cmp packages/roninos-snap/debian/control "$t/packages/roninos-snap/debian/control"
}

@test "Go moves to a new series at its first fix release: the older ones stop getting fixes" {
  go() { python3 -I - "$1" "$2" <<'PY'
import sys; sys.path.insert(0, 'tools/watch'); import upstream as u, re
src = open('tools/watch/upstream.py').read()
have, rel = sys.argv[1], sys.argv[2].split()
cands = [v for v in rel if re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", v) and u.ripe(have, v)]
assert 'cands = [v for v in rel if re.fullmatch(r"[0-9]+\\.[0-9]+\\.[0-9]+", v) and ripe(have, v)]' in src
print(max(cands, key=u.vkey) if cands else have)
PY
  }
  [ "$(go 1.27.5 '1.28.0 1.27.7')" = 1.27.7 ]
  [ "$(go 1.27.5 '1.28 1.27.7')" = 1.27.7 ]
  [ "$(go 1.27.5 '1.28.1 1.27.7')" = 1.28.1 ]
}

@test "the daily check is scheduled three times a day, hours apart, and goes on with the queued parts" {
  run grep -cE '^\s*- cron: "[0-9]+ [0-9]+ \* \* \*"' .github/workflows/watch.yml
  [ "$output" -ge 3 ]
  grep -q 'WATCH_ONLY: ${{ inputs.only }}' .github/workflows/watch.yml
  grep -q 'tools/watch/next-part.sh' .github/workflows/watch.yml
  grep -q 'gh workflow run watch.yml' .github/workflows/watch.yml
}

@test "a candidate is published only after the whole CI passed on it (upgrade test included), and the installer test" {
  # audit 2026-12-13: the daily check ran only meta.bats, nvidia.bats, the ISO and the boot test
  w=.github/workflows/watch.yml ci=.github/workflows/ci.yml
  grep -q '^  workflow_call:' $ci
  # every checkout in ci.yml takes the ref it is given
  [ "$(grep -c 'actions/checkout@' $ci)" -eq "$(grep -c 'ref: ${{ inputs.ref }}' $ci)" ]
  grep -B1 'bats tests/upgrade.bats' $ci | grep -q "if: github.event_name != 'pull_request'"
  awk '/^  tests:/{t=1} t && /^  [a-z]/ && !/^  tests:/{t=0} t' $w > "$BATS_TEST_TMPDIR/tests-job"
  grep -q 'uses: ./.github/workflows/ci.yml' "$BATS_TEST_TMPDIR/tests-job"
  grep -q 'ref: ${{ needs.detect.outputs.branch }}' "$BATS_TEST_TMPDIR/tests-job"
  grep -q 'needs: \[detect, iso, tests\]' $w
  grep -q '^  install-test:' .github/workflows/iso.yml
  grep -q 'mode: \[whole, alongside, free, free-new-esp, nvidia-offline, nvidia-internet, nvidia-580\]' .github/workflows/iso.yml
}

fake_gh_issues() { # <open issue number or empty>
  printf '#!/bin/sh\necho "$*" >> "%s/gh-calls"\ncase "$*" in *"issue list"*) echo "%s" ;; esac\nexit 0\n' "$b" "$1" > "$b/gh"; chmod +x "$b/gh"
}

@test "a part tried on its own that fails is held back and said so (audit 2026-12-15: the step died first)" {
  fake_gh_issues ""
  run env PATH="$b:$PATH" ONLY=backports PARTS=backports ISO=failure TESTS=success BRANCH=watch/x \
    GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=1 bash -e tools/watch/hold.sh
  echo "$output"; [ "$status" -eq 0 ]
  grep -q 'issue create -t Update held back' "$b/gh-calls"
  grep -q 'Held back: backports' "$b/gh-calls"
}

@test "a failed candidate of several parts comments on the open issue and says each part is tried alone" {
  fake_gh_issues 27
  run env PATH="$b:$PATH" ONLY= PARTS=backports,darkly ISO=success TESTS=failure BRANCH=watch/x \
    GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=1 bash -e tools/watch/hold.sh
  [ "$status" -eq 0 ]
  grep -q 'issue comment 27' "$b/gh-calls"
  grep -q 'each part is now tried on its own' "$b/gh-calls"
}

@test "a failed candidate's branch is deleted once the issue says what it held, with the commit it was at" {
  # audit 2026-12-15: only a passing candidate's watch/ branch was deleted; failed ones piled up
  printf '#!/bin/sh\necho "$*" >> "%s/gh-calls"\ncase "$*" in *"git/ref/heads/"*) echo 0123abcd ;; esac\nexit 0\n' "$b" > "$b/gh"; chmod +x "$b/gh"
  run env PATH="$b:$PATH" ONLY= PARTS=backports ISO=failure TESTS=success BRANCH=watch/20261215-9 \
    GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=1 bash -e tools/watch/hold.sh
  echo "$output"; [ "$status" -eq 0 ]
  grep -q '0123abcd' "$b/gh-calls"
  grep -qx 'api -X DELETE repos/o/r/git/refs/heads/watch/20261215-9' "$b/gh-calls"
  # the issue is written first, then the branch goes
  [ "$(grep -n 'issue' "$b/gh-calls" | tail -n1 | cut -d: -f1)" -lt "$(grep -n 'X DELETE' "$b/gh-calls" | cut -d: -f1)" ]
  # never a branch that is not a candidate
  : > "$b/gh-calls"
  run env PATH="$b:$PATH" ONLY= PARTS=backports ISO=failure TESTS=success BRANCH=main \
    GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=1 bash -e tools/watch/hold.sh
  ! grep -q 'X DELETE' "$b/gh-calls" || false
  sed -n '/^  hold:/,/^  next:/p' .github/workflows/watch.yml | grep -q 'contents: write'
}

@test "the daily check's hold step runs tools/watch/hold.sh" {
  grep -q 'run: tools/watch/hold.sh' .github/workflows/watch.yml
}

@test "the daily check marks the checks main requires as passed on the commit it moves main to" {
  # owner 2026-12-15: main only takes commits with the CI green; the daily check runs that same CI first
  f=.github/workflows/watch.yml
  sed -n '/^  release:/,/^  publish:/p' "$f" | grep -q 'statuses: write'
  s=tools/watch/release.sh
  grep -q 'for c in leaks tool-tests packages; do' "$s"
  # before main moves
  [ "$(grep -n 'statuses/' "$s" | head -n1 | cut -d: -f1)" -lt "$(grep -n 'HEAD:refs/heads/main' "$s" | cut -d: -f1)" ]
}

@test "a failed publish opens an issue, since main has already moved" {
  f=.github/workflows/publish.yml
  # whichever of its jobs it was
  sed -n '/^  alert:/,$p' "$f" | grep -qx '    needs: \[prepare, catalogue, sign, publish\]'
  sed -n '/^  alert:/,$p' "$f" | grep -qF "contains(needs.*.result, 'failure')"
  grep -q 'issues: write' "$f"
  # what the step says, run as written: apt-repo.bats "a failed publish says it once, truly"
}

mkrelease() { # <seconds from now the signature is valid until>
  printf 'Date: %s\nValid-Until: %s\n' "$(date -u -R)" "$(date -u -R -d "@$(( $(date +%s) + $1 ))")" > "$b/InRelease"
  printf '#!/bin/sh\ncat "%s/InRelease"\n' "$b" > "$b/curl"; chmod +x "$b/curl"
}

@test "the daily check warns when the published packages' signature has under 14 days left" {
  # audit 2026-12-15: if the weekly re-signing stopped, every PC would see "Release expired" after 30 days
  fake_gh_issues ""
  mkrelease $((10 * 86400))
  run env PATH="$b:$PATH" tools/watch/check-signature.sh o/r
  echo "$output"; [ "$status" -eq 0 ]
  grep -q 'issue create' "$b/gh-calls"
}

@test "with weeks of signature left, nothing is said" {
  fake_gh_issues ""
  mkrelease $((25 * 86400))
  run env PATH="$b:$PATH" tools/watch/check-signature.sh o/r
  [ "$status" -eq 0 ]
  [ ! -e "$b/gh-calls" ] || ! grep -q 'issue create' "$b/gh-calls"
}

@test "the daily check reads the date from Release while InRelease is away, and still fails when GitHub does not answer" {
  # the weekly signing changes InRelease last, and one cut there leaves it for the next try: PCs read Release then
  fake_gh_issues ""; mkrelease $((25 * 86400))
  printf '#!/bin/sh\ncase "$*" in */InRelease) exit 22 ;; */Release) cat "%s/InRelease" ;; esac\n' "$b" > "$b/curl"
  run env PATH="$b:$PATH" tools/watch/check-signature.sh o/r
  echo "$output"; [ "$status" -eq 0 ]; [[ $output == *"valid until"* ]]
  printf '#!/bin/sh\nexit 22\n' > "$b/curl"
  run env PATH="$b:$PATH" tools/watch/check-signature.sh o/r
  [ "$status" -ne 0 ]
}

@test "the daily check runs the signature check" {
  grep -q 'tools/watch/check-signature.sh' .github/workflows/watch.yml
}

@test "a backports list that only changes order is no update (audit 2026-12-15: 3 hours a day on a reorder)" {
  printf '# h\nhttp://x/a_1_all.deb s1 1\nhttp://x/b_2_all.deb s2 2\n' > "$b/old"
  printf '# h\nhttp://x/b_2_all.deb s2 2\nhttp://x/a_1_all.deb s1 1\n' > "$b/new"
  tools/watch/same-list.sh "$b/old" "$b/new"
  printf '# h\nhttp://x/b_3_all.deb s3 3\nhttp://x/a_1_all.deb s1 1\n' > "$b/new"
  run tools/watch/same-list.sh "$b/old" "$b/new"
  [ "$status" -eq 1 ]
  grep -q 'tools/watch/same-list.sh "$old" mirror/backports.list' tools/watch/update.sh
}

@test "a prebuilt program moves only when its file matches the checksum its authors publish" {
  # audit 2026-12-15: new versions of the prebuilt programs were published with no check of them
  run python3 - <<'PY'
import hashlib, json, sys
sys.path.insert(0, "tools/watch")
import upstream
blob = b"the new zed"
good = hashlib.sha256(blob).hexdigest()
def fake(digest, sums=None):
    def get(url, accept=None):
        if url.startswith("https://api.github.com/repos/zed-industries/zed/releases/tags/"):
            assets = [{"name": "zed-linux-x86_64.tar.gz", "digest": digest,
                       "browser_download_url": "https://github.com/zed-industries/zed/releases/download/v2/zed-linux-x86_64.tar.gz"}]
            if sums is not None:
                assets.append({"name": "sha256sums.txt", "browser_download_url": "https://github.com/x/sums"})
            return json.dumps({"assets": assets}).encode()
        if url == "https://github.com/x/sums":
            return sums.encode()
        return blob
    return get
u = "https://github.com/zed-industries/zed/releases/download/v2/zed-linux-x86_64.tar.gz"
upstream.get = fake("sha256:" + good); assert upstream.sha256(u) == good
upstream.get = fake(None, f"{good}  zed-linux-x86_64.tar.gz\n"); assert upstream.sha256(u) == good
upstream.get = fake(None); assert upstream.sha256(u) == good          # nothing published to check against
# a checksums file that is another file's, or names another file, says nothing about this one
def others(url, accept=None):
    if url.startswith("https://api.github.com/"):
        return json.dumps({"assets": [
            {"name": "zed-linux-x86_64.tar.gz", "digest": "sha256:" + good, "browser_download_url": u},
            {"name": "zed-linux-aarch64.tar.gz", "browser_download_url": "https://github.com/x/arm"},
            {"name": "zed-linux-aarch64.tar.gz.sha256", "browser_download_url": "https://github.com/x/arm.sha256"},
            {"name": "zed-linux-x86_64.tar.gz.sha256", "browser_download_url": "https://github.com/x/own.sha256"}]}).encode()
    if url == "https://github.com/x/arm.sha256":
        return ("1" * 64 + "\n").encode()
    if url == "https://github.com/x/own.sha256":
        return (own + "\n").encode()
    return blob
u = "https://github.com/zed-industries/zed/releases/download/v2/zed-linux-x86_64.tar.gz"
upstream.get = others
own = good; assert upstream.sha256(u) == good                        # <file>.sha256 with the checksum alone
own = "2" * 64
try:
    upstream.sha256(u); print("mismatch with the file's own .sha256 not caught"); sys.exit(1)
except upstream.ChecksumMismatch:
    pass
# review 2026-12-15: GitHub's digest is made from the downloaded file itself, so it always matched and
# the authors' own checksums file was never read
for bad in (fake("sha256:" + "0" * 64), fake(None, "0" * 64 + "  zed-linux-x86_64.tar.gz\n"),
            fake("sha256:" + good, "0" * 64 + "  zed-linux-x86_64.tar.gz\n")):
    upstream.get = bad
    try:
        upstream.sha256(u); print("mismatch not caught"); sys.exit(1)
    except upstream.ChecksumMismatch:
        pass
print("ok")
PY
  echo "$output"; [ "$status" -eq 0 ]
}

@test "a release tag that is not a plain version is no news: it would go into versions.toml and a changelog" {
  python3 -I -c "
import sys, json; sys.path.insert(0, 'tools/watch'); import upstream as u
def latest(tag):
    u.get = lambda *a, **k: json.dumps({'tag_name': tag})
    return u.github_latest('https://github.com/a/b/releases/download/v1.2.3/z.deb')
for tag, want in (('v1.3.0', '1.3.0'), ('0.14.0', '0.14.0'), ('v6', '6')):
    assert latest(tag) == want, (tag, latest(tag))
# git takes each of these as a tag; the first three are newer than 1.2.3 for the daily check
for tag in ('1.3.0\"', '1.3.0\$(id)', 'v1.3.0/x', '1.3.0-rc1', 'V4.4', 'v'):
    assert latest(tag) is None, (tag, latest(tag))"
}

@test "a checksum mismatch holds the program back and is reported, not skipped quietly" {
  grep -q 'except ChecksumMismatch' tools/watch/upstream.py
  grep -q 'NOT moved' tools/watch/upstream.py
}

@test "release: main moves forward to the tested candidate; one that main moved past is deleted and nothing is published" {
  # fifth audit (15 Dec): main moved during the check, the fast-forward stopped as it should, and
  # watch/20261215-49653110471 stayed. Sixth audit: the test only read the workflow; now it runs it.
  r=$(mktemp -d); trunk=main
  printf '#!/bin/sh\necho "$*" >> "%s/gh-calls"\nexit 0\n' "$r" > "$b/gh"; chmod +x "$b/gh"
  git init -q --bare -b "$trunk" "$r/o.git"
  git init -q -b "$trunk" "$r/w"; cd "$r/w"
  git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base; base=$(git rev-parse HEAD)
  cand=$(git -c user.name=t -c user.email=t@t commit-tree -p "$base" -m candidate "$(git rev-parse "$base^{tree}")")
  git --git-dir="$r/o.git" fetch -q "$r/w" "+$base:refs/heads/$trunk" "+$cand:refs/heads/watch/1"
  rel() { env PATH="$b:$PATH" REMOTE="$r/o.git" BRANCH="$1" ONLY= GITHUB_SERVER_URL=https://github.com \
    GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=7 "$BATS_TEST_DIRNAME/../tools/watch/release.sh"; }
  run rel watch/1
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(git --git-dir="$r/o.git" rev-parse "refs/heads/$trunk")" = "$cand" ]
  ! git --git-dir="$r/o.git" rev-parse -q --verify refs/heads/watch/1 || false
  grep -q "statuses/$cand -f state=success -f context=packages" "$r/gh-calls"
  # main moves past the next candidate while it is tested
  git checkout -q "$cand"
  other=$(git -c user.name=t -c user.email=t@t commit-tree -p "$cand" -m merged "$(git rev-parse "$cand^{tree}")")
  cand2=$(git -c user.name=t -c user.email=t@t commit-tree -p "$cand" -m candidate2 "$(git rev-parse "$cand^{tree}")")
  git --git-dir="$r/o.git" fetch -q "$r/w" "+$other:refs/heads/$trunk" "+$cand2:refs/heads/watch/2"
  git fetch -q "$r/o.git" "refs/heads/$trunk"; git checkout -q FETCH_HEAD
  : > "$r/gh-calls"
  run rel watch/2
  echo "$output"; [ "$status" -eq 1 ]
  [[ $output == *"main moved while the candidate was tested"* ]]
  [ "$(git --git-dir="$r/o.git" rev-parse "refs/heads/$trunk")" = "$other" ]
  ! git --git-dir="$r/o.git" rev-parse -q --verify refs/heads/watch/2 || false
  ! grep -q statuses "$r/gh-calls" || false
  cd "$BATS_TEST_DIRNAME/.."
  sed -n '/^  release:$/,/^  [a-z-]*:$/p' .github/workflows/watch.yml | grep -q 'tools/watch/release.sh'
}

@test "a check whose detect failed before any candidate existed says so, and blames no part" {
  # audit 2026-12-16: detect failed (main moved under it) and the issue said "Held back: uv"
  fake_issue_gh
  run env PATH="$b:$PATH" ONLY= PARTS=uv DETECT=failure ISO=skipped TESTS=skipped BRANCH= \
    GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=1 bash -e tools/watch/hold.sh
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(ls "$b/issues" | wc -l)" = 1 ]
  [ "$(head -n1 "$b/issues/1")" = "Daily check stopped before testing anything" ]
  grep -q 'stopped before any new version was tested' "$b/issues/1"
  ! grep -q 'Held back: uv' "$b/issues/1" || false
  sed -n '/^  hold:/,/^  next:/p' .github/workflows/watch.yml | grep -q 'DETECT: ${{ needs.detect.result }}'
}

@test "the candidate is pushed only on the main it was made from: if main moved meanwhile, nothing is pushed and nothing fails" {
  # audit 2026-12-16: two merges during detect; the candidate (on the old main) undid a change to
  # ci.yml, GitHub refused the push, and the check failed
  r=$(mktemp -d); trunk=main
  git init -q --bare -b "$trunk" "$r/o.git"
  git init -q -b "$trunk" "$r/w"; cd "$r/w"
  git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
  base=$(git rev-parse HEAD)
  git --git-dir="$r/o.git" fetch -q "$r/w" "+$base:refs/heads/$trunk"
  echo v2 > versions.toml; git add versions.toml
  run env REMOTE="$r/o.git" BASE="$base" BRANCH=watch/1 "$BATS_TEST_DIRNAME/../tools/watch/push-candidate.sh"
  echo "$output"; [ "$status" -eq 0 ]
  git --git-dir="$r/o.git" rev-parse -q --verify refs/heads/watch/1
  [[ $output == *"branch=watch/1"* ]]
  # main moves before the next candidate is pushed
  moved=$(git -c user.name=t -c user.email=t@t commit-tree -p "$base" -m moved "$(git rev-parse "$base^{tree}")")
  git --git-dir="$r/o.git" fetch -q "$r/w" "+$moved:refs/heads/$trunk"
  git checkout -q "$base"; echo v3 > versions.toml; git add versions.toml
  run env REMOTE="$r/o.git" BASE="$base" BRANCH=watch/2 "$BATS_TEST_DIRNAME/../tools/watch/push-candidate.sh"
  echo "$output"; [ "$status" -eq 0 ]
  [[ $output == *"main moved while this check ran"* ]]
  [[ $output != *"branch="* ]]
  ! git --git-dir="$r/o.git" rev-parse -q --verify refs/heads/watch/2 || false
  cd "$BATS_TEST_DIRNAME/.."
  grep -q 'tools/watch/push-candidate.sh' .github/workflows/watch.yml
}

@test "a candidate push that fails makes the detect job fail, so the hold step says so" {
  # review of 16 Dec: '| tee' took the script's exit code; a refused push passed unnoticed
  step=$(sed -n '/- name: Put them on a candidate branch/,/^  iso:/p' .github/workflows/watch.yml)
  grep -q 'tools/watch/push-candidate.sh' <<<"$step"
  ! grep -qE 'push-candidate.sh[^|]*\|' <<<"$step" || false
  # the step's own commands, run as GitHub runs them (bash -e), with a push that fails
  d=$(mktemp -d); mkdir -p "$d/tools/watch" "$d/out"
  printf '#!/bin/sh\necho "push refused" >&2\nexit 1\n' > "$d/tools/watch/push-candidate.sh"; chmod +x "$d/tools/watch/push-candidate.sh"
  body=$(sed -n '/tools\/watch\/push-candidate.sh/,/GITHUB_OUTPUT/p' <<<"$step" | sed 's/^          //')
  run bash -e -c "cd '$d'; GITHUB_OUTPUT='$d/o' GITHUB_STEP_SUMMARY='$d/s' GITHUB_RUN_ID=1 GH_TOKEN=x GITHUB_REPOSITORY=o/r; export GITHUB_OUTPUT GITHUB_STEP_SUMMARY; $body"
  [ "$status" -ne 0 ]
}

@test "update.sh marks Firefox as checked and trusted only when it was: a part alone or no answer from Mozilla leaves the issue open" {
  # audit 7 (16 Dec): the issue was closed whenever firefox-held.md was missing, also when Firefox
  # was not checked at all
  fake_tree
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  [ "$status" -eq 0 ]; [ -e "$t/out/firefox-trusted" ]
  rm -f "$t/out/firefox-trusted"
  run env WATCH_ONLY=backports "$t/tools/watch/update.sh" "$t"
  [ ! -e "$t/out/firefox-trusted" ]
  printf '#!/bin/sh\nexit 3\n' > "$t/tools/firefox/make-list.sh"
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  [ ! -e "$t/out/firefox-trusted" ]
  # what the check's step then does with it: "the Firefox step of the check, run as written"
}

@test "a candidate branch left by an earlier check goes at the next one, and a failed push of main deletes its candidate" {
  # audit 7 (16 Dec): a cancelled run, or main moving between the checkout and the push, left watch/ branches
  r=$(mktemp -d); trunk=main
  printf '#!/bin/sh\nexit 0\n' > "$b/gh"; chmod +x "$b/gh"
  git init -q --bare -b "$trunk" "$r/o.git"
  git init -q -b "$trunk" "$r/w"; cd "$r/w"
  git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base; base=$(git rev-parse HEAD)
  git --git-dir="$r/o.git" fetch -q "$r/w" "+$base:refs/heads/$trunk" "+$base:refs/heads/watch/left-behind"
  echo v2 > versions.toml; git add versions.toml
  run env REMOTE="$r/o.git" BASE="$base" BRANCH=watch/new "$BATS_TEST_DIRNAME/../tools/watch/push-candidate.sh"
  echo "$output"; [ "$status" -eq 0 ]
  ! git --git-dir="$r/o.git" rev-parse -q --verify refs/heads/watch/left-behind || false
  git --git-dir="$r/o.git" rev-parse -q --verify refs/heads/watch/new
  # release: main cannot take the push (a hook stands for main moving at that moment)
  printf '#!/bin/sh\nwhile read o n ref; do [ "$ref" = refs/heads/main ] && exit 1; done; exit 0\n' > "$r/o.git/hooks/pre-receive"
  chmod +x "$r/o.git/hooks/pre-receive"
  git fetch -q "$r/o.git" "refs/heads/$trunk"; git checkout -q FETCH_HEAD
  run env PATH="$b:$PATH" REMOTE="$r/o.git" BRANCH=watch/new ONLY= GITHUB_SERVER_URL=https://github.com \
    GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=7 "$BATS_TEST_DIRNAME/../tools/watch/release.sh"
  echo "$output"; [ "$status" -eq 1 ]
  ! git --git-dir="$r/o.git" rev-parse -q --verify refs/heads/watch/new || false
}

fake_issue_gh() {  # a fake gh with the open issues in $b/issues/<n> (first line: the title)
  mkdir -p "$b/issues"
  cat > "$b/gh" <<'SH'
#!/bin/bash
d=$(dirname "$0"); echo "$*" >> "$d/gh-calls"
case "$1 $2" in
  "issue list") q=""; while [ $# -gt 0 ]; do [ "$1" != -q ] || q=$2; shift; done
                for f in "$d"/issues/*; do [ -e "$f" ] || continue
                  jq -n --arg t "$(head -n1 "$f")" --argjson n "${f##*/}" '{number: $n, title: $t}'; done \
                | jq -s . | jq -r "$q" ;;
  "issue edit") cp "$d/issues/$3" "$d/x"; { head -n1 "$d/x"; cat "$5"; } > "$d/issues/$3" ;;
  "issue create") n=$(( $(ls "$d/issues" | sort -n | tail -n1 || echo 0) + 1 )); { echo "$4"; cat "$6"; } > "$d/issues/$n"; echo "https://x/$n" ;;
  "issue close") mv "$d/issues/$3" "$d/closed-$3" ;;
  *) ;;
esac
SH
  chmod +x "$b/gh"
}

@test "tools/issue.sh keeps one open issue per subject: updated, not duplicated, and closed when settled" {
  # audit 8 (16 Dec): "Upstream copies were not updated" was created anew on every failure
  fake_issue_gh
  echo first > "$b/body"
  PATH="$b:$PATH" tools/issue.sh open "Upstream copies were not updated" "$b/body"
  echo second > "$b/body"
  PATH="$b:$PATH" tools/issue.sh open "Upstream copies were not updated" "$b/body"
  [ "$(ls "$b/issues" | wc -l)" = 1 ]
  grep -qx second "$b/issues/1"
  # another subject with a title that contains this one is not touched
  echo other > "$b/body"; PATH="$b:$PATH" tools/issue.sh open "Upstream copies were not updated (old)" "$b/body"
  PATH="$b:$PATH" tools/issue.sh close "Upstream copies were not updated" "settled"
  [ -e "$b/closed-1" ]; [ -e "$b/issues/2" ]
}

@test "the Firefox step of the check, run as written: opens the issue when held, closes it only when trusted, leaves it otherwise" {
  # audit 8 (16 Dec): the step was only checked by grep
  fake_issue_gh
  body=$(sed -n '/- name: Say when Firefox is held back/,/- name: Say what the check could not move/p' .github/workflows/watch.yml \
         | sed -n '/run: |/,/- name: Say what the check could not move/p' | sed '1d;$d' | sed 's/^          //')
  d=$(mktemp -d); mkdir -p "$d/out" "$d/tools"; cp tools/issue.sh "$d/tools/"
  step() { (cd "$d" && env PATH="$b:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=9 bash -e -c "$body"); }
  echo "Firefox stays at 162.0.1: the key changed" > "$d/out/firefox-held.md"
  step; [ "$(ls "$b/issues" | wc -l)" = 1 ]; grep -q "key changed" "$b/issues/1"
  rm "$d/out/firefox-held.md"
  step; [ -e "$b/issues/1" ]                       # not checked this run: stays open
  : > "$d/out/firefox-trusted"
  step; [ -e "$b/closed-1" ]
}

@test "the daily check never moves Firefox back to an older version, and a list without its index date holds Firefox" {
  # audit 8 (16 Dec): Mozilla pulling a release made the newest in a newer index older than ours
  fake_tree
  printf '# Firefox 162.0.1~build1 from https://m, index of 2026-12-16T00:00:00Z (x)\nhttps://m/firefox_162.0.1~build1_amd64.deb 22 162.0.1~build1\n' > "$t/mirror/firefox.list"
  printf '#!/bin/sh\necho "# Firefox 162.0 from https://m, index of 2026-12-20T00:00:00Z (x)"\necho "https://m/firefox_162.0~build1_amd64.deb 44 162.0~build1"\n' > "$t/tools/firefox/make-list.sh"
  before=$(cat "$t/mirror/firefox.list")
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(cat "$t/mirror/firefox.list")" = "$before" ]
  [ ! -s "$t/out/watch-parts" ]; [ ! -e "$t/out/firefox-trusted" ]
  grep -q "older than" "$t/out/firefox-held.md"
  # the list RoninOS has carries no index date: nothing to compare with, so Firefox waits, loudly
  rm -f "$t/out/firefox-held.md"
  sed -i '1s/ index of [^ ]* / /' "$t/mirror/firefox.list"
  printf '#!/bin/sh\necho "should not run" >&2; exit 0\n' > "$t/tools/firefox/make-list.sh"
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  [ "$status" -eq 0 ]
  grep -q "no index date" "$t/out/firefox-held.md"
  [[ $output != *"should not run"* ]]
}

@test "release: once main has moved, a failure deleting the branch or writing issues does not stop the publish" {
  # audit 8 (16 Dec): those steps ran under set -e after main moved; a GitHub API error skipped publish
  r=$(mktemp -d); trunk=main
  printf '#!/bin/sh\ncase "$1 $2" in "issue list") echo 5 ;; "issue close"|"issue comment") exit 1 ;; esac\nexit 0\n' > "$b/gh"; chmod +x "$b/gh"
  git init -q --bare -b "$trunk" "$r/o.git"; git init -q -b "$trunk" "$r/w"; cd "$r/w"
  git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base; base=$(git rev-parse HEAD)
  cand=$(git -c user.name=t -c user.email=t@t commit-tree -p "$base" -m c "$(git rev-parse "$base^{tree}")")
  git --git-dir="$r/o.git" fetch -q "$r/w" "+$base:refs/heads/$trunk" "+$cand:refs/heads/watch/1"
  run env PATH="$b:$PATH" REMOTE="$r/o.git" BRANCH=watch/1 ONLY= GITHUB_SERVER_URL=https://github.com \
    GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=7 "$BATS_TEST_DIRNAME/../tools/watch/release.sh"
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(git --git-dir="$r/o.git" rev-parse "refs/heads/$trunk")" = "$cand" ]
  [[ $output == *"could not"* ]]
}

# --- audit 9 (16 Dec)
@test "a check whose tested candidate could not be published says so, blaming no part, and deletes its branch" {
  # release failed before moving main (a GitHub error): hold did not run, nothing was said
  fake_issue_gh
  run env PATH="$b:$PATH" DETECT=success ISO=success TESTS=success RELEASE=failure BRANCH=watch/1 PARTS=nvidia,firefox \
    GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=4 tools/watch/hold.sh
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(head -n1 "$b/issues/1")" = "Daily check could not publish a tested update" ]
  ! grep -q "Held back" "$b/issues/1" || false
  grep -q "api -X DELETE repos/o/r/git/refs/heads/watch/1" "$b/gh-calls"
  # hold runs when release fails, and a failed release is no part's fault: nothing is split
  grep -q 'needs: \[detect, iso, tests, release\]' .github/workflows/watch.yml
  expr=$(grep 'RESULT:' .github/workflows/watch.yml)
  [[ $expr != *release* ]]
}

@test "the issues the daily check opens are closed once things are right again" {
  # audit 9: "Daily check stopped", "Package signature expires soon", "Desktop parts to update",
  # "Daily check could not publish" were never closed
  fake_issue_gh
  for t in "Daily check stopped before testing anything" "Package signature expires soon" \
           "Desktop parts to update" "Daily check could not publish a tested update"; do
    echo x > "$b/body"; PATH="$b:$PATH" GH_REPO=o/r tools/issue.sh open "$t" "$b/body" >/dev/null
  done
  # a detect that ran to the end
  step=$(sed -n '/- name: Settle the issue of a check that stopped early/,/^  [a-z]/p' .github/workflows/watch.yml \
         | sed -n '/run: |/,$p' | sed '1d' | sed '/^  [a-z]/,$d' | sed 's/^          //')
  [ -n "$step" ]
  env PATH="$b:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=5 bash -e -c "$step"
  [ -e "$b/closed-1" ]
  # weeks of signature left
  mkrelease $((25 * 86400))
  env PATH="$b:$PATH" tools/watch/check-signature.sh o/r
  [ -e "$b/closed-2" ]
  # no newer desktop part, and every one was looked at
  step=$(sed -n '/- name: Say what the check could not move by itself/,/- name: Put them on a candidate branch/p' .github/workflows/watch.yml \
         | sed -n '/run: |/,$p' | sed '1d;$d' | sed 's/^          //')
  d=$(mktemp -d); mkdir -p "$d/out" "$d/tools"; cp tools/issue.sh "$d/tools/"
  : > "$d/out/upstream-report.md"; echo "hyprland" > "$d/out/upstream-skipped.txt"
  (cd "$d" && env PATH="$b:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=6 bash -e -c "$step")
  [ -e "$b/issues/3" ]                       # one was not looked at: the issue stays
  : > "$d/out/upstream-skipped.txt"
  (cd "$d" && env PATH="$b:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=6 bash -e -c "$step")
  [ -e "$b/closed-3" ]
  # "Update held back": only when every part was looked at and nothing newer waits
  echo x > "$b/body"; PATH="$b:$PATH" GH_REPO=o/r tools/issue.sh open "Update held back: a new version failed the daily check" "$b/body" >/dev/null
  held=$(ls "$b/issues" | sort -n | tail -n 1)
  step=$(sed -n '/- name: Settle the issue of what was held back/,/- name: Settle the issue of a check/p' .github/workflows/watch.yml | sed -n '/run: |/,$p' | sed '1d;$d' | sed 's/^          //')
  settle() { (cd "$d" && env PATH="$b:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=6 bash -e -c "$step"); }
  : > "$d/out/firefox-trusted"; echo cachyos-7.3.11-1 > "$d/out/kernel-next"; settle; [ ! -e "$b/closed-$held" ]
  rm "$d/out/kernel-next"; echo nvidia > "$d/out/update-skipped.txt"; settle; [ ! -e "$b/closed-$held" ]
  : > "$d/out/update-skipped.txt"; settle; [ -e "$b/closed-$held" ]
  # a release that moved main
  r=$(mktemp -d); trunk=main
  git init -q --bare -b "$trunk" "$r/o.git"; git init -q -b "$trunk" "$r/w"; cd "$r/w"
  git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base; base=$(git rev-parse HEAD)
  cand=$(git -c user.name=t -c user.email=t@t commit-tree -p "$base" -m c "$(git rev-parse "$base^{tree}")")
  git --git-dir="$r/o.git" fetch -q "$r/w" "+$base:refs/heads/$trunk" "+$cand:refs/heads/watch/1"
  env PATH="$b:$PATH" REMOTE="$r/o.git" BRANCH=watch/1 ONLY= GITHUB_SERVER_URL=https://github.com \
    GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=7 "$BATS_TEST_DIRNAME/../tools/watch/release.sh"
  [ -e "$b/closed-4" ]
}

@test "signature warnings keep one issue, updated, not a new comment pile or a second issue" {
  fake_issue_gh
  mkrelease $((10 * 86400))
  env PATH="$b:$PATH" tools/watch/check-signature.sh o/r
  env PATH="$b:$PATH" tools/watch/check-signature.sh o/r
  [ "$(ls "$b/issues" | wc -l)" = 1 ]
}

@test "release: a candidate branch that cannot be deleted after main moved does not stop the publish" {
  # audit 9: the earlier test's local remote never refused the deletion, so that path was not run
  printf '#!/bin/sh\nexit 0\n' > "$b/gh"; chmod +x "$b/gh"
  r=$(mktemp -d); trunk=main
  git init -q --bare -b "$trunk" "$r/o.git"
  printf '#!/bin/sh\nwhile read old new ref; do case $new in 0000000000000000000000000000000000000000) echo "deletion refused" >&2; exit 1;; esac; done\n' \
    > "$r/o.git/hooks/pre-receive"; chmod +x "$r/o.git/hooks/pre-receive"
  git init -q -b "$trunk" "$r/w"; cd "$r/w"
  git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base; base=$(git rev-parse HEAD)
  cand=$(git -c user.name=t -c user.email=t@t commit-tree -p "$base" -m c "$(git rev-parse "$base^{tree}")")
  git --git-dir="$r/o.git" fetch -q "$r/w" "+$base:refs/heads/$trunk" "+$cand:refs/heads/watch/1"
  run env PATH="$b:$PATH" REMOTE="$r/o.git" BRANCH=watch/1 ONLY= GITHUB_SERVER_URL=https://github.com \
    GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=7 "$BATS_TEST_DIRNAME/../tools/watch/release.sh"
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(git --git-dir="$r/o.git" rev-parse "refs/heads/$trunk")" = "$cand" ]
  [[ $output == *"could not delete the branch watch/1"* ]]
}

@test "an index from Mozilla older than the one RoninOS has (a mirror behind) is tried again, blaming no key" {
  # audit 9: make-list's "older" exit was taken for an untrusted index and opened an issue about the key
  fake_tree
  printf '#!/bin/sh\necho "make-list: older than the one RoninOS has" >&2; exit 4\n' > "$t/tools/firefox/make-list.sh"
  run env WATCH_ONLY=firefox "$t/tools/watch/update.sh" "$t"
  echo "$output"; [ "$status" -eq 0 ]
  [ ! -e "$t/out/firefox-held.md" ]; [ ! -e "$t/out/firefox-trusted" ]
  [[ $output == *"tried again on the next check"* ]]
}

@test "upstream.py lists the parts it could not look at, so the desktop issue is not closed on a guess" {
  d=$(mktemp -d); cp versions.toml "$d/"; mkdir -p "$d/tools"; cp tools/base-image "$d/tools/"
  local src=$PWD
  (cd "$d" && python3 -I -c "
import sys, urllib.error; sys.path.insert(0, '$src/tools/watch'); import upstream
def down(*a, **k): raise urllib.error.URLError('down')
upstream.github_latest = upstream.codeberg_latest = upstream.gnome_latest = upstream.github_releases = down
upstream.sid_version = upstream.sha256 = upstream.registry_digest = upstream.get = down
sys.argv = ['upstream.py', 'versions.toml']; upstream.main()" >/dev/null 2>&1)
  [ -s "$d/out/upstream-skipped.txt" ]
  [ ! -s "$d/out/upstream-report.md" ]
  upstream_fake "$d"
  [ ! -s "$d/out/upstream-skipped.txt" ]
}

signed_index() { # sets $d: test archive keys, a sid index for xone-dkms_0.5-1.dsc and $d/fx.py to sign it
  # keys made in 2019 (gpg's faked time): good and good2 are Debian's (in good.gpg), exp too but it
  # expired in 2020, other is not Debian's
  d=$(mktemp -d); export GNUPGHOME="$d/gpg"; mkdir -m 700 "$GNUPGHOME"
  for k in good:never good2:never exp:1y other:never; do
    gpg --batch --quiet --passphrase '' --faked-system-time 20190101T000000 --quick-gen-key "${k%%:*}" ed25519 sign "${k#*:}" 2>/dev/null
  done
  gpg --batch --export good good2 exp > "$d/good.gpg"
  gpg --batch --export other > "$d/other.gpg"
  printf 'Format: 3.0 (quilt)\nSource: xone-dkms\n' > "$d/x.dsc"
  printf 'Package: xone-dkms\nVersion: 0.5-1\nDirectory: pool/main/x/xone-dkms\nChecksums-Sha256:\n %s %s xone-dkms_0.5-1.dsc\n 0000 1 xone-dkms_0.5.orig.tar.gz\n\nPackage: other\nChecksums-Sha256:\n %s 9 other_1-1.dsc\n' \
    "$(sha256sum < "$d/x.dsc" | cut -c1-64)" "$(wc -c < "$d/x.dsc")" "$(printf 1%.0s {1..64})" | xz > "$d/Sources.xz"
  cat > "$d/fx.py" <<'PY'
import base64, datetime, email.utils, hashlib, os, subprocess, sys
D = os.path.dirname(os.path.abspath(__file__))
import upstream
B = "https://deb.debian.org/debian"
URL = f"{B}/pool/main/x/xone-dkms/xone-dkms_0.5-1.dsc"
files = {f"{B}/dists/sid/InRelease": "InRelease", f"{B}/dists/sid/main/source/Sources.xz": "Sources.xz", URL: "x.dsc"}
upstream.get = lambda url, accept=None: open(f"{D}/{files[url]}", "rb").read()
upstream.DEBIAN_KEYRING = f"{D}/good.gpg"
DSC = hashlib.sha256(open(f"{D}/x.dsc", "rb").read()).hexdigest()

def release(suite="unstable", codename="sid", days=7, extra=""):
    xz = open(f"{D}/Sources.xz", "rb").read()
    until = "" if days is None else "Valid-Until: " + email.utils.format_datetime(
        datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=days)).replace("-0000", "UTC") + "\n"
    head = (f"Suite: {suite}\n" if suite else "") + (f"Codename: {codename}\n" if codename else "")
    return f"Origin: Debian\n{head}{until}{extra}SHA256:\n {hashlib.sha256(xz).hexdigest()} {len(xz)} main/source/Sources.xz\n"

def clearsign(text, *keys):
    args = ["gpg", "--batch", "--quiet", "--yes", "--faked-system-time", "20190601T000000", "--clearsign"]
    for k in keys:
        args += ["-u", k]
    return subprocess.run(args, input=text.encode(), capture_output=True, check=True).stdout.decode()

def sign(text, *keys):
    open(f"{D}/InRelease", "w").write(clearsign(text, *keys))

def armor_packets(signed):
    body = signed.split("-----BEGIN PGP SIGNATURE-----\n", 1)[1].split("-----END PGP SIGNATURE-----", 1)[0]
    lines = body.split("\n\n", 1)[1].split("\n") if "\n\n" in body else body.split("\n")
    return base64.b64decode("".join(l for l in lines if l and not l.startswith("=")))

def sign_one_bad(text, good, bad):
    """text signed by <good>, plus a signature by <bad> made over other text: gpg says BADSIG for it."""
    a, b = clearsign(text, good), clearsign(text + "tampered\n", bad)
    raw = armor_packets(a) + armor_packets(b)
    crc = 0xB704CE
    for c in raw:
        crc ^= c << 16
        for _ in range(8):
            crc <<= 1
            if crc & 0x1000000:
                crc ^= 0x1864CFB
    b64 = base64.b64encode(raw).decode()
    arm = "\n".join(b64[i:i + 64] for i in range(0, len(b64), 64))
    crc = base64.b64encode((crc & 0xFFFFFF).to_bytes(3, "big")).decode()
    head = a.split("-----BEGIN PGP SIGNATURE-----", 1)[0]
    open(f"{D}/InRelease", "w").write(f"{head}-----BEGIN PGP SIGNATURE-----\n\n{arm}\n={crc}\n-----END PGP SIGNATURE-----\n")

def check(ok, why, url=URL):
    upstream._debian_sources.clear()
    try:
        got = upstream.sha256(url)
    except upstream.ChecksumMismatch as e:
        if ok:
            print(f"refused, but should pass: {why} ({e})"); sys.exit(1)
        return
    if not ok:
        print(f"not caught: {why}"); sys.exit(1)
    assert got == DSC, got
PY
}

@test "a new .dsc from sid is checked against Debian's signed index before it is pinned (audit 18 Dec)" {
  # its sha256 was taken from the downloaded file alone; now: sid's InRelease, signed by Debian's
  # archive key, gives Sources.xz's sha256, and Sources gives the .dsc's
  signed_index
  run python3 -I - "$PWD/tools/watch" "$d" <<'PY'
import sys; sys.path[:0] = [sys.argv[1], sys.argv[2]]; from fx import *
sign(release(), "good"); check(True, "signed by Debian's key")
# signed by another key
upstream.DEBIAN_KEYRING = f"{D}/other.gpg"; check(False, "another key")
upstream.DEBIAN_KEYRING = f"{D}/good.gpg"
# the .dsc changed after Debian listed it
files[URL] = "x2.dsc"; open(f"{D}/x2.dsc", "w").write("Format: 3.0 (quilt)\nSource: evil\n"); check(False, "changed .dsc")
files[URL] = "x.dsc"
# a .dsc sid does not list
u6 = f"{B}/pool/main/x/xone-dkms/xone-dkms_0.6-1.dsc"; files[u6] = "x.dsc"; check(False, "unlisted", u6)
# Sources.xz not the one the signed index names
open(f"{D}/S2.xz", "wb").write(open(f"{D}/Sources.xz", "rb").read() + b"\0")
files[f"{B}/dists/sid/main/source/Sources.xz"] = "S2.xz"; check(False, "changed Sources.xz")
print("ok")
PY
  echo "$output"; [ "$status" -eq 0 ]
  # the key it trusts is Debian's archive key, kept beside it
  gpg --show-keys tools/watch/debian-archive-keyring.gpg 2>/dev/null | grep -q 04B54C3CDCA79751B16BC6B5225629DF75B188BD
}

@test "sid's signed index counts only as sid's and only until its Valid-Until (audit 18 Dec)" {
  # a signed index of another suite, or an old one replayed after Debian replaced it, was taken
  signed_index
  run python3 -I - "$PWD/tools/watch" "$d" <<'PY'
import sys; sys.path[:0] = [sys.argv[1], sys.argv[2]]; from fx import *
for why, text in [("another suite", release(suite="testing", codename="forky")),
                  ("sid's codename on another suite", release(suite="stable")),
                  ("another codename", release(codename="forky")),
                  ("no suite", release(suite=None)), ("no codename", release(codename=None)),
                  ("expired a day ago", release(days=-1)), ("no Valid-Until", release(days=None))]:
    sign(text, "good"); check(False, why)
sign(release(days=1), "good"); check(True, "valid one more day")
print("ok")
PY
  echo "$output"; [ "$status" -eq 0 ]
}

@test "a package patched from trixie follows trixie, not sid, and is checked against trixie's index (23 Dec: plymouth)" {
  signed_index
  run python3 -I - "$PWD/tools/watch" "$d" <<'PY'
import sys; sys.path[:0] = [sys.argv[1], sys.argv[2]]; from fx import *
import os, tempfile
def t(ok, why):
    upstream._debian_sources.clear()
    try:
        assert upstream.sha256(URL, "trixie") == DSC
    except upstream.ChecksumMismatch as e:
        assert not ok, f"{why}: {e}"; return
    assert ok, why
files[f"{B}/dists/trixie/InRelease"] = "InRelease"; files[f"{B}/dists/trixie/main/source/Sources.xz"] = "Sources.xz"
stable = dict(suite="stable", codename="trixie")
sign(release(**stable, days=None), "good"); t(True, "trixie's, which has no Valid-Until")
check(False, "trixie's index served as sid's")
sign(release(), "good"); t(False, "sid's index served as trixie's")
sign(release(**stable, days=-1), "good"); t(False, "an expired one")
sign(release(**stable, days=None), "other"); t(False, "another key")
# the move: trixie's version is asked for, and the pin comes from trixie's index
asked = []
upstream.sid_version = lambda source, suite="unstable": asked.append(suite) or "0.5-1"
sign(release(**stable, days=None), "good"); upstream._debian_sources.clear()
old = URL.replace("0.5-1", "0.4-1"); os.chdir(tempfile.mkdtemp()); os.environ["WATCH_ONLY"] = "xone-dkms"
zero, one = "0" * 64, "1" * 64
open("versions.toml", "w").write(f'[deb.xone-dkms]\nsuite = "trixie"\ndsc = "{old}"\nsha256 = "{zero}"\npatches = "{one}"\n')
sys.argv = ["upstream.py", "versions.toml"]; upstream.main()
got = open("versions.toml").read()
assert asked == ["trixie"], asked
assert URL in got and f'sha256 = "{DSC}"' in got and f'patches = "{one}"' in got, got
# and trixie-backports' (28 Dec: the screen sharing service, which trixie itself does not have)
files[f"{B}/dists/trixie-backports/InRelease"] = "InRelease"; files[f"{B}/dists/trixie-backports/main/source/Sources.xz"] = "Sources.xz"
back = dict(suite="stable-backports", codename="trixie-backports")
def b(ok, why):
    upstream._debian_sources.clear()
    try:
        assert upstream.sha256(URL, "trixie-backports") == DSC
    except upstream.ChecksumMismatch as e:
        assert not ok, f"{why}: {e}"; return
    assert ok, why
sign(release(**back), "good"); b(True, "trixie-backports'"); check(False, "trixie-backports' index served as sid's")
sign(release(**back, days=None), "good"); b(False, "one of trixie-backports with no Valid-Until")
sign(release(**stable, days=None), "good"); b(False, "trixie's index served as trixie-backports'")
sign(release(**back), "good"); upstream._debian_sources.clear(); asked.clear()
open("versions.toml", "w").write(f'[deb.xone-dkms]\nsuite = "trixie-backports"\ndsc = "{old}"\nsha256 = "{zero}"\npatches = "{one}"\n')
upstream.main(); got = open("versions.toml").read()
assert asked == ["trixie-backports"], asked
assert URL in got and f'sha256 = "{DSC}"' in got and f'patches = "{one}"' in got, got
print("ok")
PY
  echo "$output"; [ "$status" -eq 0 ]
}

@test "one good signature by Debian's archive key is enough: an expired or unknown key beside it stops nothing, a bad one does" {
  # audit 18 Dec: every signature had to check out, so a new Debian key, or one in the keyring
  # expiring (bullseye's, 15 Jan 2029), would have stopped every move of the sid rebuilds
  signed_index
  run python3 -I - "$PWD/tools/watch" "$d" <<'PY'
import sys; sys.path[:0] = [sys.argv[1], sys.argv[2]]; from fx import *
sign(release(), "good", "other"); check(True, "a second signature by a key not in the keyring")
sign(release(), "good", "exp"); check(True, "a second signature by an expired key of the keyring")
sign(release(), "exp"); check(False, "only an expired key's signature")
sign(release(), "other"); check(False, "only an unknown key's signature")
sign(release(), "exp", "other"); check(False, "an expired and an unknown key")
sign_one_bad(release(), "good", "good2"); check(False, "a bad signature by a key of the keyring beside a good one")
print("ok")
PY
  echo "$output"; [ "$status" -eq 0 ]
}

@test "a Debian source whose URL cannot be checked against sid's signed index is never pinned on its own hash" {
  # audit 18 Dec: only https://deb.debian.org/debian/pool/... was checked; any other form of a
  # .dsc URL moved the pin to whatever was downloaded
  run python3 -I - "$PWD/tools/watch" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); import upstream
upstream.get = lambda url, accept=None: b"anything"
upstream.published_sha256 = lambda url: None
for url in ["http://deb.debian.org/debian/pool/main/x/xone-dkms/xone-dkms_0.6-1.dsc",
            "https://ftp.debian.org/debian/pool/main/x/xone-dkms/xone-dkms_0.6-1.dsc",
            "https://deb.debian.org/debian/pool/main/x/xone-dkms/xone-dkms_0.6-1.dsc?x=1",
            "https://snapshot.debian.org/archive/debian/20261201T000000Z/pool/main/x/xone-dkms/xone-dkms_0.6-1.dsc",
            "https://mirror.example.org/debian/pool/main/x/xone-dkms/xone-dkms_0.6-1.dsc"]:
    try:
        upstream.sha256(url); print("pinned on its own hash:", url); sys.exit(1)
    except upstream.ChecksumMismatch:
        pass
    # and a [deb.*] entry at such a URL is not moved
    text = f'[deb.xone-dkms]\ndsc = "{url}"\nsha256 = "{"0" * 64}"\n'
    try:
        upstream.move_deb_entry(text, "deb.xone-dkms", url, "0.7-1"); print("moved:", url); sys.exit(1)
    except upstream.ChecksumMismatch:
        pass
print("ok")
PY
  echo "$output"; [ "$status" -eq 0 ]
  # through the daily check: held back and reported, versions.toml as it was
  d=$(mktemp -d); local src=$PWD
  printf '[deb.xone-dkms]\ndsc = "http://deb.debian.org/debian/pool/main/x/xone-dkms/xone-dkms_0.5-1.dsc"\nsha256 = "%s"\n' "$(printf 0%.0s {1..64})" > "$d/versions.toml"
  cp "$d/versions.toml" "$d/before"
  (cd "$d" && WATCH_ONLY=xone-dkms python3 -I -c "
import sys; sys.path.insert(0, '$src/tools/watch'); import upstream
upstream.sid_version = lambda source: '0.6-1'
upstream.get = lambda *a, **k: b'anything'
sys.argv = ['upstream.py', 'versions.toml']; upstream.main()" 2>/dev/null)
  cmp "$d/versions.toml" "$d/before"
  grep -q 'xone-dkms: 0.6-1 NOT moved' "$d/out/upstream-report.md"
}

@test "a version the daily check moves takes its source's sha256 with it, so its source can be published (audit 18 Dec)" {
  # tools/publish-sources.sh publishes only a source pinned by sha256: a move without the new pin
  # would leave the new version's source unpublished
  d=$(mktemp -d); upstream_fake "$d"
  grep -q 'fnm/archive/refs/tags/v999.0.0.tar.gz" = "ffff' "$d/versions.toml"
  ! grep -q 'fnm/archive/refs/tags/v1\.' "$d/versions.toml" || false
  VERSIONS_FILE="$d/versions.toml" SOURCES_PUBLISH="local:$d/never" SOURCES_FETCH=false run tools/publish-sources.sh --list
  echo "$output"; [ "$status" -eq 0 ]
  [[ $output == *$'\tfnm-v999.0.0.tar.gz\t'* && $output == *$'\tDarkly-v999.0.0.tar.gz\t'* ]]
  # each sha256 is the one of the new version's own file, also where the build takes the same URL
  run python3 -I - "$PWD/tools/watch" <<'PY'
import sys, tomllib; sys.path.insert(0, sys.argv[1]); import upstream
upstream.sha256 = lambda url: ("a" if url.endswith(".tar.gz") else "b") * 63 + str(len(url) % 10)
text = """[pkg.darkly]
version = "0.5.49"
url = "https://github.com/B/Darkly/archive/refs/tags/v0.5.49.tar.gz"
sha256 = "%s"
source = ["https://github.com/B/Darkly/archive/refs/tags/v{v}.tar.gz", "https://x.org/{v1}/d-{v}.src.zip"]
source_sha256 = { "https://github.com/B/Darkly/archive/refs/tags/v0.5.49.tar.gz" = "%s", "https://x.org/0/d-0.5.49.src.zip" = "%s" }
""" % ("1" * 64, "1" * 64, "2" * 64)
e = tomllib.loads(upstream.move_url_entry(text, "pkg.darkly", "0.5.49", "1.0.0"))["pkg"]["darkly"]
want = {u: upstream.sha256(u) for u in ("https://github.com/B/Darkly/archive/refs/tags/v1.0.0.tar.gz", "https://x.org/1/d-1.0.0.src.zip")}
assert e["source_sha256"] == want, e["source_sha256"]
assert e["sha256"] == upstream.sha256(e["url"]) and e["version"] == "1.0.0", e
print("ok")
PY
  echo "$output"; [ "$status" -eq 0 ]
}

@test "the daily check has the kernel's packages before it looks for newer versions" {
  # the desktop depends on linux-image-roninos, which no package build makes: without it apt cannot
  # resolve the desktop and tools/stack/make-list.sh finds nothing
  detect=$(sed -n '/^  detect:/,/^  [a-z-]*:$/p' .github/workflows/watch.yml)
  grep -q 'run: tools/kernel/get.sh out/debs' <<<"$detect"
  grep -q 'actions: read' <<<"$detect"
  k=$(grep -n 'run: tools/kernel/get.sh' <<<"$detect" | cut -d: -f1)
  u=$(grep -n 'tools/watch/update.sh' <<<"$detect" | cut -d: -f1)
  [ "$k" -lt "$u" ]
}
