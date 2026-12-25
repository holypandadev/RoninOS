#!/usr/bin/python3 -I
"""The daily check's look at the RoninOS kernel (.github/workflows/watch.yml), by the rules the owner
approved on 21 Dec: a newer release is built, tested with its drivers and published with nobody's hand.

    tools/watch/kernel.py            writes the parts to try, if any, to out/kernel-next: kernel-series, kernel
    WATCH_ONLY=<part> tools/watch/kernel.py move       moves kernel/ to it, for a candidate with the kernel alone

  - A release of kernel.org's counts once it is WAIT_DAYS old. CachyOS's changes go on it: those of its tag
    for that release, once its newest one is WAIT_DAYS old too (another revision, -2, -3, starts the wait
    again); when it has none, those of the newest tag of the series, which RoninOS goes on carrying
    (kernel/changes.py). A tag that comes later is a new revision of the same release. Never an older release.
  - Changes that do not fit a release leave it out, and an issue shows what clashes.
  - The next series counts from its first stable release on (7.4.1; owner, 25 Dec), with CachyOS's tag for it.
    Its config is Debian's of that series; until Debian has one, the series RoninOS has goes on. It is a
    candidate of its own (the part kernel-series), before the one of RoninOS's series (kernel): while the new
    series fails a test, the fixes of the one RoninOS has come in all the same.
  - Moving it checks kernel.org's and CachyOS's signatures against kernel/keys/ and pins every file by
    sha256 (tools/kernel/build.sh checks both again). The Debian image it is built in moves with it.
A kernel that does not build, whose drivers do not build with it, or that fails a test is not published:
people keep the one they have, and an issue says why (tools/watch/hold.sh).
"""
import datetime, email.utils, glob, hashlib, io, json, lzma, os, re, subprocess, sys, tarfile, tempfile, urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import upstream                                         # noqa: E402

WAIT_DAYS = 3
LATE_DAYS = 14           # a release of the series that still has not come in by then is said on the kernel's issue
ORG = "https://cdn.kernel.org/pub/linux/kernel"
get = upstream.get
PARTS = ("kernel-series", "kernel")                      # as tools/watch/next-part.sh tries them
TAG = re.compile(r"cachyos-([0-9]+)\.([0-9]+)\.([0-9]+)-([0-9]+)")
SUITES = ("trixie-backports", "sid", "experimental")    # where Debian's config of a new series is looked for


def sha(data):
    return hashlib.sha256(data).hexdigest()


def parts(tag):
    m = TAG.fullmatch(tag)
    return tuple(int(x) for x in m.groups()) if m else None


def numbers(version):
    return tuple(int(x) for x in version.split("."))


def due(have, tag, tags, now, org=None):
    """What to move to, newest first: [(version, tag)]. tags: (name, when it was made); org: {release of the
    series kernel.org has: when it came out}; now: the time."""
    old = datetime.timedelta(days=WAIT_DAYS)
    newest = {}                                         # release: its newest revision's tag, and when
    for name, made in tags:
        p = parts(name)
        if p and (p[:3] not in newest or p[3] > newest[p[:3]][0][3]):
            newest[p[:3]] = (p, name, made)
    org = {numbers(v): made for v, made in (org or {}).items()}
    here, mine = numbers(have), parts(tag)
    org.setdefault(here, now)                           # a newer tag of the series counts for RoninOS's own release too
    ready = {v: (p, name) for v, (p, name, made) in newest.items() if now - made >= old}
    out = []
    for v in set(newest) | set(org):
        if v[:2] == here[:2] and v >= here:
            if v in newest:                             # its own tag, however new, is waited for
                take = ready.get(v)
            elif v == here or now - org[v] >= old:
                take = max([t for w, t in ready.items() if w[:2] == here[:2] and w < v] + [(mine, tag)])
            else:
                take = None
            if take and (take[0] < mine or (v, take[0]) == (here, mine)):
                take = None
        elif v[:2] > here[:2] and v[2] >= upstream.NEW_SERIES_FROM:
            take = ready.get(v)
        else:
            take = None
        if take:
            out.append((v, take[1]))
    return [(".".join(map(str, v)), name) for v, name in sorted(out, reverse=True)]


