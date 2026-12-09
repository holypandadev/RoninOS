#!/usr/bin/env bats
# RoninHub, the RoninOS store, updates and drivers app. Needs DEBS=<dir with built .debs>.

setup_file() { [ -z "${DEBS:-}" ] || apt-get update -qq; }
setup() { [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"; }

@test "roninhub installs with its minimal dependencies and starts headless" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  run roninhub --version
  [ "$status" -eq 0 ]; [[ "$output" == "roninhub "* ]]
  ! dpkg-deb -f "$DEBS"/roninhub_*_amd64.deb Depends | grep -q python
  apt-get install -y -qq desktop-file-utils appstream >/dev/null
  desktop-file-validate /usr/share/applications/org.roninos.Hub.desktop
  appstreamcli validate --no-net --pedantic /usr/share/metainfo/org.roninos.Hub.metainfo.xml
  [ -f /usr/share/icons/hicolor/scalable/apps/org.roninos.Hub.svg ]
}

# A user Flatpak installation in a temporary directory with a local test remote.
flatpak_setup() {
  apt-get install -y -qq flatpak ostree busybox-static >/dev/null
  R=$(mktemp -d); tests/fixtures/make-flatpak-repo.sh "$R" 1.0
  export FLATPAK_USER_DIR=$(mktemp -d) XDG_CACHE_HOME=$(mktemp -d)
  export RONINHUB_FLATPAK_INSTALLATION=$FLATPAK_USER_DIR RONINHUB_APT_LISTS=$(mktemp -d) RONINHUB_DPKG_STATUS=/nonexistent
  flatpak --user remote-add --no-gpg-verify test "file://$R/repo"
  flatpak --user update --appstream >/dev/null 2>&1
}

@test "a Flatpak app is found, installs, updates and is removed" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup
  run roninhub --cli search "test app"
  [ "$status" -eq 0 ]; [[ "$output" == *"org.roninos.TestApp"*"Test App"*"flatpak"* ]]
  run roninhub --cli install org.roninos.TestApp
  [ "$status" -eq 0 ]
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.0$'
  tests/fixtures/make-flatpak-repo.sh "$R" 1.1
  flatpak --user update --appstream >/dev/null 2>&1
  roninhub --cli updates | grep -q '^org.roninos.TestApp'
  run roninhub --cli update-all
  [ "$status" -eq 0 ]
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.1$'
  run roninhub --cli remove org.roninos.TestApp
  [ "$status" -eq 0 ]
  ! roninhub --cli installed | grep -q TestApp
}

@test "installing while the internet is unreachable fails with a plain message" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup
  flatpak --user remote-modify --url=http://127.0.0.1:9/repo test
  run roninhub --cli install org.roninos.TestApp
  [ "$status" -eq 1 ]
  [[ "$output" == "Couldn't download Test App. Check your internet connection." ]]
}

@test "an app that is not in the store cannot be installed" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup
  run roninhub --cli install org.example.Nothing
  [ "$status" -eq 1 ]; [[ "$output" == "No app called org.example.Nothing in the store." ]]
}

