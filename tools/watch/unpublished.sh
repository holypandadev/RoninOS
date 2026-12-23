#!/bin/bash
# Does main have packages that never reached people? A publish that fails after main moved (GitHub
# refusing an upload, say) left them waiting for the next new version of something, or for a person.
# The daily check asks this every time, and builds, tests and publishes main again when it is so
# (.github/workflows/watch.yml, the part "republish").
#
# Prints why, or nothing: the published batch is main's, main moved too little ago (its own publish may
# still be running), or it could not look. Run in a clone of main; the published batch names its commit
# (tools/publish-apt.sh). env: GITHUB_REPOSITORY; gh needs GH_TOKEN.
set -euo pipefail
WAIT=$((6 * 3600))
# what makes the packages: a change to anything else publishes nothing
MAKES=(packages versions.toml mirror kernel tools/kernel tools/base-image tools/build tools/build-package.sh tools/build-all.sh tools/mirror.sh tools/fetch-pinned)
[ $(( $(date +%s) - $(git show -s --format=%ct HEAD) )) -ge "$WAIT" ] || exit 0
notes=$(gh release view -R "$GITHUB_REPOSITORY" --json body -q .body) \
  || { echo "unpublished: could not read the published batch, tried again on the next check" >&2; exit 0; }
sha=$(grep -oE 'Packages of commit [0-9a-f]{40}' <<<"$notes" | head -n 1 | cut -d' ' -f4 || true)
[ -n "$sha" ] || { echo "the published batch does not say which commit it is of"; exit 0; }
[ "$sha" != "$(git rev-parse HEAD)" ] || exit 0
git cat-file -e "$sha^{commit}" 2>/dev/null || git fetch -q --depth=1 origin "$sha" \
  || { echo "unpublished: could not fetch $sha, tried again on the next check" >&2; exit 0; }
git diff --quiet "$sha" HEAD -- "${MAKES[@]}" || echo "the published batch is of ${sha:0:7}, and the packages changed since"
