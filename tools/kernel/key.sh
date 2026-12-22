#!/bin/bash
# The RoninOS kernel's key: the sha256 of everything that makes its packages (kernel/, tools/kernel/build.sh
# and the Debian image the build starts from). The same key means the same files (tools/kernel/build.sh is
# reproducible), so a kernel already built and published under it is used instead of building it again.
# Not in it: the scripts that only take the kernel, compare it or name it, tools/build/ and the other
# packages, so a change to those never rebuilds it.
set -euo pipefail
cd "$(dirname "$0")/../.."
{ echo "roninos-kernel 1"; git ls-files -s kernel tools/kernel/build.sh tools/base-image; } | sha256sum | cut -c1-64