def choose(have, tag, tags, now, org=None, clash=lambda version, tag: None, part=None):
    """((version, tag) to move to or None, [what a person has to know]). part: kernel-series for a newer series
    alone, kernel for RoninOS's alone. A new series waits for Debian's config
    of it, and a release CachyOS's changes do not fit is left out: the next newest is taken instead."""
    why, no_config = [], []
    here = numbers(have)[:2]
    for version, name in due(have, tag, tags, now, org):
        new = numbers(version)[:2]
        if part and (new > here) != (part == "kernel-series"):
            continue
        if new > here:
            if new in no_config:
                continue
            if debian_config(".".join(map(str, new))):
                return (version, name), []
            no_config.append(new)
            why = why or [f"kernel: {name.removeprefix('cachyos-')} is ready to come in, but Debian has no config of the {new[0]}.{new[1]} series yet: "
                          f"the {here[0]}.{here[1]} series goes on (pinned: {have})"]
            continue
        what = clash(version, name) if parts(name)[:3] != numbers(version) else None
        if not what:
            return (version, name), why
        why.append(f"kernel: Linux {version} does not come in: some of the performance changes RoninOS adds do not fit it. Whoever looks at them puts what "
                   f"goes instead in kernel/resolved/ (kernel/changes.py says how); until then people keep {have}, or the newest release they fit."
                   f"\n\n```diff\n{what.rstrip()}\n```")
    return None, why


def org_releases(have):
    """{release of RoninOS's series newer than its own: when it came out}, from kernel.org's list of files (its
    releases.json has the newest alone). The date is the release's own, inside its archive; move() checks both
    against the signature."""
    major, series = have.split(".")[0], have.rsplit(".", 1)[0]
    names = re.findall(r"^[0-9a-f]{64}  linux-(" + re.escape(series) + r"\.[0-9]+)\.tar\.xz$", get(f"{ORG}/v{major}.x/sha256sums.asc").decode(), re.M)
    if have not in names:
        raise ValueError(f"kernel.org's list of files has no Linux {have}")
    return {v: came_out(began(f"{ORG}/v{major}.x/linux-{v}.tar.xz")) for v in names if numbers(v) > numbers(have)}


def began(url):
    """The beginning of an .xz file, unpacked."""
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "roninos-watch"}), timeout=120) as r:
        return lzma.LZMADecompressor().decompress(r.read(1 << 20), 1 << 20)


def came_out(tar):
    """When a release was made: git archive gives every file its last commit's date."""
    with tarfile.open(fileobj=io.BytesIO(tar)) as t:
        return datetime.datetime.fromtimestamp(t.next().mtime, datetime.timezone.utc)


KEPT = {}


def once(url):
    if url not in KEPT:
        KEPT[url] = get(url)
    return KEPT[url]


def linux(version):
    """(the archive, its signature, unpacked), checked against kernel.org's keys."""
    org = f"{ORG}/v{version.split('.')[0]}.x/linux-{version}"
    data, sign = once(org + ".tar.xz"), once(org + ".tar.sign")
    tar = lzma.decompress(data)
    signed(tar, sign, "kernel", f"linux-{version}")
    return data, sign, tar


def cachyos(tag):
    """(its address, the archive, its signature), checked against CachyOS's keys."""
    url = f"https://github.com/CachyOS/linux/releases/download/{tag}/{tag}.tar.gz"
    data, sign = once(url), once(url + ".asc")
    signed(data, sign, "cachyos", tag)
    return url, data, sign


def members(tar, want=None):
    """{path without its first folder: the file's bytes, or where a link goes}; want: only these."""
    out = {}
    with tarfile.open(fileobj=io.BytesIO(tar), mode="r:*") as t:
        for m in t:
            path = m.name.partition("/")[2]
            if path and not m.isdir() and (want is None or path in want):
                out[path] = m.linkname if m.issym() else t.extractfile(m).read()
    return out


def clashes(version, tag):
    """What of the tag's changes does not fit the release, or None: kernel/changes.py, on the files they touch."""
    sys.path.insert(0, os.path.abspath("kernel"))
    import changes
    base = members(linux(".".join(map(str, parts(tag)[:3])))[2])
    theirs = members(cachyos(tag)[1])
    touched = {p for p in base.keys() | theirs.keys() if base.get(p) != theirs.get(p)}
    target = members(linux(version)[2], touched)
    with tempfile.TemporaryDirectory(dir="out") as d:
        for where, files in (("base", base), ("cachy", theirs), ("new", target)):
            os.mkdir(f"{d}/{where}")
            for p in touched & files.keys():
                if ".." in p.split("/"):
                    raise ValueError(f"a file named {p} in the kernel's sources")
                to = os.path.join(d, where, p)
                os.makedirs(os.path.dirname(to), exist_ok=True)
                if isinstance(files[p], str):
                    os.symlink(files[p], to)
                else:
                    with open(to, "wb") as f:
                        f.write(files[p])
        try:
            changes.make(f"{d}/base", f"{d}/cachy", f"{d}/new", version, "kernel/resolved")
        except changes.Clash as e:
            return str(e)


