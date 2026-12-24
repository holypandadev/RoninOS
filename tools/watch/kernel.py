#!/usr/bin/python3 -I
"""The daily check's look at the RoninOS kernel (.github/workflows/watch.yml), by the rules the owner
approved on 21 Dec: a newer release is built, tested with its drivers and published with nobody's hand.

    tools/watch/kernel.py            writes the CachyOS tag to move to, if any, to out/kernel-next
    tools/watch/kernel.py move       moves kernel/ to it, for a candidate with the kernel alone

  - A release counts once CachyOS's newest tag for it is WAIT_DAYS old: another revision of the same
    release (-2, -3) starts the wait again.
  - The next series counts from its third release on (7.4.3): Nvidia's drivers and the first fixes need
    that long. Its config is Debian's of that series; until Debian has one, the series RoninOS has goes on.
  - Moving it checks kernel.org's and CachyOS's signatures against kernel/keys/ and pins every file by
    sha256 (tools/kernel/build.sh checks both again). The Debian image it is built in moves with it.
A kernel that does not build, whose drivers do not build with it, or that fails a test is not published:
people keep the one they have, and an issue says why (tools/watch/hold.sh).
"""
import datetime, email.utils, glob, hashlib, io, json, lzma, os, re, subprocess, sys, tarfile, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import upstream                                         # noqa: E402

WAIT_DAYS = 3
get = upstream.get
TAG = re.compile(r"cachyos-([0-9]+)\.([0-9]+)\.([0-9]+)-([0-9]+)")
SUITES = ("trixie-backports", "sid", "experimental")    # where Debian's config of a new series is looked for


def sha(data):
    return hashlib.sha256(data).hexdigest()


def parts(tag):
    m = TAG.fullmatch(tag)
    return tuple(int(x) for x in m.groups()) if m else None


def due(have, tag, tags, now):
    """The tag to move to, or None. tags: (name, when it was made); now: the time."""
    newest = {}                                         # release: its newest revision's tag, and when
    for name, made in tags:
        p = parts(name)
        if p and (p[:3] not in newest or p[3] > newest[p[:3]][0][3]):
            newest[p[:3]] = (p, name, made)
    mine = parts(tag)
    series = tuple(int(x) for x in have.split(".")[:2])
    ok = [(p, name) for p, name, made in newest.values()
          if p > mine and now - made >= datetime.timedelta(days=WAIT_DAYS)
          and (p[:2] == series or (p[:2] > series and p[2] >= upstream.NEW_SERIES_FROM))]
    return max(ok)[1] if ok else None


def choose(have, tag, tags, now):
    """(the tag to move to or None, what a person has to know or None). A new series waits for Debian's
    config of it; until then it is as if it were not there, and the series RoninOS has goes on."""
    best, why = due(have, tag, tags, now), None
    series = tuple(int(x) for x in have.split(".")[:2])
    while best and parts(best)[:2] > series:
        new = parts(best)[:2]
        if debian_config(".".join(map(str, new))):
            break
        why = why or (f"kernel: {best.removeprefix('cachyos-')} is ready to come in, but Debian has no config of the {new[0]}.{new[1]} series yet: "
                      f"the {series[0]}.{series[1]} series goes on (pinned: {have})")
        tags = [(name, made) for name, made in tags if not (parts(name) and parts(name)[:2] == new)]
        best = due(have, tag, tags, now)
    return best, why if best is None or parts(best)[:2] == series else None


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
    a = text.index(f"[{section}]")
    b = text.find("\n[", a + 1)
    b = len(text) if b < 0 else b
    body, n = re.subn(rf"^{key} = .*$", lambda m: f"{key} = {value}", text[a:b], count=1, flags=re.M)
    if n != 1:
        raise ValueError(f"kernel.toml: no {key} in [{section}]")
    return text[:a] + body + text[b:]


def move(tag):
    """Moves the pins to <tag>. Everything is downloaded and checked first: a failure changes nothing."""
    import tomllib
    p = parts(tag)
    version, series = ".".join(map(str, p[:3])), f"{p[0]}.{p[1]}"
    text = open("kernel/kernel.toml").read()
    old = tomllib.loads(text)
    org = f"https://cdn.kernel.org/pub/linux/kernel/v{p[0]}.x/linux-{version}"
    cachy = f"https://github.com/CachyOS/linux/releases/download/{tag}/{tag}.tar.gz"
    linux, linux_sign = get(org + ".tar.xz"), get(org + ".tar.sign")
    changes, changes_sign = get(cachy), get(cachy + ".asc")
    tar = lzma.decompress(linux)
    signed(tar, linux_sign, "kernel", f"linux-{version}")
    signed(changes, changes_sign, "cachyos", tag)
    # the release's own date: git archive gives every file its last commit's
    with tarfile.open(fileobj=io.BytesIO(tar)) as t:
        date = email.utils.formatdate(t.next().mtime).replace("-0000", "+0000")
    for section, key, value in (("linux", "version", f'"{version}"'), ("linux", "url", f'"{org}.tar.xz"'),
                                ("linux", "sha256", f'"{sha(linux)}"'), ("linux", "date", f'"{date}"'),
                                ("cachyos", "tag", f'"{tag}"'), ("cachyos", "url", f'"{cachy}"'),
                                ("cachyos", "sha256", f'"{sha(changes)}"')):
        text = put(text, section, key, value)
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
    new = {f"kernel/signatures/linux-{version}.tar.sign": linux_sign, f"kernel/signatures/{tag}.tar.gz.asc": changes_sign}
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
    return [f'kernel: {old["cachyos"]["tag"].removeprefix("cachyos-")} → {tag.removeprefix("cachyos-")}'] + ([image] if image else [])


def main():
    import tomllib
    k = tomllib.load(open("kernel/kernel.toml", "rb"))
    os.makedirs("out", exist_ok=True)
    tag, why = choose(k["linux"]["version"], k["cachyos"]["tag"], cachyos_tags(), datetime.datetime.now(datetime.timezone.utc))
    if why:                                             # upstream.py's kernel_report() says it, on its issue
        with open("out/kernel-waits", "w") as f:
            f.write(why + "\n")
    if tag and sys.argv[1:] == ["move"]:
        lines = move(tag)
        with open("out/watch.md", "a") as f:
            f.writelines(f"- {line}\n" for line in lines)
        with open("out/watch-parts", "a") as f:
            f.write("kernel\n")
    elif tag:
        with open("out/kernel-next", "w") as f:
            f.write(tag + "\n")
    print("kernel:", f"{k['cachyos']['tag']} → {tag}" if tag else "nothing to move to yet")


if __name__ == "__main__":
    main()
