#!/usr/bin/env bats
# Mirrored upstream packages and the roninos-desktop meta package.

@test "mirror.sh refuses a .deb whose sha256 does not match" {
  src=$(mktemp -d); echo junk > "$src/x_1_amd64.deb"; out=$(mktemp -d)
  printf '[mirror.x]\nversion = "1"\nurl = "file://%s/x_1_amd64.deb"\nsha256 = "%064d"\n' "$src" 0 > "$out/versions.toml"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch for x"* ]]
  [ ! -e "$out/debs/x_1_amd64.deb" ]
}

@test "mirror.sh copies a verified .deb unchanged" {
  src=$(mktemp -d); echo payload > "$src/x_1_amd64.deb"; out=$(mktemp -d)
  sum=$(sha256sum "$src/x_1_amd64.deb" | cut -d' ' -f1)
  printf '[mirror.x]\nversion = "1"\nurl = "file://%s/x_1_amd64.deb"\nsha256 = "%s"\n' "$src" "$sum" > "$out/versions.toml"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -eq 0 ]
  cmp "$src/x_1_amd64.deb" "$out/debs/x_1_amd64.deb"
}

@test "mirror.sh copies every .deb of a [mirrorset.*] list, each checked against its sha256" {
  src=$(mktemp -d); out=$(mktemp -d); echo a > "$src/a_1_amd64.deb"; echo b > "$src/b_1_i386.deb"
  for f in a_1_amd64 b_1_i386; do printf '%s %s\n' "file://$src/$f.deb" "$(sha256sum "$src/$f.deb" | cut -d' ' -f1)"; done > "$out/set.list"
  printf '[mirrorset.s]\nversion = "1"\nlist = "%s/set.list"\n' "$out" > "$out/versions.toml"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -eq 0 ]
  cmp "$src/a_1_amd64.deb" "$out/debs/a_1_amd64.deb"; cmp "$src/b_1_i386.deb" "$out/debs/b_1_i386.deb"
  echo changed > "$src/b_1_i386.deb"; rm -rf "$out/debs"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -ne 0 ]; [[ "$output" == *"checksum mismatch for s"* ]]
}

@test "mirror.sh: a pinned .deb nobody has any more stops a build, but the daily check's first build goes on without it" {
  src=$(mktemp -d); out=$(mktemp -d); echo a > "$src/a_1_amd64.deb"
  { printf '%s %s\n' "file://$src/a_1_amd64.deb" "$(sha256sum "$src/a_1_amd64.deb" | cut -d' ' -f1)"
    printf '%s %064d\n' "file://$src/gone_1_amd64.deb" 0; } > "$out/set.list"
  printf '[mirrorset.s]\nversion = "1"\nlist = "%s/set.list"\n' "$out" > "$out/versions.toml"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -ne 0 ]; [[ "$output" == *"cannot download"*gone_1_amd64.deb* ]]
  rm -rf "$out/debs"
  MIRROR_MISSING_OK=1 VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -eq 0 ]; [[ "$output" == *"skipped"*gone_1_amd64.deb* ]]
  cmp "$src/a_1_amd64.deb" "$out/debs/a_1_amd64.deb"
  # a file that is there but is not the pinned one is never let through
  echo changed > "$src/a_1_amd64.deb"; rm -rf "$out/debs"
  MIRROR_MISSING_OK=1 VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -ne 0 ]; [[ "$output" == *"checksum mismatch for s"* ]]
}

@test "the daily check looks for newer versions even when a pinned file is gone (the new version is the fix)" {
  grep -qE '^ +run: MIRROR_MISSING_OK=1 tools/build-all.sh' .github/workflows/watch.yml
  ! grep -rn 'MIRROR_MISSING_OK' .github/workflows --include='*.yml' | grep -v 'watch.yml' || false
}

@test "apps start dark for every user: GTK through dconf, Qt through the KDE platform theme" {
  P=packages/roninos-desktop
  grep -qx "color-scheme='prefer-dark'" $P/files/dconf/20-roninos-dark
  grep -qx "gtk-theme='adw-gtk3-dark'" $P/files/dconf/20-roninos-dark
  grep -qx 'files/dconf/20-roninos-dark etc/dconf/db/local.d/' $P/debian/install
  grep -qx 'Theme=Hatter-kde-dark' $P/files/kdeglobals
  grep -qx "cursor-theme='Bibata-Modern-Classic'" $P/files/dconf/20-roninos-dark
  grep -qx 'ColorScheme=BreezeDark' $P/files/kdeglobals
  grep -qx 'files/kdeglobals etc/xdg/' $P/debian/install
  # without it Qt reads neither file, and the shell finds no icon theme (checkerboard icons)
  grep -qE '(^|[ ,])plasma-integration(,|$)' $P/debian/control
  # KDE apps draw icons with it. Debian only recommends it and the ISO is built without recommended packages: with the
  # library already there, installing an app did not bring it, and their icons were Breeze's dark ones on dark windows
  grep -qE '(^|[ ,])libkf6iconthemes-bin(,|$)' $P/debian/control
}

