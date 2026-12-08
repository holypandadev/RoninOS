#!/bin/bash
# Check that every font file in a tree may be redistributed.
#
#   tools/check-fonts.sh <tree>
#
# Each font file (ttf/otf/ttc/woff/woff2, any case) must appear in a FONTS-LICENCES.md table
# found in the tree (first column: path relative to the directory holding that file) with a
# licence from the allowlist, and its family must not match $FONT_DENYLIST.
# Exit 1 and list every offending file otherwise.
set -euo pipefail

[ $# -eq 1 ] && [ -d "$1" ] || { echo "usage: $0 <tree>" >&2; exit 64; }
tree=$1
command -v fc-scan >/dev/null || { echo "check-fonts: fc-scan not found (install fontconfig)" >&2; exit 2; }
allow='^(OFL-1\.1|Apache-2\.0|MIT|UFL-1\.0|CC0-1\.0|GPL-3\.0-with-font-exception)$'
deny=${FONT_DENYLIST:-'SF Pro|San Francisco|Ndot|Nagasaki|LED Dot-Matrix|Helvetica|Segoe'}

# file (absolute) -> licence, from every FONTS-LICENCES.md in the tree
declare -A licence
while IFS= read -r -d '' table; do
  base=$(dirname "$table")
  while IFS='|' read -r _ file _family lic _rest; do
    file=$(echo "$file" | xargs); lic=$(echo "$lic" | xargs)
    [[ -z $file || $file == File || $file == ---* ]] && continue
    licence["$base/$file"]=$lic
  done < "$table"
done < <(find "$tree" -name FONTS-LICENCES.md -print0)

bad=0
while IFS= read -r -d '' f; do
  family=$(fc-scan --format '%{family}\n' "$f" 2>/dev/null | head -n1)
  lic=${licence["$f"]:-}
  if [ -z "$lic" ]; then
    echo "NOT LISTED: $f ($family)"; bad=1
  elif ! [[ $lic =~ $allow ]]; then
    echo "NOT FREE: $f ($family, $lic)"; bad=1
  elif [[ $family =~ $deny ]]; then
    echo "DENIED FAMILY: $f ($family)"; bad=1
  fi
done < <(find "$tree" -type f \( -iname '*.ttf' -o -iname '*.otf' -o -iname '*.ttc' -o -iname '*.woff' -o -iname '*.woff2' \) -print0)
exit $bad
