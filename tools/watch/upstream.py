#!/usr/bin/python3 -I
"""The daily check's look at what versions.toml pins by hand (.github/workflows/watch.yml).

    tools/watch/upstream.py [versions.toml]
    WATCH_ONLY=<part> tools/watch/upstream.py ...     only that part (an entry's name)

Security fixes in these reach people only when their pin moves, so every day:
  - MOVE: a newer version is pinned (new URL and sha256 written into versions.toml), so the
    daily candidate builds and tests RoninOS with it; nothing reaches people unless every test
    passes. Apps and tools, and the sid rebuilds that are libraries.
  - DESKTOP: Hyprland, Quickshell, DMS and the rest of what people see, the same way, once settled.
What could not be moved because a file is not what its authors published is listed in
out/upstream-report.md, for a person.
The RoninOS kernel (kernel/kernel.toml) and the Debian image it is built from (tools/base-image) move in a
candidate of their own (tools/watch/kernel.py), which builds the kernel: never here, where a candidate takes
only a kernel main built. What a person has to look at in it is listed in out/kernel-report.md.
Appends what moved to out/watch.md and the name of each part that moved to out/watch-parts:
a failed candidate is tried again one part at a time (tools/watch/next-part.sh).
Network errors skip an entry, never fail the check.
"""
import datetime, hashlib, json, os, re, sys, urllib.error, urllib.parse, urllib.request

MOVE = {"mirror.peazip", "pkg.uv", "pkg.fnm", "files.zed", "pkg.roninos-go",
        'deb."lua5.5"', "deb.libinput", "deb.plymouth", "deb.v4l2loopback", "deb.broadcom-sta", "deb.xone-dkms", "deb.xpadneo-dkms", "deb.wayland-protocols",
        "pkg.adw-gtk3", "pkg.darkly", "pkg.python3-textual-image", "pkg.game-devices-udev"}
# The desktop (owner 22 Dec: it moves by itself too), each a part of its own, what goes together in one:
# a fix release once it is SETTLE_DAYS old, a new series from its first fix release on (2.3.1, never 2.3.0).
DESKTOP = {"hyprland": ("deb.hyprland", "deb.hyprland-plugins"), "quickshell": ("deb.quickshell",),
           "dms": ("files.dms", "files.dms-greeter", "pkg.dux-qt-runtime"), "matugen": ("files.matugen",), "decibels": ("pkg.decibels",)}
SETTLE_DAYS = 3
# Versions from <from> on build only on a Debian library newer than stable's: taken only once
# trixie or trixie-backports has <source> at <minimum> or newer, so the check does not try what no
# one can build. Reviewed 2026-12-14 and 17 Dec: Decibels 49 needs libadwaita >= 1.8 (Debian 13 has
# 1.7.6, no backport), and 49.0-49.6.1 fix no security issue; 48.0 is the last of its series and stays.
HELD = {"pkg.decibels": ("49", "libadwaita-1", "1.8")}


def get(url, accept=None):
    headers = {"User-Agent": "roninos-watch"}
    if accept:
        headers["Accept"] = accept
    if url.startswith("https://api.github.com/") and os.environ.get("GH_TOKEN"):
        headers["Authorization"] = "Bearer " + os.environ["GH_TOKEN"]
    with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=120) as r:
        return r.read()


def vkey(v):
    """Orders plain dotted versions (1.39.0 < 1.40.0); good enough for upstream release tags."""
    return [int(x) if x.isdigit() else x for x in re.split(r"[.\-+~]", v)]


def newer(a, b):
    try:
        return vkey(a) > vkey(b)
    except TypeError:
        return False


def github_latest(url):
    m = re.match(r"https://github\.com/([^/]+)/([^/]+)/", url)
    if not m:
        return None
    rel = json.loads(get(f"https://api.github.com/repos/{m.group(1)}/{m.group(2)}/releases/latest", "application/vnd.github+json"))
    return rel["tag_name"].removeprefix("v")


def codeberg_latest(url):
    """The highest version tag of a Codeberg project (its archive URLs name the tag)."""
    m = re.match(r"https://codeberg\.org/([^/]+)/([^/]+)/", url)
    tags = [t["name"].removeprefix("v") for t in json.loads(get(f"https://codeberg.org/api/v1/repos/{m.group(1)}/{m.group(2)}/tags?limit=50"))]
    tags = [t for t in tags if re.fullmatch(r"[0-9]+(\.[0-9]+)*", t)]
    return max(tags, key=vkey) if tags else None