# Owner, 25 Dec: another desktop installed beside RoninOS's starts with RoninOS's wallpaper, not Debian's. What a person
# picks there is in their own settings, which win.
@test "KDE and GNOME start with RoninOS's wallpaper, light and dark" {
  P=packages/roninos-desktop; f=$P/files; b=/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Katana
  for g in background screensaver; do
    awk -v g="[org/gnome/desktop/$g]" '/^\[/ { on = $0 == g } on' $f/dconf/20-roninos-background > "$BATS_TEST_TMPDIR/$g"
    grep -qx "picture-uri='file://$b-Light.png'\|picture-uri='file://$b.png'" "$BATS_TEST_TMPDIR/$g"
    grep -qx "picture-options='zoom'" "$BATS_TEST_TMPDIR/$g"
  done
  grep -qx "picture-uri='file://$b-Light.png'" "$BATS_TEST_TMPDIR/background"
  grep -qx "picture-uri-dark='file://$b.png'" "$BATS_TEST_TMPDIR/background"
  # built and installed: the wallpaper Plasma finds, where Debian's look for it points
  [ -n "${DEBS:-}" ] || skip "DEBS not set"
  d="$BATS_TEST_TMPDIR/d"; for p in roninos-desktop roninos-branding; do dpkg-deb -x "$DEBS"/${p}_*.deb "$d"; done
  [ -s "$d/etc/dconf/db/local.d/20-roninos-background" ]
  w=/usr/share/wallpapers/RoninOS
  python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["KPlugin"]["Id"] == "RoninOS"' "$d$w/metadata.json"
  for i in images:$b-Light.png images_dark:$b.png; do
    [ "$(readlink "$d$w/contents/${i%%:*}/3840x2160.png")" = "${i#*:}" ]
    [ -s "$d${i#*:}" ]
  done
  # Debian's own choice (desktop-base, priority 50) comes before or after, or goes: RoninOS's is the one shown
  u() { update-alternatives --altdir "$d/alt" --admindir "$d/adm" --log /dev/null "$@"; }
  mkdir -p "$d/alt" "$d/adm" "$d/deb"
  dpkg-deb --ctrl-tarfile "$DEBS"/roninos-desktop_*.deb | tar -xO ./postinst > "$d/postinst"
  line=$(grep -F 'update-alternatives --install /usr/share/wallpapers/DebianTheme' "$d/postinst")
  read -r _ _ link name path prio _ <<<"$line"
  [ "$link $name $path" = "/usr/share/wallpapers/DebianTheme desktop-plasma5-wallpaper $w" ]
  u --install "$d/DebianTheme" "$name" "$d$path" "$prio"
  u --install "$d/DebianTheme" "$name" "$d/deb" 50
  [ "$(readlink -f "$d/DebianTheme")" = "$(readlink -f "$d$w")" ]
  dpkg-deb --ctrl-tarfile "$DEBS"/roninos-desktop_*.deb | tar -xO ./prerm | grep -qF "update-alternatives --remove desktop-plasma5-wallpaper $w"
}

# 29 Dec, the owner: KDE starts dark. Debian's look for it (org.debian.desktop, set in desktop-base's kdeglobals, which
# is read after /etc/xdg) has light windows, and Plasma puts a look's colours over the ones in /etc/xdg/kdeglobals.
@test "KDE starts with RoninOS's own look, dark, and its light one is as near" {
  f=packages/roninos-desktop/files
  kde() { awk -v k="$1=" '/^\[/ { g = $0 } g == "[KDE]" && index($0, k) == 1 { print substr($0, length(k) + 1) }' $f/kdeglobals; }
  dark=$(kde LookAndFeelPackage); light=$(kde DefaultLightLookAndFeel)
  [ -n "$dark" ]
  [ -n "$light" ]
  [ "$light" != "$dark" ]
  [ "$(kde DefaultDarkLookAndFeel)" = "$dark" ]
  [ -z "${DEBS:-}" ] || dpkg-deb -x "$DEBS"/roninos-desktop_*.deb "$BATS_TEST_TMPDIR/d"
  for i in "$dark BreezeDark breeze-dark" "$light BreezeLight breeze"; do
    read -r id scheme icons <<<"$i"; d=$f/plasma/$id
    python3 -c 'import json,sys; k=json.load(open(sys.argv[1])); assert (k["KPackageStructure"], k["KPlugin"]["Id"]) == ("Plasma/LookAndFeel", sys.argv[2])' "$d/metadata.json" "$id"
    value() { awk -F= -v g="$1" -v k="$2" '/^\[/ { on = $0 == g } on && $1 == k { print $2 }' "$d/contents/defaults"; }
    [ "$(value '[kdeglobals][General]' ColorScheme)" = "$scheme" ]
    [ "$(value '[kdeglobals][Icons]' Theme)" = "$icons" ]
    # the panel follows the colours, and the wallpaper is RoninOS's: KDE's own looks bring theirs
    [ "$(value '[plasmarc][Theme]' name)" = default ]
    [ "$(value '[Wallpaper]' Image)" = RoninOS ]
    grep -q 'loadTemplate("org.kde.plasma.desktop.defaultPanel")' "$d/contents/layouts/org.kde.plasma.desktop-layout.js"
    [ -z "${DEBS:-}" ] || diff -r "$d" "$BATS_TEST_TMPDIR/d/usr/share/plasma/look-and-feel/$id"
  done
  [ -n "${DEBS:-}" ] || skip "DEBS not set"
  [ -d "$BATS_TEST_TMPDIR/d/usr/share/wallpapers/RoninOS" ]
}

# 29 Dec, the owner's pictures of light mode: the panel and the overview are light too. GNOME alone leaves them dark.
@test "GNOME's light mode reaches its panel and its overview: the extension that does it is on" {
  f=packages/roninos-desktop/files
  id=$(sed -n "s/^enabled-extensions=\['\(.*\)'\]$/\1/p" $f/dconf/20-roninos-gnome)
  [ -n "$id" ]
  python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); assert m["uuid"] == sys.argv[2] and m["shell-version"] == ["48"]' "$f/gnome/$id/metadata.json" "$id"
  grep -q "'prefer-light'" "$f/gnome/$id/extension.js"
  # GTK 3 apps too: they only know the name of a theme
  grep -q "connect('changed::color-scheme', () => this._updateGtk3())" "$f/gnome/$id/extension.js"
  # GNOME 48's own light style leaves these dark, and it reads the light file on a change only if the dark one is there
  light=$f/gnome/$id/stylesheet-light.css
  [ -s "$f/gnome/$id/stylesheet-dark.css" ]
  grep -A1 '^#overviewGroup {' "$light" | grep -q 'background-color: #e4e4e6;'
  # no text is left light: that is what the overview's dark style writes with
  ! grep -Ei '^  (color|selected-color): (#fafafb|rgba\(250)' "$light" || false
  [ -n "${DEBS:-}" ] || skip "DEBS not set"
  dpkg-deb -x "$DEBS"/roninos-desktop_*.deb "$BATS_TEST_TMPDIR/d"
  diff -r "$f/gnome/$id" "$BATS_TEST_TMPDIR/d/usr/share/gnome-shell/extensions/$id"
  cmp $f/dconf/20-roninos-gnome "$BATS_TEST_TMPDIR/d/etc/dconf/db/local.d/20-roninos-gnome"
}

