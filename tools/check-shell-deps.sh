#!/bin/bash
# Check that every runtime dependency RoninDE declares resolves to something RoninOS can install.
#
#   tools/check-shell-deps.sh [--list|--depends] <roninde-tree>
#
# Names come from the depends=() arrays in <tree>/sdata/dist-arch/*/PKGBUILD (Arch names).
# Each is mapped through $NAME_MAP (default packages/roninde-deps/name-map.tsv), one line per name:
#   <arch-name> TAB <debian-name>[, <debian-name>...]   each needs an install candidate (trixie + backports)
#   <arch-name> TAB ours:<dir>                          built by RoninOS from packages/<dir>
#   <arch-name> TAB drop:<reason>                       not needed on RoninOS, and why
# --list     print the Arch names and stop
# --depends  on success, print the dependency list for roninde-deps (Debian names and ours: packages)
# Exit 1 listing every name that does not resolve. Paths must be inside the repository.
# Outside the build container it re-runs itself inside it (apt-cache sees trixie + backports there).
set -euo pipefail

flag=
case ${1:-} in --list|--depends) flag=$1; shift ;; esac
[ $# -eq 1 ] || { echo "usage: $0 [--list|--depends] <roninde-tree>" >&2; exit 64; }
tree=${1%/}
map=${NAME_MAP:-packages/roninde-deps/name-map.tsv}

names() {
  python3 - "$tree" <<'PY'
import glob, re, sys
names = set()
for f in glob.glob(sys.argv[1] + "/sdata/dist-arch/*/PKGBUILD"):
    text = open(f, encoding="utf-8").read()
    for m in re.finditer(r"^depends=\((.*?)^\s*\)", text, re.S | re.M):
        for line in m.group(1).splitlines():
            for tok in line.split("#", 1)[0].split():
                tok = re.split(r"[<>=]", tok.strip("'\""), maxsplit=1)[0]
                if tok and not tok.startswith("illogical-impulse-"):
                    names.add(tok)
print("\n".join(sorted(names)))
PY
}

if [ "$flag" = --list ]; then names; exit 0; fi

if [ ! -e /.roninos-build ]; then
  args=(); [ -n "$flag" ] && args+=("$flag")
  exec "$(dirname "$0")/build/run.sh" env NAME_MAP="$map" tools/check-shell-deps.sh "${args[@]}" "$tree"
fi

[ -r "$map" ] || { echo "check-shell-deps: no name map at $map" >&2; exit 1; }
# Fresh package lists once per container.
compgen -G "/var/lib/apt/lists/*_Packages*" >/dev/null || apt-get update -qq >/dev/null

declare -A target=()
while IFS=$'\t' read -r arch deb; do
  [[ -z $arch || $arch == \#* ]] && continue
  target[$arch]=$deb
done < "$map"

bad=() deps=()
while read -r n; do
  [ -n "$n" ] || continue
  t=${target[$n]-}
  if [ -z "${target[$n]+x}" ]; then bad+=("$n: not in the name map"); continue; fi
  case $t in
    drop:*) [ -n "${t#drop:}" ] || bad+=("$n: drop needs a reason") ;;
    ours:*) d=${t#ours:}
            if [ -d "packages/$d/debian" ]; then deps+=("$d"); else bad+=("$n: packages/$d does not exist"); fi ;;
    *) IFS=, read -ra list <<< "$t"
       for p in "${list[@]}"; do
         p=${p// /}
         c=$(apt-cache policy "$p" 2>/dev/null | awk '/Candidate:/ {print $2}')
         if [ -z "$c" ] || [ "$c" = "(none)" ]; then bad+=("$n: $p has no candidate"); else deps+=("$p"); fi
       done ;;
  esac
done < <(names)

if [ ${#bad[@]} -gt 0 ]; then
  printf '%s\n' "${bad[@]}"
  echo "check-shell-deps: ${#bad[@]} unresolved" >&2
  exit 1
fi
if [ "$flag" = --depends ]; then
  printf '%s\n' "${deps[@]}" | sort -u | paste -sd, | sed 's/,/, /g'
fi