def github_releases(url):
    """(version, when it came out) of each release of a GitHub project, no prereleases."""
    import datetime
    m = re.match(r"https://github\.com/([^/]+)/([^/]+)/", url)
    rel = json.loads(get(f"https://api.github.com/repos/{m.group(1)}/{m.group(2)}/releases?per_page=50", "application/vnd.github+json"))
    return [(r["tag_name"].removeprefix("v"), datetime.datetime.fromisoformat(r["published_at"].replace("Z", "+00:00")))
            for r in rel if not r["prerelease"] and not r["draft"]]


def plain(version):
    """A Debian version's upstream part: 0.57.2 of 0.57.2+ds-1."""
    return re.split(r"[-+~]", version.split(":", 1)[-1])[0]


def series(version):
    return plain(version).split(".")[:-1]


def ripe(have, want):
    """A version of the series RoninOS has, or of a newer one from its first fix release on."""
    return series(want) == series(have) or int(plain(want).split(".")[-1]) >= 1


def settled(have, releases, now=None):
    """The newest release to move to, or None. releases: (version, when it came out)."""
    import datetime
    now = now or datetime.datetime.now(datetime.timezone.utc)
    ok = [v for v, out in releases if re.fullmatch(r"[0-9]+(\.[0-9]+)+", v) and newer(v, have) and ripe(have, v)
          and now - out >= datetime.timedelta(days=SETTLE_DAYS)]
    return max(ok, key=vkey) if ok else None


def gnome_latest(url):
    """The newest stable release on download.gnome.org (odd minor numbers and .alpha/.beta/.rc are not)."""
    name = url.split("/sources/", 1)[1].split("/", 1)[0]
    versions = json.loads(get(f"https://download.gnome.org/sources/{name}/cache.json"))[2][name]
    stable = [v for v in versions if re.fullmatch(r"[0-9]+\.[0-9]+(\.[0-9]+)?", v)]
    return max(stable, key=vkey) if stable else None


def latest(url):
    if url.startswith("https://codeberg.org/"):
        return codeberg_latest(url)
    if url.startswith("https://download.gnome.org/"):
        return gnome_latest(url)
    return github_latest(url)


def sid_version(source, suite="unstable"):
    out = json.loads(get(f"https://api.ftp-master.debian.org/madison?package={urllib.parse.quote(source)}&s={suite}&f=json"))
    for table in out:
        for pkg in table.values():
            for suite in pkg.values():
                for version, info in suite.items():
                    if "source" in info.get("architectures", ["source"]) or info.get("source"):
                        return version
    return None


def trixie_version(source):
    """The version of a Debian source in trixie itself, whole (24.004.60-5+deb13u1)."""
    return sid_version(source, "trixie")


def stable_version(source):
    """The newest version of a Debian source in trixie or trixie-backports, without epoch or revision."""
    out = json.loads(get(f"https://api.ftp-master.debian.org/madison?package={urllib.parse.quote(source)}&s=trixie,trixie-backports&f=json"))
    try:
        versions = [v for table in out for pkg in table.values() for suite in pkg.values() for v in suite]
        if not versions:
            raise KeyError(f"{source}: not in trixie")
        return max((v.split(":", 1)[-1].rsplit("-", 1)[0] for v in versions), key=vkey)
    except (AttributeError, TypeError) as err:
        # an answer of another shape, or versions vkey cannot order (1.8.rc1 beside 1.8.0): the part
        # is skipped, not the whole step
        raise ValueError(f"{source}: cannot read Debian's answer ({err})") from err


def held(header, want):
    """Why a newer version is not taken yet (HELD), or None."""
    if header not in HELD:
        return None
    start, source, minimum = HELD[header]
    if newer(start, want):
        return None
    have = stable_version(source)
    if not newer(minimum, have):
        return None
    return f"needs {source} >= {minimum}, Debian 13 has {have}"


class ChecksumMismatch(Exception):
    """The file does not match the checksum its authors publish for it."""


DEBIAN_KEYRING = os.path.join(os.path.dirname(os.path.abspath(__file__)), "debian-archive-keyring.gpg")
_debian_sources = {}


DEBIAN_POOL_DSC = re.compile(r"(https://deb\.debian\.org/debian)/pool/([^/]+)/[^/]+/[^/]+/([^/?#]+\.dsc)$")


def debian_hosted(url):
    """A .dsc, or any file of Debian's own sites: their pins must come from sid's signed index."""
    host = urllib.parse.urlsplit(url).hostname or ""
    return url.endswith(".dsc") or host == "debian.org" or host.endswith(".debian.org")


