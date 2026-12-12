#!/usr/bin/python3 -I
"""The daily check's look at what versions.toml pins by hand (.github/workflows/watch.yml).

    tools/watch/upstream.py [versions.toml]

Security fixes in these reach people only when their pin moves, so every day:
  - MOVE: a newer version is pinned (new URL and sha256 written into versions.toml), so the
    daily candidate builds and tests RoninOS with it; nothing reaches people unless every test
    passes. Apps and tools, and the sid rebuilds that are libraries.
  - REPORT: a newer version is only listed (out/upstream-report.md), for a person to try:
    the desktop itself (Hyprland, Quickshell, DMS), where a new version changes what people see.
Appends what moved to out/watch.md. Network errors skip an entry, never fail the check.
"""
import hashlib, json, os, re, sys, urllib.error, urllib.parse, urllib.request

MOVE = {"mirror.helium-bin", "mirror.peazip", "pkg.uv", "pkg.fnm", "files.zed", "pkg.roninos-go",
        'deb."lua5.5"', "deb.libinput", "deb.v4l2loopback", "deb.wayland-protocols"}
REPORT = {"deb.hyprland", "deb.hyprland-plugins", "deb.quickshell", "files.dms", "files.dms-greeter", "files.matugen"}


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


def sid_version(source):
    out = json.loads(get(f"https://api.ftp-master.debian.org/madison?package={urllib.parse.quote(source)}&s=unstable&f=json"))
    for table in out:
        for pkg in table.values():
            for suite in pkg.values():
                for version, info in suite.items():
                    if "source" in info.get("architectures", ["source"]) or info.get("source"):
                        return version
    return None


def sha256(url):
    return hashlib.sha256(get(url)).hexdigest()


def section_span(text, header):
    start = text.index(f"[{header}]")
    nxt = re.search(r"^\[", text[start + 1:], re.M)
    return start, (start + 1 + nxt.start()) if nxt else len(text)


def move_url_entry(text, header, old, new):
    """[pkg]/[mirror]/[files] entry: every URL with the old version gets the new one and its sha256."""
    a, b = section_span(text, header)
    body = text[a:b]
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
    a, b = section_span(text, header)
    body = text[a:b].replace(url, nurl)
    body = re.sub(r'sha256 = "[0-9a-f]{64}"', f'sha256 = "{sha256(nurl)}"', body)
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


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "versions.toml"
    import tomllib
    data = tomllib.load(open(path, "rb"))
    text = open(path).read()
    moved, report = [], []
    for header in sorted(MOVE | REPORT):
        kind, name = header.split(".", 1)
        e = data.get(kind, {}).get(name.strip('"'))
        if e is None:
            continue
        try:
            if kind == "deb":
                have = e["dsc"].rsplit("/", 1)[1].split("_", 1)[1].removesuffix(".dsc")
                want = sid_version(e["dsc"].rsplit("/", 1)[1].split("_")[0])
                is_newer = want and want.split(":", 1)[-1] != have and newer(want.split(":", 1)[-1], have)
                line = f"{name.strip(chr(34))} (Debian sid): {have} → {want}"
                if is_newer and header in MOVE:
                    text = move_deb_entry(text, header, e["dsc"], want)
            else:
                have = e["version"]
                url = e.get("url") or e["fetch"][0]["url"]
                if name == "roninos-go":     # Go: patch releases of the same minor only
                    minor = ".".join(have.split(".")[:2])
                    rel = json.loads(get("https://go.dev/dl/?mode=json"))
                    cands = [r["version"].removeprefix("go") for r in rel if r["version"].removeprefix("go").startswith(minor + ".")]
                    want = max(cands, key=vkey) if cands else have
                else:
                    want = github_latest(url)
                is_newer = want and newer(want, have)
                line = f"{name}: {have} → {want}"
                if is_newer and header in MOVE:
                    text = move_url_entry(text, header, have, want)
                    if kind in ("pkg", "files"):
                        bump_changelog(name, want, f"{name} {want} (was {have}), built and tested by the daily check.")
        except (urllib.error.URLError, TimeoutError, ConnectionError, KeyError, ValueError, IndexError) as err:
            print(f"{header}: skipped ({err})", file=sys.stderr)
            continue
        if is_newer:
            (moved if header in MOVE else report).append(line)
    open(path, "w").write(text)
    os.makedirs("out", exist_ok=True)
    if moved:
        with open("out/watch.md", "a") as f:
            f.writelines(f"- {line}\n" for line in moved)
    with open("out/upstream-report.md", "w") as f:
        f.writelines(f"- {line}\n" for line in report)
    for line in moved:
        print("moved:", line)
    for line in report:
        print("to review:", line)


if __name__ == "__main__":
    main()