# The light overview was drawn over high contrast's black one, and its small text lost most of its contrast
@test "GNOME's light panel gives way to high contrast, and comes back after it" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  e=$(echo packages/roninos-desktop/files/gnome/light-style@*/extension.js)
  cat > "$BATS_TEST_TMPDIR/t.js" <<'JS'
// GNOME Shell, only what the extension uses
const src = require("fs").readFileSync(process.argv[2], "utf8").replace(/^import .*$/gm, "").replace("export default class", "return class");
const on = {}, settings = { high_contrast: false, connect(s, f) { on[s] = f; return s; }, disconnect(s) { delete on[s]; }, notify() {} };
const Main = { sessionMode: { colorScheme: "force-dark" } }, St = { Settings: { get: () => settings } };
const Gio = { Settings: class { connect() { return 1; } disconnect() {} get_string() { return ""; } set_string() {} } };
const x = new (new Function("Gio", "St", "Main", src)(Gio, St, Main))(), seen = [];
const contrast = is => { settings.high_contrast = is; on["notify::high-contrast"]?.(); seen.push(Main.sessionMode.colorScheme); };
x.enable(); seen.push(Main.sessionMode.colorScheme); contrast(true); contrast(false);
contrast(true); x.disable(); x.enable(); seen.push(Main.sessionMode.colorScheme); x.disable();
seen.push(Main.sessionMode.colorScheme, Object.keys(on).length);
console.log(seen.join(" "));
JS
  run node "$BATS_TEST_TMPDIR/t.js" "$e"
  echo "$output"; [ "$output" = "prefer-light force-dark prefer-light force-dark force-dark force-dark 0" ]
}

# 29 Dec, the owner: the wallpaper was RoninOS's and the menu's button still KDE's.
@test "the menu of KDE's panel has RoninOS's logo, and one somebody chose stays" {
  f=packages/roninos-desktop/files/plasma/roninos-menu-logo.js
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  cat > "$BATS_TEST_TMPDIR/t.js" <<'JS'
// Plasma's scripting, only what the file uses: widgets with their type and the icon they have
const w = (type, icon) => ({ type, icon, currentConfigGroup: [],
    readConfig(k, d) { return this.currentConfigGroup[0] === "General" && k === "icon" && this.icon !== undefined ? this.icon : d; },
    writeConfig(k, v) { if (this.currentConfigGroup[0] === "General" && k === "icon") this.icon = v; } });
// "" is a button somebody left with no icon, for a text of theirs
const all = [w("org.kde.plasma.kickoff"), w("org.kde.plasma.kickoff", "start-here-kde-symbolic"), w("org.kde.plasma.kicker", ""),
    w("org.kde.plasma.kickoff", "face-cool"), w("org.kde.plasma.icontasks")], onDesktop = w("org.kde.plasma.kickerdash");
const src = require("fs").readFileSync(process.argv[2], "utf8");
new Function("panels", "desktops", src)(() => [{ widgets: () => all }], () => [{ widgets: () => [onDesktop] }]);
console.log(all.concat(onDesktop).map(x => x.icon || "-").join(" "));
JS
  [ "$(node "$BATS_TEST_TMPDIR/t.js" "$f")" = "roninos-logo roninos-logo - face-cool - roninos-logo" ]
  [ -n "${DEBS:-}" ] || skip "DEBS not set"
  d="$BATS_TEST_TMPDIR/d"; for p in roninos-desktop roninos-branding; do dpkg-deb -x "$DEBS"/${p}_*.deb "$d"; done
  cmp "$f" "$d/usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/roninos-menu-logo.js"
  icon=$(sed -n 's/.*writeConfig("icon", "\([^"]*\)").*/\1/p' "$f")
  [ -s "$d/usr/share/icons/hicolor/scalable/apps/$icon.svg" ]
}

# 29 Dec, the owner: KDE and GNOME had other apps pinned
@test "KDE and GNOME start with the apps of RoninOS's Dock, and a list somebody changed stays" {
  f=packages/roninos-desktop/files
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  # the Dock's, with each desktop's own settings for RoninOS's
  dock=$(python3 -c 'import json; print(" ".join(json.load(open("packages/roninos-session/files/home/.local/state/dms/session.json"))["dockPins"]["dock"]))')
  [ -n "$dock" ]
  gnome=$(sed -n 's/^favorite-apps=//p' $f/dconf/20-roninos-gnome | python3 -c 'import ast; print(" ".join(a.removesuffix(".desktop") for a in ast.literal_eval(input())))')
  [ "$gnome" = "${dock/dms_settings/org.gnome.Settings}" ]
  cat > "$BATS_TEST_TMPDIR/t.js" <<'JS'
const w = (type, launchers) => ({ type, launchers, currentConfigGroup: [],
    readConfig(k, d) { return this.currentConfigGroup[0] === "General" && k === "launchers" && this.launchers !== undefined ? this.launchers : d; },
    writeConfig(k, v) { if (this.currentConfigGroup[0] === "General" && k === "launchers") this.launchers = v; } });
const all = [w("org.kde.plasma.icontasks"), w("org.kde.plasma.icontasks", "applications:mine.desktop"), w("org.kde.plasma.kickoff"), w("org.kde.plasma.icontasks", "")];
const src = require("fs").readFileSync(process.argv[2], "utf8");
new Function("panels", src)(() => [{ widgets: () => all }]);
console.log([].concat(all[0].launchers).map(a => a.replace(/^applications:|[.]desktop$/g, "")).join(" "));
console.log(all[1].launchers, all[2].launchers, JSON.stringify(all[3].launchers));   // "": every pin taken off
JS
  [ "$(node "$BATS_TEST_TMPDIR/t.js" $f/plasma/roninos-pinned-apps.js)" = "${dock/dms_settings/systemsettings}
applications:mine.desktop undefined \"\"" ]
  [ -n "${DEBS:-}" ] || skip "DEBS not set"
  dpkg-deb -x "$DEBS"/roninos-desktop_*.deb "$BATS_TEST_TMPDIR/d"
  cmp $f/plasma/roninos-pinned-apps.js "$BATS_TEST_TMPDIR/d/usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/roninos-pinned-apps.js"
}