def verify_debian_signature(signed, out, workdir, where):
    """Writes the signed part of <signed> to <out> when at least one signature on it is a good one by a
    key of debian-archive-keyring.gpg, and none by a key of that keyring is bad. A signature by a key
    the keyring lacks (a new Debian key), or by one of its keys that expired (bullseye's, 15 Jan 2029),
    beside a good one is no reason to refuse. Otherwise a ChecksumMismatch."""
    import subprocess
    keyring = os.path.abspath(DEBIAN_KEYRING)
    home = os.path.join(workdir, "gpg")
    os.mkdir(home, 0o700)
    gpg = ["gpg", "--homedir", home, "--batch", "--no-default-keyring", "--keyring", keyring]
    keys = subprocess.run(gpg + ["--with-colons", "--show-keys", keyring], capture_output=True, text=True).stdout
    keyids, fprs = set(), set()
    for line in keys.splitlines():
        f = line.split(":")
        if f[0] in ("pub", "sub") and len(f) > 4:
            keyids.add(f[4].upper())
        elif f[0] == "fpr" and len(f) > 9:
            fprs.add(f[9].upper())
    r = subprocess.run(gpg + ["--status-fd", "1", "--output", out, "--decrypt", signed], capture_output=True, text=True)
    sigs = []                                  # the status lines of each signature
    for line in r.stdout.splitlines():
        f = line.split()
        if f[:1] != ["[GNUPG:]"] or len(f) < 2:
            continue
        if f[1] == "NEWSIG" or not sigs:
            sigs.append([])
        sigs[-1].append(f[1:])

    def ours(keyid):                           # a long key ID or a fingerprint of the keyring's keys
        keyid = keyid.upper()
        return keyid in keyids or keyid in fprs or any(p.endswith(keyid) for p in fprs)
    good = bad = False
    for sig in sigs:
        kinds = {s[0]: s[1:] for s in sig}
        if "GOODSIG" in kinds and "VALIDSIG" in kinds and kinds["VALIDSIG"] \
                and ours(kinds["VALIDSIG"][-1]) and ours(kinds["VALIDSIG"][0]):
            good = True
        for k in ("BADSIG", "ERRSIG", "REVKEYSIG"):
            if k in kinds and kinds[k] and ours(kinds[k][0]):
                bad = True
    if not good or bad or not os.path.exists(out):
        raise ChecksumMismatch(f"{where}: not signed by Debian's archive key")


def release_fields(release):
    """The fields of a Release file's head (Suite, Codename, Valid-Until, ...)."""
    fields = {}
    for line in release.splitlines():
        if line and not line[0].isspace() and ":" in line:
            k, v = line.split(":", 1)
            fields[k.strip()] = v.strip()
    return fields


SUITES = {"sid": "unstable", "trixie": "stable"}      # codename: suite


def check_release(release, where, codename="sid"):
    """The index of <codename> and a current one: its Suite and Codename, and Valid-Until still ahead.
    An index of another suite, or an old one served again after Debian replaced it, is a
    ChecksumMismatch. trixie's has no Valid-Until: an old one served again lists only versions trixie
    had, so the version the check moves to is not in it and stays unpinned."""
    import datetime
    import email.utils
    f = release_fields(release)
    if f.get("Suite") != SUITES[codename] or f.get("Codename") != codename:
        raise ChecksumMismatch(f"{where}: not {codename}'s index (Suite {f.get('Suite')}, Codename {f.get('Codename')})")
    if codename == "trixie" and "Valid-Until" not in f:
        return
    try:
        until = email.utils.parsedate_to_datetime(f["Valid-Until"])
    except (KeyError, TypeError, ValueError) as err:
        raise ChecksumMismatch(f"{where}: no Valid-Until it can read") from err
    if until.tzinfo is None:
        until = until.replace(tzinfo=datetime.timezone.utc)
    if until <= datetime.datetime.now(datetime.timezone.utc):
        raise ChecksumMismatch(f"{where}: valid only until {f['Valid-Until']}")