# A system bus with polkitd, RoninHub installed, and a signed local RoninOS batch holding app-dummy.
helper_setup() {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" dbus-daemon polkitd gnupg python3 >/dev/null
  WORK=$(mktemp -d); export GNUPGHOME=$(mktemp -d)
  gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "RoninOS Test Key" ed25519 sign 1d
  export APT_SIGNING_KEY=$(gpg --batch --armor --export-secret-keys)
  gpg --batch --export > "$WORK/key.pgp"; chmod 755 "$WORK"; chmod 644 "$WORK/key.pgp"
  tools/build-package.sh tests/fixtures/app-dummy --out "$WORK/debs" >/dev/null
  SITE=$WORK/site; mkdir -p "$SITE"
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261208-1 >/dev/null
  # background servers must not hold bats' fd 3, or bats waits for them forever
  (cd "$SITE" && exec python3 -m http.server 8766 >/dev/null 2>&1 3>&-) & echo $! > "$WORK/http.pid"
  echo "deb [signed-by=$WORK/key.pgp] http://127.0.0.1:8766/latest/ ./" > /etc/apt/sources.list.d/roninos-test.list
  mkdir -p /run/dbus; rm -f /run/dbus/pid; dbus-daemon --system --fork 3>&-
  /usr/lib/polkit-1/polkitd --no-debug >/dev/null 2>&1 3>&- & echo $! > "$WORK/polkitd.pid"
  HELPER_UP=1
  sleep 1
  id tester >/dev/null 2>&1 || useradd -m tester
}
# kill_matching <text>: the container has no pkill.
kill_matching() {
  for p in /proc/[0-9]*; do
    [ "${p#/proc/}" != $$ ] && tr '\0' ' ' < "$p/cmdline" 2>/dev/null | grep -q -- "$1" && kill "${p#/proc/}" 2>/dev/null
  done
  return 0
}
helper_teardown() {
  [ -n "${HELPER_UP:-}" ] || return 0
  kill "$(cat "$WORK/http.pid")" "$(cat "$WORK/polkitd.pid")" 2>/dev/null || true
  kill_matching /usr/libexec/roninhub-helper; kill "$(cat /run/dbus/pid)" 2>/dev/null || true
  # a helper stopped mid-job can leave apt running; the next test needs its lock
  for _ in $(seq 60); do kill_matching /usr/bin/apt-get; ls /proc/[0-9]*/exe -l 2>/dev/null | grep -q 'apt-get$' || break; sleep 1; done
  rm -f /etc/apt/sources.list.d/roninos-test.list /run/dbus/pid
  dpkg --purge roninos-desktop app-dummy >/dev/null 2>&1 || true
  rm -rf /var/lib/roninhub /var/lib/apt/lists/127.0.0.1*
  HELPER_UP=
}
# runs after every test, failed or not, so one failure cannot poison the next
teardown() { helper_teardown; }
hub() { busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 "$@"; }
# wait_job <job id>: prints "true <message>" or "false <message>" when the job ends.
wait_job() {
  for _ in $(seq 120); do
    r=$(busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 JobStatus s "$1")
    case $r in "bbs true "*) echo "${r#bbs true }"; return 0 ;; esac
    sleep 1
  done
  echo timeout; return 1
}
jobid() { sed -E 's/^s "(.*)"$/\1/'; }

