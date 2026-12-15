#!/bin/bash
# Exit 0 when two package lists (url sha256 version per line) hold the same packages, in any order.
#   tools/watch/same-list.sh <old> <new>
set -euo pipefail
cmp -s <(grep -v '^#' "$1" | sort) <(grep -v '^#' "$2" | sort)