def debian_dsc_sha256(url, codename="sid"):
    """The sha256 Debian's signed index gives for a .dsc of deb.debian.org's pool: the InRelease of
    sid (or of trixie, for a source followed there),
    signed by Debian's archive key (debian-archive-keyring.gpg beside this file, from Debian's
    debian-archive-keyring), names Sources.xz's sha256, and Sources lists the .dsc's. None for other
    URLs. A bad signature, an index of another suite or no longer valid, a changed Sources.xz or a
    .dsc it does not list is a ChecksumMismatch."""
    m = DEBIAN_POOL_DSC.match(url)
    if not m:
        return None
    base, comp, name = m.groups()
    if (codename, comp) not in _debian_sources:
        import lzma
        import tempfile
        where = f"{base}/dists/{codename}/InRelease"
        with tempfile.TemporaryDirectory() as d:
            signed = os.path.join(d, "InRelease")
            with open(signed, "wb") as f:
                f.write(get(where))
            verify_debian_signature(signed, os.path.join(d, "Release"), d, where)
            release = open(os.path.join(d, "Release"), encoding="utf-8", errors="replace").read()
        check_release(release, where, codename)
        want, section = None, False
        for line in release.splitlines():
            if not line.startswith(" "):
                section = line.startswith("SHA256:")
                continue
            f = line.split()
            if section and len(f) == 3 and f[2] == f"{comp}/source/Sources.xz":
                want = f[0]
        xz = get(f"{base}/dists/{codename}/{comp}/source/Sources.xz")
        if not want or hashlib.sha256(xz).hexdigest() != want:
            raise ChecksumMismatch(f"{base}/dists/{codename}/{comp}/source/Sources.xz: not the file {codename}'s signed index names")
        sums = {}
        field = ""
        for line in lzma.decompress(xz).decode("utf-8", errors="replace").splitlines():
            if line and not line.startswith(" "):
                field = line.split(":", 1)[0]
            elif field == "Checksums-Sha256":
                f = line.split()
                if len(f) == 3 and f[2].endswith(".dsc"):
                    sums[f[2]] = f[0]
        _debian_sources[codename, comp] = sums
    if name not in _debian_sources[codename, comp]:
        raise ChecksumMismatch(f"{url}: {codename}'s signed index does not list it")
    return _debian_sources[codename, comp][name]


def published_sha256(url):
    """The sha256 published for a file of a GitHub release. First the one its authors wrote: the file's
    line in a checksums file of the same release (SHA256SUMS, checksums.txt, <file>.sha256). Only when
    they wrote none, GitHub's own digest of the release file: that one is made from the very file being
    downloaded, so it catches a broken download and nothing else. None when there is neither."""
    m = re.match(r"https://github\.com/([^/]+)/([^/]+)/releases/download/([^/]+)/([^/]+)$", url)
    if not m:
        return None
    owner, repo, tag, name = m.groups()
    rel = json.loads(get(f"https://api.github.com/repos/{owner}/{repo}/releases/tags/{tag}", "application/vnd.github+json"))
    assets = rel.get("assets", [])
    names = {a.get("name", "") for a in assets}
    for a in assets:
        n = a.get("name", "")
        if not re.search(r"(sha256|checksum)", n, re.I):
            continue
        own = n.startswith(name + ".")        # <file>.sha256: may hold the checksum alone
        if not own and any(o and o != n and n.startswith(o + ".") for o in names):
            continue                          # another file's own checksum
        for line in get(a["browser_download_url"]).decode(errors="replace").splitlines():
            f = line.split()
            if not f or not re.fullmatch(r"[0-9a-fA-F]{64}", f[0]):
                continue
            if (len(f) >= 2 and f[-1].lstrip("*").split("/")[-1] == name) or (own and len(f) == 1):
                return f[0].lower()
    for a in assets:
        if a.get("name") == name and re.fullmatch(r"sha256:[0-9a-f]{64}", a.get("digest") or ""):
            return a["digest"].split(":", 1)[1]
    return None


def sha256(url, codename="sid"):
    """The file's sha256; it must match the one published with its release (published_sha256)."""
    want = debian_dsc_sha256(url, codename)
    if want is None and debian_hosted(url):
        # fail closed: a Debian source at a URL the signed index cannot vouch for is never pinned
        # on the hash of the download itself
        raise ChecksumMismatch(f"{url}: not a deb.debian.org pool URL, cannot check it against sid's signed index")
    got = hashlib.sha256(get(url)).hexdigest()
    if want and want != got:
        raise ChecksumMismatch(f"{url}: sha256 {got}, but Debian's signed index lists {want}")
    want = want or published_sha256(url)
    if want and want != got:
        raise ChecksumMismatch(f"{url}: sha256 {got}, but its authors publish {want}")
    return got


def section_span(text, header):
    start = text.index(f"[{header}]")
    nxt = re.search(r"^\[", text[start + 1:], re.M)
    return start, (start + 1 + nxt.start()) if nxt else len(text)


