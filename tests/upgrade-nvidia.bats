#!/usr/bin/env bats
# A PC with Nvidia's driver, on the packages published today, updates to these ones the way RoninHub
# does it (apt-get full-upgrade --no-remove), once per driver. tests/upgrade.bats installs the desktop
# without a driver, so a driver package that lost its place in the batch went unseen: apt would have to
# remove the old one, and RoninHub then refuses the whole update.
# apt's own plan is what is checked, on a list of installed packages made from the published ones:
# nothing is downloaded but the lists. Needs DEBS=<dir with every candidate .deb, the mirrored ones
# too> and the network; run as root in the build container.
#   PUBLISHED=<deb line of another repository>   instead of the published one (to try a bad case)

setup() { [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"; }

prepare() {
  export DEBIAN_FRONTEND=noninteractive LC_ALL=C
  # apt asks dpkg for the architectures beside the status file it is given: they are named here
  O=(-o Dir::State::status="$BATS_FILE_TMPDIR/status" -o Debug::NoLocking=1 -o APT::Architectures=amd64,i386)
  [ ! -e "$BATS_FILE_TMPDIR/ready" ] || return 0
  dpkg --add-architecture i386
  sed -i 's/^Components: main$/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
  printf 'Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie-backports\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.pgp\n' \
    > /etc/apt/sources.list.d/backports.sources
  install -Dm644 packages/roninos-archive-keyring/roninos-archive-keyring.pgp /usr/share/keyrings/roninos-archive-keyring.pgp
  cp packages/roninos-branding/files/preferences.d/* /etc/apt/preferences.d/
  # the candidate packages, with the published repository's Origin and Label (tests/upgrade.bats says why)
  R=/var/tmp/candidate; mkdir "$R"; chmod 755 "$R"   # apt reads it as its own user: not in the tests' folder
  ln -s "$(realpath "$DEBS")"/*.deb "$R"/
  (cd "$R" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null)
  (cd "$R" && apt-ftparchive -o APT::FTPArchive::Release::Origin=RoninOS -o APT::FTPArchive::Release::Label=RoninOS release . > Release)
  touch "$BATS_FILE_TMPDIR/ready"
}

published() {
  : > /etc/apt/sources.list.d/candidate.list
  if [ -n "${PUBLISHED:-}" ]; then echo "$PUBLISHED" > /etc/apt/sources.list.d/published.list
  else cp packages/roninos-archive-keyring/roninos.sources /etc/apt/sources.list.d/; fi
  apt-get update -qq
}

candidate() {
  echo "deb [trusted=yes] file:/var/tmp/candidate ./" > /etc/apt/sources.list.d/candidate.list
  : > /etc/apt/sources.list.d/published.list; rm -f /etc/apt/sources.list.d/roninos.sources
  apt-get update -qq
}

# what apt would install of the given packages, written down as installed
installed() { # package...
  cp /var/lib/dpkg/status "$BATS_FILE_TMPDIR/status"
  local plan=$BATS_TEST_TMPDIR/plan
  apt-get "${O[@]}" -s --no-install-recommends install "$@" > "$plan" || { tail -n 30 "$plan"; return 1; }
  python3 -I - "$plan" "$BATS_FILE_TMPDIR/status" <<'P'
import re, subprocess, sys
plan, status = sys.argv[1:]
new, gone = {}, set()
for l in open(plan):
    m = re.match(r"(Inst|Remv) (\S+?)(?::\S+)? (?:\[\S+\] )?(?:\((\S+) .*\[(\w+)\]\))?", l)
    if m and m[1] == "Remv": gone.add(m[2])
    elif m: new[(m[2], m[4])] = m[3]
def field(p, f):
    m = re.search(rf"^{f}: (.*)$", p, re.M); return m[1] if m else ""
keep = [p for p in open(status).read().split("\n\n") if p.strip()
        and field(p, "Package") not in gone and not any(k[0] == field(p, "Package") and field(p, "Architecture") in (k[1], "all") for k in new)]
native = subprocess.check_output(["dpkg", "--print-architecture"], text=True).strip()
ask = [f"{n}:{native if a == 'all' else a}={v}" for (n, a), v in new.items()]
got = {}
for p in subprocess.check_output(["apt-cache", "show", *ask], text=True).split("\n\n"):
    k = (field(p, "Package"), field(p, "Architecture"))
    if k in new and field(p, "Version") == new[k]: got[k] = p.strip("\n")
if set(got) != set(new): sys.exit(f"no record of {sorted(set(new) - set(got))[:9]}")
out = keep + [re.sub(r"^(Package: .*)$", r"\1\nStatus: install ok installed", p, count=1, flags=re.M) for p in got.values()]
open(status, "w").write("\n\n".join(p.strip("\n") for p in out) + "\n\n")
print(len(got), "packages put as installed")
P
}

updates() { # <driver package>
  local before after
  before=$(awk -v p="$1" '$0=="Package: " p{f=1} f&&/^Version:/{print $2; exit}' "$BATS_FILE_TMPDIR/status"); [ -n "$before" ]
  # nothing half installed to begin with, or the plan below would mean nothing
  run apt-get "${O[@]}" check
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 20; false; }
  candidate
  run apt-get "${O[@]}" -s full-upgrade
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  ! grep '^Remv ' <<<"$output" || { echo "^ RoninHub would refuse this whole update on a PC with $1"; false; }
  grep -qE '^[0-9]+ upgraded, [0-9]+ newly installed, 0 to remove and 0 not upgraded' <<<"$output" || { grep -A6 -E 'kept back|not upgraded' <<<"$output"; false; }
  after=$(dpkg-deb -f "$(echo "$DEBS/$1"_[0-9]*.deb)" Version)
  echo "$1 $before -> $after"
  [ "$before" = "$after" ] || grep -qF "Inst $1 [$before] ($after " <<<"$output"
}

@test "a PC with Nvidia 620 updates to these packages, removing nothing" {
  prepare; published
  run installed roninos-desktop roninos-nvidia; echo "$output"; [ "$status" -eq 0 ]
  updates roninos-nvidia
}

@test "a PC with Nvidia 580 updates to these packages, removing nothing" {
  prepare; published
  # RoninHub puts 580's apt pin in first; it stays in place, as on that PC
  dpkg-deb -x "$(echo "$DEBS"/roninos-nvidia-legacy-pin_*.deb)" "$BATS_TEST_TMPDIR/pin"
  cp "$BATS_TEST_TMPDIR"/pin/etc/apt/preferences.d/* /etc/apt/preferences.d/
  run installed roninos-desktop roninos-nvidia-legacy-pin roninos-nvidia-legacy; echo "$output"; [ "$status" -eq 0 ]
  updates roninos-nvidia-legacy
}