@test "the pieces Debian only recommends and something in RoninOS does not work without come with it" {
  # ssh: git and Files' sftp folders; fwupd's EFI part: UEFI updates; the rest: hardware nobody could use
  for p in systemd-cryptsetup libkf6iconthemes-bin openssh-client fwupd-amd64-signed usbmuxd libcamera-ipa ppp firmware-carl9170 libgtk-4-media-gstreamer; do
    grep -qE "(^|[ ,])$p(,|\$)" packages/roninos-desktop/debian/control || { echo "missing $p"; return 1; }
    run grep -q "^$p	" live/recommends-left-out.txt
    [ "$status" = 1 ]
  done
}

@test "missing-recommends: installed, provided, alternatives and removed packages" {
  s="$BATS_TEST_TMPDIR/status"
  printf '%s\n' 'Package: a' 'Status: install ok installed' 'Recommends: b, c (>= 2) | d, e:any, f | g' '' \
    'Package: b' 'Status: install ok installed' 'Provides: g (= 1), h' '' \
    'Package: old' 'Status: deinstall ok config-files' 'Recommends: z' '' \
    'Package: e' 'Status: deinstall ok config-files' > "$s"
  [ "$(live/missing-recommends "$s" | tr '\t\n' ' ,')" = "c a,e a," ]
}

# 25 Dec: names without their architecture hid eight 32-bit pieces (Wine's, gamemode's) behind the 64-bit ones.
@test "missing-recommends: 32 and 64 bits are different packages, by Debian's rules" {
  s="$BATS_TEST_TMPDIR/status"
  st() { printf '%s\n' "Package: $1" 'Status: install ok installed' "Architecture: $2" "${@:3}" ''; }
  miss() { live/missing-recommends "$s" | tr '\t\n' ' ,'; }
  # the 64-bit one does not serve a 32-bit program, nor the other way round
  { st wine i386 'Recommends: egl'; st egl amd64 'Multi-Arch: same'; } > "$s"
  [ "$(miss)" = "egl:i386 wine:i386," ]
  { st wine amd64 'Recommends: egl'; st egl i386 'Multi-Arch: same'; } > "$s"
  [ "$(miss)" = "egl wine," ]
  # the same package twice, each with its own list
  { st wine amd64 'Recommends: egl'; st wine i386 'Recommends: egl, cups'; st egl amd64; } > "$s"
  [ "$(miss)" = "cups:i386 wine:i386,egl:i386 wine:i386," ]
  # one asked for by name and architecture
  { st game amd64 'Recommends: lib:i386'; st lib amd64; } > "$s"
  [ "$(miss)" = "lib:i386 game," ]
  { st game amd64 'Recommends: lib:i386'; st lib i386; } > "$s"
  [ -z "$(miss)" ]
  # Multi-Arch: foreign serves everyone, also through what it provides; :any takes either
  { st wine i386 'Recommends: tool, virtual, py:any'; st tool amd64 'Multi-Arch: foreign' 'Provides: virtual'; st py amd64 'Multi-Arch: allowed'; } > "$s"
  [ -z "$(miss)" ]
  # one for all architectures counts as 64-bit, unless it is foreign
  { st app amd64 'Recommends: data'; st data all; } > "$s"
  [ -z "$(miss)" ]
  { st app i386 'Recommends: data'; st data all; } > "$s"
  [ "$(miss)" = "data:i386 app:i386," ]
  { st app i386 'Recommends: data'; st data all 'Multi-Arch: foreign'; } > "$s"
  [ -z "$(miss)" ]
  { st data all 'Recommends: lib'; st lib i386; } > "$s"
  [ "$(miss)" = "lib data," ]
}

@test "each package left out of the ISO has its reason, once" {
  f=live/recommends-left-out.txt
  [ "$(grep -v '^#' $f | grep -cvP '^[a-z0-9.+-]+(:i386)?\t\S.+$')" = 0 ]
  [ -z "$(grep -v '^#' $f | cut -f1 | sort | uniq -d)" ]
}

# The rest needs every built package: DEBS=<dir>, run as root in the build container.
# Its list goes away with it: with one left, apt takes the same version built again for a downgrade, and the
# next file in the same container (tuning.bats) could not install its own package twice.
teardown_file() { rm -f /etc/apt/sources.list.d/roninos-test.list; }
repo_setup() {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  R=$(mktemp -d); chmod 755 "$R"; cp "$DEBS"/*.deb "$R"/
  (cd "$R" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null)
  echo "deb [trusted=yes] file:$R ./" > /etc/apt/sources.list.d/roninos-test.list
  # firmware and microcode live in non-free-firmware
  sed -i 's/^Components: main$/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
  apt-get update -qq
  # roninos-branding needs plymouth for the boot splash, so apt installs it with its dependencies
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends roninos-branding >/dev/null
}

@test "installing roninos-desktop removes and downgrades nothing" {
  repo_setup
  run apt-get -s install roninos-desktop
  [ "$status" -eq 0 ] || { grep -v '^W: Symlinking' <<<"$output" | tail -n 25; false; }
  ! grep -q '^Remv' <<<"$output" || false
  # "Inst pkg [old] (new ...)": a downgrade has new < old
  while read -r pkg old new; do
    if dpkg --compare-versions "$new" lt "$old"; then echo "downgrade: $pkg $old -> $new"; return 1; fi
  done < <(sed -nE 's/^Inst ([^ ]+) \[([^]]+)\] \(([^ ]+) .*/\1 \2 \3/p' <<<"$output")
}