def source_url(template, version):
    """A source URL of versions.toml for <version> (as tools/publish-sources.sh reads it)."""
    return template.replace("{v3}", ".".join(version.split(".")[:3])).replace("{v1}", version.split(".")[0]).replace("{v}", version)


def move_source_sha256(body, old, new):
    """The entry's source_sha256 for the new version: tools/publish-sources.sh publishes a source only
    when its download is the file pinned here."""
    import tomllib
    e = next(iter(next(iter(tomllib.loads(body).values())).values()))
    templates = e.get("source")
    if not isinstance(templates, list) or not templates:
        return body
    olds = {source_url(t, old) for t in templates}
    pins = {u: s for u, s in e.get("source_sha256", {}).items() if u not in olds}
    pins.update({source_url(t, new): sha256(source_url(t, new)) for t in templates})
    line = "source_sha256 = { " + ", ".join(f'"{u}" = "{s}"' for u, s in pins.items()) + " }\n"
    if re.search(r"^source_sha256 = .*\n", body, re.M):
        return re.sub(r"^source_sha256 = .*\n", lambda m: line, body, count=1, flags=re.M)
    return re.sub(r"^source = \[.*\]\n", lambda m: m.group(0) + line, body, count=1, flags=re.M)


def move_url_entry(text, header, old, new):
    """[pkg]/[mirror]/[files] entry: every URL with the old version gets the new one and its sha256,
    and so does each source (source_sha256)."""
    a, b = section_span(text, header)
    body = move_source_sha256(text[a:b], old, new)
    for url in re.findall(r'url = "([^"]+)"', body):
        if old not in url:
            continue
        nurl = url.replace(old, new)
        body = re.sub(r'(url = "' + re.escape(url) + r'"[,\s]*sha256 = ")[0-9a-f]{64}', lambda m: m.group(1) + sha256(nurl), body)
        body = body.replace(url, nurl)
    body = body.replace(f'version = "{old}"', f'version = "{new}"')
    return text[:a] + body + text[b:]


def move_deb_entry(text, header, url, new):
    pool, name = url.rsplit("/", 1)
    source = name.split("_")[0]
    nurl = f"{pool}/{source}_{new.split(':', 1)[-1]}.dsc"
    if not DEBIAN_POOL_DSC.match(nurl):
        raise ChecksumMismatch(f"{nurl}: not a deb.debian.org pool URL, cannot check it against sid's signed index")
    a, b = section_span(text, header)
    body = text[a:b].replace(url, nurl)
    suite = re.search(r'(?m)^suite = "([a-z]+)"$', body)
    pin = sha256(nurl, suite[1]) if suite else sha256(nurl)
    body = re.sub(r'(?m)^sha256 = "[0-9a-f]{64}"', f'sha256 = "{pin}"', body)
    return text[:a] + body + text[b:]


def bump_changelog(name, version, text):
    """packages/<name>/debian/changelog: a new top entry, so apt sees a newer package."""
    import email.utils
    f = f"packages/{name}/debian/changelog"
    if not os.path.exists(f):
        return
    old = open(f).read()
    pkg = old.split(" ", 1)[0]
    entry = (f"{pkg} ({version}) trixie; urgency=medium\n\n  * {text}\n\n"
             f" -- holypanda.dev <239265931+holypandadev@users.noreply.github.com>  {email.utils.formatdate(localtime=False)}\n\n")
    open(f, "w").write(entry + old)


def registry_digest(image="library/debian", tag="trixie"):
    """The digest Docker Hub serves for image:tag now (the multi-platform index)."""
    token = json.loads(get(f"https://auth.docker.io/token?service=registry.docker.io&scope=repository:{image}:pull"))["token"]
    req = urllib.request.Request(f"https://registry-1.docker.io/v2/{image}/manifests/{tag}", method="HEAD", headers={
        "Authorization": "Bearer " + token, "User-Agent": "roninos-watch",
        "Accept": "application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json"})
    with urllib.request.urlopen(req, timeout=120) as r:
        digest = r.headers["Docker-Content-Digest"]
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest or ""):
        raise ValueError(f"unexpected digest {digest!r}")
    return digest


def move_base_image(path="tools/base-image", current=None):
    """With the kernel (tools/watch/kernel.py). tools/base-image: the build containers' Debian, pinned by
    digest; moves to what Docker Hub serves now (Debian's point releases and security fixes in the
    image). The ISO's own packages come from apt, not from this image. Returns the line for out/watch.md, or None."""
    have = open(path).read().strip()
    name, old = have.split("@", 1)
    new = (current or registry_digest)()
    if new == old:
        return None
    open(path, "w").write(f"{name}@{new}\n")
    return f"Debian base image ({name}): {old[:19]} → {new[:19]}"