def cachyos_tags():
    rel = json.loads(get("https://api.github.com/repos/CachyOS/linux/releases?per_page=100", "application/vnd.github+json"))
    tags = [(r["tag_name"], datetime.datetime.fromisoformat(r["published_at"].replace("Z", "+00:00"))) for r in rel if not r.get("draft")]
    if not any(parts(t) for t, _ in tags):
        raise ValueError("no CachyOS release it can read")
    return tags


def signed(data, signature, keys, what):
    """The file's signature is a good one by one of kernel/keys/<keys>-*.asc."""
    with tempfile.TemporaryDirectory() as d:
        os.chmod(d, 0o700)
        ring, sig = os.path.join(d, "ring.gpg"), os.path.join(d, "sig")
        armored = b"\n".join(open(f, "rb").read() for f in sorted(glob.glob(f"kernel/keys/{keys}-*.asc")))
        with open(ring, "wb") as f:
            subprocess.run(["gpg", "--homedir", d, "--batch", "--dearmor"], input=armored, stdout=f, check=True)
        with open(sig, "wb") as f:
            f.write(signature)
        r = subprocess.run(["gpgv", "--homedir", d, "--keyring", ring, sig, "-"], input=data, capture_output=True)
    if r.returncode != 0:
        raise upstream.ChecksumMismatch(f"{what}: its signature is not a good one by a key of kernel/keys/")


def debian_config(series):
    """Debian's newest config of the series: (url, kernel name, sha256) of its package, from the signed
    index of the first suite that has it. None: Debian has no kernel of that series yet."""
    base = "https://deb.debian.org/debian"
    for suite in SUITES:
        where = f"{base}/dists/{suite}/InRelease"
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "InRelease"), "wb") as f:
                f.write(get(where))
            out = os.path.join(d, "Release")
            upstream.verify_debian_signature(os.path.join(d, "InRelease"), out, d, where)
            release = open(out, encoding="utf-8", errors="replace").read()
        until = email.utils.parsedate_to_datetime(upstream.release_fields(release)["Valid-Until"])
        if until <= datetime.datetime.now(datetime.timezone.utc):
            raise upstream.ChecksumMismatch(f"{where}: valid only until {until}")
        name = "main/binary-amd64/Packages.xz"
        want = re.search(r"^ ([0-9a-f]{64}) +[0-9]+ " + re.escape(name) + "$", release, re.M)
        xz = get(f"{base}/dists/{suite}/{name}")
        if not want or sha(xz) != want.group(1):
            raise upstream.ChecksumMismatch(f"{base}/dists/{suite}/{name}: not the file its signed index names")
        found = []
        for entry in lzma.decompress(xz).decode("utf-8", errors="replace").split("\n\n"):
            m = re.search(r"^Package: linux-base-(" + re.escape(series) + r"(?:\.[0-9]+)?(?:\+deb[0-9]+)?-amd64)$", entry, re.M)
            if not m:
                continue
            f = dict(line.split(": ", 1) for line in entry.splitlines() if ": " in line and line[0] != " ")
            release_of = [int(x) for x in re.findall(r"[0-9]+", m.group(1).split("+")[0].removesuffix("-amd64"))]
            found.append((release_of, f["Filename"], m.group(1), f["SHA256"]))
        if found:
            _, path, kernel, digest = max(found)
            return f"http://deb.debian.org/debian/{path}".replace("+", "%2b").replace("~", "%7e"), kernel, digest
    return None


def put(text, section, key, value):
    """kernel.toml's <key> of [section], with its comments and the rest as they are."""
    a = re.search(rf"^\[{section}\]$", text, re.M).start()
    b = text.find("\n[", a + 1)
    b = len(text) if b < 0 else b
    body, n = re.subn(rf"^{key} = .*$", lambda m: f"{key} = {value}", text[a:b], count=1, flags=re.M)
    if n != 1:
        raise ValueError(f"kernel.toml: no {key} in [{section}]")
    return text[:a] + body + text[b:]


