#!/usr/bin/env bats
# docs/third-party-binaries.md: the rules for programs shipped as someone else built them.

setup() { tmp=$(mktemp -d); }
teardown() { rm -rf "$tmp"; }

@test "every pinned file comes over https with its sha256, and every pin is on the page" {
  run tools/check-third-party.py versions.toml docs/third-party-binaries.md
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "a new pin that the page does not name fails the check" {
  cp versions.toml "$tmp/v.toml"
  printf '\n[mirror.newthing]\nversion = "1"\nurl = "https://example.org/newthing.deb"\nsha256 = "%064d"\n' 0 >> "$tmp/v.toml"
  run tools/check-third-party.py "$tmp/v.toml" docs/third-party-binaries.md
  [ "$status" -eq 1 ]
  [[ $output == *"mirror.newthing: not on"* ]]
}

@test "a pin without its sha256, or over plain http, fails the check" {
  cp versions.toml "$tmp/v.toml"
  printf '\n[pkg.uv2]\nversion = "1"\nurl = "http://example.org/x.tar.gz"\n' >> "$tmp/v.toml"
  sed 's/`pkg.uv`/`pkg.uv` `pkg.uv2`/' docs/third-party-binaries.md > "$tmp/page.md"
  run tools/check-third-party.py "$tmp/v.toml" "$tmp/page.md"
  [ "$status" -eq 1 ]
  [[ $output == *"pkg.uv2: not over https"* && $output == *"pkg.uv2: no sha256"* ]]
}
