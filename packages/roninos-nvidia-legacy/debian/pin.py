#!/usr/bin/env python3
"""Print the apt pin that keeps the branch's packages at its version: every package of the mirror list
("url sha256 version") by name (the i386 ones as name:i386). Names, not a regular expression: a pattern
at priority 1001 made every apt run about 28 s slower."""
import sys

names = []
for line in open(sys.argv[1]):
    if not line.strip() or line.startswith("#"):
        continue
    url, _sha, version = line.split()
    name, _v, arch = url.rsplit("/", 1)[1].removesuffix(".deb").split("_")
    n = name + (":i386" if arch == "i386" else "")
    if n not in names:
        names.append(n)
print("# RoninOS: Nvidia's 580 driver branch, the last for Maxwell, Pascal and Volta cards. The RoninOS\n"
      "# repository also carries newer branches under the same package names; this keeps apt on 580.\n"
      "Package: " + " ".join(names) + "\nPin: version 580.*\nPin-Priority: 1001")