@test "the desktop stack comes from backports or RoninOS rebuilds of sid, the rest from trixie" {
  repo_setup
  cand() { apt-cache policy "$1" | awk '/Candidate:/{print $2}'; }
  # the kernel is RoninOS's own (kernel/kernel.toml), from the RoninOS repository
  [ "$(cand linux-image-roninos)" = "$(dpkg-parsechangelog -l packages/linux-roninos/debian/changelog -S Version)" ]
  for p in mesa-vulkan-drivers; do
    [[ $(cand "$p") == *~bpo13* ]] || { echo "$p candidate $(cand "$p") is not from backports"; return 1; }
  done
  for p in hyprland libinput10 liblua5.5-0 quickshell; do   # quickshell 0.3.2 for Hyprland 0.57
    [[ $(cand "$p") == *~roninos13* ]] || { echo "$p candidate $(cand "$p") is not the RoninOS rebuild"; return 1; }
  done
  # the splash with our fix (the owner's RTX 3080 lost its signal with Debian's), over the one Debian has
  for p in plymouth libplymouth5 plymouth-label plymouth-themes; do
    [[ $(cand "$p") == *+roninos13* ]] || { echo "$p candidate $(cand "$p") is not RoninOS's"; return 1; }
  done
  [[ $(cand coreutils) != *~bpo* ]]
  [[ $(cand kitty) != *~bpo* ]]
  [ "$(apt-cache policy dms | awk '/Candidate/{print $2}')" != "(none)" ]
}

@test "what RoninOS takes from backports comes only from the RoninOS repository, never straight from Debian" {
  # a new kernel, Mesa, firmware, ... reaches people only after the daily check tested RoninOS with it
  repo_setup
  f=packages/roninos-branding/files/preferences.d/roninos
  grep -q '^# BEGIN gate' "$f"
  # the gate names every package of the list, and each one's candidate is the list's version
  n=0
  while read -r url sha ver; do
    file=${url##*/}; name=${file%%_*}; arch=${file%.deb}; arch=${arch##*_}
    [ "$arch" = i386 ] && continue
    for p in mesa-vulkan-drivers libgl1-mesa-dri firmware-amd-graphics libwayland-client0; do
      [ "$name" = "$p" ] || continue
      c=$(apt-cache policy "$p" | awk '/Candidate:/{print $2}')
      [ "$c" = "$ver" ] || { echo "$p candidate $c, list $ver"; return 1; }
      n=$((n+1))
    done
  done < <(grep -v '^#' mirror/backports.list)
  [ "$n" -eq 4 ]
  # Debian's own copies are pinned out
  sed -n '/^# BEGIN gate/,/^# END gate/p' "$f" | grep -qx 'Pin: release o=Debian Backports'
  sed -n '/^# BEGIN gate/,/^# END gate/p' "$f" | grep -qx 'Pin-Priority: -1'
}

@test "every development package the backports gate pins is served, so it can be installed" {
  # audit 2026-12-13: libhyprtoolkit-dev, libxkbcommon-x11-dev and libwayland-egl-backend-dev were
  # pinned to a version only RoninOS's repository may give, and it did not have them.
  # Not served on purpose: the kernel's own tools (cpupower, bpf), which RoninOS does not build against.
  f=packages/roninos-branding/files/preferences.d/roninos
  served=$(grep -v '^#' mirror/backports.list | awk '{n=$1; sub(/.*\//, "", n); sub(/_.*/, "", n); print n}' | sort -u)
  missing=""
  for p in $(sed -n '/^# BEGIN gate/,/^# END gate/p' "$f" | sed -n 's/^Package: //p' | tr ' ' '\n' | grep -- '-dev$' | sort -u); do
    case $p in libcpupower-dev|linux-bpf-dev) continue ;; esac
    grep -qx -- "$p" <<<"$served" || missing="$missing $p"
  done
  [ -z "$missing" ] || { echo "pinned, not served:$missing"; false; }
}

@test "32-bit games and Windows apps install: Wine and the 32-bit graphics stack follow the same versions as 64-bit" {
  repo_setup
  dpkg --add-architecture i386; apt-get update -qq
  # the same 32-bit set the ISO installs (live/config/hooks/normal/0400-multiarch-i386.hook.chroot)
  i386=$(sed -n '/apt-get install/,/^$/p' live/config/hooks/normal/0400-multiarch-i386.hook.chroot | grep -o '[a-z0-9.+-]*:i386')
  [ -n "$i386" ]
  run apt-get -s install --no-install-recommends roninos-desktop $i386 libwayland-client0:i386
  [ "$status" -eq 0 ] || { grep -v '^W: Symlinking' <<<"$output" | tail -n 25; false; }
  cand() { apt-cache policy "$1" | awk '/Candidate:/{print $2}'; }
  for p in mesa-vulkan-drivers libgl1-mesa-dri libwayland-client0; do
    [ "$(cand "$p:i386")" = "$(cand "$p:amd64")" ] || { echo "$p: i386 $(cand "$p:i386"), amd64 $(cand "$p:amd64")"; false; }
  done
}

@test "apt stays quick with RoninOS's pins: no pattern pins, which cost about 28 s per apt call" {
  # 2026-12-11: regex Package: lines made every apt call (RoninHub's .deb page, update checks) take ~28 s
  ! grep -q '^Package: /' packages/roninos-branding/files/preferences.d/roninos || false
  repo_setup
  dpkg --add-architecture i386; apt-get update -qq
  s=$(date +%s%N); apt-cache policy bat >/dev/null; e=$(date +%s%N)
  echo "apt-cache policy: $(( (e - s) / 1000000 )) ms"
  [ $(( (e - s) / 1000000 )) -lt 5000 ]
}

@test "roninos-desktop adds Flathub without network access" {
  repo_setup
  apt-get install -y -qq --no-install-recommends flatpak >/dev/null
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/roninos-desktop_*_all.deb "$x"
  # no way out: any download attempt fails
  http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 flatpak remote-add --system --if-not-exists flathub "$x/usr/share/roninos/flathub.flatpakrepo"
  flatpak remotes --system | grep -q '^flathub'
}

@test "OBS's virtual camera builds for the RoninOS kernel: v4l2loopback-dkms is the RoninOS rebuild of sid" {
  # 2026-12-11: trixie's 0.15.0 fails against kernel 7.3 (v4l2_fh_add, setup_timer) and broke the ISO
  repo_setup
  v=$(apt-cache policy v4l2loopback-dkms | awk '/Candidate:/{print $2}')
  [[ $v == *~roninos13* ]] || { echo "v4l2loopback-dkms candidate $v is not the RoninOS rebuild"; false; }
  dpkg --compare-versions "$v" ge 0.15.4
}