def move(version, tag):
    """Moves the pins to Linux <version> with the changes of <tag>. Everything is downloaded and checked first:
    a failure changes nothing."""
    import tomllib
    p = numbers(version)
    series = f"{p[0]}.{p[1]}"
    text = open("kernel/kernel.toml").read()
    old = tomllib.loads(text)
    if p < numbers(old["linux"]["version"]):
        raise ValueError(f"Linux {version} is older than RoninOS's")
    base = ".".join(map(str, parts(tag)[:3]))           # the release the tag was made on
    data, sign, tar = linux(version)
    made = came_out(tar)
    if base != version and datetime.datetime.now(datetime.timezone.utc) - made < datetime.timedelta(days=WAIT_DAYS):
        raise ValueError(f"Linux {version} came out on {made}: it is not {WAIT_DAYS} days old")
    url, changes, changes_sign = cachyos(tag)
    under, under_sign, _ = linux(base)
    org = f"{ORG}/v{p[0]}.x/linux-"
    for section, key, value in (("linux", "version", version), ("linux", "url", f"{org}{version}.tar.xz"),
                                ("linux", "sha256", sha(data)), ("linux", "date", email.utils.format_datetime(made)),
                                ("cachyos", "tag", tag), ("cachyos", "url", url), ("cachyos", "sha256", sha(changes)),
                                ("base", "version", base), ("base", "url", f"{org}{base}.tar.xz"), ("base", "sha256", sha(under))):
        text = put(text, section, key, f'"{value}"')
    # another revision of the release RoninOS has is another build of it: it installs beside the one that works
    revision = old["package"]["revision"] + 1 if version == old["linux"]["version"] else 1
    text = put(text, "package", "revision", str(revision))
    if series != ".".join(old["linux"]["version"].split(".")[:2]):
        config = debian_config(series)
        if config is None:
            raise ValueError(f"Debian has no kernel {series} yet: a new series needs its config")
        url, name, digest = config
        text = put(text, "config", "url", f'"{url}"')
        text = put(text, "config", "sha256", f'"{digest}"')
        text = put(text, "config", "path", f'"usr/lib/modules/{name}/config"')
    control = open("packages/linux-roninos/debian/control").read()
    was = f'{old["linux"]["version"]}.{old["package"]["revision"]}-roninos (= {old["linux"]["version"]}-{old["package"]["revision"]})'
    if control.count(was) != 2:
        raise ValueError("packages/linux-roninos/debian/control does not name the kernel of kernel.toml")

    with open("kernel/kernel.toml", "w") as f:
        f.write(text)
    with open("packages/linux-roninos/debian/control", "w") as f:
        f.write(control.replace(was, f"{version}.{revision}-roninos (= {version}-{revision})"))
    for f in os.listdir("kernel/signatures"):
        os.remove("kernel/signatures/" + f)
    new = {f"kernel/signatures/linux-{version}.tar.sign": sign, f"kernel/signatures/linux-{base}.tar.sign": under_sign,
           f"kernel/signatures/{tag}.tar.gz.asc": changes_sign}
    for path, data in new.items():
        with open(path, "wb") as f:
            f.write(data)
    # the candidate is committed with git commit -a, which leaves out files git does not know
    subprocess.run(["git", "add", "-N", "--", *new], check=True)
    upstream.bump_changelog("linux-roninos", f"{version}-{revision}", f"Linux {version} with CachyOS's changes ({tag}), built and tested by the daily check.")
    # the drivers are built for the kernel people have until now too; without it their PCs build them (DKMS)
    if subprocess.run(["tools/kernel/previous.sh"]).returncode:
        print("the kernel before this one, for the drivers, stays as it was pinned", file=sys.stderr)
    try:
        image = upstream.move_base_image()
    except (OSError, ValueError, KeyError) as err:
        print(f"the Debian image stays as it is ({err})", file=sys.stderr)
        image = None
    return [f'kernel: {old["linux"]["version"]}-{old["package"]["revision"]} → {version}-{revision}, with the changes made for {tag.removeprefix("cachyos-")}'] + ([image] if image else [])


def main():
    import tomllib
    k = tomllib.load(open("kernel/kernel.toml", "rb"))
    os.makedirs("out", exist_ok=True)
    have, tag = k["linux"]["version"], k["cachyos"]["tag"]
    now, org = datetime.datetime.now(datetime.timezone.utc), org_releases(have)
    tags, found, why = cachyos_tags(), {}, []
    moving = sys.argv[1:] == ["move"]
    for part in [os.environ["WATCH_ONLY"]] if moving else PARTS:
        to, more = choose(have, tag, tags, now, org, clashes, part)
        why += more
        if to:
            found[part] = to
    first = min(org, key=numbers, default=None)         # the first release RoninOS lacks
    if first and not why and now - org[first] > datetime.timedelta(days=LATE_DAYS):
        why = [f"kernel: Linux {first} came out more than {LATE_DAYS} days ago and has not come in; the issue \"Update held back\" may say why (pinned: {have})"]
    if why:                                             # upstream.py's kernel_report() says it, on its issue
        with open("out/kernel-waits", "w") as f:
            f.writelines(line + "\n" for line in why)
    if found and moving:
        ((part, to),) = found.items()
        lines = move(*to)
        with open("out/watch.md", "a") as f:
            f.writelines(f"- {line}\n" for line in lines)
        with open("out/watch-parts", "a") as f:
            f.write(part + "\n")
    elif found:
        with open("out/kernel-next", "w") as f:
            f.write(" ".join(found) + "\n")
    print("kernel:", "; ".join(f"{have} ({tag}) → {to[0]} ({to[1]}), {part}" for part, to in found.items()) or "nothing to move to yet")


if __name__ == "__main__":
    main()