LATE_DAYS = 14           # CachyOS has a release of the series every week or so: silent for longer, it may not come back
NEW_SERIES_FROM = 3      # 7.4 is offered at 7.4.3: Nvidia's drivers and the first fixes need that long


def kernel_report(toml="kernel/kernel.toml"):
    """What the daily check cannot do for the kernel by itself (tools/watch/kernel.py moves it): lines for
    out/kernel-report.md. A release CachyOS lacks may be a security fix that is not coming through it; a
    series without more fixes, with no newer one that may come in yet, leaves RoninOS without them."""
    import tomllib
    k = tomllib.load(open(toml, "rb"))
    have = k["linux"]["version"]
    series = ".".join(have.split(".")[:2])

    def of(version):
        return ".".join(version.split(".")[:2])
    releases = json.loads(get("https://api.github.com/repos/CachyOS/linux/releases?per_page=100", "application/vnd.github+json"))
    dates = [(m.group(1), datetime.datetime.fromisoformat(r["published_at"].replace("Z", "+00:00"))) for r in releases
             if (m := re.fullmatch(r"cachyos-([0-9]+\.[0-9]+(?:\.[0-9]+)?)-[0-9]+", r["tag_name"]))]
    cachy = [v for v, _ in dates]
    if not cachy:
        raise ValueError("no CachyOS release it can read")
    org = [r for r in json.loads(get("https://www.kernel.org/releases.json"))["releases"] if re.fullmatch(r"[0-9]+\.[0-9]+(\.[0-9]+)?", r["version"])]
    if not org:
        raise ValueError("no kernel.org release it can read")
    lines = []
    # counted from CachyOS's last release, not kernel.org's: each new one there would start the wait again
    silent = max((d for v, d in dates if of(v) == series), default=None)
    late = silent is None or datetime.datetime.now(datetime.timezone.utc) - silent > datetime.timedelta(days=LATE_DAYS)
    reached = max([v for v in cachy if of(v) == series] + [have], key=vkey)
    in_series = [r for r in org if of(r["version"]) == series]
    for r in in_series:
        if newer(r["version"], reached) and late:
            lines.append(f"kernel: kernel.org has {r['version']}, and no patches for the {series} series have come out for more than {LATE_DAYS} days; it comes in by itself once they do (pinned: {have})")
    # a new series that is ready but cannot come in yet (tools/watch/kernel.py)
    waits = open("out/kernel-waits").read().splitlines() if os.path.exists("out/kernel-waits") else []
    lines += waits
    later = [v for v in cachy if newer(of(v), series) and int((v.split(".") + ["0"])[2]) >= NEW_SERIES_FROM]
    if (not in_series or all(r.get("iseol") for r in in_series)) and (waits or not later):
        lines.append(f"kernel: the {series} series gets no more fixes from kernel.org (pinned: {have})")
    return lines


def dsc_version(entry):
    return entry["dsc"].rsplit("/", 1)[1].split("_", 1)[1].removesuffix(".dsc")


def desktop_wants(part, data):
    """{entry: version} a part of the desktop moves to; empty: nothing yet."""
    if part in ("hyprland", "quickshell"):
        want = {}
        for header in DESKTOP[part]:
            name = header.split(".", 1)[1]
            have, new = dsc_version(data["deb"][name]), (sid_version(name) or "").split(":", 1)[-1]
            if new and new != have and newer(new, have):
                want[header] = new
        main = DESKTOP[part][0]
        if not want or (main in want and not ripe(dsc_version(data["deb"][part]), want[main])):
            return {}
        # the plugins load only in the Hyprland they are built for: both of one series, or neither moves
        after = [want.get(h, dsc_version(data["deb"][h.split(".", 1)[1]])) for h in DESKTOP[part]]
        return want if len({tuple(series(v)) for v in after}) == 1 else {}
    kind, name = DESKTOP[part][0].split(".", 1)
    e = data[kind][name]
    url = e.get("url") or e["fetch"][0]["url"]
    if url.startswith("https://download.gnome.org/"):
        want = gnome_latest(url)
        if not want or not newer(want, e["version"]) or not ripe(e["version"], want):
            return {}
        if why := held(DESKTOP[part][0], want):
            print(f"{part}: {want} not taken ({why})", file=sys.stderr)
            return {}
        return {DESKTOP[part][0]: want}
    if part != "dms":
        want = settled(e["version"], github_releases(url))
        return {DESKTOP[part][0]: want} if want else {}
    # the login screen has DMS's version, and both run in the runtime DMS's source names
    greeter = {v for v, _ in github_releases(data["files"]["dms-greeter"]["fetch"][0]["url"])}
    want = settled(e["version"], [(v, out) for v, out in github_releases(url) if v in greeter])
    if not want:
        return {}
    named = json.loads(get(f"https://api.github.com/repos/duxlabs-dev/dux-shell/contents/dux-qt-runtime?ref=v{want}", "application/vnd.github+json"))["sha"]
    tags = json.loads(get("https://api.github.com/repos/duxlabs-dev/dux-qt-runtime/tags?per_page=100", "application/vnd.github+json"))
    runtime = [t["name"].removeprefix("v") for t in tags if t["commit"]["sha"] == named]
    if not runtime:
        raise ValueError(f"DMS {want} names a dux-qt-runtime with no version ({named})")
    out = {"files.dms": want, "files.dms-greeter": want}
    if runtime[0] != data["pkg"]["dux-qt-runtime"]["version"]:
        out["pkg.dux-qt-runtime"] = runtime[0]
    return out


