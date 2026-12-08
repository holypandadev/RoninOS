#!/usr/bin/env bats
# The pre-commit hook must block personal data and secrets before they reach a public repo.

setup() {
  T=$(mktemp -d)
  git -C "$T" init -q
  git -C "$T" config user.email t@example.org; git -C "$T" config user.name t
  cp .gitleaks.toml "$T/"
}
teardown() { rm -rf "$T"; }

hook() { (cd "$T" && GITLEAKS_CONFIG_DIR=/src /src/tools/hooks/pre-commit); }
stage() { printf '%s\n' "$2" > "$T/$1"; git -C "$T" add "$1"; }

@test "blocks an absolute home path" {
  stage notes.txt "see /ho""me/alice/Projects/x"
  run hook; [ "$status" -ne 0 ]
}
@test "blocks a personal address on the project domain" {
  stage a.txt "mail me at someone@holy""panda.dev"
  run hook; [ "$status" -ne 0 ]
}
@test "allows the noreply commit address" {
  stage a.txt "239265931+holypandadev@users.noreply.github.com"
  run hook; [ "$status" -eq 0 ]
}
@test "blocks an armored private key" {
  stage k.asc "-----BEGIN PGP PRIVATE ""KEY BLOCK-----
lQdGBGZ0abcdefghijklmnopqrstuvwxyz0123456789
-----END PGP PRIVATE ""KEY BLOCK-----"
  run hook; [ "$status" -ne 0 ]
}
@test "blocks a GitHub token" {
  stage t.txt "token=ghp_""R8m2kZq9Lw4XvT7bN1cYp3Hs6Df0Gj5Ae2Ku"
  run hook; [ "$status" -ne 0 ]
}
@test "allows a clean README" {
  stage README.md "RoninOS is an experimental project."
  run hook; [ "$status" -eq 0 ]
}
@test "private rules (owner-only, not in the repo) block the owner's handle" {
  [ -f /private/leaks-private.toml ] || skip "no private rules on this machine"
  stage a.txt "$(cat /private/test-sample.txt)"
  run hook; [ "$status" -ne 0 ]
}