@test "root can refresh, install and remove a RoninOS app through the helper" {
  helper_setup
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  ls /var/lib/apt/lists/127.0.0.1*_Components-amd64.xml*
  [ -f /var/lib/roninhub/icons/64x64/org.roninos.DummyApp.png ]
  roninhub --cli search dummy | grep -qP '^org.roninos.DummyApp\tDummy App\tdeb$'
  j=$(hub InstallDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  dpkg -s app-dummy | grep -q '^Status: install ok installed'
  roninhub --cli installed | grep -qP '^org.roninos.DummyApp\tdeb\t1.0$'
  j=$(hub RemoveDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  ! dpkg -s app-dummy 2>/dev/null | grep -q 'install ok installed'
  helper_teardown
}

@test "the CLI installs and removes RoninOS apps through the helper" {
  helper_setup
  j=$(hub Refresh | jobid); wait_job "$j" >/dev/null
  run roninhub --cli install org.roninos.DummyApp
  [ "$status" -eq 0 ]
  dpkg -s app-dummy | grep -q 'install ok installed'
  run roninhub --cli remove org.roninos.DummyApp
  [ "$status" -eq 0 ]
  helper_teardown
}

@test "a caller that is not root and has no active session is refused" {
  helper_setup
  j=$(hub Refresh | jobid); wait_job "$j" >/dev/null
  run runuser -u tester -- busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 InstallDeb s app-dummy
  [ "$status" -ne 0 ]; [[ "$output" == *"org.roninos.Hub1.Error.NotAllowed"* || "$output" == *"not allowed"* ]]
  ! dpkg -s app-dummy 2>/dev/null | grep -q 'install ok installed'
  helper_teardown
}

@test "names that are not RoninOS apps are refused before apt runs" {
  helper_setup
  j=$(hub Refresh | jobid); wait_job "$j" >/dev/null
  run hub InstallDeb s coreutils
  [ "$status" -ne 0 ]; [[ "$output" == *"isn't a RoninOS app"* ]]
  # "--" so busctl passes the name on instead of reading it as its own option
  run busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 InstallDeb s -- "-o=APT::Get::Assume-Yes=1"
  [ "$status" -ne 0 ]; [[ "$output" == *"not a valid package name"* ]]
  run hub RemoveDeb s "foo;rm"
  [ "$status" -ne 0 ]; [[ "$output" == *"not a valid package name"* ]]
  helper_teardown
}

@test "removing an app the desktop needs is refused" {
  helper_setup
  j=$(hub Refresh | jobid); wait_job "$j" >/dev/null
  j=$(hub InstallDeb s app-dummy | jobid); wait_job "$j" >/dev/null
  # a stand-in roninos-desktop that depends on the app
  d=$(mktemp -d); mkdir -p "$d/DEBIAN"
  printf 'Package: roninos-desktop\nVersion: 1.0\nArchitecture: all\nMaintainer: t <t@example.org>\nDepends: app-dummy\nDescription: t\n' > "$d/DEBIAN/control"
  dpkg-deb -b "$d" "$WORK/desk.deb" >/dev/null; dpkg -i "$WORK/desk.deb" >/dev/null
  run hub RemoveDeb s app-dummy
  [ "$status" -ne 0 ]; [[ "$output" == *"Removing this would also remove parts of RoninOS."* ]]
  dpkg -s app-dummy | grep -q 'install ok installed'
  dpkg --purge roninos-desktop app-dummy >/dev/null
  helper_teardown
}

@test "a second job while one runs is refused as busy" {
  helper_setup
  j=$(hub Refresh | jobid)
  run hub Refresh
  [ "$status" -ne 0 ]; [[ "$output" == *"busy"* || "$output" == *"Busy"* ]]
  wait_job "$j" >/dev/null
  helper_teardown
}

@test "downloading upgrades stages the batch without installing it" {
  helper_setup
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  dpkg -s app-dummy | grep -q '^Version: 1.0$'
  # publish app-dummy 1.1
  src=$(mktemp -d); cp -a tests/fixtures/app-dummy/. "$src/app-dummy"
  sed -i '1s/(1.0)/(1.1)/' "$src/app-dummy/debian/changelog"
  rm "$WORK"/debs/app-dummy_*.deb; tools/build-package.sh "$src/app-dummy" --out "$WORK/debs" >/dev/null
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261208-2 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  hub ListUpgrades | grep -q '"app-dummy" "1.0" "1.1"'
  j=$(hub DownloadUpgrades | jobid); [[ $(wait_job "$j") == "true "* ]]
  grep -qx 'app-dummy 1.1' /var/lib/roninhub/staged
  dpkg -s app-dummy | grep -q '^Version: 1.0$'
  dpkg --purge app-dummy >/dev/null
  helper_teardown
}

@test "the polkit rule lets active local admins act without a password, nobody else" {
  apt-get install -y -qq nodejs >/dev/null
  run node tests/fixtures/polkit-rule-test.js packages/roninhub/data/polkit/50-roninhub.rules
  [ "$status" -eq 0 ]
  [[ "$output" == *"admin-install yes"* ]]
  [[ "$output" == *"admin-flatpak-install yes"* ]]
  [[ "$output" == *"admin-flatpak-appstream yes"* ]]
  [[ "$output" == *"admin-reboot none"* ]]
  [[ "$output" == *"admin-flatpak-modify-repo none"* ]]
  [[ "$output" == *"inactive none"* ]]
  [[ "$output" == *"remote none"* ]]
  [[ "$output" == *"not-sudo none"* ]]
}

@test "the polkit policy and bus files are valid and installed" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" libxml2-utils >/dev/null
  xmllint --noout /usr/share/polkit-1/actions/org.roninos.hub.policy
  xmllint --noout /usr/share/dbus-1/system.d/org.roninos.Hub1.conf
  [ -f /usr/share/polkit-1/rules.d/50-roninhub.rules ]
  grep -q '^Exec=/usr/libexec/roninhub-helper$' /usr/share/dbus-1/system-services/org.roninos.Hub1.service
  grep -q '^SystemdService=roninhub-helper.service$' /usr/share/dbus-1/system-services/org.roninos.Hub1.service
  [ -x /usr/libexec/roninhub-helper ]
  for a in install remove refresh update; do
    grep -q "<action id=\"org.roninos.hub.$a\">" /usr/share/polkit-1/actions/org.roninos.hub.policy
  done
  ! grep -q '<allow_active>yes</allow_active>' /usr/share/polkit-1/actions/org.roninos.hub.policy
}