def raise_rev(text, header):
    """The entry's rev, one more: its Debian package is built again under a version of its own."""
    a, b = section_span(text, header)
    body, n = re.subn(r"^rev = ([0-9]+)$", lambda m: f"rev = {int(m.group(1)) + 1}", text[a:b], count=1, flags=re.M)
    if n != 1:
        raise ValueError(f"versions.toml: no rev in [{header}]")
    return text[:a] + body + text[b:]


def follow_hyprland(text, new, plugins_moved=False):
    """What is built for one exact Hyprland (its plugins, roninos-snap) is another build with a new one: with
    the version it had, apt would not see it and would hold Hyprland back on every PC."""
    if not plugins_moved:
        text = raise_rev(text, "deb.hyprland-plugins")
    f = "packages/roninos-snap/debian/control"
    control = open(f).read()
    release = plain(new).split(".")
    below = ".".join(release[:-1] + [str(int(release[-1]) + 1)])
    control, n = re.subn(r"hyprland-dev \(>= [^)]+\), hyprland-dev \(<< [^)]+\)",
                         f"hyprland-dev (>= {new}~roninos13+1), hyprland-dev (<< {below})", control)
    if n != 1:
        raise ValueError(f"{f} does not name the Hyprland it builds with")
    have = re.match(r"roninos-snap \(([0-9]+(?:\.[0-9]+)*)\)", open("packages/roninos-snap/debian/changelog").readline()).group(1).split(".")
    with open(f, "w") as out:
        out.write(control)
    bump_changelog("roninos-snap", ".".join(have[:-1] + [str(int(have[-1]) + 1)]), f"Built against Hyprland {new}: it depends on that exact build.")
    return text


def rebuild_hyprland(path="versions.toml"):
    """The same Hyprland with other libraries (tools/watch/update.sh): it, its plugins and roninos-snap again."""
    import tomllib
    text = open(path).read()
    new = dsc_version(tomllib.loads(text)["deb"]["hyprland"])
    text = follow_hyprland(raise_rev(text, "deb.hyprland"), new)
    with open(path, "w") as f:
        f.write(text)