# The tests below install roninos-desktop alone (dpkg --force-depends): take it out again, or apt
# refuses everything after them in this container.
teardown() { dpkg --purge --force-depends roninos-desktop >/dev/null 2>&1 || true; }

@test "roninos-desktop turns the firewall on: nothing comes in unless asked for, everything goes out" {
  repo_setup
  dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx ' *ufw'
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends ufw unattended-upgrades >/dev/null
  grep -qx 'ENABLED=no' /etc/ufw/ufw.conf      # Debian's own default
  dpkg --force-depends -i "$DEBS"/roninos-desktop_*_all.deb >/dev/null 2>&1
  grep -qx 'ENABLED=yes' /etc/ufw/ufw.conf
  grep -qx 'DEFAULT_INPUT_POLICY="DROP"' /etc/default/ufw
  grep -qx 'DEFAULT_OUTPUT_POLICY="ACCEPT"' /etc/default/ufw
  # as Fedora Workstation's: the ports above 1024 open, nothing below but a shared hotspot's DHCP and
  # DNS (the rules with real packets: tests/firewall-netns.sh, in CI)
  [ -x /usr/lib/roninos/firewall-setup ]
  grep -qx -- '-A ufw-user-input -p tcp -m multiport --dports 1025:65535 -j ACCEPT' /etc/ufw/user.rules
  grep -qx -- '-A ufw-user-input -p udp -m multiport --dports 1025:65535 -j ACCEPT' /etc/ufw/user.rules
  grep -qx -- '-A ufw6-user-input -p tcp -m multiport --dports 1025:65535 -j ACCEPT' /etc/ufw/user6.rules
  grep -qx -- '-A ufw-user-input -p udp --dport 67 -j ACCEPT' /etc/ufw/user.rules
  ! grep -qE -- '--dports? ([0-9,:]*,)?(22|631|445|139)([ ,:]|$)' /etc/ufw/user.rules /etc/ufw/user6.rules || false
}

@test "a PC updating to the firewall gets it on once; one its owner turns off later stays off" {
  repo_setup
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends ufw >/dev/null
  x=$(mktemp -d); dpkg-deb -e "$DEBS"/roninos-desktop_*_all.deb "$x"
  "$x"/postinst configure 0.7.5 >/dev/null 2>&1      # from a version without it
  grep -qx 'ENABLED=yes' /etc/ufw/ufw.conf
  sed -i 's/^ENABLED=yes/ENABLED=no/' /etc/ufw/ufw.conf
  "$x"/postinst configure 0.7.6 >/dev/null 2>&1      # a later update
  grep -qx 'ENABLED=no' /etc/ufw/ufw.conf
}

@test "Debian's security fixes install on their own, and only those: no Nvidia, nothing from RoninOS or backports" {
  repo_setup
  dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx ' *unattended-upgrades'
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends unattended-upgrades >/dev/null
  dpkg --force-depends -i "$DEBS"/roninos-desktop_*_all.deb >/dev/null 2>&1
  apt-config dump | grep -qx 'APT::Periodic::Update-Package-Lists "1";'
  apt-config dump | grep -qx 'APT::Periodic::Unattended-Upgrade "1";'
  run sh -c "apt-config dump | sed -n 's/^Unattended-Upgrade::Origins-Pattern:: \"\(.*\)\";$/\1/p'"
  echo "$output"
  [ -n "$output" ]
  ! grep -v 'label=Debian-Security' <<<"$output" || false
  apt-config dump | grep -q '^Unattended-Upgrade::Package-Blacklist:: "nvidia-'
  # they come alone, whatever apt does for the person (owner 25 Dec: recommended packages, as on Debian)
  u=/usr/lib/systemd/system/apt-daily-upgrade.service.d/roninos-security-alone.conf
  e=$(sed -n 's/^Environment=//p' $u); [ "$e" = APT_CONFIG=/usr/share/roninos/security-updates.conf ]
  [ "$(apt-config dump APT::Install-Recommends)" = 'APT::Install-Recommends "1";' ]
  [ "$(env "$e" apt-config dump APT::Install-Recommends)" = 'APT::Install-Recommends "false";' ]
  env "$e" apt-config dump | grep -q '^Unattended-Upgrade::Package-Blacklist:: "nvidia-'
  # what unattended-upgrades itself makes of it
  run unattended-upgrade --dry-run --debug
  echo "$output" | grep -E 'Allowed origins' 
  ! grep -E 'Allowed origins.*(roninos|backports|o=Debian,a=stable,|label=Debian,)' <<<"$output" || false
}

