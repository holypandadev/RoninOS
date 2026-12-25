#!/usr/bin/python3 -I
"""Puts CachyOS's changes on a kernel (tools/kernel/build.sh; tools/watch/kernel.py asks first whether they fit).

    kernel/changes.py <kernel.org's tree of CachyOS's release> <CachyOS's tree> <the tree to change> <its version>

The changes are the difference between the first two trees. kernel.org goes on with a series CachyOS no longer
tags, so the tree to change may be a newer release of it. Every hunk has to apply as it is (no fuzz), except:
  - one kernel.org took in since (it is there already: it can be undone) is left out, and said;
  - one that clashes and a person has looked at: kernel/resolved/<first release>-<name>/ has CachyOS's hunk
    (changes.patch) and what goes in its place (instead.patch). From that release on, in its series, and only
    while CachyOS's hunk is that very one.
Anything else is a clash: nothing is changed, it is printed, and the exit status is 3.
"""
import os, re, subprocess, sys

HUNK = re.compile(r"@@ -[0-9]+(?:,([0-9]+))? \+[0-9]+(?:,([0-9]+))? @@")
PATCH = ["patch", "-p1", "-F0", "--no-backup-if-mismatch"]


class Clash(Exception):
    pass


def split(text):
    """[(header, [hunk, ...])] of a diff: a file's lines before its first hunk, and its hunks."""
    out, lines, i = [], text.split(b"\n"), 0
    if lines[-1] == b"":
        lines.pop()
    head = []
    while i < len(lines):
        m = HUNK.match(lines[i].decode("latin-1"))
        if not m:
            if out and head == [] and lines[i].startswith(b"\\"):      # "\ No newline at end of file"
                out[-1][1][-1] += lines[i] + b"\n"
            else:
                head.append(lines[i])
            i += 1
            continue
        old, new = (1 if n is None else int(n) for n in m.groups())
        j = i + 1
        while old > 0 or new > 0:
            c = lines[j][:1]
            old -= c in (b" ", b"-", b"")
            new -= c in (b" ", b"+", b"")
            j += 1
        while j < len(lines) and lines[j].startswith(b"\\"):
            j += 1
        if head:
            out.append((b"\n".join(head) + b"\n", []))
            head = []
        out[-1][1].append(b"\n".join(lines[i:j]) + b"\n")
        i = j
    if head:
        out.append((b"\n".join(head) + b"\n", []))
    return out


def body(hunk):
    return hunk.split(b"\n", 1)[1]


def name(header):
    m = re.search(rb"^\+\+\+ [^/\s]+/([^\t\n]+)", header, re.M)
    return m.group(1).decode() if m else ""


def resolved(folder, version):
    """{(file, CachyOS's hunk without its place): (what goes instead, the folder's name)} for this version."""
    out, mine = {}, [int(x) for x in version.split(".")]
    for d in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
        since = [int(x) for x in d.split("-", 1)[0].split(".")]
        if mine[:2] != since[:2] or mine < since:
            continue
        ((was, (hunk,)),) = split(open(f"{folder}/{d}/changes.patch", "rb").read())
        ((now, (instead,)),) = split(open(f"{folder}/{d}/instead.patch", "rb").read())
        if name(was) != name(now) or not name(was):
            raise ValueError(f"{folder}/{d}: not two patches of one file")
        out[name(was), body(hunk)] = instead, d
    return out


def fits(tree, patch, *more):
    return subprocess.run([*PATCH, "--dry-run", *more], cwd=tree, input=patch, capture_output=True).returncode == 0


def make(base, changed, tree, version, folder):
    """(the patch to apply to the tree, what was done to it). Clash when a hunk does not fit."""
    a, b = os.path.abspath(base), os.path.abspath(changed)
    if os.path.dirname(a) != os.path.dirname(b):
        raise ValueError("the two trees have to be next to each other")
    r = subprocess.run(["diff", "-urN", "--no-dereference", os.path.basename(a), os.path.basename(b)], cwd=os.path.dirname(a), capture_output=True)
    if r.returncode not in (0, 1):
        raise ValueError(f"cannot compare the two trees: {r.stderr.decode()[-300:]}")
    known, said, files = resolved(folder, version), [], []
    for header, hunks in split(r.stdout):
        f = name(header)
        for i, h in enumerate(hunks):
            if h and (f, body(h)) in known:
                hunks[i], d = known[f, body(h)]
                said.append(f"{f}: a change goes in as kernel/resolved/{d} has it")
        files.append((header, hunks))
    whole = b"".join(h + b"".join(hs) for h, hs in files)
    if not whole or fits(tree, whole, "-N"):
        return whole, said
    out, clashes = [], []
    for header, hunks in files:
        one = header + b"".join(hunks)
        if not hunks or fits(tree, one, "-N"):
            out.append(one)
            continue
        keep, bad = [], []
        for h in hunks:
            if fits(tree, header + h, "-N"):
                keep.append(h)
            elif fits(tree, header + h, "-R", "-f"):
                said.append(f"{name(header)}: kernel.org has a change already: {h.splitlines()[0].decode('latin-1')}")
            else:
                bad.append(h)
        one = header + b"".join(keep)
        if not bad and keep and not fits(tree, one, "-N"):
            bad = keep
        if bad:
            clashes.append(f"--- {name(header)}\n" + b"".join(bad).decode("utf-8", "replace"))
        elif keep:
            out.append(one)
    if clashes:
        raise Clash("\n".join(clashes))
    return b"".join(out), said


def main():
    base, changed, tree, version = sys.argv[1:]
    try:
        patch, said = make(base, changed, tree, version, os.path.join(os.path.dirname(os.path.abspath(__file__)), "resolved"))
    except Clash as e:
        print(f"CachyOS's changes do not fit Linux {version}:\n{e}", file=sys.stderr)
        sys.exit(3)
    for line in said:
        print("kernel-changes:", line)
    if patch:
        subprocess.run([*PATCH, "-N", "-s"], cwd=tree, input=patch, check=True)


if __name__ == "__main__":
    main()