def move_desktop(text, part, data):
    """Moves the part when it is due: (the new text, its lines for out/watch.md). All of it or nothing."""
    want, lines, later = desktop_wants(part, data), [], []
    for header, new in want.items():
        kind, name = header.split(".", 1)
        e = data[kind][name]
        if kind == "deb":
            old, text = dsc_version(e), move_deb_entry(text, header, e["dsc"], new)
        else:
            old, text = e["version"], move_url_entry(text, header, e["version"], new)
            later.append((name, old, new))
        lines.append(f"{name}: {old} → {new}")
    if "deb.hyprland" in want:
        text = follow_hyprland(text, want["deb.hyprland"], "deb.hyprland-plugins" in want)
    for name, old, new in later:
        log = f"packages/{name}/debian/changelog"
        ours = "+roninos1" if os.path.exists(log) and "+roninos" in open(log).readline() else ""
        bump_changelog(name, new + ours, f"{name} {new} (was {old}), built and tested by the daily check.")
        if name == "dux-qt-runtime":
            for p in ("dms", "dms-greeter"):
                f = f"packages/{p}/debian/control"
                t = open(f).read()
                if f"libdux-qt-runtime0 (>= {old})" not in t:
                    raise ValueError(f"{f} does not ask for libdux-qt-runtime0 (>= {old})")
                open(f, "w").write(t.replace(f"libdux-qt-runtime0 (>= {old})", f"libdux-qt-runtime0 (>= {new})"))
    return text, lines


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "versions.toml"
    import tomllib
    data = tomllib.load(open(path, "rb"))
    text = open(path).read()
    only = os.environ.get("WATCH_ONLY", "")
    moved, report, parts, skipped = [], [], [], []
    for header in sorted(MOVE):
        kind, name = header.split(".", 1)
        part = name.strip('"')
        if only and part != only:
            continue
        e = data.get(kind, {}).get(name.strip('"'))
        if e is None:
            continue
        try:
            if kind == "deb":
                have = dsc_version(e)
                suite = e.get("suite", "sid")
                want = (trixie_version if suite == "trixie" else sid_version)(e["dsc"].rsplit("/", 1)[1].split("_")[0])
                is_newer = want and want.split(":", 1)[-1] != have and newer(want.split(":", 1)[-1], have)
                line = f"{name.strip(chr(34))} (Debian {suite}): {have} → {want}"
                if is_newer:
                    text = move_deb_entry(text, header, e["dsc"], want)
            else:
                have = e["version"]
                url = e.get("url") or e["fetch"][0]["url"]
                if name == "roninos-go":     # a new series from its first fix release on: Go stops fixing the older ones
                    rel = [r["version"].removeprefix("go") for r in json.loads(get("https://go.dev/dl/?mode=json"))]
                    cands = [v for v in rel if re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", v) and ripe(have, v)]
                    want = max(cands, key=vkey) if cands else have
                else:
                    want = latest(url)
                is_newer = want and newer(want, have)
                line = f"{name}: {have} → {want}"
                if is_newer:
                    text = move_url_entry(text, header, have, want)
                    if kind in ("pkg", "files"):
                        bump_changelog(name, want, f"{name} {want} (was {have}), built and tested by the daily check.")
        except ChecksumMismatch as err:
            # never quietly: the file is not what its authors released
            print(f"{header}: NOT moved ({err})", file=sys.stderr)
            report.append(f"{name.strip(chr(34))}: {want} NOT moved, checksum mismatch: {err}")
            continue
        except (urllib.error.URLError, TimeoutError, ConnectionError, KeyError, ValueError, IndexError) as err:
            print(f"{header}: skipped ({err})", file=sys.stderr)
            skipped.append(header)
            continue
        if is_newer:
            moved.append(line)
            parts.append(part)
    for part in DESKTOP:
        if only and part != only:
            continue
        try:
            text, lines = move_desktop(text, part, data)
        except ChecksumMismatch as err:
            print(f"{part}: NOT moved ({err})", file=sys.stderr)
            report.append(f"{part}: NOT moved, checksum mismatch: {err}")
            continue
        except (urllib.error.URLError, TimeoutError, ConnectionError, KeyError, ValueError, IndexError, TypeError) as err:
            print(f"{part}: skipped ({err})", file=sys.stderr)
            skipped.append(part)
            continue
        if lines:
            moved += lines
            parts.append(part)
    open(path, "w").write(text)
    os.makedirs("out", exist_ok=True)
    if moved:
        with open("out/watch.md", "a") as f:
            f.writelines(f"- {line}\n" for line in moved)
    with open("out/watch-parts", "a") as f:
        f.writelines(f"{p}\n" for p in parts)
    with open("out/upstream-report.md", "w") as f:
        f.writelines(f"- {line}\n" for line in report)
    # what could not be looked at this time: the desktop issue is closed only when nothing was
    with open("out/upstream-skipped.txt", "w") as f:
        f.writelines(f"{h}\n" for h in skipped)
    if not only:
        # no file: it could not look, which is not "nothing newer" (the workflow leaves its issue alone)
        try:
            lines = kernel_report()
        except (OSError, KeyError, ValueError, IndexError, TypeError, AttributeError) as err:
            print(f"kernel: skipped ({err})", file=sys.stderr)
        else:
            with open("out/kernel-report.md", "w") as f:
                f.writelines(f"- {line}\n" for line in lines)
            for line in lines:
                print("to review:", line)
    for line in moved:
        print("moved:", line)
    for line in report:
        print("to review:", line)


if __name__ == "__main__":
    rebuild_hyprland() if sys.argv[1:] == ["rebuild-hyprland"] else main()