# audit of lab/roninhub-audit8: RoninHub dated the lists only by its own refresh, which only an
# administrator runs; apt's daily refresh left no mark it could read. apt-get update exits 0 offline
# too, so its own update-stamp can't tell; Post-Invoke-Success doesn't run when nothing could be
# fetched (it does when only some source failed: apt 3.0 on trixie, checked 2026-12-16).
@test "apt marks a refresh that fetched the lists, never one with no network, for RoninHub to date them" {
  repo_setup
  dpkg --force-depends -i "$DEBS"/roninos-desktop_*_all.deb >/dev/null 2>&1
  s=/var/lib/apt/periodic/update-success-stamp
  rm -f "$s"
  apt-get update -qq
  [ -e "$s" ]
  rm -f "$s"
  # no network: nothing can be fetched (every source points where nothing answers)
  echo "deb [trusted=yes] http://127.0.0.1:9/gone ./" > "$BATS_TEST_TMPDIR/gone.list"
  apt-get update -qq -o Dir::Etc::SourceList="$BATS_TEST_TMPDIR/gone.list" -o Dir::Etc::SourceParts=/nonexistent || true
  [ ! -e "$s" ]
  # review of #52: only RoninOS's source failing (a bad signature, gone, unreachable) leaves no
  # mark either, though Debian's answers and apt runs Post-Invoke-Success all the same
  R=$(mktemp -d); chmod 755 "$R"; export GNUPGHOME=$(mktemp -d)
  gpg -q --batch --passphrase '' --quick-gen-key t@t rsa3072 sign never
  gpg --export > "$R/key.pgp"
  printf 'Package: mark-test\nVersion: 1\nArchitecture: all\nFilename: ./m.deb\nSize: 1\nSHA256: %064d\n' 0 > "$R/Packages"
  printf 'Origin: RoninOS\nSuite: ./\nDate: %s\nSHA256:\n %s %s Packages\n' "$(date -Ru)" "$(sha256sum < "$R/Packages" | cut -d' ' -f1)" "$(stat -c %s "$R/Packages")" > "$R/Release"
  gpg -q --batch --clearsign -o "$R/InRelease" "$R/Release"; cp "$R/InRelease" "$R/good"
  (cd "$R" && exec python3 -m http.server 8779 >/dev/null 2>&1 3>&-) & web=$!
  sleep 1
  echo "deb [signed-by=$R/key.pgp] http://127.0.0.1:8779 ./" > /etc/apt/sources.list.d/roninos-mark.list
  apt-get update -qq; [ -e "$s" ]                       # both answer
  rm -f "$s"; apt-get update -qq; [ -e "$s" ]           # both answer that nothing changed
  sed 's/^Origin: RoninOS/Origin: RoninOS2/' "$R/good" > "$R/InRelease"; rm -f "$s"
  apt-get update -qq || true; [ ! -e "$s" ]             # a signature that doesn't match
  cp "$R/good" "$R/InRelease"; apt-get update -qq; [ -e "$s" ]
  kill "$web"; wait "$web" 2>/dev/null || true; rm -f "$s"
  apt-get update -qq || true; [ ! -e "$s" ]             # unreachable
  # an outside source failing is no reason to doubt RoninOS's and Debian's
  rm -f /etc/apt/sources.list.d/roninos-mark.list
  echo "deb [trusted=yes] http://127.0.0.1:9/gone ./" > /etc/apt/sources.list.d/zz-outside.list
  apt-get update -qq || true; [ -e "$s" ]
  rm -f /etc/apt/sources.list.d/zz-outside.list; unset GNUPGHOME
}

@test "an install from apt alone gets the login screen: roninos-desktop pulls in dms-greeter" {
  # audit 2026-12-13: only the ISO's package list had it; greetd came without its greeter
  dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx ' *dms-greeter'
  dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx ' *greetd'
}

@test "an Xbox Wireless Adapter works on every install: roninos-desktop pulls in roninos-xone and its driver" {
  # roninos-xone brings xone-dkms (the driver) and fetches Microsoft's firmware at first plug
  dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx ' *roninos-xone'
  dpkg-deb -f "$DEBS"/roninos-xone_*_all.deb Depends | tr ',' '\n' | grep -qE '^ *xone-dkms( |$)'
}

@test "a new backports version the RoninOS repository serves is taken in one update, with the pins already installed" {
  # audit 2026-12-15 (N3): the gate pinned exact versions, so the first update only brought the new
  # pins and the new kernel or firmware came in a second one; the daily check's upgrade test failed.
  f=packages/roninos-branding/files/preferences.d/roninos
  w=$(mktemp -d); mkdir -p "$w/repo" "$w/prefs" "$w/state/lists/partial" "$w/cache/archives/partial"
  cp "$f" "$w/prefs/roninos"
  # a package of the gate, at the version the pins name and one newer, from a repository whose
  # Origin is RoninOS
  p=libudis86-0
  mk() { d=$w/b-$1; mkdir -p "$d/DEBIAN"
    printf 'Package: %s\nVersion: %s\nArchitecture: amd64\nMaintainer: t <t@t>\nDescription: t\n' "$p" "$1" > "$d/DEBIAN/control"
    dpkg-deb --root-owner-group -b "$d" "$w/repo/${p}_$1_amd64.deb" >/dev/null; }
  old=$(awk -v p="$p" '$1=="Package:" { x = (" " $0 " ") ~ (" " p " ") } x && $1=="Pin:" && $2=="version" { print $3; exit }' "$f")
  [ -z "$old" ] || mk "$old"
  old=${old:-1.0-1}; [ -e "$w/repo/${p}_${old}_amd64.deb" ] || mk "$old"
  mk "$old.1"
  (cd "$w/repo" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null &&
   apt-ftparchive -o APT::FTPArchive::Release::Origin=RoninOS -o APT::FTPArchive::Release::Label=RoninOS release . > Release)
  echo "deb [trusted=yes] file:$w/repo ./" > "$w/sources.list"
  o=(-o Dir::Etc::SourceList="$w/sources.list" -o Dir::Etc::SourceParts=/nonexistent -o Dir::Etc::PreferencesParts="$w/prefs"
     -o Dir::State::Lists="$w/state/lists" -o Dir::Cache="$w/cache" -o APT::Architecture=amd64 -o APT::Architectures::=amd64)
  apt-get "${o[@]}" update -qq 2>/dev/null
  c=$(apt-cache "${o[@]}" policy "$p" | awk '/Candidate:/{print $2}')
  [ "$c" = "$old.1" ] || { echo "candidate $c, not the newer $old.1 the RoninOS repository serves"; false; }
  # where only Debian has them (building RoninOS, CI review 2026-12-15): the tested version still
  # installs from Debian, and a newer one of Debian's never does
  (cd "$w/repo" && apt-ftparchive -o APT::FTPArchive::Release::Origin="Debian Backports" -o APT::FTPArchive::Release::Label="Debian Backports" release . > Release)
  apt-get "${o[@]}" -o Acquire::AllowReleaseInfoChange=true update -qq 2>/dev/null
  c=$(apt-cache "${o[@]}" policy "$p" | awk '/Candidate:/{print $2}')
  [ "$c" = "$old" ] || { echo "from Debian: candidate $c, not the tested $old"; false; }
}

@test "the apps RoninOS comes with can be removed alone: recommended by roninos-desktop, in the ISO's list (owner 18 Dec)" {
  for p in firefox zed showtime loupe decibels papers flatseal gnome-disk-utility peazip; do
    # also with a version or an alternative after it (review 20 Dec: "firefox (>= 1)" got past -x)
    ! dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',|' '\n\n' | grep -qE "^ *$p( |$)" || false
    dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Recommends | tr ',' '\n' | grep -qx " *$p"
    grep -qx "$p" "$BATS_TEST_DIRNAME/../live/config/package-lists/roninos.list.chroot"
  done
  # what the system needs stays required
  for p in roninhub nautilus gnome-terminal; do
    dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx " *$p" ||
      dpkg-deb -f "$DEBS"/roninos-session_*_all.deb Depends | tr ',' '\n' | grep -qx " *$p"
  done
}

@test "the built kernel packages carry those dependencies" {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  dpkg-deb -f "$DEBS"/linux-image-*-roninos_*_amd64.deb Depends | grep -q 'initramfs-tools.*linux-initramfs-tool'
  dpkg-deb -f "$DEBS"/linux-headers-*-roninos_*_amd64.deb Depends | grep -qw 'gcc-14'
}

@test "installing wireguard on RoninOS brings no other kernel" {
  repo_setup
  run apt-get -s install linux-image-roninos linux-headers-roninos wireguard
  [ "$status" -eq 0 ]
  grep -q '^Inst wireguard ' <<<"$output"
  others=$(grep -oE '^Inst linux-(image|headers)-[^ ]+' <<<"$output" | grep -v roninos || true)
  [ -z "$others" ] || { echo "$others"; false; }
}

@test "removing GNOME's or KDE's login screen brings RoninOS's back, and nobody's choice is touched" {
  x=$BATS_TEST_TMPDIR/x; dpkg-deb -x "$DEBS"/roninos-desktop_*.deb "$x"; tool=$x/usr/lib/roninos/login-screen
  units=usr/lib/systemd/system; link=etc/systemd/system/display-manager.service; chosen=etc/X11/default-display-manager
  # apt runs it around its work, and never fails for it
  for when in Pre:before Post:after; do
    apt-config -c "$x/etc/apt/apt.conf.d/80roninos-login-screen" dump "DPkg::${when%:*}-Invoke" | grep -qF "/usr/lib/roninos/login-screen ${when#*:} || true"
  done
  # pc BEFORE AFTER: a PC whose link is BEFORE when apt starts and AFTER when it has finished
  pc() {
    r=$BATS_TEST_TMPDIR/r; rm -rf "$r"; mkdir -p "$r/$units" "$r/etc/systemd/system" "$r/etc/X11" "$r/run"
    touch "$r/$units/sddm.service"; [ -n "${3:-}" ] || touch "$r/$units/greetd.service"; echo /usr/sbin/gdm3 > "$r/$chosen"
    [ "$1" = none ] || ln -s "$1" "$r/$link"
    RONINOS_ROOT=$r "$tool" before
    rm -f "$r/$link"; [ "$2" = none ] || ln -s "$2" "$r/$link"
    RONINOS_ROOT=$r "$tool" after
    [ ! -e "$r/run/roninos-login-screen" ] || return 1
    got="$(readlink "$r/$link" || echo none) $(cat "$r/$chosen")"
  }
  gdm=/lib/systemd/system/gdm3.service; sddm=/usr/lib/systemd/system/sddm.service; ours=/usr/lib/systemd/system/greetd.service
  # KDE's, chosen, has RoninOS's logo and wallpaper; what somebody chose for it in KDE stays
  r=$BATS_TEST_TMPDIR/s; t=$r/usr/share/sddm/themes/debian-breeze; mkdir -p "$t" "$r/run"; touch "$t/theme.conf" "$r/usr/share/keep"
  RONINOS_ROOT=$r "$tool" after
  b=$BATS_TEST_TMPDIR/b; dpkg-deb -x "$DEBS"/roninos-branding_*.deb "$b"
  for k in logo background; do f=$(sed -n "s/^$k=//p" "$t/theme.conf.user"); [ -n "$f" ] && [ -f "$b$f" ] || return 1; done
  echo mine > "$t/theme.conf.user"; RONINOS_ROOT=$r "$tool" after
  [ "$(cat "$t/theme.conf.user")" = mine ]
  # KDE's login screen removed: ours goes with its folder, somebody's stays
  rm "$t/theme.conf"; RONINOS_ROOT=$r "$tool" after
  [ "$(cat "$t/theme.conf.user")" = mine ]
  rm "$t/theme.conf.user"; touch "$t/theme.conf"; RONINOS_ROOT=$r "$tool" after
  [ -s "$t/theme.conf.user" ]
  rm "$t/theme.conf"; RONINOS_ROOT=$r "$tool" after
  [ ! -e "$r/usr/share/sddm" ]
  [ -e "$r/usr/share/keep" ]
  # from the update that brings this on, whose apt does not know of it yet; what "before" kept stays for apt's end
  dpkg-deb --ctrl-tarfile "$DEBS"/roninos-desktop_*.deb | tar -xO ./postinst | grep -qF '/usr/lib/roninos/login-screen look || true'
  mkdir -p "$t"; touch "$t/theme.conf"; echo "$gdm" > "$r/run/roninos-login-screen"; RONINOS_ROOT=$r "$tool" look
  [ -s "$t/theme.conf.user" ]
  [ "$(cat "$r/run/roninos-login-screen")" = "$gdm" ]
  # left pointing at nothing, or deleted, whichever it was before
  pc $gdm $gdm
  [ "$got" = "$ours /usr/sbin/greetd" ]
  pc $gdm none
  [ "$got" = "$ours /usr/sbin/greetd" ]
  pc $ours none
  [ "$got" = "$ours /usr/sbin/greetd" ]
  # the one in use, still installed: Debian deletes its link when another one is purged
  pc $sddm none
  [ "$got" = "$sddm /usr/sbin/gdm3" ]
  # one that is there, one switched off on purpose, none before, and no greetd to go back to
  pc $gdm $sddm
  [ "$got" = "$sddm /usr/sbin/gdm3" ]
  pc /dev/null /dev/null
  [ "$got" = "/dev/null /usr/sbin/gdm3" ]
  pc none none
  [ "$got" = "none /usr/sbin/gdm3" ]
  pc $gdm $gdm without-greetd
  [ "$got" = "$gdm /usr/sbin/gdm3" ]
}
